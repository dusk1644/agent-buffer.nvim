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
  local exiting = vim.v.exiting
  if type(exiting) == "number" and exiting ~= 0 then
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
    local exiting = vim.v.exiting
    if report_to and report_to ~= bufnr and not (type(exiting) == "number" and exiting ~= 0) then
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
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_buf(win) == bufnr and #vim.api.nvim_list_wins() > 1 then
            pcall(vim.api.nvim_win_close, win, false)
          end
        end
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
        state.clear(bufnr)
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
  local token = ("%d-%d"):format(bufnr, vim.uv and vim.uv.hrtime() or (os.time() * 1000))
  local env = vim.tbl_extend("force", {}, profile.env or {}, message.env(token))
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

  set_buffer_meta(bufnr, {
    profile = profile_name,
    job_id = job_id,
    token = token,
    status = "running",
    exit_code = nil,
    cwd = cwd,
    started_at = vim.uv and vim.uv.now() or (os.time() * 1000),
    report_to = job_opts.report_to,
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
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    callback = function(ev)
      local bufnr = ev.buf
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

function M.create_buffer(api, profile_name, smods, cwd)
  profile_name = profile_name or config.options.default_profile

  local previous_win = vim.api.nvim_get_current_win()
  local previous_buf = vim.api.nvim_get_current_buf()
  local placeholder = window.open_for(smods)
  local agent_win = vim.api.nvim_get_current_win()
  local bufnr = vim.api.nvim_create_buf(true, false)
  window.wire_options()
  window.remember_sidescrolloff(agent_win)
  local displayed, err = pcall(vim.api.nvim_set_current_buf, bufnr)
  local job_id
  if displayed then
    M.configure_buffer(api, bufnr, profile_name)
    job_id, err = M.start_job_in_buffer(bufnr, profile_name, cwd)
  end

  if not job_id then
    if agent_win ~= previous_win and vim.api.nvim_win_is_valid(agent_win) then
      vim.api.nvim_win_close(agent_win, true)
    end
    if vim.api.nvim_win_is_valid(previous_win) then
      if vim.api.nvim_buf_is_valid(previous_buf) and vim.api.nvim_win_get_buf(previous_win) == bufnr then
        vim.api.nvim_win_set_buf(previous_win, previous_buf)
      end
      vim.api.nvim_set_current_win(previous_win)
    end
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
    window.delete_placeholder(placeholder)
    notify(tostring(err), vim.log.levels.ERROR)
    return nil
  end

  window.sync_sidescrolloff(agent_win)
  window.delete_placeholder(placeholder)
  if config.options.auto_insert then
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
    if pcall(vim.fn.jobstop, meta.job_id) then
      killed = true
    else
      intentional_stops[bufnr] = nil
    end
  end

  local new_bufnr = M.create_buffer(api, meta.profile, opts.smods, cwd)
  if new_bufnr then
    notify(("restarted profile '%s' in a new buffer%s (old buf %d kept)"):format(
      meta.profile,
      killed and " after stopping the old process" or "",
      bufnr
    ))
  end
  return new_bufnr
end

function M.kill()
  local bufnr = vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    notify("no running agent job in current buffer", vim.log.levels.WARN)
    return false
  end
  if meta.status ~= "running" then
    notify("agent job is not running", vim.log.levels.WARN)
    return false
  end
  intentional_stops[bufnr] = true
  local ok, err = pcall(vim.fn.jobstop, meta.job_id)
  if not ok then
    intentional_stops[bufnr] = nil
    notify("failed to stop the agent job: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  return true
end

return M
