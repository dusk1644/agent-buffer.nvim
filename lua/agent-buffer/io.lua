-- Terminal I/O operations for agent-buffer: sending text/lines/selections, logical keys,
-- scroll forwarding, tail reading, and ready-gated initial prompt delivery.

local config = require("agent-buffer.config")
local input = require("agent-buffer.input")
local message = require("agent-buffer.message")
local screen = require("agent-buffer.screen")
local state = require("agent-buffer.state")

local M = {}

local ready_timers = {}
local ready_queues = {}

function M.cancel_ready_timer(bufnr)
  local id = ready_timers[bufnr]
  if id then
    pcall(vim.fn.timer_stop, id)
    ready_timers[bufnr] = nil
  end
  ready_queues[bufnr] = nil
end

local function notify(msg, level)
  vim.notify("agent-buffer: " .. msg, level or vim.log.levels.INFO)
end

local function chansend(job_id, data, opts)
  opts = opts or {}
  local ok, sent = pcall(vim.fn.chansend, job_id, data)
  if not ok then
    if not opts.silent then
      notify("failed to send to the agent: " .. tostring(sent), vim.log.levels.ERROR)
    end
    return false
  end
  if type(sent) ~= "number" or sent <= 0 then
    if not opts.silent then
      notify("agent is not accepting input (it may have just exited)", vim.log.levels.WARN)
    end
    return false
  end
  return true
end

