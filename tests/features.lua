-- 功能测试（headless）。
-- 覆盖：send{submit}、:AgentBufferSend（参数 / range / bang）、profile 补全、list/is_agent_buffer、
--       state.prune、scroll silent、close_on_exit="always"、open_current_file 等首屏再发送、
--       非法 ready_pattern 的兜底、restart 与 close_on_exit 的交互、restart 前的 cmd 校验、
--       resolve_cmd 对相对路径 cmd 的 cwd 解析、notify_on_exit（hidden / always / 可见时不吵）。
-- Run: nvim --headless -u NONE -l tests/features.lua

local repo_root = vim.fn.getcwd()
vim.opt.rtp:prepend(repo_root)
vim.cmd.runtime("plugin/agent-buffer.lua")

local failures = {}
local passed = 0
local function ok(cond, name)
  if cond then
    passed = passed + 1
    print("[PASS] " .. name)
  else
    table.insert(failures, name)
    print("[FAIL] " .. name)
  end
end

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local long_cmd = is_win and { "cmd.exe", "/c", "for /l %i in (1,1,60) do @echo tick & ping -n 2 127.0.0.1 >nul" }
  or { "sh", "-c", "for i in $(seq 1 60); do echo tick; sleep 0.4; done" }
local fail_cmd = is_win and { "cmd.exe", "/c", "exit 3" } or { "sh", "-c", "exit 3" }

local ab = require("agent-buffer")
local state = require("agent-buffer.state")
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "tick" } },
  default_profile = "long",
  auto_insert = false,
})

-- 1) send{submit}：默认通过 submit_delay_ms 把正文/bracketed paste 与 CR 分两次写入，避免 TUI 粘贴检测吞掉回车；
--    submit_delay_ms = 0 时保持单次写入（向后兼容）。
local agent = ab.open("long")
local orig_chansend = vim.fn.chansend
local chunks = {}
vim.fn.chansend = function(_, data)
  chunks[#chunks + 1] = data
  return 1
end
ok(ab.send("hello", { bufnr = agent, submit = true, submit_delay_ms = 0 }) == true and chunks[#chunks] == "hello\r",
  "send{submit=true, submit_delay_ms=0} appends CR after single-line text")
ok(ab.send("a\nb", { bufnr = agent, submit = true, submit_delay_ms = 0 }) == true
  and chunks[#chunks] == "\27[200~a\nb\27[201~\r",
  "send{submit=true, submit_delay_ms=0} appends CR after the bracketed-paste terminator")
chunks = {}
ok(ab.send("a\nb", { bufnr = agent, submit = true, submit_delay_ms = 30 }) == true
  and chunks[1] == "\27[200~a\nb\27[201~" and #chunks == 1,
  "send{submit=true} with submit_delay_ms sends bracketed paste first")
ok(vim.wait(400, function() return #chunks >= 2 end, 10) and chunks[2] == "\r",
  "send{submit=true} with submit_delay_ms sends CR in a separate write after delay")
chunks = {}
ok(ab.send("first", { bufnr = agent, submit = true, submit_delay_ms = 200 }) == true
  and ab.send("second", { bufnr = agent, submit = false }) == true
  and chunks[1] == "first" and chunks[2] == "\r" and chunks[3] == "second",
  "back-to-back send() flushes pending CR before writing next payload to preserve FIFO order")
chunks = {}
ok(ab.send("plain", { bufnr = agent }) and chunks[1] == "plain",
  "send without submit stays paste-only")
vim.fn.chansend = orig_chansend

-- 2) profile 补全（内置 + 用户 profile）
local completions = vim.fn.getcompletion("AgentBuffer cl", "cmdline")
ok(vim.tbl_contains(completions, "claude"), "AgentBuffer completes built-in profile 'claude'")
ok(vim.tbl_contains(vim.fn.getcompletion("AgentBufferNew lo", "cmdline"), "long"),
  "AgentBufferNew completes user profile 'long'")

-- 3) :AgentBufferSend（参数 / range / bang）
local orig_send = ab.send
local sent_text, sent_opts
ab.send = function(text, opts)
  sent_text, sent_opts = text, opts or {}
  return true
end
vim.cmd("AgentBufferSend hello world")
ok(sent_text == "hello world" and not sent_opts.submit, ":AgentBufferSend passes the raw argument text")
vim.cmd("AgentBufferSend! hello")
ok(sent_text == "hello" and sent_opts.submit == true, ":AgentBufferSend! submits with Enter")
local normal = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(normal)
vim.api.nvim_buf_set_lines(normal, 0, -1, false, { "one", "two", "three" })
vim.cmd("1,2AgentBufferSend")
ok(sent_text == "one\ntwo" and not sent_opts.submit, ":1,2AgentBufferSend sends the line range")
sent_text = nil
local original_notify = vim.notify
local notice
vim.notify = function(msg)
  notice = msg
end
vim.cmd("AgentBufferSend")
ok(sent_text == nil and notice and notice:find("nothing to send", 1, true),
  ":AgentBufferSend with no text and no range warns")
vim.notify = original_notify
ab.send = orig_send

-- 4) 只读 API：is_agent_buffer / list
ok(ab.is_agent_buffer(agent) == true, "is_agent_buffer() true for an agent buffer")
ok(ab.is_agent_buffer(normal) == false, "is_agent_buffer() false for a normal buffer")
local entry
for _, item in ipairs(ab.list()) do
  if item.bufnr == agent then
    entry = item
  end
end
ok(entry ~= nil and entry.profile == "long" and entry.status == "running" and entry.job_id ~= nil,
  "list() reports profile / status / job_id")

-- 5) list() 顺手 prune 掉失效 Buffer
local ghost = 99999
state.set(ghost, { profile = "long", status = "running", job_id = 1 })
for _, item in ipairs(ab.list()) do
  ok(item.bufnr ~= ghost, "list() prunes invalid buffer entries")
end
ok(state.get(ghost) == nil, "pruned entry is gone from state")

-- 6) scroll silent：Agent 退出后 j/k 不刷通知
vim.api.nvim_set_current_buf(agent)
vim.fn.jobstop(vim.b[agent].agent_buffer.job_id)
vim.wait(1500, function() return vim.b[agent].agent_buffer.status == "exited" end, 50)
local quiet = 0
vim.notify = function()
  quiet = quiet + 1
