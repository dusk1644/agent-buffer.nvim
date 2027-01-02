local M = {}

-- 滚动转发支持的命名字节序列（config / input / health 共用单一事实源）
M.SCROLL_KINDS = { "page", "arrow", "sgr", "x10", "opencode_line" }

-- 单个 profile 支持的字段 schema（拼错的键会静默失效，由 health 消费此表校验）
M.PROFILE_FIELDS = {
  cmd = true,
  cwd = true,
  env = true,
  clear_env = true,
  input_marker = true,
  dialog_hint = true,
  dialog_pattern = true,
  ready_pattern = true,
  submit_delay_ms = true,
  scroll_send = true,
  skill_prefix = true,
  skill_dir = true,
  auto_approve_args = true,
  config_files = true,
}

-- 内置常用 Agent profile，开箱即用（用户可覆盖/追加，见 setup 的合并逻辑）。
-- cmd 只放裸命令，不带会话恢复 flag——默认开新会话更安全；想恢复的用户自己加
-- （如 pi/claude/opencode 加 -c，codex 用 resume --last，copilot 用 --continue，见 README）。
-- Windows 下统一由 resolve_cmd 自动匹配 .exe / .cmd / .bat，同时兼容原生二进制与 npm CLI 包装，
-- 避免硬编码 .cmd 导致原生 .exe 安装不可识别。
local function builtin_profiles()
  return {
    -- pi: most dialogs show "escape/ctrl+c to cancel"; /resume uses a "> search" row surrounded by blank lines.
    pi = {
      cmd = { "pi" },
      skill_prefix = "/skill:",
      dialog_hint = "escape/ctrl+c to cancel",
      dialog_pattern = "\n[ \t]*\n>[^\n]*\n[ \t]*\n",
    },
    claude = {
      cmd = { "claude" },
      skill_prefix = "/",
      skill_dir = "~/.claude/skills",
      auto_approve_args = { "--dangerously-skip-permissions" },
      dialog_hint = { "Esc to close", "Esc to clear", "Esc to cancel", "Do you want to proceed?" },
      -- Wait for Claude Code's interactive prompt (avoiding early banner/auth pause).
      ready_pattern = { "❯", "\n%s*>%s" },
    },
    -- OpenCode single-line scroll keys (Ctrl+Alt+Y / Ctrl+Alt+E), expressed as data-driven sequences.
    opencode = {
      cmd = { "opencode" },
      skill_prefix = "/",
      auto_approve_args = { "--auto" },
      input_marker = "┃",
      dialog_hint = { "esc to cancel", "esc to close", "allow once" },
      scroll_send = { up = "\27\25", down = "\27\5" },
    },
    codex = {
      cmd = { "codex" },
      skill_prefix = "$",
      auto_approve_args = { "-a", "never", "-s", "workspace-write" },
      dialog_hint = { "esc clear search/close", "esc back", "esc to cancel", "press enter to confirm" },
    },
    copilot = {
      cmd = { "copilot" },
      skill_prefix = "/",
      auto_approve_args = { "--allow-all" },
      input_marker = "┃",
      dialog_hint = { "esc to cancel", "do you want to" },
    },
    -- Antigravity CLI (agy): dialog footers either render "Keyboard: ... esc Clear Search/Exit"
    -- or explicit "esc to cancel" / "esc dismiss" hints.
    agy = {
      cmd = { "agy" },
      skill_prefix = "/",
      skill_dir = "~/.gemini/config/skills",
      auto_approve_args = { "--dangerously-skip-permissions" },
      dialog_hint = {
        "keyboard:",
        "needs you",
        "clear search/exit",
        "clear search/back",
        "esc to cancel",
        "esc cancel",
        "esc to dismiss",
        "esc dismiss",
        "esc to close",
        "esc to discard",
        "esc to exit",
        "esc to clear",
        "esc to go back",
        "esc to step back",
      },
    },
  }
end

