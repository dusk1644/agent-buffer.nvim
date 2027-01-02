-- :checkhealth agent-buffer
-- 只做体检，不改任何状态：版本、setup、autoread、每个 profile 的可执行文件、当前 Buffer。
local M = {}

local config = require("agent-buffer.config")
local screen = require("agent-buffer.screen")
local resolve_cmd = config.resolve_cmd

local SCROLL_KINDS = config.SCROLL_KINDS
local PROFILE_FIELDS = config.PROFILE_FIELDS

local function is_valid_scroll_send(v)
  if vim.tbl_contains(SCROLL_KINDS, v) then
    return true
  end
  return type(v) == "table" and type(v.up) == "string" and v.up ~= "" and type(v.down) == "string" and v.down ~= ""
end

---非空字符串或非空字符串数组
---@param v any
---@return boolean
local function is_string_or_list(v)
  if type(v) == "string" then
    return v ~= ""
  end
  if type(v) ~= "table" or #v == 0 then
    return false
  end
  for _, item in ipairs(v) do
    if type(item) ~= "string" or item == "" then
      return false
    end
  end
  return true
end

---合法的非空 Lua pattern（与 screen / input 共用单一事实源）
local is_pattern = screen.is_valid_pattern

function M.check()
  local health = vim.health
  health.start("agent-buffer")

  if vim.fn.has("nvim-0.13") == 1 then
    health.ok(("Neovim %s (requires 0.13+)"):format(tostring(vim.version())))
  else
    -- 0.13 之前没有 runtime 的 plugin/autoread.lua，下面那段不再重复报同一个根因。
    health.error(("Neovim 0.13+ required, running %s"):format(tostring(vim.version())))
  end

  if config.setup_done then
    health.ok("require('agent-buffer').setup() was called")
  else
    health.warn(
      "require('agent-buffer').setup() was not called: profiles and default_profile are not active yet"
    )
  end

  if vim.g.loaded_agent_buffer then
    health.ok("plugin/agent-buffer.lua is loaded (commands and <Plug> mappings available)")
  else
    health.warn(
      "plugin/agent-buffer.lua is not loaded: make sure the plugin is in 'runtimepath' "
        .. "and is not lazily loaded until first use"
    )
  end

  -- 0.13 起 'autoread' 的 filewatcher 由 runtime 的 plugin/autoread.lua 提供：
  -- -u NONE / --noplugin 时它不会加载，'autoread' 仍是 on，但 watcher 不存在。
  if vim.fn.has("nvim-0.13") == 1 then
    if vim.g.loaded_autoread == nil then
      health.error(
        "runtime plugin/autoread.lua is not loaded: changed files will not be reloaded "
          .. "(-u NONE / --noplugin?)"
      )
    elseif vim.o.autoread then
      health.ok("'autoread' is on (file changes are reloaded by the 0.13 system filewatcher)")
    else
      health.warn(
        "'autoread' is off: buffers will not refresh after the agent writes a file; run :set autoread"
      )
    end
  end

  local opts = config.options

  -- 已删除的配置项：留着不会报错，只会静默失效，这里给一条提示。
  for _, key in ipairs({ "refresh_debounce_ms", "refresh_flush_grace_ms" }) do
    if opts[key] ~= nil then
      health.warn(
        ("option %s was removed: file refresh is handled by native autoread on 0.13, you can delete it"):format(
          key
        )
      )
    end
  end

  health.start("profiles")
  local names = vim.tbl_keys(opts.profiles or {})
  table.sort(names)
  if #names == 0 then
    health.warn("no profiles configured")
  end
  local dialog_heuristic_count = 0
  for _, name in ipairs(names) do
    local p = opts.profiles[name] or {}
    if p.dialog_hint ~= nil or p.dialog_pattern ~= nil or p.input_marker ~= nil then
      dialog_heuristic_count = dialog_heuristic_count + 1
    end
    if type(p.cmd) ~= "table" or #p.cmd == 0 or type(p.cmd[1]) ~= "string" then
      health.error(("[%s] invalid cmd: expected a non-empty list of strings, e.g. { \"claude\" }"):format(name))
    else
      local path = resolve_cmd(p.cmd[1], p.cwd)
      if path then
        health.ok(("[%s] %s -> %s"):format(name, table.concat(p.cmd, " "), path))
      else
        health.warn(
          ("[%s] '%s' not found on PATH: install the CLI, or remove/rename this profile"):format(
            name,
            p.cmd[1]
          )
        )
      end
    end

    -- <Esc> 判据：类型 + pattern 合法性。非法 pattern 不是「不匹配」，而是每次按 <Esc>
    -- 都抛一次 Lua 错，所以启动前就会降级；这里报出来才能找到配置里的错字。
    for _, field in ipairs({ "input_marker", "dialog_hint" }) do
      if p[field] ~= nil and p[field] ~= false and not is_string_or_list(p[field]) then
        health.warn(("[%s] invalid %s: expected a string, non-empty list of strings, or false"):format(name, field))
      end
    end
    if p.ready_pattern ~= nil and p.ready_pattern ~= false then
      if not is_string_or_list(p.ready_pattern) then
        health.warn(("[%s] invalid ready_pattern: expected a string, non-empty list of strings, or false"):format(
          name
        ))
      else
        local list = type(p.ready_pattern) == "table" and p.ready_pattern or { p.ready_pattern }
        for _, pat in ipairs(list) do
          if not is_pattern(pat) then
            health.warn(("[%s] ready_pattern is not a valid Lua pattern, ignored: %s"):format(
              name,
              tostring(pat)
            ))
          end
        end
      end
    end
    if p.submit_delay_ms ~= nil and (type(p.submit_delay_ms) ~= "number" or p.submit_delay_ms < 0) then
      health.warn(("[%s] invalid submit_delay_ms = %s: expected a non-negative number"):format(
        name,
        tostring(p.submit_delay_ms)
      ))
    end
    if p.dialog_pattern ~= nil and p.dialog_pattern ~= false then
      if not is_string_or_list(p.dialog_pattern) then
        health.warn(("[%s] invalid dialog_pattern: expected a Lua pattern, list of patterns, or false"):format(name))
      else
        local list = type(p.dialog_pattern) == "table" and p.dialog_pattern or { p.dialog_pattern }
        for _, pat in ipairs(list) do
          if not is_pattern(pat) then
            health.warn(("[%s] dialog_pattern is not a valid Lua pattern, ignored: %s"):format(
              name,
              tostring(pat)
            ))
          end
        end
      end
    end
    if p.scroll_send ~= nil and p.scroll_send ~= false and not is_valid_scroll_send(p.scroll_send) then
      health.warn(
        ("[%s] invalid scroll_send = %s: use page / arrow / sgr / x10 / opencode_line, { up = ..., down = ... }, or false"):format(
          name,
          tostring(p.scroll_send)
        )
      )
    end
    if p.skill_prefix ~= nil and p.skill_prefix ~= false and (type(p.skill_prefix) ~= "string" or p.skill_prefix == "") then
      health.warn(("[%s] invalid skill_prefix = %s: expected a non-empty string (e.g. '/', '$', '/skill:') or false"):format(
        name,
        vim.inspect(p.skill_prefix)
      ))
    end
    if p.skill_dir ~= nil and p.skill_dir ~= false and (type(p.skill_dir) ~= "string" or p.skill_dir == "") then
      health.warn(("[%s] invalid skill_dir = %s: expected a non-empty directory path or false"):format(
        name,
        vim.inspect(p.skill_dir)
      ))
    end
    if p.auto_approve_args ~= nil and p.auto_approve_args ~= false then
      local valid_aa = type(p.auto_approve_args) == "table" and #p.auto_approve_args > 0
      if valid_aa then
        for _, tok in ipairs(p.auto_approve_args) do
          if type(tok) ~= "string" or tok == "" then
            valid_aa = false
            break
          end
        end
      end
      if not valid_aa then
        health.warn(("[%s] invalid auto_approve_args = %s: expected a non-empty list of flag strings or false"):format(
          name,
          vim.inspect(p.auto_approve_args)
        ))
      end
    end
    if p.config_files ~= nil then
      if type(p.config_files) ~= "table" then
        health.warn(("[%s] invalid config_files: expected a list of { path = ..., label?, scope? }"):format(name))
      else
        for idx, cf in ipairs(p.config_files) do
          if type(cf) ~= "table" or type(cf.path) ~= "string" or cf.path == "" then
            health.warn(("[%s] invalid config_files[%d]: expected table with non-empty string 'path'"):format(name, idx))
          end
        end
      end
    end
    -- 未知字段：拼错（如 dialog_patter）不会报错，只会安静地不生效
    for key in pairs(p) do
      if not PROFILE_FIELDS[key] then
        health.warn(("[%s] unknown field '%s': typo? (it has no effect)"):format(name, tostring(key)))
      end
    end
  end

  if dialog_heuristic_count > 0 then
    health.info(
      "Dialog detection uses profile UI heuristics (dialog_hint/dialog_pattern/input_marker): "
        .. "if a CLI upgrade changes its TUI and <Esc> stops closing dialogs, override those fields "
        .. "in setup({ profiles = ... }) or map <Plug>(AgentBufferSendEsc)"
    )
  end

  local dp = opts.default_profile
  if dp == nil then
    health.warn("default_profile is empty: opening an agent without a profile name cannot work")
  elseif opts.profiles[dp] then
    health.ok("default_profile = " .. dp)
  else
    health.warn(("default_profile = '%s' does not exist in profiles"):format(tostring(dp)))
  end

  health.start("runtime")
  local ok, list = pcall(function()
    return require("agent-buffer").list()
  end)
  if ok then
    local running = 0
    for _, item in ipairs(list) do
      if item.status == "running" then
        running = running + 1
      end
    end
    health.ok(("%d agent buffer(s), %d running"):format(#list, running))
    for _, item in ipairs(list) do
      local suffix = item.exit_code ~= nil and (" (exit %d)"):format(item.exit_code) or ""
      health.info(("buf %d  %-10s %s%s"):format(item.bufnr, tostring(item.profile), item.status, suffix))
    end
  else
    health.error("cannot read the agent buffer list: " .. tostring(list))
  end

  local policy = opts.close_on_exit
  if
    policy ~= false
    and policy ~= true
    and policy ~= "success"
    and policy ~= "always"
  then
    health.warn(
      ("invalid close_on_exit = %s: use true / false / \"success\" / \"always\""):format(vim.inspect(policy))
    )
  end

  local notify_policy = opts.notify_on_exit
  if notify_policy ~= false and notify_policy ~= "hidden" and notify_policy ~= "always" then
    health.warn(
      ("invalid notify_on_exit = %s: use false / \"hidden\" / \"always\""):format(vim.inspect(notify_policy))
    )
  end

  if opts.normal_hint ~= nil and type(opts.normal_hint) ~= "boolean" then
    health.warn(("invalid normal_hint = %s: expected boolean"):format(vim.inspect(opts.normal_hint)))
  end

  local send = opts.normal_scroll_send
  if not is_valid_scroll_send(send) then
    health.warn(
      ("invalid normal_scroll_send = %s: use page / arrow / sgr / x10 / opencode_line or { up = ..., down = ... }"):format(tostring(send))
    )
  end

  local keys_send = opts.normal_scroll_keys_send
  if keys_send ~= "auto" and not is_valid_scroll_send(keys_send) then
    health.warn(
      ("invalid normal_scroll_keys_send = %s: use auto / page / arrow / sgr / x10 / opencode_line or { up = ..., down = ... }"):format(
        tostring(keys_send)
      )
    )
  end

  local delay, timeout = opts.ready_delay_ms, opts.ready_timeout_ms
  if type(delay) ~= "number" or type(timeout) ~= "number" or delay < 0 or timeout < delay then
    health.warn(
      ("unreasonable ready_delay_ms = %s / ready_timeout_ms = %s: need 0 <= delay <= timeout"):format(
        tostring(delay),
        tostring(timeout)
      )
    )
  end
  if opts.ready_quiet_ms ~= nil and (type(opts.ready_quiet_ms) ~= "number" or opts.ready_quiet_ms < 0) then
    health.warn(("invalid ready_quiet_ms = %s: expected a non-negative number"):format(tostring(opts.ready_quiet_ms)))
  end
  if opts.submit_delay_ms ~= nil and (type(opts.submit_delay_ms) ~= "number" or opts.submit_delay_ms < 0) then
    health.warn(("invalid submit_delay_ms = %s: expected a non-negative number"):format(tostring(opts.submit_delay_ms)))
  end
end

return M