end
ok(ab.scroll("up", { bufnr = agent, silent = true }) == false, "silent scroll returns false when not running")
ok(quiet == 0, "silent scroll does not notify")
ok(ab.scroll("up", { bufnr = agent }) == false and quiet == 1,
  "explicit scroll still reports when not running")
vim.notify = original_notify

-- 7) close_on_exit = "always"：非 0 退出也关闭
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = "always",
  auto_insert = false,
})
local fail_buf = ab.open("fail")
ok(fail_buf ~= nil, "opened the failing profile")
vim.wait(3000, function() return not vim.api.nvim_buf_is_valid(fail_buf) end, 50)
ok(not vim.api.nvim_buf_is_valid(fail_buf), "close_on_exit='always' closes the buffer on non-zero exit")

-- 8) close_on_exit = "success"：非 0 退出保留
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = "success",
  auto_insert = false,
})
local kept_buf = ab.open("fail")
vim.wait(1500, function()
  local meta = kept_buf and vim.b[kept_buf].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(vim.api.nvim_buf_is_valid(kept_buf) and vim.b[kept_buf].agent_buffer.exit_code ~= 0,
  "close_on_exit='success' keeps a crashed buffer")

-- 9) open_current_file：等首屏（ready_pattern）后再发送
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "NEVER_READY_XYZ" } },
  default_profile = "long",
  auto_insert = false,
  ready_delay_ms = 120,
  ready_timeout_ms = 700,
})
vim.cmd("enew")
local file_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(file_buf, "ctx_file.lua")
local orig_send2 = ab.send
local captured_at, captured_text
ab.send = function(text)
  captured_at, captured_text = (vim.uv or vim.loop).now(), text
  return true
end
local started = (vim.uv or vim.loop).now()
local ctx_agent = ab.open_current_file()
ok(ctx_agent ~= nil, "open_current_file returns a buffer")
-- 用一个永不匹配的 pattern，保证各平台都走 ready_timeout_ms 兜底：Linux headless 的
-- 终端 Buffer 会拿到输出，Windows conpty 下恒为空，靠「恒为空」写测试就不跨平台了。
vim.wait(3000, function() return captured_at ~= nil end, 20)
ok(captured_text and captured_text:find("ctx_file.lua", 1, true) ~= nil,
  "open_current_file sends the current file path once the agent is ready")
ok(captured_at and (captured_at - started) >= 100,
  "open_current_file waits at least ready_delay_ms before sending")
ok(captured_at and (captured_at - started) >= 600,
  "open_current_file honors ready_timeout_ms instead of a fixed 400ms sleep")
ab.send = orig_send2

-- 10) 非法 ready_pattern：退化成「无 pattern」，不能每 60ms 抛一次错，也不能永远发不出去
if ctx_agent and vim.api.nvim_buf_is_valid(ctx_agent) and vim.b[ctx_agent].agent_buffer then
  pcall(vim.fn.jobstop, vim.b[ctx_agent].agent_buffer.job_id)
  vim.wait(1000, function()
    local meta = vim.b[ctx_agent].agent_buffer
    return meta and meta.status == "exited"
  end, 50)
end
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "[oops" } },
  default_profile = "long",
  auto_insert = false,
  ready_delay_ms = 100,
  ready_timeout_ms = 400,
})
local error_notices = {}
local orig_notify2 = vim.notify
vim.notify = function(msg, level, notify_opts)
  if level == vim.log.levels.ERROR then
    error_notices[#error_notices + 1] = msg
  end
  orig_notify2(msg, level, notify_opts)
end
vim.cmd("enew")
vim.api.nvim_buf_set_name(0, "bad_pattern_ctx.lua")
local orig_send3 = ab.send
local bad_pattern_text
ab.send = function(text)
  bad_pattern_text = text
  return true
end
local bad_agent = ab.open_current_file()
ok(bad_agent ~= nil, "open_current_file works with an invalid ready_pattern")
vim.wait(2500, function() return bad_pattern_text ~= nil end, 20)
ok(bad_pattern_text and bad_pattern_text:find("bad_pattern_ctx", 1, true) ~= nil,
  "invalid ready_pattern falls back to the timeout path")
ok(#error_notices == 0, "invalid ready_pattern does not spam Lua errors")
ab.send = orig_send3
vim.notify = orig_notify2

-- 11) close_on_exit="always" + restart：旧 Buffer 必须留着（主动停止不算崩溃）
-- 先收掉第 10 步的 Agent（此时 close_on_exit 仍是 false，避免它被当成崩溃删掉）
if bad_agent and vim.api.nvim_buf_is_valid(bad_agent) then
  pcall(vim.fn.jobstop, vim.b[bad_agent].agent_buffer.job_id)
  vim.wait(1000, function()
    local meta = vim.b[bad_agent].agent_buffer
    return meta and meta.status == "exited"
  end, 50)
end
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  close_on_exit = "always",
  auto_insert = false,
})
local keep_old = ab.open("long")
local restarted = ab.restart()
ok(restarted ~= nil and restarted ~= keep_old, "restart creates a new buffer")
vim.wait(2000, function()
  local meta = keep_old and vim.b[keep_old].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(vim.api.nvim_buf_is_valid(keep_old),
  "restart keeps the old buffer even with close_on_exit='always'")
ok(vim.api.nvim_buf_is_valid(restarted), "the restarted buffer is still alive")

-- 12) restart 先校验 cmd：新进程起不来时不能把旧进程白杀
ab.setup({
  profiles = { long = { cmd = { "definitely-not-an-agent-cli-xyz" } } },
  default_profile = "long",
  close_on_exit = false,
  auto_insert = false,
})
vim.api.nvim_set_current_buf(restarted)
local restarted_job = vim.b[restarted].agent_buffer.job_id
ok(ab.restart() == nil, "restart refuses when the profile command is not runnable")
ok(vim.fn.jobwait({ restarted_job }, 0)[1] == -1,
  "the running process survives a refused restart")

