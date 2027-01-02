-- Public facade for agent-buffer.nvim.
-- Delegates job lifecycle to `agent-buffer.lifecycle`, terminal I/O to `agent-buffer.io`,
-- window layout to `agent-buffer.window`, and inter-agent RPC to `agent-buffer.message`.

local config = require("agent-buffer.config")
local input = require("agent-buffer.input")
local io_mod = require("agent-buffer.io")
local lifecycle = require("agent-buffer.lifecycle")
local message = require("agent-buffer.message")
local screen = require("agent-buffer.screen")
local state = require("agent-buffer.state")
local window = require("agent-buffer.window")

local M = {}

local function notify(msg, level)
  vim.notify("agent-buffer: " .. msg, level or vim.log.levels.INFO)
end

local function buffer_in_dialog(bufnr, info)
  return screen.buffer_in_dialog(bufnr, info, config.options and config.options.profiles)
end

local function deliver_prompt(bufnr, prompt, submit, wait_via_send)
  if type(prompt) ~= "string" or prompt == "" then
    return
  end
  local clean = message.sanitize(prompt)
  if not clean:find("%S") then
    return
  end
  if wait_via_send then
    M.send(clean, { bufnr = bufnr, submit = submit == true, wait_ready = true })
  else
    io_mod.send_when_ready(M, bufnr, clean, submit == true)
  end
end

-- Re-export scroll sequence builder and direct I/O primitives
M.wheel_sequence = input.wheel_sequence
M.send = io_mod.send
M.scroll = io_mod.scroll
M.send_esc = io_mod.send_esc
M.send_keys = io_mod.send_keys
M.read = io_mod.read
M.kill = lifecycle.kill
M.set_env = lifecycle.set_env
M.get_env = lifecycle.get_env
M.resume_flags = lifecycle.resume_flags

function M.open(profile_name, opts)
  opts = opts or {}
  profile_name = profile_name or config.options.default_profile
  state.prune()

  -- Reuse only listed interactive buffers so foreground opens never hijack unlisted background spawns
  local existing = state.find_latest_alive_listed(profile_name)
  if existing and vim.api.nvim_buf_is_valid(existing) then
    local previous_win = vim.api.nvim_get_current_win()
    local placeholder = window.open_for(opts.smods)
    local win = vim.api.nvim_get_current_win()
    window.wire_options()
    window.remember_sidescrolloff(win)
    local ok_buf, err_buf = pcall(vim.api.nvim_set_current_buf, existing)
    if not ok_buf then
      if win ~= previous_win and vim.api.nvim_win_is_valid(win) then
        pcall(vim.api.nvim_win_close, win, true)
      end
      if vim.api.nvim_win_is_valid(previous_win) then
        pcall(vim.api.nvim_set_current_win, previous_win)
      end
      window.delete_placeholder(placeholder)
      notify("failed to switch to agent buffer: " .. tostring(err_buf), vim.log.levels.ERROR)
      return nil
    end
    window.sync_sidescrolloff(win)
    window.delete_placeholder(placeholder)
    if config.options.auto_insert and opts.defer_insert ~= true then
      vim.cmd.startinsert()
    end
    deliver_prompt(existing, opts.prompt, opts.submit == true, true)
    return existing
  end

  local bufnr = lifecycle.create_buffer(M, profile_name, opts.smods, opts.cwd, {
    defer_insert = opts.defer_insert == true,
  })
  if bufnr then
    deliver_prompt(bufnr, opts.prompt, opts.submit == true, false)
  end
  return bufnr
end

function M.new(profile_name, opts)
  opts = opts or {}
  profile_name = profile_name or config.options.default_profile
  local bufnr = lifecycle.create_buffer(M, profile_name, opts.smods, opts.cwd, {
    defer_insert = opts.defer_insert == true,
  })
  if bufnr then
    deliver_prompt(bufnr, opts.prompt, opts.submit == true, false)
  end
  return bufnr
end

function M.restart(opts)
  return lifecycle.restart(M, opts)
end

function M.tell(target, text, opts)
  opts = opts or {}
  return message.tell(target, text, { submit = opts.submit, force = opts.force, raw = opts.raw })
end

function M.send_line(opts)
  return io_mod.send_line(M, opts)
end

function M.get_visual_selection()
  return io_mod.get_visual_selection()
end

function M.send_visual(opts)
  return io_mod.send_visual(M, opts)
end

function M.send_command(args, cmd)
  return io_mod.send_command(M, args, cmd)
end

