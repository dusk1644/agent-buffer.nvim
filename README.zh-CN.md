# agent-buffer.nvim

[English](./README.md)

<div align="center">
  <img src="https://github.com/user-attachments/assets/aaabe341-4bc2-4f3a-b12e-5a90cdbe5a88" alt="agent-buffer.nvim 效果图" width="800" />
  <br />
</div>

<div align="center">
  <img src="https://img.shields.io/badge/Neovim-0.13%2B-57A143?logo=neovim&logoColor=white" alt="Neovim" />
  <img src="https://img.shields.io/badge/Lua-%E2%9C%93-2C2D72?logo=lua&logoColor=white" alt="Lua" />
  <img src="https://img.shields.io/badge/Windows-11-0078D4?logo=windows&logoColor=white" alt="Windows" />
  <img src="https://img.shields.io/badge/macOS-%E2%9C%93-000000?logo=apple&logoColor=white" alt="macOS" />
  <img src="https://img.shields.io/badge/Linux-%E2%9C%93-FCC624?logo=linux&logoColor=black" alt="Linux" />
  <img src="https://img.shields.io/badge/deps-0-4EAA25" alt="零外部依赖" />
  <img src="https://img.shields.io/badge/license-MIT-3DA639?logo=opensourceinitiative&logoColor=white" alt="MIT" />
</div>

一个轻量的 Neovim 插件：**Agent 就是运行在 Neovim Buffer 里的一个终端进程。**

不绑定任何具体 Agent，不做聊天界面或 Agent 管理器。Buffer、Window、Tab 交给 Neovim 原生机制。
Agent 之间还能通过 Neovim 互发消息、群发、读输出、发按键、等它，甚至互相启动——不需要额外进程，也不需要 MCP。