-- 13) resolve_cmd：带分隔符的相对路径按 profile.cwd 解析（jobstart 的 cwd），
-- 而不是 Neovim 的 cwd。否则 restart 会把能跑的相对路径 cmd 误判成不可运行。
local config = require("agent-buffer.config")
local probe_dir = vim.fn.tempname()
vim.fn.mkdir(probe_dir, "p")
local exe_src = vim.fn.exepath(is_win and "cmd.exe" or "sh")
local probe_name = "fake-agent" .. (is_win and ".exe" or "")
local probe_path = probe_dir .. "/" .. probe_name
local copied = exe_src ~= "" and vim.uv.fs_copyfile(exe_src, probe_path) ~= nil
if copied then
  pcall(vim.uv.fs_chmod, probe_path, 493) -- 0755
end
ok(copied, "probe executable copied into a temp dir")
ok(config.resolve_cmd("./" .. probe_name, probe_dir) ~= nil,
  "resolve_cmd resolves a relative cmd against the profile cwd")
ok(config.resolve_cmd("./" .. probe_name) == nil,
  "resolve_cmd does not resolve a relative cmd against Neovim's cwd")

-- 两个目录都有同名程序时，有 cwd 就必须选 cwd 下的那个：jobstart 也是按它启动的。
local other_dir = vim.fn.tempname()
vim.fn.mkdir(other_dir, "p")
local other_path = other_dir .. "/" .. probe_name
local copied_other = copied and vim.uv.fs_copyfile(probe_path, other_path) ~= nil
if copied_other then
  pcall(vim.uv.fs_chmod, other_path, 493)
end
local old_cwd = vim.fn.getcwd()
if copied_other then
  vim.cmd("cd " .. vim.fn.fnameescape(other_dir))
  local resolved = config.resolve_cmd("./" .. probe_name, probe_dir)
  local function norm(p)
    if not p then
      return ""
    end
    local real = (vim.uv and vim.uv.fs_realpath(p)) or p
    return vim.fn.fnamemodify(real, ":p"):gsub("\\", "/")
  end
  ok(norm(resolved) == norm(probe_path), "resolve_cmd prefers the job cwd over Neovim's cwd")
  vim.cmd("cd " .. vim.fn.fnameescape(old_cwd))
end
vim.fn.delete(other_dir, "rf")
vim.fn.delete(probe_dir, "rf")

if is_win then
  local shim_dir = vim.fn.tempname()
  local vs_shim = shim_dir .. "/copilot-shim"
  vim.fn.mkdir(vs_shim, "p")
  vim.fn.writefile({ "#!/bin/sh" }, shim_dir .. "/only_posix_ab_shim")
  vim.fn.writefile({ "@echo off" }, shim_dir .. "/fake_ab_cli.cmd")
  vim.fn.writefile({ "#!/bin/sh" }, shim_dir .. "/fake_ab_cli")
  vim.fn.writefile({ "MZ" }, vs_shim .. "/copilot.exe")
  local orig_path_ab = vim.env.PATH
  vim.env.PATH = shim_dir .. ";" .. vs_shim .. ";" .. (orig_path_ab or "")
  local r_shim = config.resolve_cmd("only_posix_ab_shim")
  local r_cmd = config.resolve_cmd("fake_ab_cli")
  local r_cop = config.resolve_cmd("copilot")
  vim.env.PATH = orig_path_ab
  vim.fn.delete(shim_dir, "rf")
  ok(r_shim == nil, "Windows resolve_cmd skips extensionless POSIX shims")
  ok(r_cmd ~= nil and r_cmd:lower():match("%.cmd$") ~= nil, "Windows resolve_cmd prefers .cmd over extensionless shim")
  ok(r_cop == nil or r_cop:gsub("\\", "/"):lower():find("copilot%-shim/", 1, false) == nil,
    "Windows resolve_cmd skips VS Code copilot-shim/copilot.exe")
end

-- 14) restart 沿用创建 Buffer 时的 cwd，:cd 之后不换目录
local cwd_a = vim.fn.tempname() .. "-A"
local cwd_b = vim.fn.tempname() .. "-B"
vim.fn.mkdir(cwd_a, "p")
vim.fn.mkdir(cwd_b, "p")
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  close_on_exit = false,
  auto_insert = false,
})
vim.cmd("cd " .. vim.fn.fnameescape(cwd_a))
local cwd_buf = ab.open("long")
local cwd_started = cwd_buf and vim.b[cwd_buf].agent_buffer.cwd
vim.cmd("cd " .. vim.fn.fnameescape(cwd_b))
local cwd_restarted = ab.restart()
ok(cwd_restarted ~= nil, "restart works after :cd")
ok(cwd_restarted and vim.b[cwd_restarted].agent_buffer.cwd == cwd_started,
  "restart keeps the cwd used when the old buffer was created")
if cwd_restarted then
  vim.api.nvim_set_current_buf(cwd_restarted)
  ab.kill()
  vim.wait(2000, function()
    local meta = vim.b[cwd_restarted] and vim.b[cwd_restarted].agent_buffer
    return meta and meta.status == "exited"
  end, 50)
end
vim.cmd("cd " .. vim.fn.fnameescape(old_cwd))
vim.fn.delete(cwd_a, "rf")
vim.fn.delete(cwd_b, "rf")

