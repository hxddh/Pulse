# Pulse

macOS 菜单栏编码 Agent 状态灯与原地审批中心：**一眼知道谁在跑、谁在等你；安全短命令原地一键放行或拒绝，长命令与高危操作完整可见。**

**版本：`43.0.1`** · [下载 DMG](https://github.com/hxddh/Pulse/releases/tag/v43.0.1) · macOS 26+（Apple Silicon + Intel 通用）

开着 Claude Code 或 OpenCode 写代码，切去开会或读文档，回来发现它早停在一个权限确认上。Pulse 把这件事收进菜单栏的一枚状态灯和一个 408pt 极简弹出框：

| 灯 | 含义 |
| --- | --- |
| 🔴 实心红 | **需要你** —— 阻塞在授权或提问上。Claude Code / OpenCode 可在托盘内看清完整原文并直接点「允许（`↩`）」或「拒绝（`⌫`）」，随时点「终端（`⌘↩`）」切回宿主；其余 Agent 一键直达对应终端或编辑器窗口 |
| 🟢 绿环 | 运行中 |
| 🟠 橙环 | 没动静 —— 会报告工具开始的 Agent（Pi、OpenCode）没有工具在跑，却久无新事件 |
| ⚪️ 灰 | 好了（灰环小勾）、最近、空闲（空心灰环），或已发现但还没收到事件（虚线圈） |

- **原地审批，零盲批、零卡死**：通过本机 `0600` 权限的 Unix Domain Socket（`pulse.sock`）与 `pulse-hook` 通信，无任何网络请求。高危命令强制标红警示；`↩` 与横幅上的「允许」只用于一条完整可见的普通命令（没有 `;`、`|`、`&&`、`$( )`、重定向、引号，也不是 `sh -c`、`env`、`python -c` 这类会再去跑别的东西的命令），横幅还要求单行且 ≤ 96 字符；其余请求看过之后在托盘里点「允许」。每次答复都认准对应的请求。当你正在终端前台、未点按钮、超时或退出 Pulse 时，自动静默回退到 Agent 原生终端提示。
- **极简到底**：单一平铺托盘 + 4 项核心设置（开机启动、全局快捷键 **⌃⌥⌘P**、通知与勿扰静音、Agent 连接与诊断）。没有详情二级页、没有悬浮窗、没有搜索/分组开关、没有自动审批规则引擎，也不显示 token、费用或模型。
- **直达终端与状态输出**：支持 tmux、Zellij、WezTerm、kitty、iTerm2、Terminal、Ghostty 1.4+、Warp 直达窗格以及 VS Code / Cursor 等编辑器窗口；多 Git worktree 并行时自动显示分支名；`pulse-hook --status [--json | --tmux]` 供状态栏与脚本只读嵌入。

完整行为见 [`EXPERIENCE.md`](EXPERIENCE.md)。

## 安装

1. 从 [Releases](https://github.com/hxddh/Pulse/releases) 下载 `pulse-x.y.z-macos-PulseBar.dmg`。
2. 打开 DMG，把左边的 Pulse 拖到右边的「应用程序」（Applications）。
3. **首次打开**：目前的构建是 ad-hoc 签名、未公证的 `preview` 包（DMG 里的「首次打开必读 · Read Me First」写的
   就是这一步），macOS 第一次会拦下它：
   - 双击打开一次；提示无法验证时点「完成」。
   - 打开「**系统设置 → 隐私与安全性**」，在「安全性」里点 Pulse 旁边的「**仍要打开**」并确认。

   或者在「终端」里只移除 Pulse 自己的下载隔离标记：
   ```bash
   xattr -dr com.apple.quarantine /Applications/Pulse.app
   ```
   macOS 15 起按住 Control 点「打开」不再能放行未公证的 App。不要全局关闭 Gatekeeper。

第一次打开时，托盘顶上的设置卡会找到这台 Mac 上的 Agent：点「连接」装上它们各自的官方 hook，再允许通知即可。

**校验**（可选，在下载文件夹里）：每个 Release 附带 DMG 的 `.sha256`；较新的 Release 还有 GitHub Actions 签的构建来源证明
（build provenance），证明这个 DMG 由本仓库的 Release 工作流从对应提交构建，不等于 Apple 公证。

```bash
shasum -a 256 -c pulse-x.y.z-macos-PulseBar.dmg.sha256
gh attestation verify pulse-x.y.z-macos-PulseBar.dmg -R hxddh/Pulse   # 需要 GitHub CLI
```

**升级**：Pulse 不连网络，也就不自动更新。下载新版 DMG，退出 Pulse（右键菜单栏图标 →「退出 Pulse」），
把新的 Pulse 拖进「应用程序」并选「替换」，再打开一次——每个未公证的新版本都要重新「仍要打开」（或 `xattr`）。
各 Agent 的 hook 不用重装：它们调用的是 `~/Library/Application Support/Pulse/pulse-hook`，不是 App 本身；
这个启动器按 `hook-runner.path` 记下的路径找 Pulse（找不到时再试 `/Applications` 与 `~/Applications`），
每次打开 Pulse 都会刷新这个路径。替换的那几秒里 hook 静默跳过、不会卡住 Agent；放行新版之前它发出的事件可能被
macOS 拦下而丢失。把 Pulse 换到别的位置时，打开一次新位置的 Pulse 即可。事件日志与设置原样保留。

## 支持的 Agent

只支持九个。全部通过厂商官方文档的 hook / 插件 / 扩展接入，卸载时逐字节还原；仅 Claude Code 与 OpenCode 支持你亲自点击触发的原地 Allow/Deny，其余七个保持纯观察模式，绝不内置自动审批规则。

| Agent | 上一步 | 最后一句话 | 原地审批 | 会不会报告「需要你」 |
| --- | --- | --- | --- | --- |
| Claude Code | `PostToolUse` | 有 | 支持（`PermissionRequest` 同步 hook，超时回退终端） | 会（PermissionRequest、权限 / 提问通知） |
| OpenCode（1.x 与 2.x） | 插件工具完成事件 | — | 支持（1.x `client.permission.reply` / 2.x `ctx.permission.reply`） | 会（1.x `permission.asked` / `question.asked`，2.x `permission.asked` / `form.created`） |
| Copilot CLI | `postToolUse` | — | 跳转终端 | 会（`permission_prompt` / `elicitation_dialog`） |
| Pi | `tool_execution_end` | 有 | 跳转终端 | 会（扩展：`ui_prompt_start`） |
| Qwen Code | `PostToolUse` / `PostToolUseFailure` | 有 | 跳转终端 | 会（`PermissionRequest`、`permission_prompt` 通知） |
| Droid（Factory） | `PostToolUse` | 有 | 跳转终端 | 会（`permission_prompt` / `elicitation_dialog` 通知） |
| Codex | `PostToolUse` | 有 | — | **不会** —— 它的 PermissionRequest 在自动审查之前触发，装了就是假等待 |
| Cursor（编辑器与 `cursor-agent`） | `afterShellExecution` / `afterFileEdit` / `afterMCPExecution` | 有 | — | **不会** —— 没有不拦截的等待事件 |
| Antigravity（App、`agy` CLI 与 IDE） | `PostToolUse` | — | — | **不会** —— 它没有通知、权限或等待事件 |

不会报告等待的三个只显示「运行中」与「好了」，Pulse 在设置 → Hooks 和诊断报告里如实这样写（「这个 Agent 不报告等待」），不伪造红灯。每个事件装在哪、变成什么、出处在哪，
见 [`docs/vendor-formats.md`](docs/vendor-formats.md)。

Pi 的扩展装在 `~/.pi/agent/extensions/`。如果你用 `PI_CODING_AGENT_DIR` 或 `--agent-dir` 让 Pi 读别的文件夹，Pulse 看不到这个
环境变量（菜单栏 App 读不到 shell 的环境），装的扩展不会被加载；`~/.pi/agent` 不存在时设置 → Hooks 会写明这一点。
Pi 的 `/login` 登录等待与恢复会话时「工作目录不存在」的确认不经过扩展事件，Pulse 看不到。

OpenCode 的插件只有一个文件 `~/.config/opencode/plugins/pulse.js`，1.x（`opencode-ai`）和 2.x（`@opencode/cli`）
都会加载它；它只读事件总线，从不挂能改工具、消息或权限的钩子。用 `OPENCODE_CONFIG_DIR` 或 `XDG_CONFIG_HOME` 让
OpenCode 读别的文件夹时，Pulse 同样看不到；`~/.config/opencode` 不存在而 OpenCode 在运行时，设置 → Hooks 会写明。

Copilot CLI 的 hook 装在 `~/.copilot/hooks/pulse.json`，直接运行启动器（`exec` + `args`，不经过 shell）。
设了 `COPILOT_HOME` 时 Copilot 改读 `$COPILOT_HOME/hooks/`，Pulse 看不到。打开了会话沙箱时，用户级 hook 在沙箱里
运行：要在 `~/.copilot/settings.json` 的 `sandbox.userPolicy` 里放行 `~/Library/Application Support/Pulse`，
否则 hook 写不进事件日志 —— 设置 → Hooks 会显示「已安装——还没有听到事件」。它的 `agentStop` 与 `postToolUse`
是同步 hook、本可以返回决定：Pulse 的 hook 只追加一行、什么也不输出，所以从不做决定（一个经过确认的例外）。

Antigravity 的 App、`agy` CLI 与 IDE 共用一个全局 `~/.gemini/config/hooks.json`，按 hook 名字分条：Pulse 只写其中名为
`pulse` 的一条（`SessionStart`、`PreInvocation`、`PostToolUse`、`Stop`），别的 hook 与文件里其余每个字节都不动，
移除时只删这一条（文件是 Pulse 建的就连文件一起删）。`~/.gemini` 也是 Gemini CLI 的文件夹 —— Pulse 不支持
Gemini CLI，也不读写它的设置。Antigravity 的 hook 全是同步的、本可以返回决定：启动器把它的输出丢进 `/dev/null`
并以 0 退出，所以从不做决定（同样是经过确认的例外）；能拦工具的 `PreToolUse` 与 `PostInvocation` 不装。

Qwen Code 的 hook 写进 `~/.qwen/settings.json` 的 `hooks`，和 Claude 一样每条都在后台运行（`async`），所以它的
`PermissionRequest` 只用来听、从不替你回答 —— 回答永远在 Qwen 自己的对话框里。`disableAllHooks` 打开时设置 → Hooks 会写明。

Droid 的 hook 写进 `~/.factory/settings.json` 的 `hooks`。Droid 没有后台 hook，全部同步、本可以返回决定：启动器把输出丢进
`/dev/null` 并以 0 退出，所以从不做决定（第三个经过确认的例外）；能拦工具的 `PreToolUse` 与 `PreCompact` 不装。注意：
`~/.factory/hooks.json`（Droid 的 `/hooks` 菜单保存到这里）里定义的事件会**替换** `settings.json` 里同名的事件 ——
那时 Pulse 的那一条不会运行，设置 → Hooks 会显示「已安装——还没有听到事件」。Task 子 Agent 在 Droid 里是一个独立会话，
在 Pulse 里也是单独的一行，永远不会改动你那一行的状态。

## 隐私

- **不连网络。** Pulse 不检查更新、不上报任何东西；设置里的「版本发布…」只是在浏览器里打开 Releases 页。
- **只读事件。** 状态与一行说的一切都来自 hook 写进本地事件日志
  `~/Library/Application Support/Pulse/events.tsv` 的行（0600，超过 1 MiB 时整份挪到 `events.1.tsv`）。它装着你敲过的提示，
  所以只有你能读。Pulse 自己只额外保存一份归约好的会话状态 `snapshot.json`（同样 0600），让重启后标题和时钟还在；
  它只是事件的缓存。Pulse 不读各 Agent 的会话文件或 transcript，不读受保护的应用数据。
- 进程用 libproc 查看，只为找出还没报过事件的会话和知道会话何时退出；完整命令行不会进入界面。
- 「复制报告」只在你点击时写进剪贴板，不含路径、提示或项目。

## 卸载

1. 设置 → Hooks →「**全部移除**」：逐字节还原每个 Agent 的配置。
2. 右键菜单栏图标 →「退出 Pulse」，把 Pulse.app 拖进废纸篓。
3. 删除 Pulse 的文件夹（事件日志、设置、hook 启动器与安装记录）：

```bash
rm -rf ~/Library/Application\ Support/Pulse
```

开过「登录时打开」的话，在「系统设置 → 通用 → 登录项」里也移除 Pulse。

## 开发

```bash
cd PulseBar && swift test
bash scripts/gates.sh            # 源码门禁
./PulseBar/Scripts/package.sh    # 打包，并检查 .app 与 --selftest
```

接手与发布流程见 [`AGENTS.md`](AGENTS.md)，改动历史见 [`CHANGELOG.md`](CHANGELOG.md)。动手前请先读 AGENTS.md
里的不变量 —— 那是产品决策，不是偏好。

## 许可

[MIT](LICENSE)。Agent 图标来自 [Simple Icons](https://simpleicons.org) 等（CC0，商标归各自所有者）；没有现成
图标的由 `scripts/make_agent_icons.py` 画成几何标记，那是 Pulse 自己的图形。