M.defaults = {
  scrollback = 100000,
  -- profiles 默认为内置常用 Agent（开箱即用）；setup 时与用户 profiles 深度合并
  -- （用户同名 profile 覆盖内置，用户新增的追加），见 setup。
  -- 单个 profile 字段：cmd（必填）/ cwd / env / clear_env；<Esc> 判定 input_marker /
  -- dialog_hint / dialog_pattern；open_current_file 的首屏判据 ready_pattern（Lua pattern）；
  -- normal_scroll_keys_send = "auto" 时 j/k 边界后的滚动输入用 profile.scroll_send。
  profiles = {},
  -- 默认 profile：nil 时 setup 会挑一个内置的（claude 优先，否则第一个），无需用户手写。
  default_profile = nil,
  -- 创建/打开 Agent Buffer 时是否自动进入 Terminal Mode
  auto_insert = false,
  -- Map <Esc> in Terminal Mode to leave to Normal Mode (<C-\><C-n>), buffer-local to Agent buffers.
  -- When the profile declares dialog hints/patterns/markers, <Esc> closes active dialogs first.
  -- Set false to keep native terminal <Esc> behavior (exit via <C-\><C-n>).
  map_esc = true,
  -- Agent 正常退出（exit_code == 0，如 pi 的 /q）时自动关闭其 Buffer 与窗口。
  -- true / "success" = 只在正常退出时关；"always" = 任何退出（崩溃、Ctrl-C）都关；false = 从不。
  close_on_exit = false,
  -- Agent 退出时发一条通知（带 profile、退出码、运行时长）。
  -- "hidden" = 只在没有窗口显示该 Buffer 时通知（人正看着就别吵，默认）；
  -- "always" = 任何退出都通知；false = 从不。
  -- 主动停止（restart / kill）与退出 Neovim 时不通知：前者是你自己按的，后者窗口都没了。
  notify_on_exit = "hidden",
  -- Show a subtle local WinBar cue (`NORMAL · i to type`) when an Agent terminal buffer is
  -- focused in Normal/Visual mode and no external/user `winbar` is active (never overwrites
  -- existing winbars such as dropbar or lualine). Set false to disable.
  normal_hint = true,
  -- Normal 模式下把滚轮转发给 Agent（用 chansend 发序列），让 Agent 滚自己的历史。
  -- 背景：map_esc 退出到 Normal 后，滚轮由 Neovim 处理、不再交给 Agent，于是「滚轮失效」。
  -- 开启后，在 Agent Buffer 的 Normal 模式滚轮会驱动 Agent 自己滚动，无需切回 Terminal Mode。
  -- 仅作用于 Agent Buffer（buffer-local），不影响普通 Buffer 的滚轮。
  normal_scroll = true,
  -- Normal 模式下保留 j/k 的逐行移动；到 buffer 首/尾后才把剩余次数按 normal_scroll_keys_send 转发给 Agent。
  -- 仅作用于 Agent Buffer（buffer-local）；alt-screen TUI 通常只有当前屏幕行，因此边界处可继续滚 Agent 历史。
  -- gg/G 不做：Agent 内部历史位置无法从终端 buffer 得知。
  -- 设 false 可关闭（恢复 j/k 原生移动光标）。
  normal_scroll_keys = true,
  -- j/k 到达 buffer 边界后的滚动输入；auto = 用 profile.scroll_send（没声明则沿用
  -- normal_scroll_send）。内置 opencode 声明了数据驱动表 { up = "\27\25", down = "\27\5" }。
  -- 也可显式设为 "page"、"arrow"、"sgr"、"x10"、"opencode_line" 或 { up = ..., down = ... }。
  normal_scroll_keys_send = "auto",
  -- 转发给 Agent 的「滚动」用哪种字节序列。opencode/pi 实测对鼠标序列（sgr/x10）都无反应，
  -- 故提供键盘滚动键作为备选（很多 TUI 的历史滚动也响应这些键）：
  --   "sgr"  = SGR 鼠标滚轮（CSI < 64/65 ; x ; y M），需 Agent 开 ?1006h。
  --   "x10"  = 老式 X10 鼠标（CSI M + 3 偏移字节），需 Agent 开 ?1000h。
  --   "page" = PageUp/PageDown（CSI 5~ / CSI 6~）。
  --   "arrow"= 上/下方向键（CSI A / CSI B）。
  normal_scroll_send = "page",
  -- Initial prompt delivery (open_current_file / spawn): wait for output to appear and
  -- stabilize for ready_quiet_ms (plus optional profile.ready_pattern) up to ready_timeout_ms.
  ready_delay_ms = 150,
  ready_quiet_ms = 350,
  ready_timeout_ms = 5000,
  -- Universal submit pacing: when submitting non-empty text, send the body (or bracketed paste)
  -- first and send CR in a separate write after submit_delay_ms so TUI burst-paste detectors
  -- (Ink/Claude/agy, Ratatui/Codex, BubbleTea/OpenCode, etc.) submit instead of inserting a newline.
  -- Set 0 globally or per-profile (`profile.submit_delay_ms = 0`) to send CR in the same chunk.
  submit_delay_ms = 150,
}