-- 14) notify_on_exit：默认 "hidden" —— Agent 在后台（没有窗口显示）退出时才通知
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = false,
  notify_on_exit = "hidden",
  auto_insert = false,
})
local notices = {}
local orig_notify3 = vim.notify
vim.notify = function(msg, level)
  notices[#notices + 1] = { msg = msg, level = level }
end

local hidden_buf = ab.open("fail")
vim.cmd("enew") -- 挪开窗口：模拟「Agent 丢在后台跑」
vim.wait(3000, function() return #notices > 0 end, 50)
ok(
  #notices == 1
    and notices[1].msg:find("fail", 1, true) ~= nil
    and notices[1].msg:find("code 3", 1, true) ~= nil,
  "notify_on_exit='hidden' reports a background exit with the profile and exit code"
)
ok(notices[1] and notices[1].level == vim.log.levels.WARN,
  "a non-zero exit notifies at WARN level")

local shown_buf = ab.open("fail") -- 新开一个，并且留在窗口里
vim.wait(3000, function()
  local meta = vim.api.nvim_buf_is_valid(shown_buf) and vim.b[shown_buf].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(#notices == 1, "a buffer that is on screen does not notify")

ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = false,
  notify_on_exit = "always",
  auto_insert = false,
})
local shown_buf2 = ab.open("fail")
vim.wait(3000, function()
  local meta = vim.api.nvim_buf_is_valid(shown_buf2) and vim.b[shown_buf2].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(#notices == 2, "notify_on_exit='always' also notifies while the buffer is on screen")
vim.notify = orig_notify3

-- 15) 公开状态 API（ab.status）、自定义 profile 配置元数据 API（ab.config_files）以及默认 setup 下 health 零配置字段告警
ab.setup({
  profiles = {
    claude = {
      config_files = {
        { label = "Claude settings", scope = "global", path = "~/.claude/settings.json" },
        { label = "Project CLAUDE.md", scope = "project", path = "{root}/CLAUDE.md" },
      },
    },
  },
})
local st_snap = ab.status(shown_buf2)
ok(type(st_snap) == "table" and st_snap.profile == "fail" and st_snap.status == "exited" and st_snap.running == false and type(st_snap.focused_at) == "number",
  "ab.status() returns public snapshot (including focused_at) for an agent buffer")
ok(ab.status(vim.api.nvim_create_buf(false, true)) == nil,
  "ab.status() returns nil for a non-agent buffer")
local cfs = ab.config_files()
ok(type(cfs) == "table" and #cfs == 2, "ab.config_files() exposes configured profile config descriptors")
local claude_cfs = ab.config_files("claude")
ok(type(claude_cfs) == "table" and #claude_cfs == 2, "ab.config_files('claude') filters by profile")
ab.setup()
local claude_prof = ab.profile("claude")
ok(type(claude_prof) == "table" and claude_prof.name == "claude" and type(claude_prof.cmd) == "table" and claude_prof.cmd[1] == "claude",
  "ab.profile('claude') returns public profile descriptor")
claude_prof.cmd[1] = "mutated"
ok(ab.profile("claude").cmd[1] == "claude", "ab.profile() returns an isolated copy (caller mutation cannot corrupt config)")
ok(ab.profile("nonexistent_profile_xyz") == nil, "ab.profile() returns nil for unknown profile")
ok(type(config.PROFILE_FIELDS) == "table" and config.PROFILE_FIELDS.cmd == true and type(config.SCROLL_KINDS) == "table",
  "config exports PROFILE_FIELDS and SCROLL_KINDS as single schema source")

local orig_health = vim.health
local stock_warns = {}
local stock_infos = {}
vim.health = {
  start = function() end,
  ok = function() end,
  info = function(msg)
    stock_infos[#stock_infos + 1] = tostring(msg)
  end,
  error = function() end,
  warn = function(msg)
    stock_warns[#stock_warns + 1] = tostring(msg)
  end,
}
require("agent-buffer.health").check()
vim.health = orig_health
local schema_warns = {}
for _, w in ipairs(stock_warns) do
  if w:find("unknown field", 1, true) or w:find("invalid scroll_send", 1, true) or w:find("invalid config_files", 1, true) then
    schema_warns[#schema_warns + 1] = w
  end
end
ok(#schema_warns == 0, "stock ab.setup() produces zero profile schema warnings in :checkhealth agent-buffer (got: " .. table.concat(schema_warns, "; ") .. ")")
local info_joined = table.concat(stock_infos, "\n")
ok(
  info_joined:find("AgentBufferSendEsc", 1, true) ~= nil,
  ":checkhealth agent-buffer documents dialog heuristic override and <Plug>(AgentBufferSendEsc) fallback"
)

-- 16) 默认 profile 优先选本机可运行的 profile，不可运行报错时提示本机可用列表
ab.setup({
  profiles = {
    claude = { cmd = { "nonexistent_claude_bin_xyz_999" } },
    codex = { cmd = long_cmd },
    agy = false,
    copilot = false,
    opencode = false,
    pi = false,
  },
})
ok(config.options.default_profile == "codex",
  "default_profile selects runnable profile ('codex') when claude is not runnable (got: " .. tostring(config.options.default_profile) .. ")")
local unrunnable_notes = {}
local orig_notify_feat = vim.notify
vim.notify = function(msg)
  unrunnable_notes[#unrunnable_notes + 1] = tostring(msg)
end
local bad_open = ab.open("claude")
vim.notify = orig_notify_feat
ok(bad_open == nil, "opening unrunnable profile returns nil")
local bad_msg = table.concat(unrunnable_notes, "\n")
ok(bad_msg:find("available: codex", 1, true) ~= nil,
  "unrunnable profile error suggests available runnable profiles (got: " .. bad_msg .. ")")

-- 17) 纯函数 is_ready 与统一 pattern 校验（拒绝空串 "" 防止 <Esc> 锁死），以及 :AgentBufferSend! 空文本按 Enter
local screen = require("agent-buffer.screen")
ok(screen.is_valid_pattern("") == false, "screen.is_valid_pattern rejects empty string ''")
ok(screen.is_valid_pattern("[oops") == false, "screen.is_valid_pattern rejects malformed Lua pattern")
ok(screen.is_valid_pattern("ready>") == true, "screen.is_valid_pattern accepts valid pattern")
ok(screen.is_ready("booting logs...\nstill loading", "ready>") == false,
  "is_ready returns false when ready_pattern is set and unrelated output appears (no Lua and/or bypass)")
ok(screen.is_ready("booting...\nready> ", "ready>") == true,
  "is_ready returns true once ready_pattern matches tail")
ok(screen.is_ready("   \n\t ", nil) == false, "is_ready without pattern waits for non-whitespace")
ok(screen.is_ready("any output", nil) == true, "is_ready without pattern accepts non-whitespace")

-- :AgentBufferSend! 空文本与 send_command(text, { submit = true }) 均按 Enter 提交
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  close_on_exit = false,
  auto_insert = false,
})
local sc_buf = ab.open("long")
local sc_sent = {}
local orig_chansend_f = vim.fn.chansend
vim.fn.chansend = function(job, data)
  sc_sent[#sc_sent + 1] = data
  return #data
end
local ok_empty_bang = ab.send_command("", { bang = true })
local ok_opts_submit = ab.send_command("ping", { submit = true })
vim.wait(400, function() return #sc_sent >= 3 end, 10)
vim.fn.chansend = orig_chansend_f
ok(ok_empty_bang == true and sc_sent[1] == "\r", ":AgentBufferSend! with empty text submits Enter")
ok(ok_opts_submit == true and sc_sent[2] == "ping" and sc_sent[3] == "\r", "send_command honors { submit = true } Lua option")
if sc_buf and vim.api.nvim_buf_is_valid(sc_buf) then
  vim.api.nvim_set_current_buf(sc_buf)
  ab.kill()
  vim.wait(2000, function()
    local meta = vim.b[sc_buf] and vim.b[sc_buf].agent_buffer
    return meta and meta.status == "exited"
  end, 50)
end

-- 18) fresh 会话隔离、通用 set_env/get_env、spawn(..., { win })、set_default_profile 与 AgentBufferClosed
local cap_jobs = {}
local orig_js = vim.fn.jobstart
vim.fn.jobstart = function(cmd, jopts)
  cap_jobs[#cap_jobs + 1] = { cmd = vim.deepcopy(cmd), opts = vim.deepcopy(jopts) }
  return 500 + #cap_jobs
end
ab.setup({
  profiles = {
    res = { cmd = { "nvim", "resume", "sess-99", "-r", "short-id", "--continue", "--resume", "abc", "-c", "model=high", "--last" } },
    pos_arg = { cmd = { "nvim", "--flag", "resume" } },
    plain = { cmd = { "nvim", "--version" } },
  },
  default_profile = "plain",
})
local rf = ab.resume_flags("res")
ok(type(rf) == "table" and #rf == 5
  and vim.tbl_contains(rf, "resume") and vim.tbl_contains(rf, "-r")
  and vim.tbl_contains(rf, "--continue") and vim.tbl_contains(rf, "--resume")
  and vim.tbl_contains(rf, "--last") and not vim.tbl_contains(rf, "-c"),
  "ab.resume_flags matches fresh=true stripping semantics and ignores -c k=v")
ok(#ab.resume_flags("pos_arg") == 0, "ab.resume_flags does not misclassify positional 'resume' after arg 2")
ok(#ab.resume_flags("plain") == 0 and #ab.resume_flags("unknown_prof_xyz") == 0, "ab.resume_flags returns empty list for plain or unknown profiles")
ok(ab.set_default_profile("res") == true, "set_default_profile updates existing profile")
ok(ab.set_default_profile("no_such_profile") == false, "set_default_profile rejects unknown profile")
ab.set_env({ KEEP_ME = "1", DROP_ME = "old" })
ab.set_env({ ADDED = "2", DROP_ME = vim.NIL }, { merge = true })
local env_copy = ab.get_env()
ok(env_copy.KEEP_ME == "1" and env_copy.ADDED == "2" and env_copy.DROP_ME == nil,
  "set_env({ merge = true }) preserves existing keys and removes vim.NIL keys")
env_copy.KEEP_ME = "mutated"
ok(ab.get_env().KEEP_ME == "1", "get_env returns an isolated copy")

vim.cmd("vsplit")
local target_w = vim.api.nvim_get_current_win()
local wins_before_mount = #vim.api.nvim_list_wins()
local f1 = ab.spawn("res", { fresh = true, visible = true, win = target_w, env = { ROLE_TAG = "a" } })
local f2 = ab.spawn("res", { fresh = true, visible = false, env = { ROLE_TAG = "b" } })
vim.fn.jobstart = orig_js

ok(#vim.api.nvim_list_wins() == wins_before_mount and vim.api.nvim_win_get_buf(target_w) == f1,
  "spawn({ visible = true, win = target_w }) mounts in target window without opening an extra split")
local fcmd = table.concat(cap_jobs[1].cmd, " ")
ok(fcmd:find("resume", 1, true) == nil and fcmd:find("sess-99", 1, true) == nil
  and fcmd:find("-r", 1, true) == nil and fcmd:find("short-id", 1, true) == nil
  and fcmd:find("--continue", 1, true) == nil and fcmd:find("abc", 1, true) == nil
  and fcmd:find("--last", 1, true) == nil and fcmd:find("-c model=high", 1, true) ~= nil,
  "fresh=true strips resume/<id>/-r/<id>/--continue/--resume/--last while preserving -c k=v")
local e1, e2 = cap_jobs[1].opts.env, cap_jobs[2].opts.env
ok(e1.KEEP_ME == "1" and e1.ROLE_TAG == "a" and e1.AGENT_BUFFER_FRESH == "1" and e1.AGENT_BUFFER_PROFILE == "res",
  "spawn merges global set_env, per-spawn env, AGENT_BUFFER_PROFILE, and AGENT_BUFFER_FRESH")
ok(type(e1.AGENT_BUFFER_SESSION_ID) == "string" and e1.AGENT_BUFFER_SESSION_ID ~= e2.AGENT_BUFFER_SESSION_ID,
  "distinct AGENT_BUFFER_SESSION_ID per spawned session")
local st1 = ab.status(f1)
ok(st1 and st1.fresh == true and st1.session_id == e1.AGENT_BUFFER_SESSION_ID,
  "status() exposes session_id and fresh")
local list_hit = nil
for _, item in ipairs(ab.list()) do
  if item.bufnr == f1 then list_hit = item end
end
ok(list_hit and list_hit.fresh == true and list_hit.session_id == e1.AGENT_BUFFER_SESSION_ID,
  "list() matches status() session_id and fresh fields")
ab.set_env(nil)
pcall(vim.api.nvim_buf_delete, f1, { force = true })
pcall(vim.api.nvim_buf_delete, f2, { force = true })

-- auto_approve=true appends profile.auto_approve_args without mutating profile.cmd or duplicating flags
local aa_jobs = {}
local orig_js_aa = vim.fn.jobstart
vim.fn.jobstart = function(cmd, jopts)
  aa_jobs[#aa_jobs + 1] = { cmd = vim.deepcopy(cmd), opts = vim.deepcopy(jopts) }
  return 600 + #aa_jobs
end
ab.setup({
  profiles = {
    aa_pair = { cmd = { "nvim", "--version" }, auto_approve_args = { "-a", "never", "-s", "workspace-write" } },
    aa_dup = { cmd = { "nvim", "-a", "on-request" }, auto_approve_args = { "-a", "never", "-s", "workspace-write" } },
    aa_off = { cmd = { "nvim", "--version" }, auto_approve_args = false },
  },
  default_profile = "aa_pair",
})
local b_aa1 = ab.spawn("aa_pair", { auto_approve = true, visible = false })
local b_aa2 = ab.spawn("aa_dup", { auto_approve = true, visible = false })
local b_aa3 = ab.spawn("aa_off", { auto_approve = true, visible = false })
local b_aa4 = ab.spawn("aa_pair", { auto_approve = false, visible = false })
vim.fn.jobstart = orig_js_aa

local c_aa1 = table.concat(aa_jobs[1].cmd, " ")
local c_aa2 = table.concat(aa_jobs[2].cmd, " ")
local c_aa3 = table.concat(aa_jobs[3].cmd, " ")
local c_aa4 = table.concat(aa_jobs[4].cmd, " ")
ok(c_aa1:find("-a never -s workspace-write", 1, true) ~= nil, "auto_approve=true appends profile.auto_approve_args")
ok(ab.status(b_aa1) and ab.status(b_aa1).auto_approve == true and aa_jobs[1].opts.env.AGENT_BUFFER_AUTO_APPROVE == "1",
  "status().auto_approve and AGENT_BUFFER_AUTO_APPROVE reflect active auto_approve")
ok(#ab.profile("aa_pair").cmd == 2, "auto_approve=true does not mutate stored profile.cmd")
ok(c_aa2:find("-a on-request", 1, true) ~= nil and c_aa2:find("-a never", 1, true) == nil and c_aa2:find("-s workspace-write", 1, true) ~= nil,
  "auto_approve skips flags already present in profile.cmd while appending missing ones")
ok(c_aa3:find("-a", 1, true) == nil and ab.status(b_aa3) and ab.status(b_aa3).auto_approve == false,
  "auto_approve_args = false opts out cleanly")
ok(c_aa4:find("-a never", 1, true) == nil and ab.status(b_aa4) and ab.status(b_aa4).auto_approve == false,
  "auto_approve=false leaves command unmodified")

-- restart preserves auto_approve on restarted buffer
vim.fn.jobstart = function(cmd, jopts)
  aa_jobs[#aa_jobs + 1] = { cmd = vim.deepcopy(cmd), opts = vim.deepcopy(jopts) }
  return 650 + #aa_jobs
end
vim.api.nvim_set_current_buf(b_aa1)
local b_aa_restarted = ab.restart({ kill_old = false })
vim.fn.jobstart = orig_js_aa
local c_aa_re = aa_jobs[#aa_jobs] and table.concat(aa_jobs[#aa_jobs].cmd, " ") or ""
ok(
  b_aa_restarted ~= nil
    and c_aa_re:find("-a never -s workspace-write", 1, true) ~= nil
    and ab.status(b_aa_restarted) ~= nil
    and ab.status(b_aa_restarted).auto_approve == true,
  "ab.restart preserves auto_approve across restarts"
)
if b_aa_restarted and vim.api.nvim_buf_is_valid(b_aa_restarted) then
  pcall(vim.api.nvim_buf_delete, b_aa_restarted, { force = true })
end
for _, bb in ipairs({ b_aa1, b_aa2, b_aa3, b_aa4 }) do
  pcall(vim.api.nvim_buf_delete, bb, { force = true })
end

-- ab.send(..., { wait_ready = true }) sends immediately once ready and queues while cold-booting
ab.setup({
  profiles = { wr = { cmd = long_cmd, ready_pattern = "WR_READY>" } },
  default_profile = "wr",
  close_on_exit = false,
  auto_insert = false,
  ready_delay_ms = 50,
  ready_quiet_ms = 60,
  ready_timeout_ms = 300,
})
local wr_buf = ab.spawn("wr", { visible = false })
local wr_chunks = {}
local orig_cs_wr = vim.fn.chansend
vim.fn.chansend = function(_, data)
  wr_chunks[#wr_chunks + 1] = data
  return #data
end
local ok_wr = ab.send("delayed hello", { bufnr = wr_buf, submit = false, wait_ready = true })
ok(ok_wr == true and #wr_chunks == 0, "send({ wait_ready = true }) queues delivery while cold-booting")
vim.wait(1200, function() return #wr_chunks >= 1 end, 20)
ok(wr_chunks[1] == "delayed hello", "send({ wait_ready = true }) delivers queued payload once ready/settled")
local ok_wr_now = ab.send("immediate hello", { bufnr = wr_buf, submit = false, wait_ready = true })
vim.fn.chansend = orig_cs_wr
ok(ok_wr_now == true and wr_chunks[2] == "immediate hello", "send({ wait_ready = true }) delivers synchronously after ready_timeout_ms")
if wr_buf and vim.api.nvim_buf_is_valid(wr_buf) then
  pcall(vim.api.nvim_buf_delete, wr_buf, { force = true })
end

-- Hidden buffer dialog detection trims trailing PTY blank padding lines
do
  local screen = require("agent-buffer.screen")
  local hbuf = vim.api.nvim_create_buf(false, true)
  local padded = {
    "Do you want to proceed?",
    "1. Yes",
    "2. No",
    "Esc to cancel",
  }
  for _ = 1, 50 do
    padded[#padded + 1] = ""
  end
  vim.api.nvim_buf_set_lines(hbuf, 0, -1, false, padded)
  ok(
    screen.in_dialog(hbuf, { dialog_hint = { "Esc to cancel" } }) == true,
    "screen.in_dialog catches first-screen dialog in hidden buffer padded with 50 trailing blank lines"
  )
  pcall(vim.api.nvim_buf_delete, hbuf, { force = true })
end

-- AgentBufferClosed fires when close_on_exit removes an exited Agent buffer,
-- and closes the Agent window even when the only other window in the tab is a sidebar (e.g. NvimTree).
local closed_ev = nil
local cg = vim.api.nvim_create_augroup("ab_test_closed_ev", { clear = true })
vim.api.nvim_create_autocmd("User", {
  group = cg,
  pattern = "AgentBufferClosed",
  callback = function(ev) closed_ev = ev.data end,
})
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = "always",
  auto_insert = false,
})
vim.cmd("tabnew")
local sb_buf = vim.api.nvim_create_buf(false, true)
vim.bo[sb_buf].buftype = "nofile"
vim.bo[sb_buf].filetype = "NvimTree"
vim.api.nvim_set_current_buf(sb_buf)
local sb_win = vim.api.nvim_get_current_win()
vim.wo[sb_win].winfixwidth = true
local cb_buf = ab.open("fail", { smods = { vertical = true } })
local agent_win_sb = vim.api.nvim_get_current_win()
ok(#vim.api.nvim_tabpage_list_wins(0) == 2 and agent_win_sb ~= sb_win, "Agent opened beside sidebar window")
vim.wait(3000, function() return closed_ev ~= nil end, 50)
pcall(vim.api.nvim_del_augroup_by_id, cg)
ok(closed_ev ~= nil and closed_ev.bufnr == cb_buf and closed_ev.profile == "fail",
  "User AgentBufferClosed fires with bufnr and profile after close_on_exit")
ok(not vim.api.nvim_win_is_valid(agent_win_sb),
  "close_on_exit closes exited Agent window beside sidebar without leaving an empty window")
pcall(vim.cmd, "tabclose!")

-- ab.open({ prompt }) queues initial prompt delivery via send_when_ready
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "NEVER_MATCH_OPEN_PROMPT" } },
  default_profile = "long",
  close_on_exit = false,
  auto_insert = false,
  ready_delay_ms = 50,
  ready_timeout_ms = 200,
})
local orig_send_prompt = ab.send
local queued_prompt = nil
ab.send = function(text, sopts)
  queued_prompt = { text = text, submit = sopts and sopts.submit }
  return true
end
local prompt_buf = ab.open("long", { prompt = "check ready prompt", submit = false })
ok(prompt_buf ~= nil, "ab.open with opts.prompt returns buffer")
vim.wait(1500, function() return queued_prompt ~= nil end, 20)
ab.send = orig_send_prompt
ok(queued_prompt ~= nil and queued_prompt.text == "check ready prompt" and queued_prompt.submit == false,
  "ab.open({ prompt }) delivers initial prompt via ready gate")
if prompt_buf and vim.api.nvim_buf_is_valid(prompt_buf) then
  pcall(vim.api.nvim_buf_delete, prompt_buf, { force = true })
end

-- ab.open/ab.new honor opts.cwd and ab.kill({ bufnr = b }) stops a background buffer from another window
local custom_cwd = vim.fn.tempname()
vim.fn.mkdir(custom_cwd, "p")
ab.setup({
  profiles = { sleeper = { cmd = long_cmd } },
  default_profile = "sleeper",
  close_on_exit = false,
  auto_insert = false,
})
local cwd_buf = ab.open("sleeper", { cwd = custom_cwd })
local cwd_st = ab.status(cwd_buf)
ok(cwd_st and cwd_st.cwd == custom_cwd, "ab.open honors opts.cwd")
vim.cmd("enew")
local killed_bg = ab.kill({ bufnr = cwd_buf })
ok(killed_bg == true, "ab.kill({ bufnr = target }) stops running agent from another buffer")
vim.wait(1500, function()
  local st = ab.status(cwd_buf)
  return st and st.status == "exited"
end, 40)
ok(ab.status(cwd_buf) and ab.status(cwd_buf).status == "exited", "background agent transitioned to exited after ab.kill({ bufnr })")
pcall(vim.api.nvim_buf_delete, cwd_buf, { force = true })
vim.fn.delete(custom_cwd, "rf")

-- ab.status() and ab.list() expose busy and in_dialog on running buffers
ab.setup({
  profiles = { dlg_prof = { cmd = long_cmd, dialog_hint = "Esc to cancel" } },
  default_profile = "dlg_prof",
  close_on_exit = false,
  auto_insert = false,
})
local dlg_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_lines(dlg_buf, 0, -1, false, { "Allow edit?", "1. Yes", "Esc to cancel" })
local now_ts = (vim.uv or vim.loop).now()
state.set(dlg_buf, {
  profile = "dlg_prof",
  job_id = 4242,
  status = "running",
  cwd = vim.fn.getcwd(),
  started_at = now_ts,
  last_output_at = now_ts,
})
local dlg_st = ab.status(dlg_buf)
ok(dlg_st ~= nil and dlg_st.busy == true and dlg_st.in_dialog == true,
  "ab.status() reports busy=true and in_dialog=true when dialog hint matches")
local dlg_list_hit = nil
for _, item in ipairs(ab.list()) do
  if item.bufnr == dlg_buf then
    dlg_list_hit = item
    break
  end
end
ok(dlg_list_hit ~= nil and dlg_list_hit.busy == true and dlg_list_hit.in_dialog == true,
  "ab.list() reports busy and in_dialog for running buffers")
vim.api.nvim_buf_set_lines(dlg_buf, 0, -1, false, { "All done." })
ok(ab.status(dlg_buf).in_dialog == false, "ab.status().in_dialog clears once dialog lines disappear")
state.clear(dlg_buf)
pcall(vim.api.nvim_buf_delete, dlg_buf, { force = true })

-- Built-in Normal-mode WinBar cue (`normal_hint = true` by default): works zero-config and never overwrites external winbars
do
  local win_mod = require("agent-buffer.window")
  ab.setup({
    profiles = { hint_prof = { cmd = long_cmd } },
    default_profile = "hint_prof",
    close_on_exit = false,
    auto_insert = false,
  })
  vim.cmd("tabnew")
  local saved_go_wb = vim.go.winbar
  vim.go.winbar = ""
  local hwin = vim.api.nvim_get_current_win()
  local hbuf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_win_set_buf(hwin, hbuf)
  state.set(hbuf, { profile = "hint_prof", job_id = 9191, status = "running", cwd = vim.fn.getcwd() })

  win_mod.sync_normal_hint(hwin, { force = true })
  ok(vim.wo[hwin].winbar:find("agent-buffer.window", 1, true) ~= nil,
    "built-in normal_hint installs %! WinBar expression when no external winbar is active")
  local rendered_normal = win_mod.render_winbar(hwin)
  ok(rendered_normal:find("AgentBufferNormalBar", 1, true) ~= nil and rendered_normal:find("NORMAL", 1, true) ~= nil,
    "built-in render_winbar shows AgentBufferNormalBar cue on focused Agent terminal in Normal mode")

  -- Switching focus to another window calms the WinBar back to AgentBufferWinBar without resizing PTY
  vim.cmd("vsplit")
  vim.cmd("enew")
  local rendered_unfocused = win_mod.render_winbar(hwin)
  ok(rendered_unfocused:find("AgentBufferWinBar", 1, true) ~= nil and rendered_unfocused:find("NORMAL", 1, true) == nil,
    "built-in render_winbar calms to AgentBufferWinBar when Agent window loses focus")

  -- Opt-out (`normal_hint = false`) suppresses built-in Normal cue and removes owned winbar
  vim.api.nvim_set_current_win(hwin)
  ab.setup({
    profiles = { hint_prof = { cmd = long_cmd } },
    default_profile = "hint_prof",
    close_on_exit = false,
    auto_insert = false,
    normal_hint = false,
  })
  ok(win_mod.render_winbar(hwin) == "", "normal_hint = false suppresses built-in Normal WinBar output")
  win_mod.sync_normal_hint(hwin, { force = true })
  ok(vim.wo[hwin].winbar == "", "normal_hint = false detaches owned WinBar expression")

  -- External/user winbar (e.g. dropbar / lualine) is NEVER overwritten or cleared
  ab.setup({
    profiles = { hint_prof = { cmd = long_cmd } },
    default_profile = "hint_prof",
    close_on_exit = false,
    auto_insert = false,
    normal_hint = true,
  })
  vim.api.nvim_set_option_value("winbar", "EXTERNAL_WB", { scope = "local", win = hwin })
  win_mod.sync_normal_hint(hwin, { force = true })
  ok(vim.wo[hwin].winbar == "EXTERNAL_WB", "normal_hint never overwrites an existing external winbar")

  -- Detaches owned AB_WINBAR when a global winbar is enabled lazily after window open
  vim.api.nvim_set_option_value("winbar", "", { scope = "local", win = hwin })
  vim.go.winbar = ""
  win_mod.sync_normal_hint(hwin, { force = true })
  ok(vim.wo[hwin].winbar:find("agent%-buffer%.window") ~= nil, "normal_hint attaches before lazy global winbar")
  vim.go.winbar = "LAZY_GLOBAL_WB"
  win_mod.sync_normal_hint(hwin, { force = true })
  ok(vim.wo[hwin].winbar == "LAZY_GLOBAL_WB", "normal_hint yields when global winbar is enabled lazily")

  -- Non-zero exit code renders ✗ instead of ✓ in built-in WinBar
  state.set(hbuf, { profile = "hint_prof", status = "exited", exit_code = 1 })
  local failed_wb = win_mod.render_winbar(hwin)
  ok(failed_wb:find("✗", 1, true) ~= nil, "built-in WinBar distinguishes non-zero exit with ✗")

  vim.go.winbar = saved_go_wb
  state.clear(hbuf)
  pcall(vim.cmd, "tabclose!")
  pcall(vim.api.nvim_buf_delete, hbuf, { force = true })

  -- health.check warns on non-boolean normal_hint
  local orig_health = vim.health
  local warns = {}
  vim.health = {
    start = function() end,
    ok = function() end,
    info = function() end,
    error = function() end,
    warn = function(m) warns[#warns + 1] = tostring(m) end,
  }
  ab.setup({
    profiles = { hint_prof = { cmd = long_cmd } },
    default_profile = "hint_prof",
    normal_hint = "always",
  })
  require("agent-buffer.health").check()
  vim.health = orig_health
  local found_nh_warn = false
  for _, w in ipairs(warns) do
    if w:find("normal_hint", 1, true) then
      found_nh_warn = true
      break
    end
  end
  ok(found_nh_warn, "health.check warns when normal_hint is not a boolean")
  ab.setup({
    profiles = { hint_prof = { cmd = long_cmd } },
    default_profile = "hint_prof",
    normal_hint = true,
  })
end

-- Unlisted background spawns (`visible = false`) are isolated from interactive ab.open / send_command,
-- while remaining reachable via inter-agent RPC (ab.tell)
do
  ab.setup({
    profiles = { bg_iso = { cmd = long_cmd } },
    default_profile = "bg_iso",
    close_on_exit = false,
    auto_insert = false,
  })
  local bg_buf = ab.spawn("bg_iso", { visible = false })
  ok(bg_buf ~= nil and vim.bo[bg_buf].buflisted == false, "spawn({ visible = false }) creates unlisted background buffer")
  vim.cmd("enew")
  local orig_notify_iso = vim.notify
  vim.notify = function() end
  local send_to_bg = ab.send_command("should not hit background daemon", {})
  vim.notify = orig_notify_iso
  ok(send_to_bg == false, ":AgentBufferSend does not target unlisted background daemon when no listed Agent exists")
  local fg_buf = ab.open("bg_iso")
  ok(fg_buf ~= nil and fg_buf ~= bg_buf and vim.bo[fg_buf].buflisted == true,
    "ab.open creates a fresh listed foreground buffer instead of hijacking an unlisted background spawn")
  if fg_buf and vim.api.nvim_buf_is_valid(fg_buf) then
    ab.kill({ bufnr = fg_buf })
    pcall(vim.api.nvim_buf_delete, fg_buf, { force = true })
  end
  local orig_cs_iso = vim.fn.chansend
  local rpc_sent = nil
  vim.fn.chansend = function(_, data)
    rpc_sent = data
    return #data
  end
  local ok_tell = ab.tell("bg_iso", "rpc ping", { submit = false })
  vim.fn.chansend = orig_cs_iso
  ok(ok_tell == true and rpc_sent == "rpc ping", "inter-agent RPC ab.tell still resolves unlisted background buffer")
  if bg_buf and vim.api.nvim_buf_is_valid(bg_buf) then
    ab.kill({ bufnr = bg_buf })
    pcall(vim.api.nvim_buf_delete, bg_buf, { force = true })
  end
end

if #failures == 0 then
  print(("features: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("features: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