function M.is_agent_buffer(bufnr)
  return state.get(bufnr or vim.api.nvim_get_current_buf()) ~= nil
end

---Mark an Agent buffer as most recently focused (single runtime source of truth for focus ordering).
---@param bufnr integer
---@return boolean
function M.mark_focused(bufnr)
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) or not state.get(bufnr) then
    return false
  end
  state.focus(bufnr)
  return true
end

---Public runtime status snapshot for an Agent buffer (nil if not an agent buffer).
---Preferred integration API for statusline, workflow, and product layers.
---@param bufnr? integer
---@return { bufnr: integer, profile: string, session_id?: string, fresh: boolean, auto_approve: boolean, status: string, running: boolean, busy: boolean, in_dialog: boolean, last_output_at?: integer, exit_code?: integer, cwd?: string, started_at?: integer, focused_at?: integer }|nil
function M.status(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local info = state.get(bufnr)
  if type(info) ~= "table" then
    return nil
  end
  return {
    bufnr = bufnr,
    profile = info.profile,
    session_id = info.session_id,
    fresh = info.fresh == true,
    auto_approve = info.auto_approve == true,
    status = info.status,
    running = info.status == "running",
    busy = state.is_busy(info),
    in_dialog = buffer_in_dialog(bufnr, info),
    last_output_at = info.last_output_at,
    exit_code = info.exit_code,
    cwd = info.cwd,
    started_at = info.started_at,
    focused_at = state.focused_at(bufnr),
  }
end

---Return declared CLI config file descriptors from configured profiles (sorted by profile).
---@param profile_name? string
---@return table[]
function M.config_files(profile_name)
  local out = {}
  local map = config.options and config.options.profiles
  if type(map) ~= "table" then
    return out
  end
  local names = {}
  if profile_name then
    if type(map[profile_name]) == "table" then
      names[1] = profile_name
    end
  else
    for name in pairs(map) do
      names[#names + 1] = name
    end
    table.sort(names)
  end
  for _, name in ipairs(names) do
    local prof = map[name]
    if type(prof) == "table" and type(prof.config_files) == "table" then
      for _, cf in ipairs(prof.config_files) do
        if type(cf) == "table" and type(cf.path) == "string" and cf.path ~= "" then
          local entry = vim.deepcopy(cf)
          entry.profile = name
          entry.label = cf.label or (name .. " config")
          entry.scope = cf.scope == "project" and "project" or "global"
          entry.path = cf.path
          out[#out + 1] = entry
        end
      end
    end
  end
  return out
end

function M.list()
  state.prune()
  local out = {}
  for _, entry in ipairs(state.entries()) do
    local info = entry.meta
    out[#out + 1] = {
      bufnr = entry.bufnr,
      profile = info.profile,
      session_id = info.session_id,
      fresh = info.fresh == true,
      auto_approve = info.auto_approve == true,
      job_id = info.job_id,
      status = info.status,
      busy = state.is_busy(info),
      in_dialog = buffer_in_dialog(entry.bufnr, info),
      exit_code = info.exit_code,
      cwd = info.cwd,
      started_at = info.started_at,
      focused_at = state.focused_at(entry.bufnr),
    }
  end
  table.sort(out, function(a, b)
    return (a.started_at or 0) < (b.started_at or 0)
  end)
  return out
end

function M.open_current_file(opts)
  opts = opts or {}
  local file = vim.api.nvim_buf_get_name(0)
  return M.open(opts.profile, {
    smods = opts.smods or { vertical = true },
    cwd = opts.cwd,
    prompt = (file and file ~= "") and file or nil,
    submit = opts.submit == true,
  })
end

function M.spawn(profile_name, opts)
  opts = opts or {}
  profile_name = profile_name or config.options.default_profile
  local profile = config.options.profiles[profile_name]
  if not profile or not profile.cmd or #profile.cmd == 0 then
    return nil, ("profile '%s' is not configured"):format(tostring(profile_name))
  end
  local has_win = type(opts.win) == "number" and vim.api.nvim_win_is_valid(opts.win)
  local is_visible = opts.visible == true or (opts.visible ~= false and has_win)
  window.wire_options()
  local parent = message.buffer_of_token(opts.parent_token)
  local bufnr = vim.api.nvim_create_buf(true, false)
  lifecycle.configure_buffer(M, bufnr, profile_name, { buflisted = is_visible })

  local ok, res = pcall(vim.api.nvim_buf_call, bufnr, function()
    local job_id, err = lifecycle.start_job_in_buffer(bufnr, profile_name, opts.cwd, {
      focus = false,
      fresh = opts.fresh == true,
      auto_approve = opts.auto_approve == true,
      env = opts.env,
      parent_label = parent and message.label(parent) or nil,
      report_to = parent,
    })
    return { job_id = job_id, err = err }
  end)
  if not ok or type(res) ~= "table" or not res.job_id then
    if vim.api.nvim_buf_is_valid(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
    return nil, (not ok and tostring(res)) or (type(res) == "table" and res.err) or "failed to start"
  end

  if is_visible then
    local ok_open = pcall(function()
      if type(opts.win) == "number" and vim.api.nvim_win_is_valid(opts.win) then
        vim.api.nvim_set_current_win(opts.win)
        window.remember_sidescrolloff(opts.win)
        vim.api.nvim_win_set_buf(opts.win, bufnr)
        state.focus(bufnr)
        window.sync_sidescrolloff(opts.win)
        window.sync_normal_hint(opts.win)
      else
        local placeholder = window.open_for({ vertical = true })
        local win = vim.api.nvim_get_current_win()
        window.remember_sidescrolloff(win)
        vim.api.nvim_set_current_buf(bufnr)
        window.sync_sidescrolloff(win)
        window.sync_normal_hint(win)
        window.delete_placeholder(placeholder)
      end
    end)
    if not ok_open then
      notify(
        ("spawned %s but could not open it in a split"):format(message.label(bufnr) or profile_name),
        vim.log.levels.WARN
      )
    end
  end
  deliver_prompt(bufnr, opts.prompt, opts.submit ~= false, false)
  return bufnr
end

function M.profiles()
  local names = {}
  local map = config.options and config.options.profiles
  if type(map) == "table" then
    for name in pairs(map) do
      names[#names + 1] = name
    end
    table.sort(names)
  end
  return names
end

---Return a read-only copy of a configured profile descriptor (or nil if unknown).
---Allows downstream integrations to inspect profile metadata (such as `cmd` or `cwd`)
---strictly through the public API without importing `agent-buffer.config`.
---@param name string
---@return table|nil
function M.profile(name)
  if type(name) ~= "string" or name == "" then
    return nil
  end
  local map = config.options and config.options.profiles
  local prof = type(map) == "table" and map[name] or nil
  if type(prof) ~= "table" then
    return nil
  end
  local copy = vim.deepcopy(prof)
  copy.name = name
  return copy
end

function M.runnable_profiles()
  return config.runnable_profiles()
end

---Resolve a CLI executable through agent-buffer's platform-aware PATH resolver.
---@param cmd string
---@param cwd? string
---@return string|nil
function M.resolve_cmd(cmd, cwd)
  return config.resolve_cmd(cmd, cwd)
end

---Invalidate agent-buffer's cached PATH index so newly installed CLIs are detected immediately.
function M.refresh_path()
  config.refresh_path()
end

---Register a CLI Agent profile if not already present (never overwrites an existing profile).
---@param name string
---@param spec { cmd: string[], cwd?: string, env?: table }
---@return boolean
function M.ensure_profile(name, spec)
  if type(name) ~= "string" or name == "" or type(spec) ~= "table" or type(spec.cmd) ~= "table" or #spec.cmd == 0 then
    return false
  end
  config.options = config.options or {}
  config.options.profiles = config.options.profiles or {}
  if not config.options.profiles[name] then
    config.options.profiles[name] = vim.deepcopy(spec)
  end
  return true
end

---Remove a runtime CLI Agent profile by name.
---@param name string
---@return boolean
function M.remove_profile(name)
  if type(name) ~= "string" or name == "" then
    return false
  end
  local map = config.options and config.options.profiles
  if type(map) ~= "table" or map[name] == nil then
    return false
  end
  map[name] = nil
  if config.options.default_profile == name then
    config.options.default_profile = config.resolve_default(map)
  end
  return true
end

---Update the active default profile through the public API.
---@param name string
---@return boolean
function M.set_default_profile(name)
  if type(name) ~= "string" or name == "" then
    return false
  end
  local map = config.options and config.options.profiles
  if type(map) ~= "table" or type(map[name]) ~= "table" then
    return false
  end
  config.options.default_profile = name
  return true
end

function M.setup(opts)
  config.setup(opts)
  if vim.fn.has("nvim-0.13") == 0 then
    vim.notify_once(
      ("agent-buffer: requires Neovim 0.13+ (running %s); automatic file reload is unavailable")
        :format(tostring(vim.version())),
      vim.log.levels.WARN
    )
  end
  lifecycle.ensure_cleanup_wired()
  state.prune()
end

return M