> **想一步到位体验完整的 AI-Native Neovim？**
> 如果你喜欢自己亲手搭建 Neovim 配置，单装 `agent-buffer.nvim` 就够了——零依赖、纯粹稳定的 Agent Runtime。
> 如果你喜欢 `agent-buffer.nvim` 的理念，又想开箱体验一整套轻量、克制的 AI-Native 开发环境（多 Agent 工作流、左右分栏 Diff Review、测试/调试闭环与 AI 自配置），欢迎直接体验脱胎于 `agent-buffer.nvim` 的发行版 **[aVim](https://github.com/avim-dev/aVim)**。

## 功能

- **任意 CLI Agent 即普通终端 Buffer** — Buffer、Window、Tab 100% 归 Neovim（`:ls`、`:split`、`:tab`、
  `:bdelete!`），不做聊天界面，也不做 Agent 管理器
- **内置 6 个常用 profile，开箱即用** — `pi`、`claude`、`opencode`、`codex`、`copilot`、`agy`；命令按 OS 自动
  适配（Windows 用 `.cmd`/`.exe`），支持自定义 profile 与 `env` / `cwd`，会话恢复用 CLI 自己的参数
- **编辑器 → Agent 发送** — `:AgentBufferSend[!]`、发送当前行或 Visual 选区，`open_current_file()` 一键
  打开 Agent 并把当前文件路径作为上下文发给它
- **Agent 生命周期** — `:AgentBuffer`、`:AgentBufferNew`、`:AgentBufferRestart`（先确认新命令可运行再停旧
  进程）、`:AgentBufferKill`，以及可选的退出自动关闭与退出通知
- **Agent 之间通信** — 每个 Agent 都自带一个极小客户端：`tell` 兄弟 Agent、`read` 它的输出、发一个
  `key`、`wait` 等它、用 `tell --all` 群发，或在 Agent 里 `spawn` 另一个 Agent。Neovim 就是枢纽，
  不需要额外进程、MCP 或配置；详见 [与其他 Agent 通信](#与其他-agent-通信)
- **滚动转发** — Normal 模式下滚轮和 `j`/`k` 转发给 Agent，滚它自己的历史，而不是滚一份过时的终端快照
- **智能 `<Esc>`** — 一键离开 Terminal Mode；Agent 正在显示弹窗、且 profile 声明了弹窗提示 / pattern /
  input_marker 时，`<Esc>` 改为发给 Agent 关闭弹窗
- **原生文件刷新** — Agent 改动的文件通过 Neovim 0.13 由 filewatcher 驱动的 `autoread` 自动重载；未保存
  的修改不会被覆盖
- **零依赖、无全局 keymap** — 公开 Lua API、`<Plug>` 映射以及 `:checkhealth agent-buffer`

## 演示视频

同一段演示，两个平台任选：[YouTube](https://www.youtube.com/watch?v=jbRW2yf5rEk) ·
[Bilibili](https://www.bilibili.com/video/BV1hMmRzGEoh/)

## 与其他插件对比

大多数 AI 插件会在你和 Agent 之间加一层：聊天界面、prompt 库、diff 审阅、Copilot 补全建议。
这个插件反过来——Agent 就是一个普通终端 Buffer，Buffer / Window / Tab 全归 Neovim。
这是明确的取舍，不是「它们更差」：想要 diff、prompt 或 Next Edit Suggestions，用下面这些。

| | **agent-buffer.nvim** | [sidekick.nvim](https://github.com/folke/sidekick.nvim) | [claudecode.nvim](https://github.com/coder/claudecode.nvim) | [claude-code.nvim](https://github.com/greggh/claude-code.nvim) |
|---|---|---|---|---|
| 定位 | 任意 CLI Agent 即终端 Buffer，并内置 Agent ↔ Agent 通信 | Copilot NES + AI CLI 封装 | Claude Code 的 IDE 协议 | Claude Code 窗口 |
| 支持的 Agent | 任意 | 内置约 11 个 | 仅 Claude Code | 仅 Claude Code |
| 依赖 | 零 | copilot LSP；可选 snacks.nvim、tmux/zellij、lsof | snacks.nvim（可选，增强终端） | plenary.nvim |
| Agent ↔ Agent 通信 | 内置：任意 Agent 都能通过 Neovim 给另一个 Agent 发消息（不需要 MCP，也没有额外进程） | – | – | – |
| Neovim ↔ Agent 的连接 | 普通终端 Buffer | 插件托管的终端窗口 | WebSocket MCP（与 VS Code 扩展同一协议） | 插件托管的终端窗口 |
| Buffer/Window/Tab 归属 | Neovim（`:ls`、`:bdelete!`、`:split`、`:tab`） | 插件 | 插件（split + diff 窗口） | 插件（split/float） |
| 键位 | 无全局 keymap；`<Plug>` + 少量 buffer-local 默认 | README 给推荐键位 | diff 不设键位，README 给片段 | 内置开关与窗口键位 |
| Windows | 一等公民（`.cmd`、E903） | 文档未涉及 | 仅 WSL | 文档未涉及 |
| Neovim | 0.13+ | 0.11.2+ | 0.8+ | 0.7+ |

四个插件可以同时安装，本插件不与它们冲突。

## 要求

- Neovim **0.13+**（文件刷新依赖其由 filewatcher 驱动的 `autoread`）
- 零外部依赖（仅 Neovim 内置 API）

## 版本

发布号形如 `0.<n>.<补丁>`，其中 `<n>` 跟随插件要求的 Neovim 代：

| 系列 | 目标 | 分支 | 状态 |
|---|---|---|---|
| `0.13.x` | Neovim 0.13+（原生 `autoread`） | `main` | 主线 |
| `0.12.x` | Neovim 0.11 / 0.12（`checktime` 刷新） | `pre-0.13` | 维护：只收 bug 修复 |

提高最低 Neovim 版本属于破坏性变更，会开一个新系列、落到新分支上；`main` 永远跟最新系列，旧系列只出
补丁版（`0.12.1`、`0.12.2`…），不再加新功能。用 lazy.nvim 钉版本可用 `tag = "v0.12.0"`（或
`branch = "pre-0.13"`）。

**从 0.13 之前的版本升级**：`refresh_debounce_ms` / `refresh_flush_grace_ms` 已删除，配过的请删掉
（留着会被 `:checkhealth agent-buffer` 提示）。Neovim 0.12 及以下插件仍能加载，但文件变更不再自动重载。

## 安装（lazy.nvim）

```lua
{
  "dusk1644/agent-buffer.nvim", -- 或本地目录
  config = function()
    require("agent-buffer").setup({
      default_profile = "claude", -- 可选；不填自动挑（claude 优先）
      auto_insert = true,         -- 打开即进入 Terminal Mode（光标落在 Agent 输入框）
      close_on_exit = true,       -- Agent 正常退出（如 pi 的 /q）后关闭 Buffer 与窗口；"always" 崩溃也关
      notify_on_exit = "hidden",  -- 没有窗口显示该 Agent 时，结束才通知（默认）
      normal_scroll = true,       -- Normal 模式下把滚轮转发给 Agent（滚动其历史）
      ready_timeout_ms = 5000,    -- open_current_file：等首屏最多等这么久，超时仍发送
    })
  end,
}
```

**内置常用 Agent profile，开箱即用**（无需手写）：`pi`、`claude`、`opencode`、`codex`、`copilot`（GitHub Copilot CLI）、`agy`（Google Antigravity CLI）。
命令按 OS 自动适配（Windows 用 `.cmd`/`.exe` 变体避 E903，macOS/Linux 用原命令名）。
默认 profile 不填时优先选 `PATH` 上可运行的 `claude`，其次取第一个可运行的 profile（否则回退到已配置列表）。

想覆盖或追加 profile、加会话恢复，传 `profiles`（与内置**深度合并**，同名覆盖、新增追加）：

```lua
require("agent-buffer").setup({
  profiles = {
    -- 覆盖内置 claude，加会话恢复（-c 恢复最近一次 session，agy 也用 -c；Agent 自身参数，插件不解释）
    claude = { cmd = { "claude", "-c" } },       -- codex 用 { "codex", "resume", "--last" }，copilot 用 { "copilot", "--continue" }
    myagent = { cmd = { "my-agent-cli" } },  -- 追加自定义 Agent
  },
  default_profile = "claude",
})
```

> **光标**：`auto_insert = true` 时打开即进入 Terminal Mode，终端光标由终端自身管理
> （TUI Agent 会把它放在自己的输入框）。Terminal-Normal 模式下按原生命令导航输出。

**值得关注的选项**

| 选项 | 默认 | 含义 |
|---|---|---|
| `close_on_exit` | `false` | `true`/`"success"` 只在正常退出时关；`"always"` 崩溃 / Ctrl-C 也关。`:AgentBufferRestart` / `:AgentBufferKill` 不触发——你主动停的，输出要留着 |
| `notify_on_exit` | `"hidden"` | `"hidden"` 只在没有窗口显示该 Agent 时通知（后台跑完不会没声没息）；`"always"` 你正看着也通知；`false` 从不。通知带 profile、退出码和运行时长。Restart/Kill 与退出 Neovim 保持静默 |
| `ready_delay_ms` / `ready_quiet_ms` / `ready_timeout_ms` | `150` / `350` / `5000` | `open_current_file` / `spawn` 等 Agent 首屏出现并稳定后再发送初始文本；profile 的 `ready_pattern`（字符串或 Lua pattern 列表）可指定精确特征 |
| `submit_delay_ms` | `150` | `submit = true` 时正文 / bracketed paste 与 `\r` 之间的间隔，避免 TUI 粘贴检测吞掉回车（设为 `0` 可恢复单次写入） |
| `normal_hint` | `true` | Agent Buffer 处于 Normal 模式时在本地 WinBar 高亮提示（`NORMAL · i to type`，`AgentBufferNormalBar` 高亮）；检测到外部/用户自定义 `winbar` 时自动让权不覆盖 |
| `normal_scroll_keys` | `true` | `j`/`k` 先原生移动，到 Buffer 边界后把剩余次数转发给 Agent |

不配 `ready_pattern` 时，出现任意非空白输出就算「就绪」。若 Agent 先打 banner 再进 raw mode，粘贴仍可能丢；
冷启动慢的 Agent 建议在 profile 里配 `ready_pattern`（Lua pattern）。

`:checkhealth agent-buffer` 会检查版本、`autoread`、每个 profile 的可执行文件（含 Windows 的 `.cmd` 变体）
以及当前 Agent Buffer 列表。

## 快速开始

```lua
-- 1) 安装 + 一行配置即可（内置 pi/claude/opencode/codex/copilot/agy，开箱即用）
require("agent-buffer").setup({ default_profile = "claude" })
```

```vim
" 2) 打开/跳转 Agent（`:vertical` 会在侧边分屏）
:vertical AgentBuffer claude

" 3) 在普通 Buffer 里选中一行/多行，发送给 Agent
:lua require("agent-buffer").send_line()
:'<,'>lua require("agent-buffer").send_visual()
```

或者绑定按键（推荐）：

```lua
vim.keymap.set("n", "<leader>al", "<Plug>(AgentBufferSendLine)", { remap = true })
vim.keymap.set("x", "<leader>av", "<Plug>(AgentBufferSendVisual)", { remap = true })
vim.keymap.set("n", "<leader>ao", "<Plug>(AgentBufferOpen)", { remap = true })
vim.keymap.set("t", "<Esc><Esc>", "<Plug>(AgentBufferTermNormal)", { remap = true }) -- 可选：离开 Terminal Mode
```

Agent 就是普通 Terminal Buffer：`<C-\><C-n>` 返回 Normal，`:hide`/`:split`/`:tab`/`:bdelete` 按原生行为用。
默认 `<Esc>` 也能回 Normal，详见 [Agent Buffer 里的 `<Esc>`](#agent-buffer-里的-esc)。

## Agent Buffer 里的 `<Esc>`

默认 `map_esc = true`：在 Terminal Mode 按 `<Esc>` 回到 Normal。映射是 **buffer-local**，
只影响 Agent Buffer。之后可用 `<C-w>h/j/k/l` 或 `<C-w>w` 切换窗口；回到 Agent 窗口按 `i`/`a` 重新进入输入框。

**智能 `<Esc>`**：Agent 里的弹窗/菜单（会话选择、设置、模型选择等）也靠 `<Esc>` 关闭。弹窗打开时 Agent 本来
就不能输入，所以内置 profile 识别到弹窗时把 `<Esc>` 发给 Agent，否则照常回 Normal。

<details>
<summary>内置 profile 弹窗识别规则与自定义字段（完整列表见 <code>:help agent-buffer-options</code>）</summary>

| Profile | 如何识别弹窗 |
|---|---|
| `opencode`、`copilot` | 聚焦时终端光标所在行、光标左侧**没有**输入框边框 `┃`，或底部附近出现弹窗提示（`opencode`：`esc to cancel` / `esc to close` / `allow once`；`copilot`：`esc to cancel` / `do you want to`） |
| `claude` | 屏幕底部附近出现 `Esc to close` / `Esc to clear` / `Esc to cancel` / `Do you want to proceed?` |
| `pi` | `/resume` 的搜索行，或底部附近出现 `escape/ctrl+c to cancel` |
| `codex` | 底部附近出现 `esc clear search/close` / `esc back` / `esc to cancel` / `press enter to confirm` |
| `agy` | 底部附近出现 `Keyboard:` / `needs you` / `Clear Search/Exit` / `esc to cancel` / `esc to dismiss` / `esc dismiss` / `esc to close` 等提示 |

自定义 profile 可任选以下判据开启：

```lua
profiles = {
  myagent = {
    cmd = { "my-agent" },
    input_marker = "┃",               -- 光标行、光标左侧没有它 => 弹窗
    dialog_hint = "esc to close",      -- 底部 5 行非空行出现 => 弹窗（不分大小写）
    dialog_pattern = "\n>[^\n]*\n",    -- 可见文本（行间 "\n" 连接）匹配该 Lua pattern => 弹窗
    scroll_send = "arrow",            -- j/k 到 buffer 边界后转发什么（page/arrow/sgr/x10/opencode_line 或 { up = "...", down = "..." }）
    skill_prefix = "/",               -- 原生 Skill 调用前缀（"/"、"$"、"/skill:" 或 false）
    skill_dir = "~/.agents/skills",   -- 该 CLI 读取的主 Skill 目录
    auto_approve_args = { "--auto" }, -- 可选：`auto_approve = true` 启动时追加的原生参数列表（或 false 显式禁用）
    config_files = {                  -- 可选：供 ab.config_files() 暴露的 CLI 配置文件元数据
      { label = "MyAgent config", scope = "global", path = "~/.myagent/config.json" },
    },
  },
}
```

</details>

Lua pattern 在打开 Buffer 时就校验：写错的 `dialog_pattern` / `ready_pattern` 会被丢弃并提示，
而不是每按一次 `<Esc>` 都报错；`:checkhealth agent-buffer` 会把它们列出来（包括拼错的 profile
字段名——那些本来只会安静失效）。

没识别出弹窗时（例如 CLI 升级改了界面），可在 `profiles` 中覆盖弹窗判据或把 `<Plug>(AgentBufferSendEsc)`（Terminal Mode）绑到某个键手动发 `<Esc>`。
设 `map_esc = false` 恢复原生行为（用 `<C-\><C-n>` 或 `<Plug>(AgentBufferTermNormal)` 退出）。

## 命令

| 命令 | 行为 |
|---|---|
| `:AgentBuffer [profile]` | 跳转到该 profile 最近使用且仍存活的 Buffer；没有则新建。支持 `:vertical`/`:tab` 等 modifier |
| `:AgentBufferNew [profile]` | 总是新建一个 Agent Buffer |
| `:AgentBufferSend[!] [text]` | 把 `text` 发给目标 Agent；带 range（`:'<,'>AgentBufferSend`）则发送所选行；`!` 额外按一次回车 |
| `:AgentBufferTell[!] <target> <text>` | 给另一个 Agent 投递消息（`claude`、`bufnr:3`、`claude@3` 或 `#3`），末尾回车提交；`!` 即使目标在弹窗中也投递 |
| `:AgentBufferRestart` | 重启当前 Buffer 的 profile：先停掉旧进程，再新建 Buffer（旧 Buffer 保留可回看） |
| `:AgentBufferKill` | 终止当前 Buffer 的进程 |

`:AgentBuffer` 与 `:AgentBufferNew` 都支持 profile 名补全（内置 + 自定义）。`send` 系列会发给当前
Agent Buffer；在普通 Buffer 中调用时发给**最近聚焦**的那个运行中 Agent（没有记录则回退到最近启动的）。
`:AgentBufferRestart` 会**先**确认该 profile 的命令可运行，再停旧进程——配置坏了也不会让你手上什么都不剩。

`<C-\><C-n>` 离开 Terminal Mode（原生行为）。隐藏/关闭 Window **不会**停止进程（`bufhidden=hide`）。
删除一个**运行中**的 Agent Buffer，Neovim 会报 E89 提示将终止进程，需显式 `:bdelete!` 才会真正终止。

## 与其他 Agent 通信

本插件启动的 Agent 之间可以互相发消息。Neovim 就是中转站：它本身就是 RPC server，每个 Agent 进程启动时
都会拿到几个指回它的环境变量，不需要额外安装任何东西。

客户端可以 `tell` 兄弟 Agent、`read` 它的输出、发一个 `key`、`wait` 等它、用 `tell --all` 群发，或者在
Agent 里 `spawn` 另一个 Agent。

在 Agent 的终端里：

```sh
"$AGENT_BUFFER_CLI" list                         # 谁在这里：claude@3、pi@5……
"$AGENT_BUFFER_CLI" whoami                       # 自己的目标名
"$AGENT_BUFFER_CLI" tell claude@5 "看一下 src/api.lua，只报告可执行的结论"
"$AGENT_BUFFER_CLI" tell bufnr:5 --stdin <<'EOF' # 长消息从 stdin 读
...
EOF
"$AGENT_BUFFER_CLI" read claude@5 --lines 80     # 看目标的最近输出（退出后也能读）
"$AGENT_BUFFER_CLI" key claude@5 esc             # 发一个按键：esc / ctrl-c / ctrl-d / enter / tab / backspace / space / up / down / left / right
"$AGENT_BUFFER_CLI" key claude@5 up-app          # 同一个方向键（up/down/left/right-app）的 SS3 形式
"$AGENT_BUFFER_CLI" tell claude@5 --raw "1"      # 无 [from ...] 前缀原样输入（自动穿透弹窗保护，适合回选交互提示）
"$AGENT_BUFFER_CLI" wait claude@5 --quiet-ms 1500        # 等它不再输出
"$AGENT_BUFFER_CLI" wait claude@5 --match "Done" --stop-on-dialog --idle-ms 15000 --timeout 600000
"$AGENT_BUFFER_CLI" wait --all --cwd . --stop-on-dialog --print --timeout 60000
"$AGENT_BUFFER_CLI" tell --all "构建已经恢复"     # 发给除自己之外所有运行中的 Agent
"$AGENT_BUFFER_CLI" spawn codex --cwd ../other-repo "审一下改动"
"$AGENT_BUFFER_CLI" spawn codex --visible "审一下 src/api.lua 的改动"
```

`read` 打印目标终端最后 `--lines`（默认 40）行，并去掉屏幕没画到的空白行；目标退出后照样能读（`wait`
遇到已退出的目标会输出 `exited (code N)`）。不带 `--match` / `--regex` 的 `wait` 只等「安静」：Agent
思考时间超过 `--quiet-ms`（默认 1000）时也会被当成结束，要判断真正完成请用 `--match`。`--match` 是纯文本子串，`--regex` 是 **Lua pattern**（不是 PCRE：用 `%d`、`%s` 这类写法）；两者都只看
最后 `--lines` 行（`wait` 默认 60），滚出窗口的标记看不到。

`spawn` 让一个 Agent 拉起另一个 Agent（默认剥离 `-c` / `resume --last` 等会话恢复参数以保持 helper 会话隔离）：默认隐藏（不开窗口、不抢焦点、不进 `:ls`），加 `--visible` 才分屏
显示，`--cwd DIR` 可指定工作目录。初始消息在 helper 打出首屏后发送；helper 退出时父 Agent 会收到一条普通
消息 `[agent-buffer] helper codex@7 exited (code 0)`，这条消息代替退出通知。helper 的环境变量里有
`AGENT_BUFFER_PARENT` 指向父 Agent，可以在退出前用 `tell` 回报结果。helper 的 Buffer 会留着（不进 `:ls`），
方便事后 `read` 最后的输出（除非开了 `close_on_exit`，那样它会像普通 Agent 一样被删掉），用完 `:bdelete`
删掉即可。默认隐藏（unlisted）的 helper 与前台交互完全隔离：`:AgentBuffer <profile>` 与 `:AgentBufferSend` 只会命中 `buflisted = true` 的前台 Agent（仅当加了 `--visible` 使其可见时才会被跳到；想要新开一个用 `:AgentBufferNew`）。`wait` 的轮询在客户端进程里做，Neovim 端不为它起任何
定时器。

客户端是 `$AGENT_BUFFER_CLI`（随插件分发：Windows 下是 `bin/agent-buffer.cmd`，cmd 里用
`"%AGENT_BUFFER_CLI%"`、PowerShell 里用 `& $env:AGENT_BUFFER_CLI`；其余平台是 `bin/agent-buffer`）。它**不在 `PATH` 上**，要通过这个变量调用，因此也不依赖
`PATH`。消息按普通终端输入投递：多行走 bracketed paste，末尾默认补回车，接收方会当作一次提问。来自其他
Agent 的消息带 `[from claude@3]` 前缀——这个名字本身就可以直接作为回复的 target。消息正文里的 ESC 等控制
字符会被剥掉。选项：`--stdin`、`--force`、`--raw`、`--no-submit`、`--stop-on-dialog` / `--idle-ms` / `--print` / `--all [--cwd DIR]`（wait）、`--visible` / `--cwd`（spawn）、`--help` / `-h`；
`--` 用来结束选项解析，消息里出现独立的选项词（`--help`、`--force` 等）时把它写在 target 之后。

以下情况拒绝投递：目标没在运行、目标就是发送方自己、消息为空、目标正显示弹窗或菜单——按 profile 的
`dialog_hint` / `dialog_pattern` 判断，目标就是当前 Buffer 且处于 Terminal Mode 时还会用 `input_marker`。
`--force` 可跳过这项检查。`input_marker` 需要目标的实时光标，目标不是当前聚焦的 Terminal Buffer 时会跳过；
因此仅配了 `input_marker` 的自定义 profile 只有在你正看着它时才受保护（内置 `opencode`、`copilot` 同时配了 `dialog_hint`，在后台也能识别常见取消与确认弹窗）。
有三件事**不会阻断投递**：目标正在生成回复（`list` 会标 `[busy]`、`status().busy` 为 `true`，但 `tell` 仍会粘贴提交）；目标输入框里已有没写完的草稿（消息会照常粘贴并提交，在意草稿
就先清空）；目标刚启动、还没开始接受输入。客户端等 Neovim 没有超时：Neovim 卡在需要人回答的提示里时，
命令（以及调用它的 Agent）会一直等到 Neovim 空闲。

| Agent 进程内的环境变量 | 含义 |
|---|---|
| `AGENT_BUFFER_ADDR` | Neovim 的 RPC 地址（与 `$NVIM` 相同） |
| `AGENT_BUFFER_TOKEN` | 本次运行的身份，`whoami` 与消息来源前缀用它 |
| `AGENT_BUFFER_CLI` | 客户端脚本路径 |
| `AGENT_BUFFER_NVIM` | Neovim 可执行文件，客户端因此不依赖 `PATH` 上的 `nvim` |
| `AGENT_BUFFER_PARENT` | 只有 spawn 出来的 helper 才有：父 Agent 的目标名 |

`AGENT_BUFFER_ADDR` 给 Agent 及其子进程的是与 `$NVIM` 相同的 RPC 访问权；`AGENT_BUFFER_TOKEN` 只是身份
标签，不是密钥：Agent 里跑的任何东西都能调用客户端，也能在消息里伪造任意 `[from ...]` 前缀。请把本插件
启动的 Agent 当作可信的本地进程。

编辑器侧：`:AgentBufferTell claude@5 文本`（`:AgentBufferTell!` 跳过弹窗检查）或 `ab.tell("claude@5", "文本", { force = true })`。

### 安装 skill（可选）

仓库里自带一个小 skill：`skills/buffer/SKILL.md`（skill 名 `buffer`）。它会先检查 `AGENT_BUFFER_CLI`，并教 Agent 使用上面的命令，这样你可以直接用短名字 `buffer` 调用它（`@buffer` 或 `/buffer`，取决于你的 Agent；或者直接说用 `buffer` skill），不用每次都自己拼客户端路径。它不会自动安装：需要的话把插件目录下的 `skills/buffer` 复制到 Agent 的 skills 目录。

```sh
mkdir -p ~/.agents/skills
cp -r <plugin-dir>/skills/buffer ~/.agents/skills/
# Claude Code 读取 ~/.claude/skills：
mkdir -p ~/.claude/skills
ln -s ~/.agents/skills/buffer ~/.claude/skills/buffer
```

用 lazy.nvim 时 `<plugin-dir>` 是 `~/.local/share/nvim/lazy/agent-buffer.nvim`。Windows 上把插件目录下的 `skills\buffer`
复制到 `%USERPROFILE%\.agents\skills\buffer`（Claude Code 用 `%USERPROFILE%\.claude\skills\buffer`）。只想在单个项目里用，
就复制到该项目的 `.agents/skills/buffer` 或 `.claude/skills/buffer`。安装后重启 Agent。目录结构（`<name>/SKILL.md`）
是 skill 加载器的约定；调用名来自 frontmatter 里的 `name`。

## Lua API

```lua
local ab = require("agent-buffer")
ab.open("pi", { cwd, prompt, submit, smods, defer_insert }) -- 打开/跳转（复用存活的前台 Buffer）
ab.new("pi", { cwd, prompt, submit, smods, defer_insert })  -- 总是新建
ab.restart()                       -- 重启当前 profile（新建 Buffer，保留旧）
ab.restart({ kill_old = false })   -- 保留正在运行的进程，只再开一个
ab.kill({ bufnr })                 -- 终止当前（或指定 `bufnr`）Agent Buffer 的进程
ab.send(text, { bufnr, submit, wait_ready }) -- 发送文本（多行自动用 bracketed paste）；submit = true 额外按回车；wait_ready = true 等待冷启动就绪后投递
ab.send_line({ submit, profile })  -- 发送当前行到目标 Agent Buffer
ab.send_visual({ submit, profile })-- 发送 Visual 选区到目标 Agent Buffer
ab.get_visual_selection()          -- 读取当前 Visual 选区表 `{ lines, text, l1, l2 }`（无选区返回 nil）
ab.send_command("text", opts)      -- :AgentBufferSend 的底层实现
ab.tell(target, text, { submit, force, raw }) -- 给另一个 Agent 发消息（profile、"bufnr:N" 或 "claude@3"）
ab.read(bufnr, { lines })          -- 读该 Buffer 最近的终端输出
ab.send_keys(bufnr, "esc")         -- 发一个逻辑按键（esc / ctrl-c / ctrl-d / enter / tab / backspace / space / up / down / left / right / *-app）
ab.spawn("codex", { prompt = "审一下改动", cwd = "../repo", visible = false, win = nil, fresh = false, auto_approve = false, env = nil }) -- 派生 helper Agent（`win` 挂载到已有窗口；`fresh = true` 剥离续聊参数并设置 AGENT_BUFFER_FRESH=1；`auto_approve = true` 追加 profile.auto_approve_args 并设置 AGENT_BUFFER_AUTO_APPROVE=1）
ab.set_env({ MY_VAR = "value" }, { merge = false }) -- 设置全局 Agent 环境变量（默认整表替换；传 `{ merge = true }` 合并，值为 `vim.NIL` 删除该键）
ab.get_env()                       -- 返回当前全局额外环境变量的深拷贝
ab.set_default_profile("claude")   -- 通过公开 API 切换当前默认 profile
ab.open_current_file()             -- 垂直分屏打开 Agent，并把当前文件路径作为上下文发送（Agent 自行处理）
ab.scroll("up", { silent })        -- 把滚轮事件转发给 Agent（滚动其自身历史）
ab.wheel_sequence("up")            -- 构造终端滚轮转义序列
ab.send_esc()                      -- 把裸 Esc 发给 Agent（关闭其弹窗）
ab.is_agent_buffer(bufnr)          -- 判断某 Buffer 是否为 Agent Buffer
ab.mark_focused(bufnr)             -- 记录该 Agent Buffer 为最近聚焦
ab.status(bufnr)                   -- 公开运行态快照：{ bufnr, profile, session_id, fresh, auto_approve, status, running, busy, in_dialog, last_output_at, exit_code, cwd, started_at, focused_at }
ab.profiles()                      -- 返回所有已配置 profile 名称的有序列表
ab.profile(name)                   -- 返回指定 profile 的只读副本（含 cmd / cwd 等），不存在时返回 nil
ab.resume_flags(name)              -- 返回该 profile 配置的续聊参数（`fresh = true` 时会被剥离）
ab.ensure_profile(name, spec)      -- 仅当 profile 尚未配置时注册它（绝不覆盖已有配置）
ab.remove_profile(name)            -- 按名称移除运行时 profile
ab.resolve_cmd(cmd, cwd)           -- 按平台感知的 PATH 规则解析可执行文件（Windows 自动匹配 .exe/.cmd）
ab.refresh_path()                  -- 清空 PATH 缓存索引（便于立即识别新安装的 CLI）
ab.runnable_profiles()             -- 返回当前 PATH 上可运行的 profile 列表及默认项（`runnable, default_profile`）
ab.config_files(profile_name)      -- 返回 profile 声明的 CLI 配置文件元数据（不传则返回全部）
ab.list()                          -- 快照：{ bufnr, profile, session_id, fresh, auto_approve, job_id, status, busy, in_dialog, exit_code, cwd, started_at, focused_at }[]
```

`restart` 沿用旧 Buffer 创建时的工作目录；之后再 `:cd` 不会把重启后的 Agent 带到新目录。
显式配置的 `profile.cwd` 仍然优先。

`send_line` / `send_visual` 默认**不**提交（选区先粘进 Agent 输入框，问题自己写完再回车）；想一步到位传
`submit = true`。同时开了多个 Agent 时，传 `profile = "claude"` 可定向发送。

`send("", { submit = true })` 只按一次回车，可用来确认 Agent 的默认菜单项。从已退出的 Agent Buffer
发送会被拒绝，不会悄悄改发给另一个 Agent。

## `<Plug>` 映射（用户自行绑定按键，插件不内置全局 keymap）

```lua
vim.keymap.set("n", "<leader>al", "<Plug>(AgentBufferSendLine)", { remap = true })
vim.keymap.set("x", "<leader>av", "<Plug>(AgentBufferSendVisual)", { remap = true })
-- 同上，但发完自动回车提交（选中代码 → 直接提问的闭环）
vim.keymap.set("n", "<leader>aL", "<Plug>(AgentBufferSendLineAndSubmit)", { remap = true })
vim.keymap.set("x", "<leader>aV", "<Plug>(AgentBufferSendVisualAndSubmit)", { remap = true })
vim.keymap.set("n", "<leader>ao", "<Plug>(AgentBufferOpen)", { remap = true })
vim.keymap.set("t", "<Esc><Esc>", "<Plug>(AgentBufferTermNormal)", { remap = true }) -- 可选：离开 Terminal Mode
vim.keymap.set("t", "<C-]>", "<Plug>(AgentBufferSendEsc)", { remap = true })        -- 可选：把 Esc 发给 Agent
```

<details>
<summary>多 Agent 绑定示例（<code>&lt;leader&gt;a</code> + 动作 + agent 三键方案）</summary>

内置了多个 Agent profile 时，用「动作 + agent」的两级键位最省心：`<leader>a` + 动作 + agent。
动作 `v`/`s`/`t`/`f` = 垂直分屏 / 水平分屏 / 新 tab / 带当前文件；agent `p`/`c`/`o`/`x`/`g`/`a` = pi / claude / opencode / codex / copilot / agy。
每个组合都补全到 3 键，没有裸 2 键前缀，不会有多键 timeout 延迟。

```lua
local agents = {
  p = { profile = "pi",       name = "pi" },
  c = { profile = "claude",   name = "claude" },
  o = { profile = "opencode", name = "opencode" },
  x = { profile = "codex",    name = "codex" },
  g = { profile = "copilot",  name = "copilot" },
  a = { profile = "agy",      name = "agy" },
}
local actions = {
  v = { desc = "vertical split", open = function(prof) vim.cmd("vertical AgentBuffer " .. prof) end },
  s = { desc = "horizontal split", open = function(prof) vim.cmd("horizontal AgentBuffer " .. prof) end },
  t = { desc = "new tab", open = function(prof) vim.cmd("tab AgentBuffer " .. prof) end },
  f = { desc = "current file", open = function(prof)
    require("agent-buffer").open_current_file({ profile = prof })
  end },
}
for akey, action in pairs(actions) do
  for gkey, agent in pairs(agents) do
    vim.keymap.set("n", "<leader>a" .. akey .. gkey, function()
      action.open(agent.profile)
    end, { desc = agent.name })
  end
end

-- 可选：装了 which-key 时注册分组名（否则动作层显示 "+4 keymap"）
local wk_ok, wk = pcall(require, "which-key")
if wk_ok then
  local spec = { { "<leader>a", group = "agent" } }
  for akey, action in pairs(actions) do
    table.insert(spec, { "<leader>a" .. akey, group = action.desc })
  end
  wk.add(spec)
end

-- 发送类用 <Plug>（agent 无关，发给当前/最近聚焦的运行中 Agent）
vim.keymap.set("x", "<leader>aa", "<Plug>(AgentBufferSendVisual)", { remap = true })
```

</details>

## Buffer 元数据与事件

推荐使用 `require("agent-buffer").status(bufnr)` 查询 Agent Buffer 的运行状态（非 Agent Buffer 返回 `nil`）：

```lua
local info = require("agent-buffer").status(bufnr)
-- {
--   bufnr = 5,
--   profile = "pi",
--   session_id = "pi-5-12948504000", -- 每次启动唯一的会话标识（同时导出为 AGENT_BUFFER_SESSION_ID）
--   fresh = false,                   -- 通过 spawn(..., { fresh = true }) 隔离启动时为 true
--   auto_approve = false,            -- 通过 auto_approve = true 追加了原生免确认参数时为 true
--   status = "running", -- "running" | "exited"
--   running = true,
--   busy = false,                    -- 最近 2 秒内有终端输出时为 true
--   in_dialog = false,               -- 屏幕上识别到交互弹窗或确认提示时为 true
--   last_output_at = 12948504,       -- 最近一次终端输出时间戳（vim.uv.now()）
--   exit_code = nil,    -- 退出时设置
--   cwd = "/path/to/project",
--   started_at = 12948504, -- vim.uv.now() 毫秒整数，用于排序
--   focused_at = 3,        -- 单调递增聚焦序号（从未聚焦时为 0）
-- }
```

为兼容轻量状态栏插件，同时保留 `vim.b[bufnr].agent_buffer` 只读镜像。

并触发 `User AgentBufferOpen` / `User AgentBufferActivity`（`data.busy = true|false`） / `User AgentBufferExit` / `User AgentBufferClosed`（`close_on_exit` 自动清理已退出 Buffer 时触发）自动命令事件（详情在 `event.data`），同时向每个 Agent 进程导出 `AGENT_BUFFER_PROFILE` 与 `AGENT_BUFFER_SESSION_ID`（`fresh = true` 时附加 `AGENT_BUFFER_FRESH=1`，`auto_approve = true` 追加了原生参数时附加 `AGENT_BUFFER_AUTO_APPROVE=1`）。Agent 窗口会自动隔离 `sidescrolloff = 0`、关闭行号 / signcolumn / cursorline / wrap，切回普通文件 Buffer 时自动恢复原窗口选项。
statusline、bufferline 等插件可基于这些自行集成。

## 文件变更检测

这是 Neovim 0.13 的原生行为，插件不再额外实现：

- `'autoread'` 默认开启并由系统 filewatcher 事件驱动，Agent 在磁盘上改动的文件会自动重载。
  插件没有定时器、没有 `checktime` 自动命令，也不自己建 watcher。
- **已修改的 Buffer 不会被覆盖**：Neovim 会在每次磁盘文件变化时提示原生 `W12`，由你决定保留哪一份。
- 仅作用于已加载的普通文件 Buffer（`buftype == ""`）；scratch / 终端 Buffer 不会重载。
- 不投递 fs 事件的文件系统（部分网络挂载）会退回旧时机：在聚焦或 `:checktime` 时重载，而不是立即重载。
- 重载等待期间 Neovim 会设置 `vim.bo.busy`，默认 statusline 会显示。

## 已知限制

**同一个 Agent 显示在多个窗口（如跨 tab 用 bufferline 的 `H`/`L`）**：一个终端只有一个尺寸。同一个 Agent Buffer
同时显示在多个窗口（包括其他 tab）时，Neovim 按其中最大的窗口定尺寸，较小的窗口里就会显示错位、左移或被裁。
常见触发方式：用 `:tab AgentBuffer …` 让每个 Agent 各占一个 tab，再在另一个 tab 里用 `H`/`L`
（`:bprevious`/`:bnext`）切 buffer——这会把 Agent 在当前窗口里**再显示一份**，而不是跳到它的 tab。
tab 式布局请用 `gt`/`gT` 在 Agent 之间切换；`H`/`L` 适合所有东西都在同一个 tab 里的布局（`:vertical`/`:horizontal`）。

**`gg` / `k` 可能翻不到 Agent 更早的输出**：使用备用屏幕（alt-screen）的全屏 TUI 通常由 Agent
自己维护历史，不写入 Neovim 终端的 `scrollback`：

- **Normal Mode** 下默认开启 `normal_scroll = true`（滚轮）与 `normal_scroll_keys = true`（`j`/`k`
  到首尾时），会自动把滚动转发给 Agent（可通过 `normal_scroll_send`、`normal_scroll_keys_send` 或
  profile 的 `scroll_send` 调整）。
- **Terminal Mode** 下 Neovim 原生将鼠标滚轮透传给 Agent。
- **codex 用户**：在 profile 中加 `--no-alt-screen`（如 `{ "codex", "--no-alt-screen" }`）即可 inline
  运行并保留终端 scrollback，支持 `gg` / `k` 翻看历史。

## 许可

[MIT](./LICENSE)
