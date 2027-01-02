-- agent-buffer 客户端：在 Agent 的终端里和同一 Neovim 中的其他 Agent 说话。
-- 由 bin/agent-buffer（sh）转发，用 `nvim -l` 运行，零外部依赖。
-- 连接地址与自身身份来自启动时注入的环境变量（AGENT_BUFFER_ADDR / AGENT_BUFFER_TOKEN）。
local function die(msg)
  io.stderr:write("agent-buffer: " .. msg .. "\n")
  os.exit(1)
end

local usage = [[
usage: agent-buffer <command> [args]

  list                          list agents in this Neovim
  whoami                        print your own target name
  tell <target> [message...]    send a message to another agent
  tell --all [message...]       send the message to every running agent but yourself
  read <target> [--lines N]     print the target's recent terminal output
  key <target> <key>            send one logical key (esc, ctrl-c, enter, ...)
  wait <target> [options]       wait until the target goes quiet, prints a match, or exits
  wait --all [options]          watch all running agents (except yourself, optionally filtered by --cwd)
  spawn <profile> [message...]  start another agent; it reports back on exit

target: profile name (claude), buffer (bufnr:3 / #3), or the name from a sender prefix (claude@3)
options:
  --stdin            read the message from stdin
  --all              tell/wait: target every running agent but yourself
  --force            send even if the target is showing a dialog
  --raw              tell: send without [from ...] prefix (implies --force, for prompt choices)
  --no-submit        type the message without pressing Enter
  --visible          spawn: open a split instead of staying hidden
  --cwd DIR          spawn: working directory; wait --all: only watch agents whose cwd is inside DIR
  --lines N          read: how many lines (default 40); wait: how many to watch (default 60)
  --match TEXT       wait: stop when the output contains TEXT
  --regex PATTERN    wait: stop when the output matches the Lua pattern
  --stop-on-dialog   wait: stop early and print 'dialog' when a dialog/prompt is detected
  --idle-ms N        wait: stop early and print 'idle' when output stays unchanged for N ms (even with --match/--regex)
  --print            wait: append '---' and the final screen tail after the status line (saves a separate read)
  --quiet-ms N       wait: stop after the output has been quiet this long (default 1000)
  --timeout MS       wait: give up after this long (default 120000)
  --help, -h         print this help
  --                 everything after this is message text

keys: esc, ctrl-c, ctrl-d, enter, tab, backspace, space, up, down, left, right, up-app, down-app, left-app, right-app
]]

-- nvim -l 把脚本路径放在 arg[0]，ipairs 只遍历真正的参数
local function argv()
  local out = {}
  for _, v in ipairs(_G.arg or {}) do
    out[#out + 1] = v
  end
  return out
end

local function open_rpc()
  local addr = vim.env.AGENT_BUFFER_ADDR
  if not addr or addr == "" then
    die("AGENT_BUFFER_ADDR is not set: run this inside an agent started by agent-buffer")
  end
  -- v:servername 也可能是 TCP 地址（--listen host:port / serverstart）；Windows 命名管道
  -- 与 Unix socket 路径都不是 host:port 形态。
  local mode = "pipe"
  if addr:match(":%d+$") and not addr:match("^[/\\%.~]") and not addr:match("^%a:[/\\]") then
    mode = "tcp"
  end
  local chan = vim.fn.sockconnect(mode, addr, { rpc = true })
  if chan == 0 then
    die("cannot connect to Neovim at " .. addr)
  end
  return chan
end

local function call_on(chan, req)
  local ok, res = pcall(
    vim.fn.rpcrequest,
    chan,
    "nvim_exec_lua",
    "return require('agent-buffer.message').handle(...)",
    { req }
  )
  if not ok then
    pcall(vim.fn.chanclose, chan)
    die(tostring(res))
  end
  return res
end

local function call(req)
  local chan = open_rpc()
  local res = call_on(chan, req)
  pcall(vim.fn.chanclose, chan)
  return res
end

-- 取值的选项：--lines 10 这种。其余 --xxx 都是开关。
local VALUE_OPTS = {
  ["--lines"] = true,
  ["--match"] = true,
  ["--regex"] = true,
  ["--idle-ms"] = true,
  ["--quiet-ms"] = true,
  ["--timeout"] = true,
  ["--cwd"] = true,
}

local args = argv()
local rest, flags = {}, {}
local options_done = false
local i = 1
while i <= #args do
  local a = args[i]
  if options_done then
    rest[#rest + 1] = a
  elseif a == "--" then
    -- 之后全是消息文本：消息本身以 -- 开头时用它在前面断开
    options_done = true
  elseif VALUE_OPTS[a] then
    local value = args[i + 1]
    if value == nil then
      die(("option '%s' needs a value"):format(a))
    end
    flags[a] = value
    i = i + 1
  elseif
    a == "--stdin"
    or a == "--force"
    or a == "--raw"
    or a == "--no-submit"
    or a == "--visible"
    or a == "--all"
    or a == "--stop-on-dialog"
    or a == "--print"
  then
    flags[a] = true
  elseif a == "--help" or (a == "-h" and #rest == 0) then
    flags[a] = true
  elseif a:sub(1, 2) == "--" then
    -- 不认识的选项必须报错：消息里的 --force 被当成选项会悄悄关掉弹窗保护
    die(("unknown option '%s'\n%s"):format(a, usage))
  else
    rest[#rest + 1] = a
  end
  i = i + 1
end

local command = rest[1]
if not command or flags["--help"] or flags["-h"] then
  print(usage)
  os.exit((command or flags["--help"] or flags["-h"]) and 0 or 1)
end

---数值选项：传了但不是数字就直接报错，别静默回退到默认值。
local function number_flag(name)
  local raw = flags[name]
  if raw == nil then
    return nil
  end
  local n = tonumber(raw)
  if not n then
    die(("%s needs a number, got '%s'"):format(name, tostring(raw)))
  end
  return n
end

local function message_text(from)
  local text = table.concat(rest, " ", from)
  if flags["--stdin"] then
    text = io.stdin:read("*a") or ""
  end
  if not text:find("%S") then
    die("this command needs a message (or --stdin)")
  end
  return text:gsub("\r\n", "\n")
end

if command == "list" then
  local res = call({ method = "list" })
  for _, a in ipairs(res.agents or {}) do
    local extra = a.in_dialog and " [dialog]" or (a.busy and " [busy]" or "")
    print(("%-24s %-8s %s%s"):format(a.name, a.status, a.cwd or "", extra))
  end
elseif command == "whoami" then
  local res = call({ method = "whoami", token = vim.env.AGENT_BUFFER_TOKEN })
  if not res.ok then
    die(res.err)
  end
  print(res.me)
elseif command == "tell" and flags["--all"] then
  local res = call({
    method = "broadcast",
    text = message_text(2),
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    force = flags["--force"] or nil,
    raw = flags["--raw"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  local results = res.results or {}
  if #results == 0 then
    print("no other running agents")
    os.exit(0)
  end
  local failed = 0
  for _, r in ipairs(results) do
    if r.ok then
      print("sent to " .. r.name)
    else
      failed = failed + 1
      print(("failed: %s: %s"):format(r.name, tostring(r.err)))
    end
  end
  if failed > 0 then
    os.exit(1)
  end
elseif command == "tell" then
  local target = rest[2]
  if not target then
    die("tell needs a target (profile name or bufnr:N)\n" .. usage)
  end
  local res = call({
    method = "tell",
    target = target,
    text = message_text(3),
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    force = flags["--force"] or nil,
    raw = flags["--raw"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  print("sent to " .. res.to)
elseif command == "read" then
  local target = rest[2]
  if not target then
    die("read needs a target\n" .. usage)
  end
  local res = call({
    method = "read",
    target = target,
    lines = number_flag("--lines"),
  })
  if not res.ok then
    die(res.err)
  end
  print(res.text or "")
elseif command == "key" then
  local target, key = rest[2], rest[3]
  if not target or not key then
    die("key needs a target and a key name\n" .. usage)
  end
  local res = call({ method = "key", target = target, key = key })
  if not res.ok then
    die(res.err)
  end
  print("sent " .. key .. " to " .. res.to)
elseif command == "wait" then
  local timeout = number_flag("--timeout") or 120000
  local has_quiet_flag = flags["--quiet-ms"] ~= nil
  local quiet_ms = number_flag("--quiet-ms") or 1000
  local idle_ms = number_flag("--idle-ms")
  local stop_on_dialog = flags["--stop-on-dialog"] == true
  local print_tail = flags["--print"] == true
  local lines_opt = number_flag("--lines") or 60
  if idle_ms ~= nil and idle_ms <= 0 then
    die("--idle-ms must be positive")
  end

  local function make_finisher(chan)
    return function(code, msg, tail_text)
      pcall(vim.fn.chanclose, chan)
      if code == 0 then
        print(msg)
        if print_tail and type(tail_text) == "string" and tail_text ~= "" then
          print("---")
          print(tail_text)
        end
        os.exit(0)
      end
      die(msg)
    end
  end

  if flags["--all"] then
    if flags["--match"] ~= nil or flags["--regex"] ~= nil then
      die("wait --all does not support --match or --regex")
    end

    local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
    local function norm_path(p)
      local s = tostring(p or ""):gsub("\\", "/")
      local is_unc = s:sub(1, 2) == "//"
      s = s:gsub("/+", "/")
      if is_unc then
        s = "/" .. s
      end
      if s == "/" or s:match("^%a:/$") then
        return is_win and s:lower() or s
      end
      s = s:gsub("/+$", "")
      return is_win and s:lower() or s
    end
    local function is_subpath(child, root)
      if not root then
        return true
      end
      if type(child) ~= "string" or child == "" then
        return false
      end
      local c, r = norm_path(child), norm_path(root)
      if c == r then
        return true
      end
      local prefix = r:sub(-1) == "/" and r or (r .. "/")
      return c:sub(1, #prefix) == prefix
    end

    local cwd_filter = flags["--cwd"]
    if cwd_filter ~= nil then
      if cwd_filter == "" then
        die("--cwd needs a non-empty directory path")
      end
      cwd_filter = vim.fn.fnamemodify(cwd_filter, ":p")
      if vim.fn.isdirectory(cwd_filter) == 0 then
        die("--cwd is not a directory: " .. cwd_filter)
      end
    end

    local chan = open_rpc()
    local finish = make_finisher(chan)
    local self_label = nil
    if vim.env.AGENT_BUFFER_TOKEN and vim.env.AGENT_BUFFER_TOKEN ~= "" then
      local me_res = call_on(chan, { method = "whoami", token = vim.env.AGENT_BUFFER_TOKEN })
      if me_res and me_res.ok and type(me_res.me) == "string" then
        self_label = me_res.me
      end
    end

    local interval = 200
    local deadline = vim.uv.now() + timeout
    local last_active = vim.uv.now()
    local dialog_hits = {}

    while true do
      local res = call_on(chan, { method = "list" })
      if not res or not res.ok then
        finish(1, (res and res.err) or "failed to list agents")
      end
      local watched = {}
      local active_names = {}
      local any_busy = false
      for _, a in ipairs(res.agents or {}) do
        if a.name ~= self_label and is_subpath(a.cwd, cwd_filter) then
          watched[#watched + 1] = a
          active_names[a.name] = true
          if a.busy then
            any_busy = true
          end
        end
      end
      for k in pairs(dialog_hits) do
        if not active_names[k] then
          dialog_hits[k] = nil
        end
      end
      if #watched == 0 then
        finish(0, "exited")
      end

      if stop_on_dialog then
        for _, a in ipairs(watched) do
          if a.in_dialog then
            dialog_hits[a.name] = (dialog_hits[a.name] or 0) + 1
            if dialog_hits[a.name] >= 2 then
              local tail = nil
              if print_tail then
                local rd = call_on(chan, { method = "read", target = a.name, lines = lines_opt })
                tail = (rd and rd.ok) and rd.text or nil
              end
              finish(0, "dialog " .. a.name, tail)
            end
          else
            dialog_hits[a.name] = 0
          end
        end
      end

      if any_busy then
        last_active = vim.uv.now()
      else
        local unchanged_ms = vim.uv.now() - last_active
        if (has_quiet_flag or (not idle_ms and not stop_on_dialog)) and unchanged_ms >= quiet_ms then
          finish(0, "quiet")
        elseif idle_ms and unchanged_ms >= idle_ms then
          finish(0, "idle")
        end
      end

      if vim.uv.now() >= deadline then
        finish(1, ("timed out after %dms"):format(timeout))
      end
      vim.wait(interval, function()
        return false
      end)
    end
  else
    local target = rest[2]
    if not target then
      die("wait needs a target\n" .. usage)
    end
    local match = flags["--match"]
    local pattern = flags["--regex"]
    if match == "" then
      die("--match needs a non-empty value")
    end
    if pattern == "" then
      die("--regex needs a non-empty pattern")
    end
    if pattern then
      -- 非法 pattern 只应在参数阶段报一次，不能等到轮询里抛裸 Lua 错误
      local ok, perr = pcall(string.find, "", pattern)
      if not ok then
        die(("invalid --regex pattern: %s"):format(perr))
      end
    end
    local interval = 200
    local deadline = vim.uv.now() + timeout
    local last_text, last_change = nil, vim.uv.now()
    local seen_running = false
    local dialog_hits = 0
    local chan = open_rpc()
    local finish = make_finisher(chan)
    while true do
      local res = call_on(chan, { method = "read", target = target, lines = lines_opt })
      if not res.ok then
        -- 若之前已观察到目标在运行，而现在 buffer 不见了（例如 close_on_exit 自动关闭），按已退出处理
        if seen_running then
          finish(0, "exited (buffer closed)", last_text)
        end
        finish(1, res.err)
      end
      if res.status == "running" then
        seen_running = true
      end
      local text = res.text or ""
      -- 先看匹配：目标打印完标记就退出时，`--match` 仍应报 matched 而不是 exited
      if match and text:find(match, 1, true) then
        finish(0, "matched", text)
      end
      if pattern and text:find(pattern) then
        finish(0, "matched", text)
      end
      -- 目标先退出了：正常返回，让调用方读最后的输出，而不是报「找不到 Agent」
      if res.status and res.status ~= "running" then
        finish(0, ("exited (code %s)"):format(tostring(res.exit_code)), text)
      end
      -- 弹窗提前唤醒：连续两次采样均命中弹窗（避免半帧闪烁），立即返回供调用方读屏处理
      if stop_on_dialog then
        if res.in_dialog then
          dialog_hits = dialog_hits + 1
          if dialog_hits >= 2 then
            finish(0, "dialog", text)
          end
        else
          dialog_hits = 0
        end
      end
      if text ~= last_text then
        last_text, last_change = text, vim.uv.now()
      else
        local unchanged_ms = vim.uv.now() - last_change
        if not match and not pattern and (has_quiet_flag or (not idle_ms and not stop_on_dialog)) and unchanged_ms >= quiet_ms then
          -- 「安静」不是「完成」：Agent 思考超过 quiet_ms 时这里也会返回
          finish(0, "quiet", text)
        elseif idle_ms and unchanged_ms >= idle_ms then
          finish(0, "idle", text)
        end
      end
      if vim.uv.now() >= deadline then
        finish(1, ("timed out after %dms"):format(timeout))
      end
      -- 轮询留在 CLI 里：Neovim 端不需要任何定时器
      vim.wait(interval, function()
        return false
      end)
    end
  end
elseif command == "spawn" then
  local profile = rest[2]
  if not profile then
    die("spawn needs a profile name\n" .. usage)
  end
  local text
  if flags["--stdin"] then
    text = io.stdin:read("*a")
    if text then
      text = text:gsub("\r\n", "\n")
      if not text:find("%S") then
        text = nil
      end
    end
  elseif #rest > 2 then
    text = table.concat(rest, " ", 3)
  end
  local cwd = flags["--cwd"]
  if cwd then
    -- 相对路径按调用方（Agent）的 cwd 解析：直接交给 Neovim 会按 Neovim 自己的 cwd 算错
    cwd = vim.fn.fnamemodify(cwd, ":p")
    if #cwd > 1 and cwd:match("[/\\]$") and not cwd:match("^%a:[/\\]$") then
      cwd = cwd:sub(1, -2)
    end
    if vim.fn.isdirectory(cwd) == 0 then
      die("--cwd is not a directory: " .. cwd)
    end
  end
  local res = call({
    method = "spawn",
    profile = profile,
    text = text,
    cwd = cwd,
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    visible = flags["--visible"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  print("spawned " .. res.name)
else
  die(("unknown command '%s'\n%s"):format(command, usage))
end
