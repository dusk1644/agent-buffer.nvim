-- Window option isolation (sidescrolloff=0), tail-view restore, and split modifier helpers for agent-buffer.

local config = require("agent-buffer.config")
local state = require("agent-buffer.state")

local M = {}

local window_options_wired = false
local ever_attached_winbar = false
local initializing_bufs = {}
local SAVED_SISO = "agent_buffer_saved_sidescrolloff"
local SAVED_TERM_WO = "agent_buffer_saved_term_wo"
local AB_WINBAR = "%!v:lua.require('agent-buffer.window').render_winbar()"

local function ensure_normal_hl()
  pcall(vim.api.nvim_set_hl, 0, "AgentBufferNormalBar", { default = true, link = "IncSearch" })
  pcall(vim.api.nvim_set_hl, 0, "AgentBufferWinBar", { default = true, link = "WinBarNC" })
end

local function esc_stl(str)
  return (tostring(str or ""):gsub("%%", "%%%%"))
end

---Render the built-in local WinBar for an Agent terminal window (evaluated via `%!`).
---Flips highlight in Normal/Visual mode without mutating window options or resizing the PTY.
---@param win? integer
---@return string
function M.render_winbar(win)
  win = win or vim.g.statusline_winid or vim.api.nvim_get_current_win()
  if not (type(win) == "number" and vim.api.nvim_win_is_valid(win)) then
    return ""
  end
  if config.options and config.options.normal_hint == false then
    return ""
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local meta = vim.api.nvim_buf_is_valid(buf) and state.get(buf) or nil
  if not meta then
    return ""
  end
  local prof = esc_stl(meta.profile or "agent")
  local focused = (win == vim.api.nvim_get_current_win())
  if focused and meta.status == "running" then
    local mode = vim.api.nvim_get_mode().mode
    if mode ~= "t" then
      local m0 = mode:sub(1, 1)
      local cue = (m0 == "v" or m0 == "V" or m0 == "\22") and "VISUAL" or "NORMAL · i to type"
      return ("%%#AgentBufferNormalBar# ● %s%%= %s "):format(prof, cue)
    end
  end
  local dot = meta.status == "running" and (focused and "●" or "○")
    or (meta.exit_code == 0 and "✓" or "✗")
  return ("%%#AgentBufferWinBar# %s %s%%="):format(dot, prof)
end

---Attach or detach the built-in `%!` WinBar expression strictly when no external/user `winbar`
---is configured (`normal_hint = true` by default; defers to dropbar, lualine, etc.).
---@param win integer
---@param opts? { force?: boolean }
function M.sync_normal_hint(win, opts)
  if #vim.api.nvim_list_uis() == 0 and not (type(opts) == "table" and opts.force == true) then
    return
  end
  if not (type(win) == "number" and vim.api.nvim_win_is_valid(win)) then
    return
  end
  local cfg = vim.api.nvim_win_get_config(win)
  if cfg and cfg.relative ~= "" then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local cur_wb = vim.wo[win].winbar or ""
  local owned = (cur_wb == AB_WINBAR)
  -- Respect any external/user local or global winbar (e.g. dropbar, lualine)
  local has_global_wb = (vim.go.winbar or "") ~= ""
  if not owned and (cur_wb ~= "" or has_global_wb) then
    return
  end

  local meta = vim.api.nvim_buf_is_valid(buf) and state.get(buf) or nil
  local is_init = initializing_bufs[buf] == true
  local want_expr = (config.options and config.options.normal_hint ~= false)
    and not has_global_wb
    and (is_init or meta ~= nil)

  if want_expr then
    if not owned then
      ensure_normal_hl()
      ever_attached_winbar = true
      pcall(vim.api.nvim_set_option_value, "winbar", AB_WINBAR, { scope = "local", win = win })
    end
  elseif owned then
    pcall(vim.api.nvim_set_option_value, "winbar", "", { scope = "local", win = win })
  end
end

local function has_owned_winbar()
  if config.options and config.options.normal_hint == false then
    return false
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) and vim.wo[w].winbar == AB_WINBAR then
      return true
    end
  end
  return false
end

local function sync_all_normal_hints()
  if config.options and config.options.normal_hint == false and not ever_attached_winbar then
    return
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    M.sync_normal_hint(w)
  end
end

---Mark a buffer as being initialized by `create_buffer` so the intermediate `BufEnter`
---fired before `state.set()` does not clear the window's saved editor options.
---@param bufnr integer
---@param active boolean
function M.mark_initializing(bufnr, active)
  if type(bufnr) == "number" then
    initializing_bufs[bufnr] = active and true or nil
  end
end

local function saved_sidescrolloff(win)
  local ok, value = pcall(vim.api.nvim_win_get_var, win, SAVED_SISO)
  return ok and value or nil
end

local function saved_term_wo(win)
  local ok, value = pcall(vim.api.nvim_win_get_var, win, SAVED_TERM_WO)
  return (ok and type(value) == "table") and value or nil
end

local function capture_term_wo(win)
  return {
    number = vim.wo[win].number,
    relativenumber = vim.wo[win].relativenumber,
    signcolumn = vim.wo[win].signcolumn,
    cursorline = vim.wo[win].cursorline,
    wrap = vim.wo[win].wrap,
  }
end

