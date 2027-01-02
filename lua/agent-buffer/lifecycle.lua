-- Terminal job lifecycle for agent-buffer: spawning jobs, exit callbacks, exit notifications,
-- intentional stop tracking, buffer creation, restart/kill, and buffer-delete cleanup.

local config = require("agent-buffer.config")
local input = require("agent-buffer.input")
local io_mod = require("agent-buffer.io")
local message = require("agent-buffer.message")
local state = require("agent-buffer.state")
local window = require("agent-buffer.window")

local M = {}

local cleanup_wired = false
-- Buffers intentionally stopped via :AgentBufferRestart / :AgentBufferKill keep their output buffer
-- even when close_on_exit = "always".
local intentional_stops = {}
-- Per-buffer one-shot timers that fire `User AgentBufferActivity { busy = false }` once output settles.
local idle_timers = {}
-- Generic environment variables injected into spawned/opened agent processes (configured by callers via set_env).
local extra_env = {}

local BUSY_WINDOW_MS = state.BUSY_WINDOW_MS

local function cancel_idle_timer(bufnr)
  local tid = idle_timers[bufnr]
  if tid then
    pcall(vim.fn.timer_stop, tid)
    idle_timers[bufnr] = nil
  end
end

---Set (replace by default, or merge when `opts.merge == true`) generic environment variables
---passed to every launched Agent process. In merge mode, `vim.NIL` deletes an existing key.
---@param map table<string, any>|nil
---@param opts? { merge?: boolean }
function M.set_env(map, opts)
  if not (type(opts) == "table" and opts.merge == true) then
    extra_env = {}
  end
  if type(map) == "table" then
    for k, v in pairs(map) do
      if type(k) == "string" and k ~= "" then
        if v == vim.NIL then
          extra_env[k] = nil
        elseif v ~= nil then
          extra_env[k] = tostring(v)
        end
      end
    end
  end
end

---Return a deep copy of the current global extra environment variables.
---@return table<string, string>
function M.get_env()
  return vim.deepcopy(extra_env)
end

