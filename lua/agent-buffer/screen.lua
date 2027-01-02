local M = {}

---Buffer 末尾若干行。终端 Buffer 的末尾就是屏幕上最后画出的内容，与窗口是否显示无关。
---@param bufnr integer
---@param count? integer 缺省 60 行
---@return string[]
function M.tail(bufnr, count)
  local total = vim.api.nvim_buf_line_count(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, math.max(0, total - (count or 60)), total, false)
end

---Buffer 末尾若干行，先裁掉终端底部空白填充行再取最后 `count` 行。
---用于隐藏终端（无窗口）及超高终端的首屏检测，避免被 PTY 空白填充把真实输出顶出采样窗口。
---@param bufnr integer
---@param count? integer 缺省 60 行
---@return string[]
function M.trimmed_tail(bufnr, count)
  local want = count or 60
  local scan = math.max(want + 160, (vim.o.lines or 0) + 40)
  local raw = M.tail(bufnr, scan)
  local last = #raw
  while last > 0 and not raw[last]:find("%S") do
    last = last - 1
  end
  if last == 0 then
    return {}
  end
  local start = math.max(1, last - want + 1)
  local out = {}
  for i = start, last do
    out[#out + 1] = raw[i]
  end
  return out
end

---当前一屏的行：优先用显示该 Buffer 的窗口高度（inline 模式下更早的输出留在
---回滚区，拿它判断弹窗会把早已关闭的菜单当成还开着）；没有窗口时裁掉底部空白
---填充再取 24 行，避免隐藏 PTY 高度 > 24 时漏掉首屏弹窗。
---@param bufnr integer
---@return string[]
local function screen_lines(bufnr)
  local wins = vim.fn.win_findbuf(bufnr)
  if type(wins) == "table" and #wins > 0 then
    local ok, height = pcall(vim.api.nvim_win_get_height, wins[1])
    if ok and type(height) == "number" and height > 0 then
      return M.tail(bufnr, height)
    end
  end
  return M.trimmed_tail(bufnr, 24)
end

---光标所在行、光标左侧是否出现任一标记（输入框左边框）。
---@param win integer
---@param markers string[]
---@return boolean
function M.cursor_in_input_box(win, markers)
  local cur = vim.api.nvim_win_get_cursor(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local line = vim.api.nvim_buf_get_lines(buf, cur[1] - 1, cur[1], false)[1] or ""
  local left = line:sub(1, cur[2])
  for _, m in ipairs(markers) do
    if left:find(m, 1, true) then
      return true
    end
  end
  return false
end

---末尾最后 5 行非空行压缩空白后，是否包含任一提示（不分大小写、纯文本）。
---弹窗的按键提示在底部，只看底部能避免匹配到历史对话里的同样文字。
---@param lines string[]
---@param hints string[]
---@return boolean
function M.has_hint(lines, hints)
  local tail = {}
  for i = #lines, 1, -1 do
    if lines[i]:find("%S") then
      table.insert(tail, 1, lines[i])
      if #tail >= 5 then
        break
      end
    end
  end
  local text = table.concat(tail, " "):gsub("%s+", " "):lower()
  for _, h in ipairs(hints) do
    if text:find(h:lower(), 1, true) then
      return true
    end
  end
  return false
end

---文本（行间 "\n" 连接、首尾补 "\n"）是否匹配任一 Lua pattern。
---@param lines string[]
---@param patterns string[]
---@return boolean
function M.matches(lines, patterns)
  local text = "\n" .. table.concat(lines, "\n") .. "\n"
  for _, p in ipairs(patterns) do
    if text:find(p) then
      return true
    end
  end
  return false
end

---Single source of truth for Lua pattern validation across input, screen, and health checks.
---Rejects empty string `""` because `string.find(s, "")` always matches (would lock <Esc> in dialog mode).
---@param pattern any
---@return boolean
function M.is_valid_pattern(pattern)
  return type(pattern) == "string" and pattern ~= "" and pcall(string.find, "", pattern) ~= false
end

---Pure readiness check for `open_current_file` / `spawn` initial prompt delivery.
---Accepts a Lua pattern string or a list of patterns; when set, waits specifically for a match
---(never bypassed by unrelated output).
---@param tail string
---@param pattern? string|string[]
---@return boolean
function M.is_ready(tail, pattern)
  if type(tail) ~= "string" then
    return false
  end
  if type(pattern) == "string" and pattern ~= "" then
    if not M.is_valid_pattern(pattern) then
      return tail:find("%S") ~= nil
    end
    return tail:find(pattern) ~= nil
  end
  if type(pattern) == "table" and #pattern > 0 then
    local matched_valid = false
    for _, pat in ipairs(pattern) do
      if M.is_valid_pattern(pat) then
        matched_valid = true
        if tail:find(pat) ~= nil then
          return true
        end
      end
    end
    if matched_valid then
      return false
    end
  end
  return tail:find("%S") ~= nil
end

---Normalize a profile criterion (single string or list) into a non-empty string list.
---Shared by `input.lua` (which passes `on_invalid` to warn once) and `screen.in_dialog` (silent).
---@param v any
---@param on_invalid? fun(item: any)
---@return string[]|nil
function M.normalize_strings(v, on_invalid)
  local list
  if type(v) == "string" then
    list = { v }
  elseif type(v) == "table" and #v > 0 then
    list = v
  else
    if v ~= nil and v ~= false and on_invalid then
      on_invalid(v)
    end
    return nil
  end
  local out = {}
  for _, item in ipairs(list) do
    if type(item) == "string" and item ~= "" then
      out[#out + 1] = item
    elseif on_invalid then
      on_invalid(item)
    end
  end
  return #out > 0 and out or nil
end

---Normalize a profile Lua pattern criterion (single pattern or list) into valid Lua patterns.
---@param v any
---@param on_invalid? fun(item: any)
---@return string[]|nil
function M.normalize_patterns(v, on_invalid)
  local list
  if type(v) == "string" then
    list = { v }
  elseif type(v) == "table" and #v > 0 then
    list = v
  else
    if v ~= nil and v ~= false and on_invalid then
      on_invalid(v)
    end
    return nil
  end
  local out = {}
  for _, item in ipairs(list) do
    if M.is_valid_pattern(item) then
      out[#out + 1] = item
    elseif on_invalid then
      on_invalid(item)
    end
  end
  return #out > 0 and out or nil
end

---该 Buffer 是否显示着弹窗/菜单：按 profile 声明的三类判据判断（<Esc> 与消息投递共用）。
---input_marker 依赖光标位置，只有 Terminal Mode 下才可信，其余情况跳过（宁可不拦，也不误拦）。
---@param bufnr integer
---@param profile table
---@param opts? { win?: integer, lines?: string[], hints?: string[], patterns?: string[], markers?: string[], terminal_mode?: boolean }
---@return boolean
function M.in_dialog(bufnr, profile, opts)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  opts = opts or {}
  profile = profile or {}
  local lines = opts.lines or screen_lines(bufnr)
  local hints = opts.hints
  if hints == nil then
    hints = M.normalize_strings(profile.dialog_hint)
  end
  if hints and M.has_hint(lines, hints) then
    return true
  end
  local patterns = opts.patterns
  if patterns == nil then
    patterns = M.normalize_patterns(profile.dialog_pattern)
  end
  if patterns and M.matches(lines, patterns) then
    return true
  end
  local markers = opts.markers
  if markers == nil then
    markers = M.normalize_strings(profile.input_marker)
  end
  if not markers then
    return false
  end
  -- 只有 Terminal Mode 下光标才反映 Agent 的输入框位置。Buffer 不在当前窗口、或用户在
  -- Normal 模式里滚动过之后，光标是 Neovim 自己的，拿它判断只会误报成弹窗。
  local in_term = opts.terminal_mode
    or (bufnr == vim.api.nvim_get_current_buf() and vim.api.nvim_get_mode().mode == "t")
  if not in_term then
    return false
  end
  return not M.cursor_in_input_box(opts.win or vim.api.nvim_get_current_win(), markers)
end

---Running agent buffer dialog check shared by public `status()` and inter-agent RPC.
---@param bufnr integer
---@param meta table|nil
---@param profiles table|nil
---@return boolean
function M.buffer_in_dialog(bufnr, meta, profiles)
  if type(meta) ~= "table" or meta.status ~= "running" then
    return false
  end
  local prof = type(profiles) == "table" and profiles[meta.profile] or {}
  return M.in_dialog(bufnr, prof)
end

return M
