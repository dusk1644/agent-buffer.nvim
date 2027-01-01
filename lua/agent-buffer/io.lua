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
local pending_submits = {} -- bufnr -> { timer = timer_id, job_id = job_id }

local function cancel_pending_submit(bufnr, flush)
  local entry = pending_submits[bufnr]
  if not entry then
    return
  end
  pcall(vim.fn.timer_stop, entry.timer)
  pending_submits[bufnr] = nil
  if flush then
    local cur = state.get(bufnr)
    if cur and cur.status == "running" and cur.job_id == entry.job_id then
      pcall(vim.fn.chansend, entry.job_id, "\r")
    end
  end
end

function M.is_waiting_ready(bufnr)
  return ready_timers[bufnr] ~= nil
end

function M.cancel_ready_timer(bufnr)
  cancel_pending_submit(bufnr, false)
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
  -- Flush any delayed CR from an immediately preceding send() before writing new input so FIFO order holds.
  cancel_pending_submit(bufnr, true)
  if text == "" then
    if opts.submit then
      return chansend(meta.job_id, "\r", { silent = opts.silent })
    end
    return true
  end

  local body = text:find("\n") and ("\27[200~" .. text .. "\27[201~") or text
  local profile = meta.profile and config.options.profiles[meta.profile] or {}
  local delay_ms = opts.submit_delay_ms
  if delay_ms == nil then
    delay_ms = profile.submit_delay_ms
  end
  if delay_ms == nil then
    delay_ms = config.options.submit_delay_ms
  end
  if opts.submit and type(delay_ms) == "number" and delay_ms > 0 then
    if not chansend(meta.job_id, body, { silent = opts.silent }) then
      return false
    end
    local job_id = meta.job_id
    local tid
    tid = vim.fn.timer_start(delay_ms, function()
      local entry = pending_submits[bufnr]
      local on_done = entry and entry.on_done or nil
      if entry and entry.timer == tid then
        pending_submits[bufnr] = nil
      end
      local cur = state.get(bufnr)
      if cur and cur.status == "running" and cur.job_id == job_id then
        chansend(job_id, "\r", { silent = true })
        if type(on_done) == "function" then
          on_done()
        end
      end
    end)
    pending_submits[bufnr] = { timer = tid, job_id = job_id }
    return true
  end
  local data = opts.submit and (body .. "\r") or body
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
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id or meta.status ~= "running" then
    return false
  end
  cancel_pending_submit(bufnr, false)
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
  cancel_pending_submit(bufnr, false)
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

---Read the active (or last) Visual/Select-mode selection from the current buffer and exit Visual/Select mode.
---@return { lines: string[], text: string, l1: integer, l2: integer }|nil
function M.get_visual_selection()
  local mode = vim.fn.mode()
  local in_visual = false
  local region_type, start, finish
  if mode == "v" or mode == "V" or mode == "\22" then
    in_visual = true
    region_type = mode
    start, finish = vim.fn.getpos("v"), vim.fn.getpos(".")
  elseif mode == "s" or mode == "S" or mode == "\19" then
    in_visual = true
    region_type = mode == "s" and "v" or (mode == "S" and "V" or "\22")
    start, finish = vim.fn.getpos("v"), vim.fn.getpos(".")
  else
    local vm = vim.fn.visualmode()
    if vm == "s" then
      vm = "v"
    elseif vm == "S" then
      vm = "V"
    elseif vm == "\19" then
      vm = "\22"
    end
    region_type = vm
    start, finish = vim.fn.getpos("'<"), vim.fn.getpos("'>")
  end
  local max_line = vim.api.nvim_buf_line_count(0)
  if region_type == "" or start[2] <= 0 or finish[2] <= 0 or start[2] > max_line or finish[2] > max_line then
    return nil
  end
  local ok_reg, lines = pcall(vim.fn.getregion, start, finish, { type = region_type })
  if in_visual then
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  end
  if not ok_reg or type(lines) ~= "table" or #lines == 0 then
    return nil
  end
  return {
    lines = lines,
    text = table.concat(lines, "\n"),
    l1 = math.min(start[2], finish[2]),
    l2 = math.max(start[2], finish[2]),
  }
end

function M.send_visual(api, opts)
  opts = opts or {}
  local target = target_agent_bufnr(opts)
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local sel = M.get_visual_selection()
  if not sel then
    notify("no visual selection in current buffer", vim.log.levels.WARN)
    return false
  end
  return api.send(sel.text, { bufnr = target, submit = opts.submit })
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
  local raw_pattern = profile.ready_pattern
  local pattern = nil
  if raw_pattern ~= nil then
    if type(raw_pattern) == "string" or type(raw_pattern) == "table" then
      pattern = screen.normalize_patterns(raw_pattern, function(bad)
        notify(
          ("profile '%s': ready_pattern is not a valid Lua pattern, ignored: %s"):format(
            tostring(profile_name),
            tostring(bad)
          ),
          vim.log.levels.WARN
        )
      end)
    else
      notify(
        ("profile '%s': ready_pattern is not a valid Lua pattern, ignored: %s"):format(
          tostring(profile_name),
          tostring(raw_pattern)
        ),
        vim.log.levels.WARN
      )
    end
  end
  local min_delay = opts.ready_delay_ms or 150
  local quiet_ms = type(opts.ready_quiet_ms) == "number" and opts.ready_quiet_ms or 350
  local timeout = opts.ready_timeout_ms or 5000
  local started = uv.now()
  local last_tail = nil
  local last_change_at = started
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
      local now = uv.now()
      local elapsed = now - started
      local ready = false
      if alive then
        local tail = table.concat(screen.tail(bufnr), "\n")
        if tail ~= last_tail then
          last_tail = tail
          last_change_at = now
        end
        if elapsed >= min_delay and screen.is_ready(tail, pattern) then
          local settle_ms = pattern and math.min(quiet_ms, min_delay) or quiet_ms
          ready = settle_ms <= 0 or (now - last_change_at) >= settle_ms
        end
      end
      if not alive or ready or elapsed >= timeout then
        local pending = ready_queues[bufnr]
        stop_own()
        if alive and pending and #pending.items > 0 then
          local items = pending.items
          local function drain(idx)
            local item = items[idx]
            if not item then
              return
            end
            api.send(item.text, { bufnr = bufnr, submit = item.submit })
            if idx < #items then
              local ps = pending_submits[bufnr]
              if ps then
                ps.on_done = function()
                  drain(idx + 1)
                end
              else
                drain(idx + 1)
              end
            end
          end
          drain(1)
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