---Parse `cmd` into a copy with known session-resume flags stripped and the list of matched flags.
---Single source of truth shared by `fresh = true` spawning and `ab.resume_flags(profile_name)`.
---@param cmd string[]
---@return string[] cleaned, string[] matched
local function parse_resume_flags(cmd)
  local out = { cmd[1] }
  local matched = {}
  local seen = {}
  local i = 2
  while i <= #cmd do
    local arg = tostring(cmd[i] or "")
    local low = arg:lower()
    local next_arg = tostring(cmd[i + 1] or "")
    -- Bare `-c` is a boolean continue flag (`claude -c`, `agy -c`) taking no positional arg;
    -- when followed by a non-flag value (`codex -c k=v`, `nvim -c "lua ..."`, `sh -c "..."`), preserve it.
    local is_bare_continue = low == "-c" and (next_arg == "" or next_arg:match("^%-") ~= nil)
    local is_resume_subcmd = low == "resume" and i == 2
    if is_bare_continue
      or low == "-r"
      or low == "--continue"
      or low == "--resume"
      or is_resume_subcmd
      or low == "--last"
      or low:match("^%-%-resume=")
      or low:match("^%-%-continue=")
    then
      if not seen[arg] then
        seen[arg] = true
        matched[#matched + 1] = arg
      end
      -- Skip resume flag (and its immediate non-flag session-id argument for `-r <id>` / `--resume <id>` / `resume <id>`).
      -- `--continue` is a boolean switch across supported CLIs and never consumes a trailing positional argument.
      if (low == "-r" or low == "--resume" or is_resume_subcmd) and next_arg ~= "" and not next_arg:match("^%-") then
        i = i + 2
      else
        i = i + 1
      end
    else
      out[#out + 1] = arg
      i = i + 1
    end
  end
  return out, matched
end

---Append `extra_args` onto `cmd` without duplicating flags already configured in `cmd`.
---Treats a `-flag` followed by a non-flag value as a single 2-token unit.
---@param cmd string[]
---@param extra_args string[]
---@return string[]
local function append_unique_args(cmd, extra_args)
  local existing = {}
  for idx = 2, #cmd do
    existing[tostring(cmd[idx] or "")] = true
  end
  local i = 1
  while i <= #extra_args do
    local tok = tostring(extra_args[i] or "")
    local nxt = extra_args[i + 1]
    local is_pair = tok:match("^%-") ~= nil and type(nxt) == "string" and nxt ~= "" and nxt:match("^%-") == nil
    if tok ~= "" and not existing[tok] then
      cmd[#cmd + 1] = tok
      existing[tok] = true
      if is_pair then
        cmd[#cmd + 1] = nxt
      end
    end
    i = i + (is_pair and 2 or 1)
  end
  return cmd
end

---Return session-resume flags configured on `profile_name` that `fresh = true` will strip.
---@param profile_name string|nil
---@return string[]
function M.resume_flags(profile_name)
  if type(profile_name) ~= "string" or profile_name == "" then
    return {}
  end
  local map = config.options and config.options.profiles
  local prof = type(map) == "table" and map[profile_name] or nil
  if type(prof) ~= "table" or type(prof.cmd) ~= "table" then
    return {}
  end
  local _, matched = parse_resume_flags(prof.cmd)
  return matched
end

local function notify(msg, level)
  vim.notify("agent-buffer: " .. msg, level or vim.log.levels.INFO)
end

local function set_buffer_meta(bufnr, meta)
  state.set(bufnr, meta)
  vim.b[bufnr].agent_buffer = meta
end

local function format_duration(ms)
  if type(ms) ~= "number" or ms < 1000 then
    return nil
  end
  local seconds = math.floor(ms / 1000)
  if seconds < 60 then
    return ("%ds"):format(seconds)
  end
  local minutes = math.floor(seconds / 60)
  if minutes < 60 then
    return ("%dm %02ds"):format(minutes, seconds % 60)
  end
  return ("%dh %02dm"):format(math.floor(minutes / 60), minutes % 60)
end

local function notify_exit(profile_name, code, started_at, intentional, displayed, reported)
  local policy = config.options.notify_on_exit
  if policy == false or intentional or reported then
    return
  end
  if displayed and policy ~= "always" then
    return
  end
  if type(vim.v.exiting) == "number" then
    return
  end
  local now = vim.uv and vim.uv.now() or nil
  local took = format_duration(now and started_at and (now - started_at) or nil)
  local msg = code == 0
      and ("%s exited cleanly"):format(profile_name)
    or ("%s exited with code %d"):format(profile_name, code)
  if took then
    msg = msg .. " after " .. took
  end
  notify(msg, code == 0 and vim.log.levels.INFO or vim.log.levels.WARN)
end

-- Guard strictly on launch token so a late exit callback after :bwipeout! + bufnr reuse never touches user files.
local function on_job_exit(bufnr, token, profile_name, code)
  local prev = state.get(bufnr)
  if not prev or prev.token ~= token then
    if not prev then
      intentional_stops[bufnr] = nil
    end
    return
  end
  cancel_idle_timer(bufnr)
  local displayed = vim.api.nvim_buf_is_valid(bufnr) and window.is_displayed(bufnr)
  local intentional = intentional_stops[bufnr] == true
  io_mod.cancel_ready_timer(bufnr)

  if vim.api.nvim_buf_is_valid(bufnr) then
    local meta = vim.tbl_extend("force", state.get(bufnr) or {}, {
      status = "exited",
      exit_code = code,
    })
    set_buffer_meta(bufnr, meta)
    vim.api.nvim_exec_autocmds("User", {
      pattern = "AgentBufferExit",
      data = { bufnr = bufnr, profile = profile_name, exit_code = code },
    })

    local report_to = prev.report_to
    local reported = false
    if report_to and report_to ~= bufnr and type(vim.v.exiting) ~= "number" then
      pcall(function()
        local label = message.label(bufnr) or profile_name
        local ok = message.tell(
          "#" .. report_to,
          ("[agent-buffer] helper %s exited (code %d)"):format(label, code),
          {}
        )
        reported = ok == true
      end)
    end
    notify_exit(profile_name, code, prev.started_at, intentional, displayed, reported)

    intentional_stops[bufnr] = nil
    local policy = config.options.close_on_exit
    local should_close = not intentional
      and (policy == "always" or (code == 0 and (policy == true or policy == "success")))
    if should_close then
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(bufnr) then
          return
        end
        local cur_meta = state.get(bufnr)
        if not cur_meta or cur_meta.token ~= token then
          return
        end
        local function normal_wins(tab)
          local count = 0
          for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
            if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_config(w).relative == "" then
              count = count + 1
            end
          end
          return count
        end
        for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
          for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
            if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == bufnr then
              local is_float = vim.api.nvim_win_get_config(win).relative ~= ""
              if is_float or normal_wins(tab) > 1 or #vim.api.nvim_list_tabpages() > 1 then
                pcall(vim.api.nvim_win_close, win, false)
              end
            end
          end
        end
        if vim.api.nvim_buf_is_valid(bufnr) then
          pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
        end
        state.clear(bufnr)
        vim.api.nvim_exec_autocmds("User", {
          pattern = "AgentBufferClosed",
          data = { bufnr = bufnr, profile = profile_name, exit_code = code },
        })
      end)
    end
  else
    intentional_stops[bufnr] = nil
    state.clear(bufnr)
  end
end

local function agent_buffer_name(profile_name)
  local used = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    used[vim.api.nvim_buf_get_name(b)] = true
  end
  local base = "term://agent-buffer/" .. profile_name
  local name, n = base, 1
  while used[name] do
    n = n + 1
    name = ("%s-%d"):format(base, n)
  end
  return name
end

function M.start_job_in_buffer(bufnr, profile_name, cwd_override, job_opts)
  M.ensure_cleanup_wired()
  job_opts = job_opts or {}
  local profile = config.options.profiles[profile_name]
  if not profile or not profile.cmd or #profile.cmd == 0 then
    return nil, ("profile '%s' is not configured with a valid cmd"):format(tostring(profile_name))
  end

  local cwd = cwd_override or profile.cwd or vim.fn.getcwd()
  local exe = config.resolve_cmd(profile.cmd[1], cwd)
  if not exe then
    local runnable = config.runnable_profiles()
    local hint = #runnable > 0
        and (" (available: " .. table.concat(runnable, ", ") .. ")")
      or " (no runnable CLI agent found on PATH; run :checkhealth agent-buffer)"
    return nil, ("profile '%s': command is not runnable: %s%s"):format(profile_name, tostring(profile.cmd[1]), hint)
  end
  local cmd = vim.deepcopy(profile.cmd)
  cmd[1] = exe
  if job_opts.fresh == true then
    cmd = parse_resume_flags(cmd)
  end
  local auto_approved = false
  if job_opts.auto_approve == true and type(profile.auto_approve_args) == "table" and #profile.auto_approve_args > 0 then
    cmd = append_unique_args(cmd, profile.auto_approve_args)
    auto_approved = true
  end
  local token = ("%d-%d"):format(bufnr, vim.uv and vim.uv.hrtime() or (os.time() * 1000))
  local session_id = ("%s-%s"):format(profile_name, token)
  local env = vim.tbl_extend(
    "force",
    {},
    extra_env,
    profile.env or {},
    type(job_opts.env) == "table" and job_opts.env or {},
    message.env(token)
  )
  env.AGENT_BUFFER_PROFILE = profile_name
  env.AGENT_BUFFER_SESSION_ID = session_id
  if job_opts.fresh == true then
    env.AGENT_BUFFER_FRESH = "1"
  end
  if auto_approved then
    env.AGENT_BUFFER_AUTO_APPROVE = "1"
  end
  if job_opts.parent_label then
    env.AGENT_BUFFER_PARENT = job_opts.parent_label
  end
  local ok, job_id = pcall(vim.fn.jobstart, cmd, {
    term = true,
    cwd = cwd,
    env = next(env) and env or nil,
    clear_env = profile.clear_env,
    on_exit = function(_, code, _)
      on_job_exit(bufnr, token, profile_name, code)
    end,
  })

  if not ok or job_id <= 0 then
    local reason = ok and ("jobstart returned " .. job_id) or tostring(job_id)
    return nil, ("failed to start profile '%s': %s"):format(profile_name, reason)
  end

  local started_now = vim.uv and vim.uv.now() or (os.time() * 1000)
  cancel_idle_timer(bufnr)
  set_buffer_meta(bufnr, {
    profile = profile_name,
    job_id = job_id,
    token = token,
    session_id = session_id,
    fresh = job_opts.fresh == true,
    auto_approve = auto_approved,
    status = "running",
    exit_code = nil,
    cwd = cwd,
    started_at = started_now,
    last_output_at = started_now,
    report_to = job_opts.report_to,
  })
  -- Track real terminal output bursts with zero idle polling or per-chunk timer churn
  -- so UI layers can show working vs idle state via `ab.status(bufnr).busy` and `User AgentBufferActivity`.
  local function arm_idle_timer(delay_ms)
    if idle_timers[bufnr] then
      return
    end
    local tid
    tid = vim.fn.timer_start(delay_ms or (BUSY_WINDOW_MS + 20), function()
      if idle_timers[bufnr] == tid then
        idle_timers[bufnr] = nil
      end
      local latest = state.get(bufnr)
      if not latest or latest.token ~= token or latest.status ~= "running" then
        return
      end
      local now_ts = vim.uv and vim.uv.now() or (os.time() * 1000)
      local elapsed = type(latest.last_output_at) == "number" and (now_ts - latest.last_output_at) or BUSY_WINDOW_MS
      if elapsed >= BUSY_WINDOW_MS then
        vim.api.nvim_exec_autocmds("User", {
          pattern = "AgentBufferActivity",
          data = { bufnr = bufnr, profile = profile_name, busy = false },
        })
      else
        arm_idle_timer((BUSY_WINDOW_MS - elapsed) + 20)
      end
    end)
    idle_timers[bufnr] = tid
  end

  arm_idle_timer()
  local idle_scheduled = false
  pcall(vim.api.nvim_buf_attach, bufnr, false, {
    on_lines = function()
      local cur = state.get(bufnr)
      if not cur or cur.token ~= token or cur.status ~= "running" then
        return true
      end
      local ts = vim.uv and vim.uv.now() or (os.time() * 1000)
      local was_busy = state.is_busy(cur, ts)
      cur.last_output_at = ts
      if was_busy and (idle_timers[bufnr] ~= nil or idle_scheduled) then
        return
      end
      idle_scheduled = true
      vim.schedule(function()
        idle_scheduled = false
        local latest = state.get(bufnr)
        if not latest or latest.token ~= token or latest.status ~= "running" then
          return
        end
        arm_idle_timer()
        if not was_busy then
          vim.api.nvim_exec_autocmds("User", {
            pattern = "AgentBufferActivity",
            data = { bufnr = bufnr, profile = profile_name, busy = true },
          })
        end
      end)
    end,
  })
  if job_opts.focus ~= false and vim.api.nvim_get_current_buf() == bufnr then
    state.focus(bufnr)
  end

  pcall(vim.api.nvim_buf_set_name, bufnr, agent_buffer_name(profile_name))
  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferOpen",
    data = { bufnr = bufnr, profile = profile_name, job_id = job_id, cwd = cwd },
  })
  return job_id
end

function M.ensure_cleanup_wired()
  if cleanup_wired then
    return
  end
  cleanup_wired = true
  local group = vim.api.nvim_create_augroup("AgentBufferCleanup", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = group,
    callback = function(ev)
      local bufnr = ev.buf
      cancel_idle_timer(bufnr)
      io_mod.cancel_ready_timer(bufnr)
      if state.get(bufnr) then
        intentional_stops[bufnr] = nil
        state.clear(bufnr)
      end
    end,
  })