M.options = vim.deepcopy(M.defaults)

---路径是否绝对（POSIX / Windows 盘符 / UNC）
---@param path string
---@return boolean
local function is_absolute(path)
  return path:match("^/") ~= nil or path:match("^%a:[/\\]") ~= nil or path:match("^\\\\") ~= nil
end

local function is_vscode_copilot_shim(cmd_low, resolved)
  return cmd_low:match("^copilot") ~= nil
    and resolved:gsub("\\", "/"):lower():find("copilot%-shim/", 1, false) ~= nil
end

local cached_path_env = nil
local cached_path_index = nil

---Clear the cached PATH executable index so newly installed CLI tools are picked up without restart.
function M.refresh_path()
  cached_path_env = nil
  cached_path_index = nil
end

local function build_path_index(is_win)
  local env_path = vim.env.PATH or ""
  if cached_path_index and cached_path_env == env_path then
    return cached_path_index
  end
  cached_path_env = env_path
  cached_path_index = {}

  local uv = vim.uv or vim.loop
  if not uv then
    return cached_path_index
  end
  local sep = is_win and ";" or ":"
  local dir_idx = 0
  for dir in env_path:gmatch("[^" .. sep .. "]+") do
    local clean = dir:gsub('^"(.*)"$', "%1")
    if clean ~= "" and clean ~= "/" and not clean:match("^%a:[/\\]$") then
      clean = clean:gsub("[/\\]+$", "")
    end
    if clean ~= "" then
      dir_idx = dir_idx + 1
      local handle = uv.fs_scandir(clean)
      if handle then
        local base = clean:gsub("\\", "/")
        if base:sub(-1) ~= "/" then
          base = base .. "/"
        end
        while true do
          local name, typ = uv.fs_scandir_next(handle)
          if not name then
            break
          end
          if typ == "file" or typ == "link" or typ == nil then
            local full = base .. name
            local key = is_win and name:lower() or name
            if not cached_path_index[key] then
              if is_win then
                if not is_vscode_copilot_shim(key, full) then
                  cached_path_index[key] = { path = full, dir_idx = dir_idx }
                end
              else
                local st = uv.fs_stat(full)
                if st and st.type == "file" and st.mode and bit.band(st.mode, 0x49) ~= 0 then
                  cached_path_index[key] = { path = full, dir_idx = dir_idx }
                end
              end
            end
          end
        end
      end
    end
  end
  return cached_path_index
end