function M.send(text, opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    notify("buffer is not an agent buffer", vim.log.levels.WARN)
    return false
  end
  if meta.status ~= "running" then
    notify("agent job is not running", vim.log.levels.WARN)
    return false
  end
  text = message.sanitize(text)
  if text == "" then
    if opts.submit then
      return chansend(meta.job_id, "\r", { silent = opts.silent })
    end
    return true
  end
  local data = text:find("\n") and ("\27[200~" .. text .. "\27[201~") or text
  if opts.submit then
    data = data .. "\r"
  end
  return chansend(meta.job_id, data, { silent = opts.silent })
end

function M.scroll(dir, opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    if not opts.silent then
      notify("buffer is not an agent buffer", vim.log.levels.WARN)
    end
    return false
  end
  if meta.status ~= "running" then
    if not opts.silent then
      notify("agent job is not running", vim.log.levels.WARN)
    end
    return false
  end
  if dir ~= "up" and dir ~= "down" then
    notify(("invalid scroll dir '%s'"):format(tostring(dir)), vim.log.levels.ERROR)
    return false
  end
  local data = input.wheel_sequence(dir, opts.col or 1, opts.row or 1, opts.count or 1, opts.send)
  return chansend(meta.job_id, data, { silent = opts.silent })
end

function M.send_esc(bufnr)
  local meta = state.get(bufnr or vim.api.nvim_get_current_buf())
  if not meta or not meta.job_id or meta.status ~= "running" then
    return false
  end
  return chansend(meta.job_id, "\27")
end

function M.send_keys(bufnr, key, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local bytes = input.KEY_BYTES[key]
  if not bytes then
    return false, ("unknown key '%s'"):format(tostring(key))
  end
  local meta = state.get(bufnr)
  if not meta or meta.status ~= "running" or not meta.job_id then
    return false, "agent is not running"
  end
  local ok = chansend(meta.job_id, bytes, { silent = opts and opts.silent })
  return ok, ok and nil or "key not delivered"
end

function M.read(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, "buffer is gone"
  end
  if not state.get(bufnr) then
    return nil, "not an agent buffer"
  end
  local lines = math.max(1, math.min(200, math.floor(tonumber(opts.lines) or 40)))
  local pad = math.max(200, vim.o.lines or 0)
  local tail = screen.tail(bufnr, lines + pad)
  while #tail > 0 and tail[#tail]:match("^%s*$") do
    tail[#tail] = nil
  end
  while #tail > lines do
    table.remove(tail, 1)
  end
  while #tail > 0 and tail[1]:match("^%s*$") do
    table.remove(tail, 1)
  end
  return table.concat(tail, "\n"), nil
end

local function target_agent_bufnr(opts)
  opts = opts or {}
  local cur = vim.api.nvim_get_current_buf()
  if state.is_running(cur) then
    if not opts.profile or state.get(cur).profile == opts.profile then
      return cur
    end
  elseif state.get(cur) then
    return nil
  end
  if opts.profile then
    local focused = state.last_focused(opts.profile)
    if state.is_running(focused) then
      return focused
    end
    return state.find_latest_alive(opts.profile)
  end
  local focused = state.last_focused()
  if state.is_running(focused) then
    return focused
  end
  return state.find_latest_alive_any()
end

function M.send_line(api, opts)
  opts = opts or {}
  local target = target_agent_bufnr(opts)
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  return api.send(vim.api.nvim_get_current_line(), { bufnr = target, submit = opts.submit })
end

function M.send_visual(api, opts)
  opts = opts or {}
  local target = target_agent_bufnr(opts)
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local mode = vim.fn.mode()
  local start, finish
  if mode == "v" or mode == "V" or mode == "\22" then
    start, finish = vim.fn.getpos("v"), vim.fn.getpos(".")
  else
    mode = vim.fn.visualmode()
    start, finish = vim.fn.getpos("'<"), vim.fn.getpos("'>")
  end
  if mode == "" or start[2] == 0 or finish[2] == 0 then
    notify("no visual selection in current buffer", vim.log.levels.WARN)
    return false
  end
  local lines = vim.fn.getregion(start, finish, { type = mode })
  return api.send(table.concat(lines, "\n"), { bufnr = target, submit = opts.submit })
end

function M.send_command(api, args, cmd)
  cmd = cmd or {}
  local target = target_agent_bufnr()
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local text = args or ""
  if cmd.range and cmd.range > 0 then
    text = table.concat(vim.api.nvim_buf_get_lines(0, cmd.line1 - 1, cmd.line2, false), "\n")
  end
  local submit = cmd.bang == true or cmd.submit == true
  if text == "" and not submit then
    notify("nothing to send (pass text, use a range, or :AgentBufferSend! to press Enter)", vim.log.levels.WARN)
    return false
  end
  return api.send(text, { bufnr = target, submit = submit })
end

function M.send_when_ready(api, bufnr, text, submit)
  local uv = vim.uv or vim.loop
  local opts = config.options
  local profile_name = (state.get(bufnr) or {}).profile
  local profile = profile_name and opts.profiles[profile_name] or {}
  local pattern = profile.ready_pattern
  if pattern ~= nil and not input.is_valid_pattern(pattern) then
    notify(
      ("profile '%s': ready_pattern is not a valid Lua pattern, ignored: %s"):format(
        tostring(profile_name),
        tostring(pattern)
      ),
      vim.log.levels.WARN
    )
    pattern = nil
  end
  local min_delay = opts.ready_delay_ms or 150
  local timeout = opts.ready_timeout_ms or 4000
  local started = uv.now()
  local token = (state.get(bufnr) or {}).job_id

  local existing = ready_queues[bufnr]
  if ready_timers[bufnr] and existing and existing.token == token then
    existing.items[#existing.items + 1] = { text = text, submit = submit }
    return
  end

  local timer_id
  local function stop_own()
    if timer_id and ready_timers[bufnr] == timer_id then
      pcall(vim.fn.timer_stop, timer_id)
      ready_timers[bufnr] = nil
      ready_queues[bufnr] = nil
    end
  end

  M.cancel_ready_timer(bufnr)
  ready_queues[bufnr] = {
    token = token,
    items = { { text = text, submit = submit } },
  }
  timer_id = vim.fn.timer_start(60, function()
    if ready_timers[bufnr] ~= timer_id then
      return
    end
    local ok, err = pcall(function()
      local meta = state.get(bufnr)
      if not meta or meta.job_id ~= token then
        stop_own()
        return
      end
      local alive = meta.status == "running" and vim.api.nvim_buf_is_valid(bufnr)
      local elapsed = uv.now() - started
      local ready = false
      if elapsed >= min_delay then
        local tail = alive and table.concat(screen.tail(bufnr), "\n") or ""
        ready = screen.is_ready(tail, pattern)
      end
      if not alive or ready or elapsed >= timeout then
        local pending = ready_queues[bufnr]
        stop_own()
        if alive and pending then
          for _, item in ipairs(pending.items) do
            api.send(item.text, { bufnr = bufnr, submit = item.submit })
          end
        end
      end
    end)
    if not ok then
      stop_own()
      notify("send_when_ready failed: " .. tostring(err), vim.log.levels.ERROR)
    end
  end, { ["repeat"] = -1 })
  ready_timers[bufnr] = timer_id
end

return M