end

function M.configure_buffer(api, bufnr, profile_name, opts)
  opts = opts or {}
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].scrollback = config.options.scrollback
  if opts.buflisted ~= nil then
    vim.bo[bufnr].buflisted = opts.buflisted
  end
  input.wire_term_esc(bufnr, profile_name, function(b) return api.send_esc(b) end)
  input.wire_normal_scroll(bufnr, function(dir, s_opts) return api.scroll(dir, s_opts) end)
end

function M.create_buffer(api, profile_name, smods, cwd, opts)
  opts = type(opts) == "table" and opts or {}
  profile_name = profile_name or config.options.default_profile

  local previous_win = vim.api.nvim_get_current_win()
  local previous_buf = vim.api.nvim_get_current_buf()
  local placeholder = window.open_for(smods)
  local agent_win = vim.api.nvim_get_current_win()
  local bufnr = vim.api.nvim_create_buf(true, false)
  window.wire_options()
  window.remember_sidescrolloff(agent_win)
  window.mark_initializing(bufnr, true)
  local displayed, err = pcall(vim.api.nvim_set_current_buf, bufnr)
  local job_id
  if displayed then
    -- Reserve the local WinBar BEFORE termopen so the PTY starts at its exact final row height (zero post-open resize)
    window.sync_normal_hint(agent_win)
    M.configure_buffer(api, bufnr, profile_name)
    job_id, err = M.start_job_in_buffer(bufnr, profile_name, cwd, {
      fresh = opts.fresh == true,
      auto_approve = opts.auto_approve == true,
    })
  end
  window.mark_initializing(bufnr, false)

  if not job_id then
    if agent_win ~= previous_win and vim.api.nvim_win_is_valid(agent_win) then
      pcall(vim.api.nvim_win_close, agent_win, true)
    end
    if vim.api.nvim_win_is_valid(previous_win) then
      if vim.api.nvim_buf_is_valid(previous_buf) and vim.api.nvim_win_get_buf(previous_win) == bufnr then
        pcall(vim.api.nvim_win_set_buf, previous_win, previous_buf)
      end
      pcall(vim.api.nvim_set_current_win, previous_win)
      window.sync_sidescrolloff(previous_win)
      window.sync_normal_hint(previous_win)
    end
    if vim.api.nvim_buf_is_valid(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
    window.delete_placeholder(placeholder)
    notify(tostring(err), vim.log.levels.ERROR)
    return nil
  end

  window.sync_sidescrolloff(agent_win)
  window.sync_normal_hint(agent_win)
  window.delete_placeholder(placeholder)
  if config.options.auto_insert and opts.defer_insert ~= true then
    vim.cmd.startinsert()
  end
  return bufnr
end

function M.restart(api, opts)
  opts = opts or {}
  local bufnr = vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.profile then
    notify("current buffer is not an agent buffer", vim.log.levels.WARN)
    return nil
  end

  local profile = config.options.profiles[meta.profile]
  local cmd = profile and profile.cmd
  local cwd = (profile and profile.cwd) or meta.cwd or vim.fn.getcwd()
  if type(cmd) ~= "table" or type(cmd[1]) ~= "string" or not config.resolve_cmd(cmd[1], cwd) then
    notify(
      ("cannot restart: command for profile '%s' is not runnable (see :checkhealth agent-buffer)"):format(meta.profile),
      vim.log.levels.ERROR
    )
    return nil
  end

  local killed = false
  if meta.status == "running" and meta.job_id and opts.kill_old ~= false then
    intentional_stops[bufnr] = true
    local ok_stop, stopped = pcall(vim.fn.jobstop, meta.job_id)
    if ok_stop and stopped == 1 then
      killed = true
    else
      intentional_stops[bufnr] = nil
    end
  end

  local keep_fresh = meta.fresh == true
  if opts.fresh ~= nil then
    keep_fresh = opts.fresh == true
  end
  local keep_auto_approve = meta.auto_approve == true
  if opts.auto_approve ~= nil then
    keep_auto_approve = opts.auto_approve == true
  end
  local new_bufnr = M.create_buffer(api, meta.profile, opts.smods, cwd, {
    fresh = keep_fresh,
    auto_approve = keep_auto_approve,
  })
  if new_bufnr then
    notify(("restarted profile '%s' in a new buffer%s (old buf %d kept)"):format(
      meta.profile,
      killed and " after stopping the old process" or "",
      bufnr
    ))
  end
  return new_bufnr
end

function M.kill(opts)
  local bufnr = (type(opts) == "table" and type(opts.bufnr) == "number" and opts.bufnr)
    or (type(opts) == "number" and opts)
    or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    notify("no running agent job in target buffer", vim.log.levels.WARN)
    return false
  end
  if meta.status ~= "running" then
    notify("agent job is not running", vim.log.levels.WARN)
    return false
  end
  intentional_stops[bufnr] = true
  local ok, stopped = pcall(vim.fn.jobstop, meta.job_id)
  if not ok or stopped ~= 1 then
    intentional_stops[bufnr] = nil
    local reason = not ok and tostring(stopped) or "process already exited"
    notify("failed to stop the agent job: " .. reason, vim.log.levels.ERROR)
    return false
  end
  return true
end

return M