---Resolve an executable on PATH (cached per PATH value) or relative to `cwd` when `cmd` contains separators.
---On Windows, honors PATH directory precedence first and prefers directly spawnable extensions
---(.exe/.cmd/.bat/.com) within the same directory, skipping extensionless POSIX shims and VS Code's copilot-shim.
---@param cmd string
---@param cwd? string jobstart working directory (profile.cwd)
---@return string|nil
function M.resolve_cmd(cmd, cwd)
  if type(cmd) ~= "string" or cmd == "" then
    return nil
  end
  local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
  local win_exts = { ".exe", ".cmd", ".bat", ".com" }
  local low = cmd:lower()
  local has_win_ext = is_win
    and (low:match("%.exe$") or low:match("%.cmd$") or low:match("%.bat$") or low:match("%.com$")) ~= nil
  local exts = (is_win and not has_win_ext) and win_exts or { "" }

  -- Paths with separators are resolved directly (honoring jobstart cwd for relative paths).
  local has_sep = cmd:find("[/\\]") ~= nil
  if has_sep then
    local base = (cwd and cwd ~= "" and not is_absolute(cmd))
        and ((cwd .. "/" .. cmd):gsub("\\", "/"))
      or cmd
    for _, ext in ipairs(exts) do
      if vim.fn.executable(base .. ext) == 1 then
        return vim.fn.exepath(base .. ext)
      end
    end
    return nil
  end

  local idx = build_path_index(is_win)
  local key = is_win and low or cmd
  if is_win and not has_win_ext then
    local best = nil
    for _, ext in ipairs(win_exts) do
      local entry = idx[key .. ext]
      if entry and (not best or entry.dir_idx < best.dir_idx) then
        best = entry
      end
    end
    return best and best.path or nil
  end
  local entry = idx[key]
  return entry and entry.path or nil
end

---Return sorted list of runnable profile names and the current default_profile.
---@param profiles_map? table
---@return string[], string|nil
function M.runnable_profiles(profiles_map)
  local runnable = {}
  local map = profiles_map or (M.options and M.options.profiles)
  local default_prof = M.options and M.options.default_profile or nil
  if type(map) == "table" then
    for name, prof in pairs(map) do
      if type(prof) == "table" and type(prof.cmd) == "table" and type(prof.cmd[1]) == "string" then
        if M.resolve_cmd(prof.cmd[1], prof.cwd) then
          runnable[#runnable + 1] = name
        end
      end
    end
    table.sort(runnable)
  end
  return runnable, default_prof
end

---Resolve a fallback default_profile (preferring runnable `claude`, then first runnable, then first configured).
---@param profiles_map? table
---@return string|nil
function M.resolve_default(profiles_map)
  local map = profiles_map or (M.options and M.options.profiles)
  if type(map) ~= "table" then
    return nil
  end
  local runnable = M.runnable_profiles(map)
  for _, name in ipairs(runnable) do
    if name == "claude" then
      return "claude"
    end
  end
  if #runnable > 0 then
    return runnable[1]
  end
  if map.claude then
    return "claude"
  end
  local names = vim.tbl_keys(map)
  table.sort(names)
  return names[1]
end

function M.setup(opts)
  opts = opts or {}
  -- 内置 profile 先铺底；用户 profiles 传 false 可禁用对应内置 profile，传表则深度合并覆盖/追加
  local user_profiles = type(opts.profiles) == "table" and opts.profiles or {}
  local profiles = builtin_profiles()
  for name, override in pairs(user_profiles) do
    if override == false then
      profiles[name] = nil
    elseif type(override) == "table" then
      if type(profiles[name]) == "table" then
        profiles[name] = vim.tbl_deep_extend("force", profiles[name], override)
      else
        profiles[name] = vim.deepcopy(override)
      end
    end
  end
  -- 先用 defaults 合并非 profiles 字段，再把合并好的 profiles 塞进去
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  M.options.profiles = profiles
  M.setup_done = true

  local dp = M.options.default_profile
  if not dp or not profiles[dp] then
    if dp then
      vim.notify(
        ("agent-buffer: default_profile '%s' not found, falling back"):format(tostring(dp)),
        vim.log.levels.WARN
      )
    end
    M.options.default_profile = M.resolve_default(profiles)
  end
end

return M