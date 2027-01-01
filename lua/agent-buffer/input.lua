-- Smart Terminal <Esc> routing, Normal-mode scroll/wheel forwarding, and logical key byte encoding.

local config = require("agent-buffer.config")
local screen = require("agent-buffer.screen")
local state = require("agent-buffer.state")

local M = {}

M.KEY_BYTES = {
  esc = "\27",
  ["ctrl-c"] = "\3",
  ["ctrl-d"] = "\4",
  enter = "\r",
  tab = "\t",
  backspace = "\127",
  space = " ",
  up = "\27[A",
  down = "\27[B",
  right = "\27[C",
  left = "\27[D",
  ["up-app"] = "\27OA",
  ["down-app"] = "\27OB",
  ["right-app"] = "\27OC",
  ["left-app"] = "\27OD",
}

local function notify(msg, level)
  vim.notify("agent-buffer: " .. msg, level or vim.log.levels.INFO)
end

function M.is_valid_pattern(pattern)
  return screen.is_valid_pattern(pattern)
end

local function valid_patterns(patterns, profile_name, field)
  return screen.normalize_patterns(patterns, function(p)
    notify(
      ("profile '%s': %s is not a valid Lua pattern, ignored: %s"):format(profile_name, field, tostring(p)),
      vim.log.levels.WARN
    )
  end)
end

local function string_list(v, profile_name, field)
  return screen.normalize_strings(v, function(item)
    notify(
      ("profile '%s': %s must be a string or a list of strings (ignored %s)"):format(
        profile_name,
        field,
        vim.inspect(item)
      ),
      vim.log.levels.WARN
    )
  end)
end

local function visible_lines()
  local win = vim.api.nvim_get_current_win()
  local top = vim.fn.line("w0", win)
  local bottom = vim.fn.line("w$", win)
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), top - 1, bottom, false)
end

---Wire buffer-local Terminal <Esc> (smart dialog vs input-box routing when profile declares markers/hints).
---@param bufnr integer
---@param profile_name string
---@param send_esc_fn fun(bufnr: integer)
function M.wire_term_esc(bufnr, profile_name, send_esc_fn)
  if not config.options.map_esc then
    return
  end
  local profile = config.options.profiles[profile_name] or {}
  local markers = string_list(profile.input_marker, profile_name, "input_marker")
  local hints = string_list(profile.dialog_hint, profile_name, "dialog_hint")
  local patterns = valid_patterns(profile.dialog_pattern, profile_name, "dialog_pattern")
  local smart = markers or hints or patterns

  local rhs = "<C-\\><C-n>"
  if smart then
    rhs = function()
      local win = vim.api.nvim_get_current_win()
      local cur_buf = vim.api.nvim_win_get_buf(win)
      local in_dialog = screen.in_dialog(cur_buf, profile, {
        win = win,
        lines = visible_lines(),
        hints = hints or false,
        patterns = patterns or false,
        markers = markers or false,
        terminal_mode = true,
      })
      if in_dialog then
        send_esc_fn(bufnr)
      else
        vim.cmd.stopinsert()
      end
    end
  end
  vim.keymap.set("t", "<Esc>", rhs, {
    buffer = bufnr,
    silent = true,
    nowait = true,
    desc = smart and "agent-buffer: <Esc> to normal from input box, else send to agent"
      or "agent-buffer: leave terminal mode to normal",
  })
end

---Construct terminal escape sequence for Normal-mode scrolling.
---Accepts named presets (`sgr`, `x10`, `arrow`, `page`, `opencode_line`) or a data-driven `{ up = string, down = string }` table.
---@param dir "up"|"down"
---@param col integer
---@param row integer
---@param count integer
---@param send? string|{ up: string, down: string }
---@return string
function M.wheel_sequence(dir, col, row, count, send)
  col = math.max(1, math.floor(tonumber(col) or 1))
  row = math.max(1, math.floor(tonumber(row) or 1))
  count = math.max(1, math.floor(tonumber(count) or 1))
  send = send or config.options.normal_scroll_send
  local one
  if type(send) == "table" and type(send[dir]) == "string" and send[dir] ~= "" then
    one = send[dir]
  elseif send == "sgr" then
    local button = (dir == "up") and 64 or 65
    one = string.format("\27[<%d;%d;%dM", button, col, row)
  elseif send == "x10" then
    local button = (dir == "up") and 64 or 65
    one = string.format("\27[M%c%c%c", button + 32, math.min(col, 223) + 32, math.min(row, 223) + 32)
  elseif send == "arrow" then
    one = (dir == "up") and "\27[A" or "\27[B"
  elseif send == "opencode_line" then
    one = (dir == "up") and "\27\25" or "\27\5"
  else
    one = (dir == "up") and "\27[5~" or "\27[6~"
  end
  return one:rep(count)
end

---Wire buffer-local Normal-mode wheel and boundary j/k scroll forwarding to the Agent TUI.
---@param bufnr integer
---@param scroll_fn fun(dir: "up"|"down", opts: table)
function M.wire_normal_scroll(bufnr, scroll_fn)
  if not config.options.normal_scroll and not config.options.normal_scroll_keys then
    return
  end
  local function mouse_position()
    local pos = vim.fn.getmousepos()
    local col, row = 1, 1
    if type(pos) == "table" then
      col = math.max(1, tonumber(pos.wincol) or tonumber(pos.screencol) or 1)
      row = math.max(1, tonumber(pos.winrow) or tonumber(pos.screenrow) or 1)
    end
    return col, row
  end

  if config.options.normal_scroll then
    local function scroll(dir)
      local col, row = mouse_position()
      scroll_fn(dir, { bufnr = bufnr, col = col, row = row, count = vim.v.count1, silent = true })
    end
    vim.keymap.set("n", "<ScrollWheelUp>", function() scroll("up") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: scroll agent history up (forward wheel)",
    })
    vim.keymap.set("n", "<ScrollWheelDown>", function() scroll("down") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: scroll agent history down (forward wheel)",
    })
  end

  if config.options.normal_scroll_keys then
    local function keysend(dir, key)
      local count = vim.v.count1
      local line = vim.api.nvim_win_get_cursor(0)[1]
      local line_count = vim.api.nvim_buf_line_count(0)
      local available = dir == "up" and (line - 1) or (line_count - line)
      local move_count = math.min(count, math.max(0, available))
      if move_count > 0 then
        vim.cmd("normal! " .. move_count .. key)
      end
      local scroll_count = count - move_count
      if scroll_count == 0 then
        return
      end

      local send = config.options.normal_scroll_keys_send
      if send == "auto" then
        local meta = state.get(bufnr)
        local profile = (meta and meta.profile and config.options.profiles[meta.profile]) or {}
        send = profile.scroll_send
      end
      local col, row = 1, 1
      local coordinate_send = send or config.options.normal_scroll_send
      if coordinate_send == "sgr" or coordinate_send == "x10" then
        col, row = mouse_position()
      end
      scroll_fn(dir, { bufnr = bufnr, col = col, row = row, count = scroll_count, send = send, silent = true })
    end
    vim.keymap.set("n", "k", function() keysend("up", "k") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: move up; forward at buffer start",
    })
    vim.keymap.set("n", "j", function() keysend("down", "j") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: move down; forward at buffer end",
    })
  end
end

return M