---Record a window's original sidescrolloff and editor gutter options before showing an Agent Buffer in it.
---@param win integer
function M.remember_sidescrolloff(win)
  if saved_sidescrolloff(win) == nil then
    vim.api.nvim_win_set_var(win, SAVED_SISO, vim.wo[win].sidescrolloff)
  end
  if saved_term_wo(win) == nil then
    vim.api.nvim_win_set_var(win, SAVED_TERM_WO, capture_term_wo(win))
  end
end

---Keep Agent windows clean (sidescrolloff=0, no line numbers/signcolumn/cursorline) while
---restoring original window options when a normal buffer takes the window.
---@param win integer
function M.sync_sidescrolloff(win)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local cur_buf = vim.api.nvim_win_get_buf(win)
  if initializing_bufs[cur_buf] then
    return
  end
  local saved = saved_sidescrolloff(win)
  local saved_wo = saved_term_wo(win)
  if state.get(cur_buf) then
    local from = vim.fn.win_getid(vim.fn.winnr("#"))
    if saved == nil then
      saved = (from ~= 0 and from ~= win and saved_sidescrolloff(from)) or vim.wo[win].sidescrolloff
      vim.api.nvim_win_set_var(win, SAVED_SISO, saved)
    end
    if saved_wo == nil then
      saved_wo = (from ~= 0 and from ~= win and saved_term_wo(from)) or capture_term_wo(win)
      vim.api.nvim_win_set_var(win, SAVED_TERM_WO, saved_wo)
    end
    vim.wo[win].sidescrolloff = 0
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].cursorline = false
    vim.wo[win].wrap = false
  else
    if saved ~= nil then
      vim.wo[win].sidescrolloff = saved
      vim.api.nvim_win_del_var(win, SAVED_SISO)
    end
    if saved_wo ~= nil then
      vim.wo[win].number = saved_wo.number
      vim.wo[win].relativenumber = saved_wo.relativenumber
      vim.wo[win].signcolumn = saved_wo.signcolumn
      vim.wo[win].cursorline = saved_wo.cursorline
      vim.wo[win].wrap = saved_wo.wrap
      vim.api.nvim_win_del_var(win, SAVED_TERM_WO)
    end
  end
end

---Wire once-per-session window option sync, focus tracking, and tail-view restore.
function M.wire_options()
  if window_options_wired then
    return
  end
  window_options_wired = true
  local group = vim.api.nvim_create_augroup("agent_buffer_window_options", { clear = true })
  ensure_normal_hl()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = ensure_normal_hl,
    desc = "Keep AgentBufferNormalBar highlight default linked after colorscheme changes",
  })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "TermEnter", "TermLeave" }, {
    group = group,
    callback = function(ev)
      M.sync_sidescrolloff(vim.api.nvim_get_current_win())
      sync_all_normal_hints()
      local buf = ev.buf or vim.api.nvim_get_current_buf()
      if buf and state.get(buf) then
        state.focus(buf)
      end
    end,
    desc = "Keep agent terminal cursor visible and sync built-in Normal-mode hint without clobbering external winbars",
  })
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    callback = function()
      if #vim.api.nvim_list_uis() > 0 and has_owned_winbar() then
        pcall(vim.cmd, "redrawstatus")
      end
    end,
    desc = "Redraw built-in Agent Normal-mode WinBar cue on mode change",
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentBufferExit",
    callback = function()
      if #vim.api.nvim_list_uis() > 0 and has_owned_winbar() then
        vim.schedule(function()
          if has_owned_winbar() then
            pcall(vim.cmd, "redrawstatus!")
          end
        end)
      end
    end,
    desc = "Redraw built-in Agent WinBar cue across all windows once the job exits",
  })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(ev)
      if not state.get(ev.buf) then
        return
      end
      vim.schedule(function()
        if #vim.fn.win_findbuf(ev.buf) > 1 then
          return
        end
        local win = vim.api.nvim_get_current_win()
        if vim.api.nvim_win_get_buf(win) ~= ev.buf or vim.api.nvim_get_mode().mode == "t" then
          return
        end
        vim.api.nvim_win_call(win, function()
          vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(ev.buf), 0 })
          vim.cmd("normal! zb")
          vim.fn.winrestview({ leftcol = 0 })
        end)
      end)
    end,
    desc = "Show the live bottom of an agent terminal when it is displayed again",
  })
end

---Return true when bufnr is currently displayed in any window.
---@param bufnr integer
---@return boolean
function M.is_displayed(bufnr)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      return true
    end
  end
  return false
end

---Delete an unused empty [No Name] placeholder buffer created by :tabnew.
---@param bufnr? integer
function M.delete_placeholder(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if vim.api.nvim_buf_get_name(bufnr) ~= "" then
    return
  end
  if vim.bo[bufnr].modified or vim.bo[bufnr].buftype ~= "" then
    return
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      return
    end
  end
  pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
end

---Open a host window according to command modifiers (:vertical/:horizontal/:tab/position).
---@param smods? table
---@return integer|nil placeholder_bufnr
function M.open_for(smods)
  smods = smods or {}
  if smods.tab and smods.tab >= 0 then
    vim.cmd("tabnew")
    return vim.api.nvim_get_current_buf()
  end
  local vertical = smods.vertical == true
  local pos = smods.split
  local has_pos = type(pos) == "string" and pos ~= ""
  if vertical or smods.horizontal == true or has_pos then
    local dir = vertical and "vertical" or "horizontal"
    local prefix = has_pos and (pos .. " ") or ""
    vim.cmd(prefix .. dir .. " split")
  end
  return nil
end

return M
