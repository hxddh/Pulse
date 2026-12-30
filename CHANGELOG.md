# Changelog

All notable changes to Pulse are documented here.

## 52.0.0 — 原生

没有新功能。界面重做，修好五件会误导人或丢东西的事。

### 界面
- **审阅窗口用系统的工具栏**：「简报 / 改动」「去终端」「验收」都在窗口顶上，不再是正文里自己拼的一块；不常用的收进一个菜单。窗口标题就是项目和分支。
- **简报像一篇文章**：标题、结论、改动、步骤一路读下来，居中、不拉宽。改了哪些文件、提交、步骤、等你回答的问题各成一张卡片。
- **「改动」页没有多余的横条**：左边文件，右边代码；行距更松，加减号和代码分开，每个文件一条标题。
- **每个会话一个图标**：是哪个 Agent、现在怎样，合成一个标记，弹窗和侧栏一样。
- **弹窗去掉横线和一排灰图标**，留白来分隔；快捷键写在按钮提示和右键菜单里。
- **设置是标准的 Mac 设置窗口**，工具栏上有图标；登录项需要允许时，能直接打开系统设置。

### 修好
- **连接 Agent 时不再改写你的设置文件。** 从 47 版起，连接会去掉注释、打乱顺序。现在只增减 Pulse 自己那几行，别的一个字节都不动。被 47–51 版去掉的注释，如果文件之后没再改过，升级后会自动放回来；改过的，没法恢复。
- **迟到的步骤不会再吃掉结果。** 结束之后才写到的步骤不再让会话回到「在跑」；接着干活却没有新结果时，之前没看过的结果会回来。
- **OpenCode 等你回答时不会提前变绿**：别的步骤做完不再当成你已经回答。
- **更多凭据会被遮掉**：小写或带空格的 `password:` / `client_secret=`、连接字符串、地址里的 `api_key=`、Cookie、Slack 和 Discord 的 webhook、`ASIA…`、`sbp_…`、`pypi-…`。
- **「测试」说正常才是真的正常**：以前找不到 Pulse 的程序也会说正常。
- 「去终端」只有确认切到了那个窗口才算验收；只切到应用、或分不清是哪个窗口时，结果留着。
- 清掉 47 版停止支持 Antigravity 后留在 `~/.gemini/config/hooks.json` 里的 Pulse 条目。

### 验证
- 每一条修复都加了回归测试；改设置文件的部分另用 4000 份随机生成的文件验证过。
- 没有在真机上用真实的 Agent 跑过；跳到各种终端、玻璃效果也没有在真机上确认。

## 51.0.0 — 打磨

没有新功能。把已有的做对、做顺、做好看。

### 不丢、不错
- **断开连接只去掉 Pulse 自己加的内容。** 以前会把文件还原成连接时的样子，连接之后你自己加的设置会一起没掉；软链接会变成普通文件，权限会变宽。现在都保留。**如果用过 50 或更早的版本，升级后再点「断开」。**
- **之前就改了的真的不算。** 一轮开始时记下哪些文件已经改过、内容是什么；没再动过的不算，再动过的写明「含之前的改动」。
- **不再把有改动说成没有。** 手工解决的合并、子模块、别的工作目录里的动静测不到，就写明「可能不全」。Windows 换行的文件也能看到改动了。
- **结果不会被晚到的事件冲掉**，也不会显示上一轮的回答；等你回答的时候，上一个没看过的结果还在。
- 记录文件损坏时自动重建、保留旧文件，并告诉你。
- 补上漏掉的凭据格式（`AWS_SECRET_ACCESS_KEY=`、数据库地址里的密码、JWT 等），普通文字不再被误遮。

### 顺手
- `↑` `↓` 在弹窗和审阅窗口里真的能用了，可以一直走到历史；中文输入法下 `/`、`[`、`]` 也能用；`⌘F` 在代码里查找。
- 审阅窗口被别的应用挡住时照常通知。你正看着那个终端时，等待会晚一点提醒，不再永远不提醒。
- 「去终端」没找到时会说出来；tmux 切换失败不再当成成功；第一次需要授权时不再三秒就放弃。
- 没连接的 Agent 现在都找得到（以前只看了四分之一的进程）。
- 弹窗单击就打开；处理一个会话，不会再把你正看的另一页换掉。

### 优雅
- 弹窗每行先说结论，再说改动和没过的测试；状态只标一次。
- 审阅窗口只有一个列表、一个搜索，用系统原生的列表；历史就在会话下面。
- 简报先说结论，直接列出改了哪些文件；指令和标题一样时不重复；步骤默认收起；正文不再拉得很宽。
- 「改动」页去掉 Git 自己的标记，只留文件名、行号和代码。
- 审阅窗口保持你拉好的大小，切到「改动」不再自己变宽；表格按列对齐。
- 设置只留必要的，换成大白话；中文界面不再夹英文。
- 旁白能读出每个会话的状态和每个按钮。

### 验证
- 上面「不丢、不错」的每一条都先复现，再加回归测试。
- CI 会在真实窗口里按键，检查快捷键；并画出空的、很满的、很长的和最小的窗口。
- 没有在真机上用真实的 Agent 跑过 `scripts/smoke.sh`；跳到各种终端、通知横幅和玻璃效果也没有在真机上确认。

## 50.0.0 — 只看结果

Pulse 回到一件事：告诉你 Agent 做完了什么、改了什么。它只看，不动手。

### 删掉
- 在 Pulse 里允许或拒绝、向终端发送指令、排队自动发送、中止、实时终端、暂存与还原文件、派生 worktree 启动 Agent。
- 模型名和上下文百分比。
- 以前为审批写进 Claude 配置的参数会在启动时自动清掉。

### 结果更准
- **改动只算这一轮自己的。** 之前就改了的、之后才改的都不算进来。49 版会把同一目录里别的改动一起算上。
- **分不清就直说。** 同目录还有别的 Agent 在干活时写「可能含 X 的改动」；没看到这一轮什么时候开始，或者没能完整读取，也会写明，不再显示成「没有改动」。
- **每一轮存自己的改动。** 打开历史里的旧结果，不会再看到后来的改动。
- **没看过的结果不会消失。** 退出 Agent、在同一个终端开新会话、重启之后都还在，保留 14 天（以前是 24 小时）。撤销和「放回待验收」不会再盖掉更新的结果。
- **事件不漏。** 很多 hook 同时写入时不再丢事件；在 Pulse 里点验收的同时到达的事件也不会被跳过。

### 修复
- **Pi 和 OpenCode 2.x 自 47 版起收不到任何事件。** 插件用错了它们的接口，测试用的是假接口，所以没有发现。现在按两家的源码重写，已连接的会自动更新。
- 「代码改动」里代码被行号栏的背景盖住，只看得到行号；现在代码完整显示，每行从第一个字开始。
- VS Code 用 Claude 的 hooks 跑自己的对话时，不再当成 Claude 会话。
- Copilot 的子任务开始时，不再当成新的一轮。

### 验证
- 恢复每个 Agent 的 hook 样本和测试（按厂商源码和文档重建，不是真机抓取），恢复 OpenCode 与 Pi 的 18 个场景。
- CI 用真实的 Git 仓库跑一遍，把每个窗口画成图片；显示的改动不对就失败。
- 没有在真机上用真实的 Agent 跑过 `scripts/smoke.sh`。

## 49.0.0 — Cockpit（指挥台）

从「只读菜单栏提醒」彻底进化为真正高实用价值的 **双面原生 macOS 26 编码 Agent 指挥台（Dual-Surface Agent Cockpit）**，同时系统性修复内核、多 Agent 适配器、终端精准定位与代码 Diff 阅读体验中的全部关键缺陷。

### 双面原生 macOS 26 界面
- **420pt 极速快速弹窗（[`InboxPanelController`](PulseBar/Sources/PulseApp/InboxPanelController.swift) + [`InboxView`](PulseBar/Sources/PulseApp/InboxView.swift)）**：专注 1 秒扫一眼与快捷审批；彻底取消输入筛选时的窗口动画卡顿与玻璃叠玻璃，采用清晰 3 行信息层级（结论与等待原话永不被分支名挤掉），支持就地一键「批准 / 拒绝」与可隐藏的首次引导条。
- **独立可缩放、可拖拽指挥台窗口（[`WorkbenchWindowController`](PulseBar/Sources/PulseApp/WorkbenchWindowController.swift) + [`WorkbenchView`](PulseBar/Sources/PulseApp/WorkbenchView.swift)）**：原生 macOS 26 `NavigationSplitView`（默认 `1120×720`、记忆窗口位置、可选 `.floating` 置顶绝不遮挡 Spotlight）。左侧为半透明 Tahoe 侧栏（支持 **按项目分组** 与 **14 天 SQLite 持久化历史全文检索**）；右侧为高对比不透明审阅画布，包含 **简报与轨迹**、**代码改动**、**实时终端** 三个标签页与底部指令输入框。

### 完整主动控制闭环（全部按需开关）
- **Claude Code 同步权限审批**：通过本地 `AF_UNIX SOCK_STREAM` 决策桥（[`DecisionBridgeServer`](PulseBar/Sources/PulseKit/WakeSocket.swift) / `decision.sock`，`0600` 权限）实现在快速弹窗、指挥台与 macOS 系统通知中心直接「批准 / 拒绝」`PermissionRequest`；超时未响应自动安全交还终端确认，绝不卡死或误批。
- **终端控制桥（[`TerminalBridge`](PulseBar/Sources/PulseApp/TerminalFocus.swift)）**：支持 `tmux` / `WezTerm` / `Kitty` / `iTerm2` 的 **1Hz 实时终端输出预览**、**直接发送追问**、**中止 `Ctrl-C`**，以及 **排队下一条指令（Queued Next Prompt）**——在 Agent 完成本轮 `.working → .ready` 后自动派发下一条任务。
- **安全 Git 审阅与 Worktree 派生**：代码改动面板支持 **点击行号在运行中编辑器精准跳行**（Cursor / VS Code / Zed / Sublime）、**一键刷新 Diff**、**单文件暂存（Stage）**、**安全回滚（先用 `git stash create` 悬空引用或临时备份保存现场再还原）**，以及 **一键派生隔离 Git Worktree 并在终端启动 Agent**。

### 真正好用的 Markdown 与 Diff 审阅器
- **缓存原生 Markdown 渲染器（[`MarkdownMessageView`](PulseBar/Sources/PulseApp/MarkdownAndDiffViews.swift)）**：新增 GFM 表格渲染、有序/缩进列表、引用块、分割线、严格 `# ` 标题识别，以及带语言标签、语法着色与一键复制按钮的代码块。
- **真正独立的不可复制行号槽（[`NativeDiffView`](PulseBar/Sources/PulseApp/MarkdownAndDiffViews.swift)）**：改用 AppKit `NSRulerView` 实现独立双列行号槽——框选复制代码不再夹带行号与竖线；支持全宽增删底色、行内词级 Diff 高亮、同名文件父目录消歧（`PulseApp/Models.swift` vs `PulseKit/Models.swift`）、实时 hunk 计数器（`2 / 14`），以及点击行号直达编辑器对应行。

### 全面深度修复（内核、适配器与窗口定位）
- **OpenCode 2.x/1.x 与 Pi 插件重写**：完整兼容 OpenCode 2.x（`raw.data`、`location` 目录过滤、`parentID` 归并子会话、`question.asked`）与 1.x（`message.updated` / `message.part.updated` / `session.status` / `todo.updated`）；Pi 插件改用按会话隔离状态、结构化数组正文抽取与 `session_shutdown` 同步刷盘，消除子进程挂起风险。
- **消除虚假绿色测试与误报**：[`VerificationDetector`](PulseBar/Sources/PulseKit/Sanitizer.swift) 改为严格命令位置匹配（不再把 `git commit -m "fix pytest"` 或 `rg pytest` 误判为测试通过），并引入三态 `.passed / .failed / .ran`（未知退出码的 Codex/Cursor 工具绝不伪造绿标）。
- **精准窗口与进程定位**：修正 `ITERM_SESSION_ID` 的 `w0t1p0:` 前缀剥离；修正多客户端 `tmux` 选错客户端及无客户端时复制 `tmux attach`；新增 `AXUIElement` 窗口标题/文档匹配，解决 Ghostty / VS Code / Cursor 多窗口切错与 monorepo 重复开窗；支持 Claude 原生版本化二进制路径发现与 macOS 26 `NSApp.yieldActivation(to:)`；修复 `AsyncProcess` 管道锁死锁、`pulse status/doctor/diff` 1 秒卡顿、Codex 400 文件日期截断悬崖、撤销重启回弹、`⌘Z` / 完整 Edit 菜单、状态栏等待计时刷新与橙色失败灯态；新增自定义全局快捷键录制器与通知阈值/提示音设置。

### 验证
- Swift 6.2 严格并发零警告编译、全套 Swift Testing 单元测试（含新增 `CockpitV49Tests`：同步审批桥、三态验证检测、iTerm2/AXWindow 定位、OpenCode/Cursor/Codex 新 Hook 与配置漂移、14 天历史检索与排队指令持久化、安全 Git 暂存/回滚/Worktree 派生）、Node OpenCode 2.x/1.x + Pi 适配器测试，以及 macOS 26 打包与端到端验证。

## 48.0.0 — Tahoe（琉璃与闭环）

面向 **macOS 26（Tahoe）+ Apple Silicon（`arm64`）Only** 的原生跃升：卸下 macOS 15 兼容层与 Intel 历史包袱，以原生 Liquid Glass 面板、0ms 进程退出监听、Codex 运行中静默报错 Watchdog 与极致 5 秒审阅闭环，把 Agent Inbox 打磨至系统级质感。

不兼容之处：最低系统要求升级至 **macOS 26（Tahoe）** 且仅支持 **Apple Silicon（`arm64`）**，不再提供 macOS 15 兼容与 Intel `x86_64` 二进制。

### 原生 macOS 26 Liquid Glass
- **AppKit 原生玻璃外壳**：[`InboxPanelController`](PulseBar/Sources/PulseApp/InboxPanelController.swift) 彻底告别 `NSVisualEffectView`，采用 `NSGlassEffectView`（`.regular`、`cornerRadius = 18`）直接承载 `NSHostingController`（`sizingOptions = []`，先组装后挂载杜绝布局抖动与 AttributeGraph 异常），并修正全屏 Space 行为（`[.moveToActiveSpace, .fullScreenAuxiliary, .transient]`）。
- **克制分层设计**：顶栏工具控件、底部动作栏与可撤销 Toast 统一使用 `GlassEffectContainer` + `.glassEffect` / `.buttonStyle(.glass / .glassProminent)`；高密度列表、Markdown 正文与代码 Diff 保持清晰高对比底衬，绝不在代码文字下滥用透明。

### 零延迟内核闭环
- **0ms 瞬时进程退出**：使用内核 `kqueue` `DispatchSource.makeProcessSource(.exit)` 监听所有活跃 Agent PID，终端关闭瞬间收口状态，后台扫描彻底降为冷发现兜底。
- **Codex / Claude 运行中 Watchdog**：当 `.working` 会话静默超过阈值时，自动以只读 `O_EVTONLY` `DispatchSourceFileSystemObject` 监听 rollout JSONL 尾部，1 秒内捕获 `stream_error` / `turn_aborted` / 漏发 `task_complete` 并转入待验收。
- **跨 Worktree 撞车雷达**：回合结束测量 Git 改动时，自动以防沙箱篡改方式检查同仓库下其他活跃会话所在 linked worktree 的脏文件集合，命中同文件直接在简报顶部告警。

### 5 秒审阅手感与极客 CLI
- **`⌘Z` 撤销 + 「今日已验收」折叠区**：验收或忽略操作进入 10 步撤销栈，Toast 内嵌可点「撤销 ⌘Z」按钮；收件箱底部可随时折叠回看 24 小时内已验收会话及缓存 Diff，并支持一键「放回待验收」。
- **Diff 审阅增强**：[`NativeDiffView`](PulseBar/Sources/PulseApp/MarkdownAndDiffViews.swift) 新增旧/新双列行号槽、`[`/`]` 按 hunk 跳转（带原生高亮闪烁），以及**仅针对运行中编辑器**的单文件直开按钮（绝不冷启动未运行的 IDE）。
- **运行中 6 步轨迹卡 & `/` 快筛**：展开运行中会话可实时查看本轮最近 6 步工具执行轨迹；多会话并行时按 `/` 秒筛项目名、分支或标题。
- **命令行伙伴 `pulse`**：`pulse-hook` 新增 `pulse status [--json | --tmux]`、`pulse doctor` 与 `pulse diff [query]` 子命令，可在「设置 → 通用」一键安全安装/移除 `~/.local/bin/pulse` 软链。

### 验证
- Swift 6.2 严格并发零警告编译、全套 Swift Testing 单元测试（含 6 步轨迹、撤销与已验收回溯、真实 `git worktree` 跨 worktree 撞车测试、Codex Watchdog 探针、`pulse doctor`/`diff` 及软链测试）、Node JS 插件测试与 macOS 26 端到端打包 E2E。

## 47.0.0 — Inbox（收件箱）

彻底推倒重来的一次大版本重构：抛弃过去 46 个版本积累的 17 列手写 TSV、408pt `NSPopover` 黑客排版与孤立 Diff 窗，把 Pulse 从「被动菜单栏小灯」重建为真正高频可用的 **「外周信号灯 + 5 秒交付收件箱（Agent Inbox）」**，同时将核心源码量砍掉一半以上、系统门槛降至 macOS 15+。

不兼容之处：存储引擎全面切换为本地 `pulse.sqlite`（SQLite3 WAL，0600 权限），不再读取旧版 `events.tsv` 与 `snapshot.json`；OpenCode 与 Pi 插件改为纯 stdin 管道传参（彻底消除 `argv` 凭据暴露），安装器会自动识别并提示更新；移除低价值高脆弱性的 Antigravity 专属格式，聚焦 8 个 Agent（4 个 Tier 1 主力 + 4 个 Tier 2 声明式扩展）。

### 双态原生收件箱（`NSPanel`）

- **告别 `NSPopover` 与孤立改动窗**：改用系统原生浮动面板，支持 **紧凑态（420pt）↔ 审阅分栏态（880pt）** 丝滑原位展开，并支持 **⌘P 置顶固定**。
- **每个结果平等审阅**：点击任意完成或等待会话、或按 **Space**，左栏保留完整会话队列（带 `ScrollViewReader` 键盘跟随），右栏直接展开完整的 **交付简报（Turn Brief）**：
  - **原生 Markdown 排版**：保留标题、列表、行内代码与代码块，不再粗暴压扁成纯文本。
  - **测试 / 构建验证信号胶囊**：自动从本轮 shell 工具结果提炼最后一次 `swift test` / `pytest` / `npm test` / `cargo test` 等执行结果（通过 / 失败），一眼判断是否可收。
  - **内嵌原生 `NSTextView` Diff 视图**：按文件筛选、支持跨行框选复制与流畅滚动，彻底删掉孤立的 `ChangesView` 窗口及焦点隐藏冲突。
  - 统一底部动作栏：`[↩ 去终端]` · `[⌘D 验收 / 忽略]` · `[⌘C 复制]`（附即时轻提示）。
- **回归极简 3 态菜单栏灯**：红（需要你）、蓝（待验收，完成带勾 / 出错带叹号）、绿环/灰环（运行中/安静），移除仅对两个 Agent 有效的「橙色没动静」。

### 内核与数据层彻底重写

- **SQLite3 WAL 单文件真相源**：取代 17 列自定义转义 TSV、轮转与主线程 `BookSnapshot` 序列化，零崩溃丢数窗口、零启动重放延迟，保留 24 小时历史与缓存 Diff（绝不漂移）。
- **零 `argv` 密钥泄露**：`pulse-hook` 与 OpenCode / Pi JS 插件全部改走 **stdin 管道** 传 JSON，配合 `< 0.2ms` 非阻塞 `AF_UNIX SOCK_DGRAM` 唤醒（无全局 `umask` 竞态，同步钩子零阻塞）。
- **Turn-Start Git 基线引擎**：每轮开始/结束仅运行 2–3 次只读防沙箱篡改的 `git` 命令（采用非阻塞 `AsyncProcess`，彻底消除旧版 25–40 次子进程 + 100 条原生线程风暴、删除文件查到 `/` 的 Bug 及英文 reflog 正则依赖）。
- **可选只读本地会话补全**：默认开启（设置中可随时关闭），在 Hook 缺标题或 Codex 静默报错时，严格只读地从本地 JSONL 尾部分块优雅补全。

### 修复与可靠性

- **修复 `TerminalFocus` 冷启动错误 IDE**：编辑器跳转严格只匹配当前正在运行的 App Bundle（不再在 PyCharm 会话里冷启动 IntelliJ），修正 `com.jetbrains.fleet` 标识，补齐 iTerm2 `select s` 分屏聚焦与 tmux `-c <client>`，AppleScript 超时从 45 秒收紧至 3 秒。
- **修复含空格路径与单引号用户名**：`ProcessMonitor` 保持 `[String]` 参数数组不拼接空格，且先按可执行文件名过滤再读 `KERN_PROCARGS2`；`JSONPatcher` 原生支持 JSONC 注释与尾逗号，并正确解析含单引号的家目录路径。
- **修复高危适配器缺陷**：移除 Claude `foreignHost` 的 `timestamp is String` 定时炸弹；补齐 Qwen `dontAsk` 与 `ask_user` 提问正文抽取；超大载荷抢救仅限 `PostToolUse`；移除闲置 `Cursor.app` 幽灵行。
- **系统门槛降至 macOS 15+（Sequoia，Apple Silicon `arm64` 原生构建）**，同时在 macOS 26 上渐进适配新外观（含 Liquid Glass 图标编译）。

### 验证

- CI 的 macOS 完整构建（Swift 6 严格并发零警告）、全套 Swift Testing 单元测试（含真实 Git 仓库、SQLite WAL、JSONC 安装/逐字节还原与只读会话补全测试）、Node JS 插件测试（断言零 `argv` 密钥）及打包 E2E。
- **尚待在真机上完成端到端手感验收（`scripts/smoke.sh`）**。

## 46.0.0 — Diff（改）

Agent 自己跑完以后，你回来的第一个问题不是「做完了没有」，而是「**改了什么，能不能收**」。以前 Pulse 只能转述 Agent 自己的话，用命令行写的文件一个也数不到。这一版直接去问 Git。

### 真实改动

- 每个结果写明**改了几个文件、加减多少行、提交了没有**。数字来自 Git，九个 Agent 都有，不管文件是编辑工具写的还是命令行写的。
- 拉下来的、别人的提交不算；之前就改了、这一轮没碰的也不算。
- **没有改动就直说**：「这个仓库里没有文件改动」。
- 横幅里也有同一句。

### 看改动

- 点结果里的「看改动」，或按 **⌘Y**：一个窗口，左边是文件，右边逐行是改了什么。只读。

### 撞车提醒

- 两个 Agent 同时在一个文件夹里干活时，两行都写明；做完后也会说「改动里可能有它的」，因为 Git 分不出是谁改的。
- 在不同 worktree 里改了同一个文件，会点名是哪个 Agent、哪个文件。

### 改了一条规则

- 以前 Pulse 只在你点击时才运行别的程序。现在每轮结束时会自动运行 Git：只读，不写仓库、不连网，也不运行仓库配置里写的任何程序（Agent 能在沙箱里改那份配置，Pulse 在沙箱外）。
- 项目放在「文稿」「桌面」「下载」里时，macOS 第一次会问 Pulse 能不能读这个文件夹。不允许也能用，只是没有这些数字。

### 看不到、分不清的

- Git 忽略的文件看不到；不是 Git 仓库的文件夹没有这些数字。
- 这一轮碰过的文件里，你之前就没提交的改动会一起算进来。
- Pulse 没在运行时结束的结果，不自动给数字，但「看改动」还能点。

### 验证

- 改动的算法用真实的 Git 仓库测过：命令行写的、新建、删除、提交、改写提交、撤销、变基、切分支、多个 worktree，以及仓库配置里藏了程序的情况。
- **还没有在真机上运行 `scripts/smoke.sh`**（新增第 ⑨ 步）。

## 45.0.0 — Kept（留）

44 版把重心换成「有结果了」。这一版让结果**留得住、说得全、去得到**：Agent 说的最后一段话不再被截断，会话没了结果还在，没有终端的会话也有办法接回去。

不兼容之处：事件日志升到 v11，会话快照换了版本。升级后旧日志不再读取，从空的开始——升级那一刻托盘里还没看过的结果会消失，请先看完再升级。OpenCode 和 Pi 的插件有改动，设置里会显示「需要更新」，点一下即可；其他 Agent 不用动。

### 结束语留全

- **最后说的话留到 2 KiB，换行照留**。以前压成一行、最多 200 字，横幅只显示前 160 字——「还有两个测试没过，要我继续吗？」这种写在最后的话正好被截掉。更长的省掉中间，开头和结尾都在。
- **卡片**：放不下时显示开头几行和最后一行，点「显示全文」（或按空格）看全部。Markdown 记号去掉，列表照样是列表。
- **横幅**：第一句加最后一句。
- **OpenCode 的结果现在也有它最后说的话**（1.x 与 2.x）。

### 会话没了，结果还在

- 进程退出、终端被关、Mac 重启，或厂商只说「会话结束」而没说是你结束的，**没看过的结果都留着**，直到你看过或满一天。以前它们跟着会话一起消失，等于从没告诉过你。
- 你自己结束的（`/clear`、在提示符退出、登出、换到别的会话、归档）照旧立刻离开。
- 去终端没成功，不再算你看过了。
- 进程没了的结果，点「去终端」只有 iTerm2 和 Warp 还能回到原来的会话，其他终端只激活 App：tty 和 tmux、Zellij、WezTerm、kitty 的编号会给后来的终端用，照旧去会到错的地方。

### Claude 的后台会话

- `claude --bg` 和 agent view 里的会话在行上标明「后台」。它们没有终端，所以主按钮是**「复制接入命令」**（`claude attach <id>`），粘贴到任意终端就能接上。Pulse 不替你开终端，也不替你敲。
- 管着它们的后台服务和备用进程不再冒充「已发现」的会话。
- 后台服务自己重启会话时，没看过的结果不会被清掉。

### Codex 桌面版

- 点一下直接打开那个对话（`codex://threads/<id>`），不再只是把 App 调到前台；打不开时退回激活 App。

### 没做的

- macOS 27 的菜单栏扩展界面仍没采用：要先在装了 27 的真机上看过现状再决定。
- Copilot、Droid、Antigravity 的结束事件里没有它最后说的话，结果里也就没有。

### 验证

- Claude 后台会话的进程结构、环境变量和接入命令，在 Linux 上用真实的 Claude Code 2.1.358 跑过。Codex 的链接只有官方文档为证，没有在 Mac 上点过；OpenCode 的事件按它的源码核对，没有实际运行。
- **还没有在真机上运行 `scripts/smoke.sh`**。

## 44.0.1

- **「改了几个文件」不再多算**：Codex 一次改多个文件时，以前会把「a.swift (+1)」这样的说明也当成一个文件。
- **关掉「长任务做完时通知我」立刻生效**：静音期间攒下、还没发出的结果，关掉之后不会在静音结束时再发出来。
- **切换应用不会误标「看过了」**：要在同一个应用里停留约两秒才算；以前从浏览器很快切到终端，也可能算上前一个应用的时间。

由 44.0.0 合并后完成的自动代码评审发现，已补测试。未在真机上跑过 `scripts/smoke.sh`。

## 44.0.0 — Done（成）

编码 Agent 现在默认自己跑到底（Claude Code 与 Codex 的 auto 模式、OpenCode 的默认全放行），很少再停下来要批准。人回来找它，多半是因为**有结果了**。这一版把 Pulse 的重心从「等你批准」换成「有结果了」，删掉原地审批，并重做了托盘与设置。

不兼容之处：原地审批整个没有了；`pulse.sock` 只剩唤醒与「终端是否在最前」两种消息；会话快照换了版本（旧快照忽略，从日志重放）；Claude 的 `PermissionRequest` hook 改为后台运行，Pulse 会把旧的标为「需要更新」。事件日志仍是 v10，设置文件只多一个键。

### 结果

- **做完了是蓝灯**：实心蓝加白勾；出错了是白叹号。只要有没看过的结果，别的会话还在跑也是蓝灯；需要你时仍是红灯。
- **结果留到你看过为止**，最多一天。以前 30 分钟后就悄悄变成「最近」。
- **长任务做完会通知**：跑了两分钟以上、或以错误结束的回合发一条没有声音的通知，一起到的合成一条；终端就在最前、托盘开着、启动时已在的都不发，静音期间的攒到最后合并发。按钮是「前往」「看过了」。设置里可以关掉。
- **结果说清这一回合做了什么**：最后的话、用时、改了几个文件、被 auto 模式拦下几次、是否还有后台任务。只写事件说过的。
- 切到一个应用、停留约两秒，而那个应用里只有这一个会话时，它的结果算看过了。

### 判断

- **Claude 还有后台子代理时不算做完**：`Stop` 说还有后台子代理、工作流或 MCP 任务时，这一行仍是运行中；只剩后台 shell、监视或定时任务时算做完，并注明。
- **Claude 的任务清单**（`TaskCreate` / `TaskUpdate`）也能显示进度，和 `TodoWrite`、Codex 的计划一样。
- **几个子代理同时在问，要逐个答完才熄灯**：以前后一个提问会盖掉前一个，答了一个红灯就灭了。

### 删掉原地审批

- 托盘与横幅上的「允许」「拒绝」、危险命令判断、`--decide` 都删了。Claude Code 和 OpenCode 的权限请求和别的 Agent 一样：亮红灯、写原话、一键回终端。
- 好处是 Claude 的权限提示不再等 Pulse：以前要等它答复、最长两分钟。旧的 OpenCode 插件在更新之前若还来问，得到的是沉默，它会照常显示自己的提示。

### 界面

- **托盘重做**：标题是任务，不是状态词；Agent 图标带状态角标；等待和最新的结果是卡片，其余两行一个；安静的折叠成一行；顶部一句话说最要紧的；有计划的会话显示细进度线；底部是「Pulse 设置…」。卡片用中性底色，颜色只留给状态和主按钮。
- **键盘**：↩ 永远是去终端，⌘D 是「看过了」或「忽略」并跳到下一个，⌘C 复制原话。
- **设置改成标准的三页**（通用、Agent、关于）：每个 Agent 一个开关，诊断信息收起来，出了问题再看。

### 修复

- 装好 hook 之后你自己改过配置、又再装一次，卸载时不会再把你的改动一起还原掉。
- 卸载时配置文件写不进去，不再丢掉安装记录，下次仍能逐字节还原。

### 没做的

- macOS 27 的菜单栏扩展界面没有采用：公开文档没说清它的锚点、窗口和按键行为，也没法在真机上验证，仍用系统弹出框。

### 验证

- CI 的 macOS 构建、全部测试、端到端脚本与 QA 截图；**这次没有在真机上运行 `scripts/smoke.sh`**。

## 43.0.1

- **回车不再一次放行多条命令**：OpenCode 的一次 bash 权限请求带多条普通命令（如 `git status`、`npm test`）时，以前每条都普通就算「快捷放行」，回车会整体通过。现在快捷放行只认恰好一条命令，多条要在托盘里看过再点「允许」。由发布后的代码审查发现，已补测试。未在真机上跑过 `scripts/smoke.sh`。

## 43.0.0 — Sure（稳）

把 42.0.0 之后全面复查找到的问题一次修完：审批更难被骗、一个对话一行的规则补齐了漏洞、各 Agent 的识别更准、界面和发布流程收干净。hook 与 app 之间的 `pulse.sock` 判断请求多了一个字段（`quickAllow`），新旧两端不能混用；托盘对一个请求的答复改为按请求 id 而不是按会话；Copilot 的子代理开始改由主 Agent 说出。这些是协议和行为上的不兼容，所以是 major。事件日志仍是 v10，设置不变。

### 审批

- **OpenCode 的一次权限请求不再问两遍**：插件自己的 `--decide` 子进程负责发起判断，同一事件的观察行只通知托盘刷新。以前两条路径都会向 Pulse 要答复，第二个请求会把第一个顶掉。
- **快捷放行只认「一条看得完整的普通命令」**：Write、Edit、MCP 调用卡片上只显示目标、不显示内容，一律要点「允许」；回车和横幅上的「允许」现在只对单条、没有 `;`、`|`、`&&`、`$( )`、重定向、引号、通配符，也不是 `sh -c`、`env`、`xargs`、`python -c` 这类会去跑别的东西的命令生效。其余命令照样能在托盘里点「允许」，只是要你看过再点。
- **危险命令更难绕过**：`sh -c 'rm -rf ~'`、`\rm -rf ~`、`rm --recursive --force`、`bash -c "sudo …"`、`git push --mirror / --delete / :branch`、`git branch -D`、`curl … | sudo bash`、`shutil.rmtree`、`kubectl delete`、`terraform destroy` 等都会标红；`> /dev/null` 不再误报。
- **答复认准是哪一个请求**：托盘按钮、回车、右键菜单都带上请求 id。同一会话里换了一个新请求时，旧卡片上的点击不会答复新请求。
- **答复真正写到 Agent 才算送达**：写 socket 失败时不再当作已答复，行保持红色。
- **OpenCode 请求被截断时会说出来**：超过 4 条或单条超过 500 字的命令列表会带上 `truncated`，这样的请求不能快捷放行。
- **在 Pulse 里答复之后，同样的请求再来一次就是新请求**：以前紧接着的同一个请求会被当成回声吞掉，Agent 会一直等。

### 一个对话一行

- 一个进程只跑一个对话的 Agent（Claude、Codex、Copilot、Pi、Qwen）：它当前的对话即使被你忽略、或者久没动静，也一直留在托盘，直到进程退出。以前 15 分钟后会消失，同时还占着进程，终端就既不显示会话、也不显示「已发现」。
- 「当前对话」按最近一次开始或干活来算；忽略一个旧的等待，不会让旧对话顶掉新对话。
- 其余 Agent（Cursor、OpenCode、Antigravity、Droid）一天没动静的会话照常清理，不再因为进程还活着而永远留着。
- Droid 子代理的子代理也并入最上层的对话；子代理自己的进程号不再改写对话的进程。
- 时间晚于现在太多的行不再教会 Pulse 子代理关系；「未采用」的行不改变任何状态。

### Agent 识别

- 一次性运行的识别补全：`codex exec`、`cursor-agent -p`、`copilot -p` 也只记一条「未采用：没人能看到提示」。参数按整段或 `--flag=value` 认；`exec` 这类子命令只认第一个位置，提示里出现的同一个词不算。
- Antigravity 的 `Stop` 带 `fullyIdle: false` 时，表示还有后台任务在跑，记为「后台任务运行中」，不再当作你的回合。
- Copilot 的 `subagentStart` 由主 Agent 说出，子代理的类型写在 `type` 里。以前它用子代理的名字当说话人，之后这个名字再也不会出现。
- Pi 的排除名单只看程序名本身：装在 `/Users/pixel/…` 下的 Pi 不再被当成别的程序。
- 厂商文档地址更新：Factory 的 hooks 文档移到 docs.factory.com；Cursor 的 hooks 文档现在跳到 docs.grok.com（Grok 的 Agents Window 读同一个 `~/.cursor/hooks.json`，它的 hook 按 Cursor 显示）。

### 安装与本地文件

- 你和 Pulse 共用的 matcher 组（同一个 `hooks` 数组里既有你的 hook 也有 Pulse 的）：移除时只拿掉 Pulse 的那一条，你的保留。以前整组一起删掉。
- 写 Agent 配置时，临时文件从一开始就是原文件的权限（新文件 0644），写完、落盘、再原子替换。
- `events.tsv` 不跟随符号链接，也不接受普通文件以外的东西。
- tmux 跳转只接受 `%数字` 形式的 pane 和绝对路径的 socket。
- 脱敏补上 `PGPASSWORD`、`MYSQL_PWD`、`curl -u 用户:密码`、`Authorization: Basic`、GitLab `glpat-`、Hugging Face `hf_`、Google `ya29.` 令牌。

### 界面

- 「好了」的行不再把最后一句话在标题和副标题里各说一遍：标题写「好了」，副标题写它最后说的话。
- 空托盘不再两次写「当前没有编码 Agent」：顶部写 Pulse，下面一次。
- 不能跳转终端的行不再是按钮，读屏也不会把它报成按钮；行的第二行与第一行相同时不再重复（「已发现」、没有话的「好了」）。
- 设置：显示 hook 的总体状态（已安装几个、哪个失败）；从菜单打开某一节时第一次也会滚到那里；读取各 Agent 配置挪到后台，打开设置不再卡住；安装或移除之后关闭开关的状态立刻刷新。
- 退出时（包括注销）写一次快照，下次启动重放更少；应用反复激活时最多每 5 秒向系统确认一次通知和登录项状态。

### 精简

- 删掉 126 条已经没有界面使用的文案（详情页、时间线、横幅设置、悬浮灯塔、分组、筛选等旧功能留下的）。
- 删掉过期的 Homebrew Cask 模板（发布时会按版本生成）、没有调用方的代码和过时注释。

### 发布流程

- 所有 GitHub Actions 固定到提交哈希。
- 手动发布填写的版本号通过环境变量传入，不再拼进脚本。
- `[release]` 只认提交的标题行。
- 打包后删除签名用的临时钥匙串、证书和公证密钥。
- Homebrew Cask 要求 macOS 26（Tahoe），描述改为九个 Agent。
- CI 的编译缓存只在代码变化时重建。

### 验证

- CI 的 macOS 构建、全部测试和 QA 截图；**这次没有在真机上运行 `scripts/smoke.sh`**。

## 42.0.0 — One（一）

一次针对「一个任务显示好几行」和一批深层 bug 的彻底整理。托盘现在只列**还活着的对话，每个对话一行**。快照格式变了：升级后第一次启动会丢掉旧快照、从事件日志整个重放一次（不迁移，也不需要迁移），所以是 major。

### 一个对话一行

- **结束了就离开**：会话一结束（进程退出、`end`、`/clear`、`/new`、切换到别的会话）就立刻从托盘消失，不再留一个「已结束」的行陪着新会话 45 分钟。这是「一个任务好几行」最常见的来源：在同一个终端里 `/clear` 或重开 Agent，旧行和新行并排。
- **同一个进程只列最新的对话**：Claude、Codex、Copilot、Pi、Qwen 一个进程只跑一个对话，同一个进程上更早的对话不再单独成行，除非它还在等你。
- **停在提示符的对话跟着进程走**：以前一个空闲的终端 75 分钟后从列表消失，24 小时后又以「已发现」的灰行回来。现在只要进程活着，它就一直是安静的一行；进程退出就离开。一个进程跑多个对话的 Agent（Cursor、OpenCode 等）和不知道进程的会话，停在提示符 15 分钟后离开（原来 45 分钟）。
- **Droid 子代理并入调用它的对话**：Droid 的 Task 子代理是它自己的会话。以前它单独占一行，它的权限请求让那一行变红，你的那行却还写着「运行中」。现在它说的一切都算调用它的对话、由子代理说：不另起一行，它的提问在你那一行变红，它结束不算你的回合结束。
- **脚本里的一次性运行不成行**：`claude -p`、`qwen -p`、`pi -p`、`droid exec` 这类没人坐在前面的运行（脚本、Git hook、另一个 Agent 的工具调用）只记一条「未采用：没人能看到提示」，不再每次多出一行「好了」。
- **陈旧的会话不再吞掉新进程**：一个不知道进程、已经不在列表里的旧会话，不会再因为同一个终端名或同一个文件夹，把一个新开的 Agent 进程「认领」走。
- **项目不跟着 `cd` 跑**：Agent 的工具在别的目录里跑一下，这一行的项目和分支不再跟着变；只有你的提示或会话开始才会改。

### 判断与横幅

- **在 Pulse 里点了允许或拒绝，灯立刻离开红色**：以前要等那个工具跑完（`npm test` 跑 3 分钟，就红 3 分钟），这期间托盘还给一个已经回答过的请求显示「去终端 / 忽略」。现在 Agent 收到答复的那一刻，这一行就回到「运行中」。
- **没送达的答复不算答复**：请求已经交还终端时，你点的允许或拒绝不会再让横幅消失、让你以为已经允许了；行保持红色，提示还开在终端里。
- **过期横幅上的按钮不再是空按钮**：请求超时或已交还终端后，再点横幅上的「允许 / 拒绝」会打开托盘、定位到那一行，而不是什么都不发生。

### 可观测

- 安静的行说清楚自己：停在提示符的写「停在提示符」和它最后说的话，没动静的写最后一步，被忽略的写「已忽略等待」，并都带上次听到它的时间（「12 分钟前」）。以前一律是「最近」，没有时间；没有标题的安静行甚至写着「运行中」。

### 更快、更稳

- 判断「会话的进程还在不在」的检查（每个活着的会话一次 `proc_pidinfo` 加一次 argv 读取）从主线程挪到后台，和进程扫描一起做。
- 「已发现」的进程行也跟随退出事件：关掉终端，那一行立刻消失，不再等下一次扫描（最长 5 到 10 分钟）。
- 危险命令的 15 条规则只编译一次；行标题的判断只在标题变化时做一次，不再在排序和每次重绘里反复跑正则。
- 超过 1 MiB 的 hook 负载（编辑大文件、长输出）不再整条丢掉：从开头读回会话、目录、事件和工具名，这一步照常回答对应的请求，红灯不会因此卡住。

### 安装

- 厂商自己改过配置文件（比如 Claude 的 `/hooks` 界面）之后再点「安装」，不再丢掉第一次安装时记下的原文件和 Pulse 建的文件夹；移除时仍能按记录还原。
- hook 命令里的启动器路径按 shell 需要加引号：路径里有 `$`、反引号、`"` 或 `!` 时用单引号，不会被 shell 展开。

### 验证

- CI 的 macOS 构建、全部测试和 QA 截图；**这次没有在真机上运行 `scripts/smoke.sh`**。

## 41.4.0 — Hush（轻声）

一次只动界面的打磨：托盘和设置都更接近 macOS 自己的样子——颜色只留给灯，文字回到系统的文字颜色，危险的东西才有边框，次要的操作收进菜单。**事件日志仍是 v10，设置文件不变，行为不变**，所以是 minor。

### 托盘

- **顶部计数**：不再是一串彩色粗体字，改成「灯 · 数字 · 状态词」。颜色由小灯承担，数字用等宽数字，状态词是次要文字，读起来像系统菜单而不是记分牌。
- **等你批准的卡片**：去掉常驻的红色描边和嵌套的红色底块，只留一层很淡的红色底；选中时底色加深，和菜单的悬停一致。只有危险命令才有红色描边，危险提示改成一行红色图标加文字。命令区换成更深一层的系统填充，和卡片分开。
- **按键提示只在选中的卡片上出现**（↩、⌫、⌘↩），因为键盘只回答这一张；其他卡片的按钮只写字。复制按钮改成次要颜色。
- **会话行**：小灯和 Agent 图标对齐标题的基线，第二行和提醒行直接对齐项目名，不再靠写死的缩进；去掉标题里的「·」分隔，时间用三级文字。

### 设置

- 全局快捷键的组合键从无标题的分段控件改成带「快捷键」标题的弹出菜单。
- 静音通知从两个并排的按钮改成一个弹出菜单（关闭 / 30 分钟 / 1 小时）；静音中仍显示剩余时间和「恢复通知」。
- 「全部移除」不再紧挨着「全部安装」，收进右侧的 ⋯ 菜单并标为破坏性操作；每个 Agent 行只显示它需要的按钮（安装或更新），「移除」在该行的 ⋯ 菜单里。Agent 名称改用常规字重，和系统设置的列表一致。
- 忙碌时整行一起变灰，而不是逐个按钮。

### 验证

- CI 的 macOS 构建、全部测试和 QA 截图通过；**这次没有在真机上运行 `scripts/smoke.sh`**。

## 41.3.0 — Chorus（合唱）

逐个严肃评估了主流编码 Agent：标准是有官方文档写明的 hook、能只听不拦，并且「需要你」来自厂商自己的阻塞事件。这次新增两个都会变红的 Agent：**Qwen Code** 和 **Factory Droid**，名单变成九个。**事件日志仍是 v10，设置文件不变**，所以是 minor。

### 新增 Qwen Code

- 装到 `~/.qwen/settings.json` 的 `hooks`，形状和 Claude Code 一样；每一条都在后台运行（`async`），Qwen 不会读到 Pulse 的任何决定。
- **会变红**：权限对话框弹出时的 `PermissionRequest`，以及同时发出的 `permission_prompt` 通知。之后同一工具跑完，红灯就熄灭。回答永远在 Qwen 自己的对话框里，Pulse 只是告诉你它在等。
- 每一步的工具和命令都看得到，失败的步骤带上错误的第一行；你中断工具时记为「已停止」；API 错误或死循环结束的回合记为失败；子 Agent 的开始和结束不会动你那一行。
- `qwen -p` 运行时没人能看到对话框，不会变红；`disableAllHooks` 打开时，设置里会写明。
- 能改变 Qwen 行为的事件一律不装：`PreToolUse`、`MessageDisplay`、`UserPromptExpansion`、`PostToolBatch`、`PreCompact` 和待办事件。

### 新增 Factory Droid

- 装到 `~/.factory/settings.json` 的 `hooks`，文件里你自己的 `hooksDisabled` 等内容原样保留。
- **会变红**：执行工具前请你批准时的 `permission_prompt` 通知，以及要你填写结构化输入时的 `elicitation_dialog` 通知；工具跑完、你发出新提示或回合结束时红灯熄灭。
- **owner 认可的第四个例外**：Droid 没有后台 hook，每个都是同步的、本可以返回决定。Pulse 的启动器把它的输出全部丢弃、一律退出 0，所以不会替你做任何决定，也不会往模型里塞任何文字。能拦工具的 `PreToolUse` 和能拦压缩的 `PreCompact` 不装。
- Task 子 Agent 在 Droid 里是独立会话，在 Pulse 里也是单独一行，永远不会改变你那一行的状态。`droid exec` 一次性运行时不会变红。

### 评估了但这次没有加

- **Gemini CLI**：官方文档写明它已在 2026-06-18 由 Antigravity CLI 取代，Antigravity 已经支持。
- **Windsurf**：已并入 Devin Local，hook 文档还在迁移。
- **Kiro CLI**：配置格式正在 2.x 和 3.x 之间迁移。
- **Cline**：hook 要在它的面板里手动启用，而且它是编辑器插件，Pulse 认不出它的进程。
- **Amp**：没有官方 hook 文档。
- **Kimi Code CLI**：事件表和等待事件都还没核实。

### 已知限制

- Droid 的 `~/.factory/hooks.json`（它的 `/hooks` 菜单保存在这里）里定义的事件会替换 `settings.json` 里的同名事件，Pulse 的那一条就不会运行，设置里会显示「已安装——还没有听到事件」。
- 一个已获批准但执行失败的 Droid 工具不会触发 `PostToolUse`，红灯要等回合结束或你发出下一句话才熄灭。
- Qwen Code 与 Droid 的格式来自各自的官方文档（2026-12-15 核对），没有录过真机负载；未核实的字段写在 `docs/vendor-formats.json` 的 `unverified` 里。
- **由 owner 决定直接正式发布**：没有在真机上跑过 `scripts/smoke.sh`；分发包仍是 ad-hoc 签名、未公证的 `preview` 构建。

## 41.2.0 — Gravity（引力）

第七个 Agent：**Google Antigravity**（App、`agy` CLI、IDE 共用一份 hook 配置），并把 41.1.0 写明的两条已知限制修掉。**事件日志仍是 v10，设置文件不变**，安装器多了一种「只占共享文件里一个具名成员」的写法，所以是 minor。

### 新增 Antigravity（owner 决定，推翻 30.0.0「不引入 Antigravity」）

- 安装到 `~/.gemini/config/hooks.json` 里一个名为 `pulse` 的成员：文件里别的内容一个字节都不动，移除时逐字节还原（文件是 Pulse 新建的就连文件一起删）；同名成员不是 Pulse 写的就拒绝安装、也绝不删除。
- 听 4 个事件：`SessionStart`（会话开始）、`PreInvocation`（每次调用模型前：在跑）、`PostToolUse`（每个工具之后：步骤，命令 / 文件 / MCP 一眼可见，出错的步骤标红字）、`Stop`（回合结束：好了；你取消的是「已停止」，系统错误是失败的回合）。不装能拦截工具的 `PreToolUse`，也不装 `PostInvocation`。
- **Antigravity 的 hook 不报告「在等你」**：它没有通知或权限事件，所以 Antigravity 的行只会是绿灯和「好了」，**永远不会变红**——和 Codex、Cursor 一样，设置里如实写「这个 Agent 不报告等待」。
- 子 Agent 不是你：同一会话里子 Agent 的事件按 `rootConversationId` 归到主会话下，子 Agent 的结束不会把你的回合标成「好了」。
- **owner 认可的例外**：Antigravity 的每个 hook 都是同步的，且都能返回决定。Pulse 的启动器把这些 hook 的标准输出全部丢弃、一律退出 0，所以不可能替你做任何决定；代价是每次调用模型前多一次毫秒级的 hook。
- 格式来自 Antigravity 官方文档（2026-12-15 核对），没有在真机上录过真实负载；CLI 的可执行文件名 `agy`、旧版本是否带 `rootConversationId` 等写在 `docs/vendor-formats.json` 的 `unverified` 里。

### 打磨原地审批

- **切到终端，Claude 的原生提示立即出现**：请求到达后你才切到那个终端（或者它跑在 tmux 里、到达时判断不了），以前要等你点「终端」或等约 2 分钟超时；现在只要终端一到前台，Pulse 就立刻让路。
- **不发数据的连接再也卡不住界面**：每个连接的第一帧改在独立队列上读，点「允许」时不会再被一个半开的连接拖住最多 1 秒。
- 取消先于请求到达时不再留下点不动的卡片；socket 文件从创建那一刻就是 0600。
- 托盘里的按钮换回系统标准控件：macOS 26 上它们自己就是 Liquid Glass 的样子，内容层不再自己画玻璃（不叠玻璃）。

### 其他主流 Agent 的评估（这次没有加）

按 Pulse 的硬约束评估——只装官方文档写明的、不拦截的 hook；红灯只来自厂商自己的「等你」事件：

- **能变红、建议下一批加入**：**Qwen Code**（`~/.qwen/settings.json`，有 `Notification` 的 `permission_prompt` 与 `PermissionRequest`）、**Gemini CLI**（`Notification` 的 `ToolPermission`，只观察不拦截；30.0.0 因用户迁往 Antigravity 被删）、**Factory Droid**（与 Claude 同形的 `~/.factory/settings.json`，`Notification` 的 `permission_prompt`）。
- **只能绿灯 / 好了**：Windsurf（Cascade hooks）、Kiro CLI（2.x / 3.x 配置格式正在迁移）、Cline（hook 是按事件命名的可执行文件，需要在它的面板里手动启用）。
- **暂不支持**：Amp（只有插件，没有官方 hook 文档）；Kimi Code CLI（事件表与等待事件未核实）。

### 已知限制

- Antigravity 不会变红：它的 hook 里没有「等你」的事件，Pulse 不猜。
- **由 owner 决定直接正式发布**：没有在真机上跑过 `scripts/smoke.sh`，Antigravity 也没有在真机上验证；分发包仍是 ad-hoc 签名、未公证的 `preview` 构建。

## 41.1.0 — Glass（琉璃）

对 41.0.0 的深度复查：原地放行/拒绝的方向是对的，但它把「只看不动」变成了「能替你按下允许」，安全边界就必须一处不漏——这次修掉了复查找到的会让人「批准了没看到的东西」的几处问题，并把界面整体换成 macOS 26 的 Liquid Glass。**事件日志仍是 v10，设置文件不变**；本机 socket 只多一种可选请求，所以是 minor。

### 只需 macOS 26

- 最低系统改为 **macOS 26**，不再为旧系统保留任何分支。
- 托盘就是系统的 Liquid Glass 弹出框，内容不再自绘底色：分层填充（`.quinary` / `.quaternary`）在玻璃上保持通透，圆角与弹出框同心；字号回到系统文字样式（行文 13pt，和菜单一致），不再用圆体。
- 等待卡片的「允许 / 拒绝」是玻璃按钮（允许为醒目样式；高危命令的允许不醒目、不响应 `↩`），右上角「更多操作」是圆形玻璃按钮；空托盘用系统的 `ContentUnavailableView`。
- 设置的每一行用系统的 `LabeledContent` 对齐，按钮回到常规尺寸。

### 原地审批：堵上「批准了没看到的东西」

- **旧横幅不会再批准新请求**：横幅的「允许 / 拒绝」此前只认会话，同一会话里来了新请求（并行子 Agent、OpenCode 同一根会话的第二个询问）后，点旧横幅会批准新的那条——哪怕它是 `rm -rf`。现在横幅带着它展示的那一条请求的身份，对不上就不作答，改为打开托盘让你看清当前的请求。横幅上的「允许」在锁屏时需要先解锁。
- **高危判断看原文**：此前先脱敏、再截到 4096 字符才判断是否高危，一段长 heredoc 后面的 `rm -rf ~` 会被截掉而不标红、还能按 `↩` 放行。现在在原文上判断。高危规则补上 `/bin/rm -rf`、`/usr/bin/sudo`、`git push origin +main`、`bash <(curl …)`、`chmod 0777`、`find … -delete`。
- **只有完整显示的 shell 命令才能在横幅上放行**：Write / Edit 只显示了路径、MCP 调用只显示了名字，内容从未给你看过——此前它们因为「短、单行」反而可以在横幅上一键允许。现在它们只能在托盘里审阅。
- **从 41.0.0 之前升级的 Claude 安装会提示「需要更新」**：旧安装的 `PermissionRequest` 仍带 `async`，Claude 不读异步 hook 的输出，于是在 Pulse 里点「允许」什么也不会发生、红灯却熄了。现在设置把它标为需要更新，点一次就改成同步。
- **OpenCode 的决定不再丢**：插件改为在子进程输出读完（`close`）后再读结果，而不是进程退出（`exit`）时。
- **脱敏补漏**：`AWS_SECRET_ACCESS_KEY=…`、`DB_PASSWORD=…` 这类带前缀的名字、`--password xxx`、`mysql -pxxx` 现在都会打码——托盘会显示 4096 字符的完整命令，这比以前更要紧。

### 修复 41.0.0 的回归

- **「你正看着的那个窗口」又能判断了**：41.0.0 把 hook 换成不链接 AppKit 的 `pulse-hook` 后，再也没有记录提示是否在最前面，于是你看着终端完成的回合也会发「好了」横幅、已经在眼前的等待也会弹横幅。现在 `pulse-hook` 通过本机 socket 问正在运行的 Pulse（最多等 250ms；Pulse 没开就记「不知道」，从不当作证据）。
- 启动器只让 Claude 的 `PermissionRequest` 向标准输出写字，其余 hook 一律静默（41.0.0 去掉了这一保护）；找不到 `pulse-hook` 时 `--decide` 直接退出，不会从 OpenCode 里拉起 Pulse 的界面。

### 已知限制

- 终端在请求到达后才被你切到前台、或 Agent 跑在 tmux / screen 里时，Claude 的原生提示仍要等你在 Pulse 里点「终端」或超时（约 2 分钟）才出现。
- 一个连上 socket 却不发数据的客户端最多会占住 socket 队列 1 秒。
- **由 owner 决定直接正式发布**：没有在真机上跑过 `scripts/smoke.sh`，Liquid Glass 的观感只经过 CI 编译、测试与端到端检查；仓库未配置 Apple Developer ID 凭据，分发包仍是 ad-hoc 签名、未公证的 `preview` 构建。

### 发布流程

- **不再有预发布**：去掉 `[prerelease]` 标记、`[promote]` 提升流程和 `release.sh --prerelease`。每个版本发布即为正式版并成为 Latest；是否在真机上验证过照实写进 CHANGELOG。

## 41.0.0 — Decisive Minimalism（一锤定音）

彻底推翻重建：**从「只看不动」的状态灯，进化为「一眼看到、原地放行/拒绝」的极简权限与状态中心**，同时大刀阔斧删掉 40.x 累积的冗余界面与设置。设置结构、事件流传输与 Claude Code / OpenCode hook 契约有重大变化，因此升主版本 `41.0.0`。

### 原地放行 / 拒绝（Claude Code & OpenCode）

- **本地 0600 Unix Socket 实时通道（`pulse.sock`）**：零网络依赖（纯 POSIX `AF_UNIX`），事件直达与交互审批走同一条本机私密管道；`pulse-hook` 剥离 AppKit 依赖，冷启动保持毫秒级。
- **Claude Code 原生同步审批**：`PermissionRequest` 改为同步 hook（`timeout: 120`，不设 `async: true`），用户在 Pulse 内点「允许（`↩`）」或「拒绝（`⌫`）」时立即向标准输出返回官方 `hookSpecificOutput.decision` JSON；用户当前正在终端前台、超时、未点或退出 Pulse 时静默返回空输出并退出 0，无缝回退到 Claude 原生终端提示，永不卡死会话。`AskUserQuestion` / `ExitPlanMode` 等交互问答保留在终端处理。
- **OpenCode（1.x 与 2.x）异步双线审批**：插件在收到 `permission.asked` 时后台拉起 `pulse-hook --decide` 等待人工表态，1.x 通过 `client.permission.reply({ reply: "once" | "reject" })`、2.x 通过 `ctx.permission.reply({ decision: "once" | "reject" })` 回传；若用户在 OpenCode TUI 里先操作，`permission.replied` / 回合结束立即终止等待进程，绝不重复提交。
- **安全护栏与完整原文**：
  - 托盘内展开显示完整命令原文（最多 4096 字符并自动脱敏密钥），可滚动查阅，绝不对着截断摘要盲批。
  - 高危命令（`rm -rf`、`git push --force`、`git reset --hard`、`sudo`、`curl | sh`、`DROP TABLE`、`chmod -R 777` 等）强制标红警示，禁用 `↩` 快捷键盲批，且**禁止**在通知横幅里直接放行。
  - 系统通知横幅仅在「非高危、单行、≤ 96 字符且无截断」时提供原生「允许 / 拒绝」按钮；其余请求通知仅保留「查看」，点开在托盘里审阅完整原文。
- Codex、Cursor、Pi、Copilot CLI 保持严格只读观察与一键跳转终端，不伪造红灯，也不内置任何自动审批规则。

### 极致瘦身：把复杂度砍回骨架

- **单一 408pt 平铺托盘**：删除会话详情页（`SessionDetailView`）、回合工具/文件摘要（`TurnDigest`）、悬浮等待灯塔（`FloatingBeacon`）、并发文件冲突检测（`SessionConflicts`）、托盘搜索筛选、按项目分组、`⌘1–⌘9` 角标与 `⌃⌥⌘↩` 直跳快捷键。
- **单时钟驱动**：列表级单一 `TimelineView` 替代每行独立定时器，修复多会话 `N+1` 刷新开销；每个等待行直接内联呈现完整审批卡片，其余运行中与「好了」会话保持安静单行。
- **设置缩减为 4 项核心控制**：仅保留「开机启动」「全局快捷键」「通知与勿扰静音」「Agent 连接与诊断」；旧版 `settings.json` 中的历史字段读取时自动忽略，不再写回。

### 已知限制

- 仅 Claude Code 与 OpenCode 支持原地 Allow/Deny；其余 Agent 仍需点击「终端（`⌘↩`）」回到宿主处理。
- **未经真机验证，由 owner 决定直接正式发布 `41.0.0`**：没有在真机上跑过 `scripts/smoke.sh`；仓库未配置 Apple Developer ID 凭据，分发包是 ad-hoc 签名、未公证的 `preview` 构建。

## 40.3.0 — Reach（达）

把「一个 ↩ 就到提示」做到主流终端都成立，用真实的 Agent 每晚验证红灯，并把「打扰」收成一处——**事件日志仍是 v10**（落地字段多一个可选键），设置文件可读旧版，所以是 minor。

### 一个 ↩ 落到准确的地方

- **Ghostty 1.4+ 直达那个分屏**：Ghostty 1.4 的 AppleScript 字典给每个终端加了 `tty`，Pulse 按会话的 tty 找到它并 `focus`，切到那个分屏、带前它的窗口（第一次前往时 macOS 询问「自动化」，设置 → Hooks 里多一行 Ghostty 的授权状态）。更早的 Ghostty 没有 `tty`，找不到就照旧打开应用。
- **Warp 直达那个窗格**：Warp 会在每个窗格的 shell 里放一个指回它自己的链接 `WARP_FOCUS_URL`（`warp://session/<uuid>`）。hook 记下它（只认 Warp 的确切格式），前往时打开这个链接，Warp 自己切到那个窗格——不需要任何权限。没有这个链接的 Warp 照旧打开应用。
- **编辑器里的终端如实说「打开项目窗口」**：VS Code、Cursor、Zed、JetBrains 本来就是带前这个项目的窗口，但之前一律说「打开应用」。现在落地精度分三级——准确 / 窗口 / 应用——按钮写「打开项目窗口」，落到后提示终端面板需要你自己点开；报告里写 `go window`。不装编辑器扩展、不用辅助功能模拟点击：编辑器没有不装扩展就能选中某个终端面板的接口。

### 用真实的 Agent 验证红灯

- 新增 `scripts/agents_e2e.sh` 与每晚运行的 `Agents e2e` 工作流：在 macOS 机器上装好真实的 Claude Code 与 Pi，用伪终端驱动它们，通过 `pulse-hook --status --json` 一步步检查灯——Claude 弹出真实的权限提示时是红，按下默认的「Yes」后回到运行，回合结束是「好了」，`/exit` 后会话结束；Pi 跑一轮是绿，结束是「好了」。
- 它需要一个模型：仓库里没有 `ANTHROPIC_API_KEY` 这个 Secret 时，它明确说「没跑」并通过，不冒充跑过。配好之后，厂商的二进制一变、红灯不再成立，当晚就会知道。

### 打扰收成一处

- 设置 → 通知的「这些 Agent 的横幅」「回合结束时发横幅」「长回合自动提醒」三项合成一项「横幅」：这台 Mac 上的每个 Agent 一行、一个选择——不发 / 需要你时（默认）/ 需要你时，及长回合结束 / 需要你时，及每轮结束。不报告等待的 Codex、Cursor 只有「不发 / 长回合结束时 / 每轮结束时」。长回合固定为五分钟及以上。
- 旧的设置读一次就换成新的一项：静音的是「不发」，勾了「回合结束时发横幅」的是「及每轮结束」，开了长回合提醒的其余 Agent 是「及长回合结束」（原来的 2 / 10 分钟按 5 分钟算）；旧键不再写回。
- 设置文件里关于横幅的三个键变成一个 `banners`，持久化的用户设置从 11 项减到 9 项。界面文案没有零引用的旧条目可删，新增的是这一项的几个选项，总数基本持平。

### 已知限制

- 编辑器（VS Code、Cursor 等）仍然只能落到项目窗口：不装扩展，没有办法选中某个终端面板。
- Warp 的 `WARP_FOCUS_URL` 已在它的开源代码里，但官方文档还没写、不确定是从哪个正式版开始有；没有它时照旧打开应用。
- 真实 Agent 的每晚验证需要 owner 在仓库里配置 `ANTHROPIC_API_KEY`；Codex、Cursor、Copilot、OpenCode 还没有纳入。
- **未经真机验证，由 owner 决定直接正式发布**：没有在真机上跑过 `scripts/smoke.sh`；仓库未配置 Apple Developer ID 凭据，分发包是 ad-hoc 签名、未公证的 `preview` 构建，「需要你」的横幅在专注模式下可能被压住。

## 40.2.0 — Proof（证）

把 40.1.0 的承诺变成可验证的事实：隐私由门禁检查、诊断数字名副其实、厂商契约由新的哨兵按契约比对——**事件日志仍是 v10，快照格式不变**，设置文件只多一个可选字段，所以是 minor。

### 更正 40.1.0

- **统一日志此前会带出会话 id 与路径**：40.1.0 把调试行以公开级别写进 macOS 统一日志，并称这些行「不含会话、项目」——这不属实。负责脱敏的 `DebugLog.key` 实际上没有任何调用方，几处横幅日志写的是原始会话 key，资源包路径含用户名，错误描述可能带文件名。现在会话只写 Agent 加一个短摘要（同一会话前后一致），错误只写域与代码，文件只写文件名；`catalog_check.py` 静态检查每一处 `DebugLog.write`，再插入会话 key、路径、错误描述或载荷字段就不能合入（门禁在修复前能抓到全部 10 处）。
- **「since launch」不再把启动重放读到的历史算成这次运行听到的**：此前快照是否加载成功会让同一台 Mac 报出相差很多的数字；重放的行数仍单独列出，耗时从成功的那次读取算起（不含失败重试的等待）。
- 40.1.0 说「修复灯塔无障碍标签写死 Claude」：实际只有设置里的预览写死了，真正的灯塔本来就读对了 Agent 名。

### 正确性

- **同一进程上的会话切换只信厂商的话**：一次只跑一个会话的 CLI 在同一进程里由厂商报告开始了新会话（`/new`、`/clear`、恢复）时，旧会话照旧结束；只是同一进程号上出现了别的会话的提示时，正卡在等你的旧会话不再被结束——红灯不因推断熄灭。
- **勿扰截止时间被手改成极大值不再让 App 每次启动都崩**：到期等待最多睡一天，到点仍在勿扰就再睡。
- **悬浮灯塔的位置存进 `settings.json`**（`beaconPlace`），不再写系统偏好；旧版存的位置启动时迁移一次后删除。为此 App 启动时先读设置再启动灯塔。
- 补上真正证明「每轮清空改动文件」的测试（新一轮还没改任何文件时，另一会话改上一轮的文件不算冲突）；`--status` 的测试改用临时目录，不再读开发者本机的日志。

### 厂商与漂移哨兵

- **漂移哨兵按契约比对**：以前任何触及监视文件的提交都会让每周检查变红，结果没人看。现在只有已安装的事件名消失、监视文件不存在或来源读不到才是红；出现新的事件名是黄色提示；只改了文件没改事件名的提交列出即过。Claude 与 Cursor 这类文档来源也纳入检查：页面仍需写着每个已安装事件，hooks 页的事件标题与 `known` 清单比对。
- **Claude Code 核对到 2.1.334**：已安装事件不变；不安装能拦截操作的 `PreSkillShellCommand`，Notification 只匹配 Pulse 读的类型（quota 与用量相关，不装）。**评估了 2.1.333 的 `session.state`（busy / waiting / idle）但不采用**：它只给 mod 用，接入要从 marketplace 装一个插件、改 `enabledPlugins`，代码跑在 Claude Code 里且能批准工具调用——远超「只观察、可逐字节还原」的 hook，而它提供的信号 PermissionRequest 与 Notification 已经给了。若 settings hook 将来也能收到它再议。
- **Cursor**：仍没有不拦截的等待事件，继续「不报告等待」。
- **Codex** `1640c74`、**Pi** `2e77cf4`、**OpenCode** v2.4.3：契约中的事件名没有变化，移动 pin。Pi 新出现的 `terminal_lost` 是它的崩溃日志分类，不是扩展事件；Pi 因此退出时由进程退出结束会话。

### 已知限制

- **未经真机验证，由 owner 决定直接正式发布**：没有在真机上跑过 `scripts/smoke.sh`；仓库未配置 Apple Developer ID 凭据，分发包是 ad-hoc 签名、未公证的 `preview` 构建，首次打开需在「隐私与安全性」里点「仍要打开」。这需要 owner 的 Apple 开发者账号，代码改不了。
- 漂移哨兵只识别至少两个词组成的事件名（`Stop`、`Notification` 这类单词事件只检查「仍存在」，不检查「新增」）。

## 40.1.0 — Calibrate（校）

一次「校准」：不加新界面，修掉 v38–v40 引入的不诚实信号，跟上四家厂商的 hook 变化，升级工具链，把「Pulse 自己在做什么」补进诊断——**事件日志仍是 v10，快照格式不变**，所以是 minor。

### 正确性：只说事件证明的事

- **冲突雷达不再拿旧回合报警**：会话改过的文件（`changedFiles`）在每一轮开始时清空，只有两个**正在进行**（运行中或在等你）的回合改了同一文件才算并发；已经结束的回合（哪怕没看过）不算。此前 A 会话三轮前改过 `Auth.swift`，B 现在一改，两行连同灯塔、`--status` 全部亮 ⚠。
- **冲突雷达收窄到行上的安静图标与详情页**：第二行文案、悬浮灯塔与命令行不再提它——它是一个「去看看」的指针，不是常驻警报。
- **勿扰到期即补发**：勿扰的截止时刻到了就立刻补发仍未解决的等待，不再等最多 60 秒后的下一次时钟。
- **`pulse-hook --json --status` 不再被吞**：启动器在参数任何位置看到 `--status` 都保留标准输出（接收器本来就这样读）。
- **家目录里的 dotfiles 仓库不再被当成项目**：向上找 `.git` 走到家目录就停（从家目录本身出发仍算），编辑器不会再为家目录下的普通文件夹打开整个 `~`，也不会显示 `~/.git` 的分支。
- **`node --inspect pi.js` 能认出 Pi**：`--inspect` / `--inspect-brk` 不再被当成带值参数而吞掉脚本路径。

### 悬浮灯塔：默认关闭，勿扰时让开

- 新安装默认**关闭**（已有设置文件的保持原值——升级用户请在设置 → 通用里按需关闭），在设置 → 通用里打开。
- 勿扰生效时隐藏——勿扰的意思就是别打扰，灯塔与横幅一起让开，菜单栏红灯照旧。
- 胶囊**不再显示请求原文**（命令、问题），只显示会话任务或等待种类：它浮在每个 Space 与共享屏幕之上，原文离它只有一次点击。
- 修复无障碍标签把「Claude」写死的问题，现在读出这个等待真正的 Agent。

### 厂商契约跟进（漂移哨兵：Codex、Copilot、Pi、OpenCode 1.x 转绿）

- **Copilot**：读取新的托管策略——`/Library/Application Support/GitHubCopilot/managed-settings.json` 中 `allowManagedHooksOnly: true` 或 `strictPluginOnlyCustomization: true` 时，设置写「已安装——但管理策略不让 Copilot 运行它」（只读；MDM 描述文件与数组写法不读，不猜）。文档核对到 `6dd875c`。
- **OpenCode 2.x**：v2.4 新增的 `session.archived` 作为会话结束（与 1.x 的归档同一条 `session.updated` 线，**不新增安装事件**），`session.unarchived` 之后可再次结束；子会话的归档不出声。pin 移到最新正式版 v1.19.6 / v2.4.2，修复插件文档迁移导致的哨兵监视路径失效；`dev` 分支在 v2.4.2 之后还有 11 个未发布提交触及监视文件（多为重新生成的类型文件），哨兵对 2.x 仍提示，待它们发布时再核对。
- **Codex**：核对到 `065e18b`，已安装事件的输入结构没有变化。新增的 `PreModelRequest` / `PostModelRequest` **不安装**——后者带 `token_usage`，Pulse 从不读用量。托管子代理改发 `SubagentStart/Stop`、子线程不再发 `SessionEnd`，与现有处理一致。仍然报不出等待。
- **Pi**：核对到 `2126569`。`ui_prompt_start` 仍只带 `kind` 与 `title`；`ctx.ui.custom()` 的 `blocked` 和 `blockedKind` 不进扩展事件，所以自定义提示仍记「未采用」，不猜成红灯。README 补充 `--agent-dir` 与 `PI_CODING_AGENT_DIR` 一样会移走扩展目录。

### 可观测性：更全，但不做诊断窗口

- **「复制报告」新增「since launch」一节**（只在内存里计数，不落盘）：运行时长、启动重放的行数与耗时（来自快照还是整份日志）、日志 `seq` / 大小 / 重新开始次数 / 读失败次数、进程扫描次数与当前间隔、时钟间隔、横幅送出 / 被拒 / 撤回 / 勿扰压下的条数，以及每个 Agent 听到几行、未采用几行（按接收器的原因分桶）。只有数字与原因，没有事件名或内容。
- **`--status --json` 带 `schema: 2` 与 `health`**：日志字节数与 `seq`、是否轮转过、是否有快照、每个 Agent 最近一行与最近未采用一行距今的秒数和原因。`conflicts` 字段移除（这就是 schema 加一的原因）。
- **`debug.log` 同步写入 macOS 统一日志**（子系统 `io.github.hxddh.pulse`，Console.app 或 `log stream` 可见）；启动重放与每次投影用 `OSSignposter` 打了区间，Instruments 可直接分析。

### 工具链与依赖

- CI 与发版的 macOS 任务从 `macos-26` 迁到 GA 的 `xcode-27` 镜像（macOS 27、Xcode 27.1、Swift 6.4，固定 `DEVELOPER_DIR`），`swift-tools-version` 升到 6.4；部署目标仍是 macOS 14。
- DMG 布局工具升级到 dmgbuild 2.0.0 / ds-store 1.3.4 / mac-alias 2.2.4（改用 `diskutil`，避开 macOS 27 弃用的 `hdiutil` 路径；去掉已不支持的 `compression_level`），继续按哈希固定。
- CI 的 Python 从 3.11 升到 3.13。

### 已知限制

- **未经真机验证，由 owner 决定正式发布**：先以 prerelease 发出，没有在真机上跑过 `scripts/smoke.sh`，owner 决定直接转为正式版（Latest）。仓库未配置 Apple Developer ID 凭据，分发包是 ad-hoc 签名、未公证的 `preview` 构建。源码门禁、Node 适配器测试、Swift 单元测试、打包、端到端 hook 链路与 QA 截图在 GitHub Actions `xcode-27` 上通过。
- 同一 pid 上出现新会话即结束旧会话（`supersedeSameProcess`）仍是推断而非厂商报告，这一版没有改动；灯塔位置仍存在 `UserDefaults` 里。
- 「漂移哨兵报红时只允许 prerelease」的发版门禁没有做（需要在发版任务里联网克隆厂商仓库）。

## 40.0.0 — Apex（巅）

把 Pulse 的每一层体验——悬浮灯塔交互、勿扰补发闭环、冲突雷达直跳、凭据脱敏、CLI 启动器与键盘流——全部打磨到旗舰水准：**事件日志仍是 v10**，快照格式与 v37–v39 完全兼容。

### 核心打磨与关键修复

- **修复已安装 `pulse-hook --status` 输出被吞**：`HooksInstaller.ensureLauncher()` 在检测到 `--status` 时直通 `exec "$RUNNER" "$@"` 保留标准输出，其余 hook 路径保持静默无阻塞；`scripts/e2e.sh` 同步新增 `--status --json` 与 `--status --tmux` 端到端断言。
- **勿扰模式结束自动补发未解等待（Quiet-Mode Catch-Up）**：勿扰期间产生的新等待不再被静默丢弃，而是安全登记进内存 `WaitLedger` 队列；若在勿扰期间已被回答或忽略则自动清除；一旦勿扰到期或手动点击「恢复通知」，仍处于阻塞状态的等待立刻自动补发横幅。
- **悬浮等待灯塔 2.0（Floating Beacon HUD）**：
  - 原生 AppKit 屏幕坐标拖拽分离（位移 > 4 pt 才视为拖动，松手不误触跳转；≤ 4 pt 正常单击直跳）。
  - 记住左/右边缘锚定方向，内容宽度随文本或悬停按钮变化时从靠边一侧向内平滑伸缩，不再越界抖动；监听显示器热插拔自动重新贴边夹紧。
  - 淡入淡出 0.16s 动画自动尊重系统「减少动态效果」；悬停胶囊右侧展开快捷「打开托盘」「忽略」图标；多等待队列徽章升级为清晰序号（如 `1/3`）。
  - 「设置 → 通用」新增 **「预览 5 秒」** 按钮：即使当前没有阻塞 Agent 也能呼出灯塔查看效果并直接拖拽定位。
- **冲突雷达交互升级 + 托盘零挤压**：托盘第一行冲突标记精简为 10 pt 琥珀色 `⚠` 图标（悬停显示完整重叠文件提示），不再挤压会话标题宽度；行第二行在无其他状态副行时自动展示「并发修改 Auth.swift」；详情页升级为交互式琥珀警示卡片，逐个列出并发修改同一文件的对端会话与图标，并支持一键「前往」直跳对端终端（或打开其详情）。
- **脱敏器、标题清洗与终端着陆增强**：
  - `ContentSanitizer` 扩展脱敏数据库/消息队列连接串密码（`postgres`/`mysql`/`redis`/`mongodb`/`amqp`）、Google/Gemini（`AIza...`）、npm（`npm_...`）、PyPI（`pypi-...`）、Supabase（`sbp_...`）、Stripe（`sk_live_`/`rk_live_`）、AWS 临时凭证（`ASIA...`）与紧凑 JWT。
  - `TitleHeuristics` 支持提取 `<user_request>` 并自动剥离 `<t3_code_instructions>`、`<runtime_info>`、`<ide_opened_file>`、`<ide_selection>` 等现代 IDE/编排包装标签。
  - Zellij 嵌套在 iTerm2 内时，聚焦完 Zellij 窗格后同步精准切回外层 iTerm2 标签页。
- **键盘流与视觉回归补齐**：托盘新增 `⇧Tab` 反向循环等待行、`⌘K` 同效 `⌘F` 展开搜索、详情页无选中文本时 `⌘C` 一键复制当前阻塞命令/问题；`SurfaceFixtures` 与 macOS QA 截图新增 `beacon-waiting`、`row-conflict`、`detail-conflict` 三个视觉回归场景。

### 已知限制

- **仍没有在真机上跑过 `scripts/smoke.sh`**，且仓库未配置 Apple Developer ID 凭据，因此分发包仍是 ad-hoc 签名、未公证的 `preview` 构建（全部源码门禁、Node 适配器测试、Swift 单元测试、Universal Binary 打包、端到端 hook 链路与 QA 截图均已在 GitHub Actions `macos-26` 上通过）。

## 39.0.0 — Beacon（烽）

面向全屏 IDE、外接大屏与多 Agent 并行协作的一次体验质变：**事件日志仍是 v10**，快照格式与 v37/v38 完全兼容。

### 全屏灯塔、并发冲突雷达与终端生态

- **悬浮等待灯塔（Floating Beacon HUD）**：平时 **0 像素完全隐身**；一旦有 Agent 阻塞在授权或提问上，角落浮现一枚不抢键盘焦点、全屏应用上方也可见的极简毛玻璃胶囊（`NSPanel`，`.nonactivatingPanel` + `.canJoinAllSpaces` + `.fullScreenAuxiliary`），展示等待数量、项目、请求与等待时长。支持自由拖拽定位（记忆位置）、单击直接循环跳到最早等待终端、右键忽略/静音/隐藏；托盘打开时自动避让；可在「设置 → 通用」随时开关。
- **并行文件冲突雷达（File Conflict Radar）**：纯内存零开销分析所有活跃会话的 `TurnDigest` 修改文件集合（自动归一化相对与绝对路径）；当 ≥2 个活跃会话同时修改同一文件时，托盘行右侧立刻亮起琥珀色 `⚠ 文件名` 警示，详情页列出全部重叠文件，提前拦下多 Agent 静默互相覆盖代码。
- **自有 Hook 模块内容级检测 + 启动静默自愈**：`HooksSupport.inspect` 新增 `.outdatedModule` 内容级比对（覆盖 Pi `pulse.js`、OpenCode `pulse.js`、Copilot `pulse.json`），彻底解决“升级 Pulse 后仍在跑旧扩展却显示已安装”的隐性断层；App 启动时凡是磁盘内容与账本 `ledger.written` 逐字节一致（未被用户手改）的自有模块，自动静默升级到最新版并保留 `original` 保障卸载 100% 字节还原。
- **精准着陆再升级 + 听声辨位**：编辑器（Cursor / VS Code / Zed / JetBrains）打开目录前自动向上解析 Git 仓库/worktree 根目录（零子进程），不再因单仓子目录多弹重复窗口；托盘阻塞行的命令类请求（如 `Bash: ...`）改用等宽代码字体便于一眼扫读；通知声音新增「区分音（等待与完成不同音效）」——等待用清脆 `Glass`、回合完成用轻柔 `Tink`，不看屏幕也能听声辨位。
- **只读终端状态 CLI（`pulse-hook --status`）**：复用轻量二进制直读本地快照与事件日志尾部（<5ms、零网络、零常驻），支持 `--status` / `--json` / `--tmux`，可直接嵌入 tmux 状态栏、SketchyBar、Raycast 或 Starship 提示符；同步更新 `EXPERIENCE.md` 体验规格。

### 已知限制

- **仍没有在真机上跑过 `scripts/smoke.sh`**，且仓库未配置 Apple Developer ID 凭据，因此分发包仍是 ad-hoc 签名、未公证的 `preview` 构建（全部源码门禁、Node 适配器测试、Swift 单元测试、Universal Binary 打包、端到端 hook 链路与 QA 截图均已在 GitHub Actions `macos-26` 上通过）。

## 38.0.0 — Clarity（澄）

彻底治理 **Pi 多重无效幽灵行**与进程识别准确性，并补齐 v37 筛选、勿扰与近期会话清理细节：**事件日志仍是 v10**，快照格式与 v37 完全兼容。

### Pi 与进程识别准确性彻底治理

- **过滤 Pi 后台服务、子代理与单次运行**：`pi-rpc`、`pi --mode json` / `--mode print` / `--mode rpc`、`-p` / `--print` / `--no-session` 纳入服务/非交互过滤规则；`pi.js` 同步静默 `rpc` 模式并跳过空 `session_id` 事件；`PulseHookReceiver` 对强会话 Agent（Pi）拦截空 `session_id`，不再生成孤立的目录键幽灵行。
- **消除 `process.title` 覆写 argv 导致的无终端幽灵行**：macOS 上 Pi 改写进程标题后会抹去 `--mode json -p` 等参数，现在无控制终端（TTY）且无已知宿主 App 的未认领 Pi 进程不会再作为无效「已发现」行占屏。
- **同进程切换会话自动结束旧会话**：在同一个终端里执行 `/new`、`/resume`、`/fork` 或 `/clear` 时，`pi.js` 先为旧会话补发 `session_shutdown (reason: "switch")`，`SessionBook` 也为单会话 CLI（Claude / Codex / Pi / Copilot）在同 PID 切入新会话时自动结束被替代的旧会话，并在托盘立即隐藏被替代行，不再叠加多个假存活项。
- **同 TTY 归属防重行 & 修复解释器带值参数误判**：`TrayState` 归属判断新增同 TTY 兜底（即使工作目录在 `$HOME` 且 PID 未知也不重复出现 `processOnly` 行）；`AgentProcesses` 正确跳过 `node`/`bun`/`deno`/`tsx` 的 `-e`/`-r`/`--require`/`--import`/`--loader` 等带值参数与 `bun run` 子命令，避免误匹配无关进程。

### v37 体验打磨与修复

- **托盘清理近期会话 & 单行隐藏**：`⋯` 菜单新增「清理近期会话（N）」，近期行与未连接进程行右键菜单新增「隐藏」——若该会话后续产生新事件会自动重新浮现。
- **修复筛选栏内 `⌘⌫` 误忽略等待**：搜索栏激活时按 `⌘⌫` 正常删除整行筛选词，不再误触发忽略当前选中的等待行；筛选切换时同步估算弹窗高度，消除残留空白。
- **修复 Warp Preview 进程过滤**：`AgentProcesses` 同步识别与过滤 `WarpPreview.app` 辅助进程并标记 `viaWarp`。
- **Git 分支与勿扰模式同步增强**：回合结束（`.turn`/`.failed`）与进程扫描（`processOnly`）同步刷新 `.git/HEAD`，中途 `git checkout` 即刻更新；托盘顶部勿扰胶囊按 5 秒时钟实时倒计时，菜单栏悬停提示与「设置 → 通知」同步展示勿扰状态并可一键恢复。

### 已知限制

- **仍没有在真机上跑过 `scripts/smoke.sh`**，且仓库未配置 Apple Developer ID 凭据，因此分发包仍是 ad-hoc 签名、未公证的 `preview` 构建（全部源码门禁、Node 适配器测试、Swift 单元测试、Universal Binary 打包、端到端 hook 链路与 QA 截图均已在 GitHub Actions `macos-26` 上通过）。

## 37.0.0 — Focus（专）

面向 10+ 并行 Agent 与多 Git worktree 工作流的零摩擦指挥台升级：**事件日志仍是 v10（`meta` 新增向后兼容的 `branch` 字段）**，快照版本号升级到 v3（首次启动自动从事件日志无损重放）。

### 并行开发与多会话体验质变

- **Git 分支 / Worktree 原生感知（零子进程）**：`pulse-hook` 在会话启动、提问或阻塞时直接读取 `.git/HEAD`（兼容普通仓库与 `git worktree` 的 `gitdir:` 指针文件，零 `git` 子进程），记录 `branch`。当同一仓库有多个分支并行或在按项目分组模式下，托盘自然展示 `项目 · 分支`（单分支时保持安静），详情页同步显示「分支」。
- **循环式全局直跳 `⌃⌥⌘↩`**：存在多个阻塞会话时，若最早等待的终端已在前台（或刚跳转过），再次按下 `⌃⌥⌘↩` 自动轮转到下一个阻塞终端，成为 AI 阻塞队列的专属 `⌘Tab`。
- **`⌘` 按住浮现 `⌘1`–`⌘9` 键帽提示**：平时零视觉噪音；打开托盘后按住 `⌘`，前 9 行右侧轻柔浮现等宽数字键帽，直观建立肌肉记忆。
- **零占位瞬时筛选（`/` 或 `⌘F`）**：平时完全隐藏；按下 `/` 或 `⌘F` 在托盘顶部展开单行搜索栏，支持按项目、分支、Agent、标题、请求内容与状态词多词联合筛选，`Esc` 先清空筛选再关闭托盘。
- **一键静音小憩（Quiet Mode）**：开会或共享屏幕时，从托盘 `⋯` 或菜单栏右键菜单一键静音横幅 30 分钟 / 1 小时（菜单栏红灯依然诚实点亮），顶部显示轻柔胶囊倒计时，点击或到期自动恢复。
- **菜单栏 3 档显示密度**：设置 → 通用新增「菜单栏显示」，支持「默认（仅等待时显示计数）」「仅显示灯标（刘海屏省宽）」「显示运行与完成计数」三档。
- **菜单栏右键快捷菜单增强**：右键点击菜单栏图标即可直接「跳到最早等待」「全部看过」「静音通知」，不必先展开托盘。

### 核心正确性、着陆与分发修复

- **修复 `pulse-hook` 前台判定失真**：改用 LaunchServices 精确的 `NSWorkspace.shared.frontmostApplication`（仍不启动 `NSApplication`，零 SwiftUI/Carbon），彻底消除画中画、浮窗或多显示器置顶窗口导致的前台误判。
- **消除 `pulse-hook` 壳脚本多余子进程**：启动器改用纯 POSIX 参数展开与内建 `read`，去掉每次 Hook 调用额外的 `dirname` / 子 shell / `cat` fork。
- **回合完成横幅限流队列 + 静音演示修正**：`postTurnDone` 纳入 `WaitNotifier` 限流队列并遵循静音小憩，多会话同时收尾不再连轰通知；`willPresent` 在静音模式下不再附带 `.sound`。
- **tmux 客户端后台标签页精准着陆**：切完 tmux pane 后优先按 `client_tty` 选通 Terminal.app / iTerm2 的后台标签页，再回退到激活宿主进程；`tmux` / `zellij` 路径搜索新增 Nix 常见位置。
- **主流开发宿主补齐**：`HostAppKind` 与 `LandingPlan` 新增 JetBrains 全家桶、Xcode、Sublime Text、Neovide、T3 Code 以及 Alacritty、Hyper、Tabby、Rio、Warp Preview。
- **弹窗高度与详情状态隔离**：每次打开托盘按当前行数预估高度消除 10→1 行闪烁；详情页绑定 `.id(row.key)` 防止直接切换详情时高度与复制反馈串台。
- **Release 自动产出真实 SHA-256 的 `pulse.rb`**：新增 `scripts/render_cask.py` 并接入 `.github/workflows/release.yml`，每个 Release 自动附带校验好 SHA-256 的 Homebrew Cask 文件。

### 已知限制

- **仍没有在真机上跑过 `scripts/smoke.sh`**，且仓库未配置 Apple Developer ID 凭据，因此分发包仍是 ad-hoc 签名、未公证的 `preview` 构建（全部源码门禁、Swift 单元测试、Universal Binary 打包、端到端 hook 链路与 QA 截图均已在 GitHub Actions `macos-26` 上通过）。

## 36.0.0 — Craft（致）

围绕「不漏报、不撒谎、零摩擦直达、超轻内核」的一次全面打磨版本：**事件日志仍是 v10**；会话状态新增「已忽略等待」状态，快照版本号升级到 v2（首次启动自动从事件日志无损重放，不丢失历史事件）。

### 正确性与可靠性修复

- **多标签同终端不再永久吞掉通知**：在同一终端（Ghostty / iTerm2 / Warp / Terminal）里切到其他标签页时，后台标签页弹出的授权等待不再因为「应用仍在前台」而被永久静默——前 30 秒离开终端即提醒，超过 **90 秒** 仍未处理时无论前台是否是该终端都会补发一次横幅。
- **修复「这一轮好了时提醒我」横幅点击与撤回**：完成横幅使用独立的通知分类（只有「前往」，不再显示无效的「忽略」按钮）；点击完成横幅现在能直接跳到对应终端；会话开始新一轮、被标为看过或结束时，旧的完成横幅自动撤回。
- **忽略等待（⌘D）不再假装成绿色「运行中」**：在 Pulse 里忽略一条等待时，状态变为诚实的灰色「已忽略等待」（`dismissedWait`），不再用假绿灯误导你；一旦终端里继续执行工具或发新提示，立即恢复绿灯。
- **修复时间线重复条目**：点击忽略或看过时，乐观写入与磁盘日志回读不再在时间线里产生两条重复记录。
- **修复分组模式破坏冻结顺序与重复项目名**：开启「托盘按项目分组」时，分组顺序在打开托盘时冻结，新来的行追加在末尾不再把鼠标下的行顶跑；分组行内不再重复显示组标题里的项目名。
- **2 字中文提示词不再被丢弃**：像「重构」「测试」「提交」这类简短中文指令现在会正常保留为会话标题（仍过滤「继续」「好的」等续写词）。
- **弹窗高度与右键菜单稳定**：首次打开托盘按行数预估高度避免 40pt 闪烁；详情页滚动区动态测量内容高度；打开「⋯」菜单或行右键菜单时不再误触发失焦关窗。

### 体验质变

- **菜单栏与托盘轻区分「好了」与「空闲」**：新增灰色模板态 `Lamp.done`（圆环 + 小勾），保持零打扰灰态与无障碍独立读法，但在余光里一眼能分辨「有回合做完了」与「完全空闲」。
- **一等公民的「回合结束提醒」**：
  - 设置 → 通知支持按 Agent 勾选「回合结束时发横幅」（默认全关；特别适合不报告等待的 Codex / Cursor）。
  - 新增「长回合自动提醒」（关闭 / 超过 2 / 5 / 10 分钟），长任务跑完自动安静提醒，横幅直接带上最后一句或报错摘要。
  - 新增通知声音选项（默认 / 静音）。
  - 单次「这一轮好了时提醒我」提升到行右键菜单与快捷键 **`⌘B`**，已盯住的行在时间旁显示小铃铛标记。
- **肌肉记忆导航与零摩擦分诊**：
  - 可选第二全局快捷键 **`⌃⌥⌘↩`**（设置 → 通用，默认关）：不打开托盘，直接跳到最早阻塞的那个终端。
  - 托盘新增快捷键：**`⌘1`–`⌘9`** 直达第 1–9 行，**`Tab`** 在所有「需要你」行之间循环，**`⌘B`** 开关本轮完成提醒。
  - 托盘在「需要你」与其余会话之间加了克制的细分隔线；详情页的阻塞命令采用等宽代码排版并附带一键复制按钮。
  - 设置 → Hooks 每个 Agent 行旁新增独立的「安装 / 更新 / 移除」按钮。

### 架构与分发升级

- **独立极速 `pulse-hook` 二进制**：`Pulse.app/Contents/MacOS/pulse-hook` 仅链接 `PulseKit` + `CoreGraphics`（零 AppKit / SwiftUI / Carbon / UserNotifications），`pulse-hook` 启动器优先调用它，大幅降低高频工具事件开销。
- **Pi / OpenCode 脚本抽离为真正的 `.js` 文件**：模板独立存放于 `PulseKit/Agents/JS/`，通过 `scripts/sync_js_modules.py` 同步与 `node --check` 校验，淘汰脆弱的 Swift 字符串正则抽取。
- **Universal Binary（arm64 + x86_64）**：`package.sh` 默认构建 Apple Silicon + Intel 通用二进制，并附带 Homebrew Cask 模板（`PulseBar/Packaging/Homebrew/pulse.rb`）。

### 已知限制

- **仍没有在真机上跑过 `scripts/smoke.sh`**，且仓库未配置 Apple Developer ID 凭据，因此分发包仍是 ad-hoc 签名、未公证的 `preview` 构建（全部源码门禁、Swift 单元测试、Universal Binary 打包、端到端 hook 链路与 QA 截图均已在 GitHub Actions `macos-26` 上通过）。

## 35.0.0 — Machine（机）

一次重构 Pulse 核心的版本：会话状态由一台显式的状态机推进，子代理不再走一条复制出来的平行路径；
再加上几件小而常用的功能。**事件日志仍是 v10，升级不会清空日志和快照**（快照的数据结构没有变）。

### 核心：一台状态机

- 每一行事件先读成一个「信号」（开始、提示、工作、阻塞、停下、命名、回合结束、在提示符前、已解决、结束），
  再由「谁说的」（主 Agent 或某个子代理）决定怎么动。主 Agent 与子代理的规则逐个信号并排写在一个函数里，
  以前那条单独的子代理路径删掉了。
- 新增性质测试，对随机生成的事件序列检查三条不变量：子代理永远不会回答主 Agent 的阻塞；结束之前盖章的事件
  不会让会话复活；未采用的行从不改变状态。原有六个 Agent 的真值表全部照旧通过——行为没有变。
- 这算大版本，是因为扩展代码的方式变了：新的事件含义加在信号与转移上，而不是加在各处的 `switch` 里。

### 新功能

- **托盘按项目分组**（设置 → 通用，默认关）：同一项目的行排在一起，各组留在它第一行的位置，
  最久的等待所在的项目仍在最前；每组上方一行项目名，键盘顺序与看到的一致。
- **全部看过**：托盘「⋯」菜单里，有「好了」的会话时可以一次全部标为看过。
- **换快捷键**：⌃⌥⌘P、⌥⌘P、⌃⌥Space 三选一。
- **前往终端的权限**：设置 → Hooks 里，正在运行的 Terminal / iTerm2 各说一句 macOS 是否允许 Pulse 选中
  它的标签页（不弹窗地询问）；未允许时给出「打开『自动化』」。

### 更精简

- AGENTS.md 从 330 行减到约 140 行，只留不变量、代码地图和发布方式。

### 已知限制

- **仍没有在真机上验证过**，仍是 ad-hoc 签名、未公证。这一版按维护者的决定直接发布为正式版，没有等真机冒烟
  （`scripts/smoke.sh`）。
- 上一次评估里提到的「适配器声明化」和「Pi / OpenCode 的 JS 改成真正的 .js 资源」**没有放进这一版**：
  后者要把安装器需要的模块从 app 的资源包传进只用 Foundation 的内核，牵动安装、端到端测试和 QA 驱动，
  而这些改动只能在 CI 里间接验证；为了不冒险弄坏 hook 安装，留到之后单独做。
- 自动化权限的查询、分组后的键盘顺序，只能在真机上最终确认。

## 34.0.0 — Ground（落地）

一次把地基打实的版本：修掉会让发布、点击和重放出错的问题，把事件日志换成更简单、更难出错的结构，
把文案收成三个词，并加上真正用得上的几件事。**事件日志升到 v10，升级后旧的 v9 日志会被清空重来**
（只丢以前的时间线，不影响 hook）；不兼容任何旧数据。

### 发布与点击

- **公证不再被自己弄失效**：以前公证、装订之后又改了 `Info.plist` 再签一次名，装订的票据就对不上了。
  现在先定好分发通道再签名、最后公证，公证后不再碰包里的任何文件。
- **点击能真正落到 Terminal / iTerm 的标签页**：补上 Apple Events 的 entitlement 和 `NSAppleEventsUsageDescription`。
  以前在 hardened runtime 下，AppleScript 很可能被静默拒绝，只能激活 app。
- **落地不再卡住菜单栏**：落地改在后台线程跑；第一次点击时 macOS 会问「自动化」权限，
  AppleScript 会等你回答（最多 45 秒），不再 5 秒就超时报「没能前往」。
- 标签页按整个设备名匹配，`ttys1` 不会落到 `ttys10` 上。
- 日志文件被替换（轮转、重新开始）之后，watcher 重新挂上时会立即补读一次，不会漏掉中间写进来的那一行。

### 事件日志 v10：轮转 + 快照

- **不再按语义压缩**：超过 1 MiB 时，hook 把整个文件原样挪到 `events.1.tsv`，再从同一个 `gen`、接着的 `seq`
  继续写。hook 不再解析日志，也不再在锁里跑 reducer，所以不会拖慢 Agent。
- 读取时连同 `events.1.tsv` 一起读，每一行都按编号只应用一次。
- **快照**：Pulse 把归约好的会话状态写进 `snapshot.json`（0600，原子写入，最多每 15 秒一次，退出时也写一次）；
  启动时先读快照，再只重放快照之后的行。很早以前开始的会话，标题和时钟在重启后仍然在。
  快照只是缓存：读不了或版本不对就忽略，从日志重放。
- 修掉两个旧问题：压缩后重启时已经结束的会话可能重新显示「运行中」；超长的一行可能让行号倒退、
  后面的行被丢掉。现在每行最长 8 KiB。
- 新增性质测试：随机生成的日志，「整份重放」和「快照 + 剩下的行」得到的状态必须完全一样。

### 三个词

- 「轮到你」改成 **好了**，「停滞」改成 **没动静**，「仅进程」改成 **已发现**（英文 Done / Quiet / Detected）。
  需要你、运行中、最近不变。
- 详情页的时间线默认只显示最新 5 条，按 → 或点「显示全部」看完整的 40 条和每一步；
  **按住 ⌥** 才显示厂商的事件名。

### 新功能

- **全局快捷键 ⌃⌥⌘P**：打开托盘并选中等得最久的那个，再按一次关掉。不需要任何权限；
  被别的应用占用时设置里会说出来。可以在设置 → 通用里关掉。
- **这一轮好了时提醒我**：在一个正在运行的会话的详情页勾选，这一轮结束时发一条横幅，只发一次。
  默认不会因为回合结束而打扰你。
- **按 Agent 静音横幅**：设置 → 通知里，可以单独关掉某个 Agent 的「需要你」横幅；灯和托盘照常显示。
- **测试连接**：设置 → Hooks 里点一下，Pulse 会运行已安装的 `pulse-hook --ping`，确认 hook 能找到这个 Pulse、
  能写进它的文件夹。这个检查不往事件日志写任何一行。
- 通知设置里提示：专注模式下 macOS 可能压住横幅。

### 更精简

- 一个「同一个请求说了两次」的时间窗（`SessionBook.sameAskMs`），不再有几份各自的 20 秒常量。
- `SessionBook` 拆成三个文件：归约、值类型、时间线。
- 结束原因、启动来源这类厂商的词在适配器里就转换成 Pulse 自己的词，界面层不再出现厂商字符串。
- 文案规则（「为什么」不说 hook、一步不说「正在」）从源码正则门禁改成针对字符串的测试。

### 已知限制

- **仍没有在真机上验证过**，也仍是 ad-hoc 签名、未公证的 `preview` 构建；需要 Apple Developer ID 才能公证。
  这一版先以预发布发出，随后按维护者的决定直接转为正式版（Latest），没有等真机冒烟（`scripts/smoke.sh`）。
- 自动化权限、全局快捷键、专注模式下的横幅，只能在真机上确认。
- 升级时旧的 v9 日志会被清空，以前的时间线不保留。

## 33.0.0 — Trace（迹）

一次把「会话里发生了什么」讲清楚的版本：工具、Skill、MCP、子代理、改过的文件、计划进度，Agent 报了的都看得见。
**事件日志升到 v9，升级后旧的 v8 日志会被清空重来**（只丢以前的时间线，不影响 hook）。

### 看得见这一轮

- **详情页「正在进行」**：每个还在跑的工具和它自己的用时，加上还活着的子代理（「子代理 · Explore · 6 步」）。
- **详情页「本轮」**：你的提示、用时和步数、工具分布（`Edit 9 · Bash 6 · Read 5`）、**改动的文件**（相对项目目录，
  最多 5 个，其余 +N）、用到的 **Skill**、**MCP 服务**、**子代理**、**计划**（`3/7 · 当前这一项`）；恢复的会话、
  `/clear` 之后的会话说出来；结束的会话说结束原因。有才显示，没有就不写。
- **时间线**从 12 条加到 40 条；合并的「Edit ×4」可以展开（点一下或 →），看到每一步的文件、命令和用时，失败的标出来。
- **复制本轮摘要**：一段纯文本，带上提示与文件路径，方便贴进 PR 或聊天——这是你主动要的内容；设置里的「复制报告」
  仍然不带任何内容。
- **托盘行**仍是一行：几个工具同时在跑写「当前：Bash · npm test · 3分钟 +2」；Agent 报了计划时安静地带上 `3/7`。

### 协议 v9

- 新增两列：`cat`（这一步的类别：编辑、读取、命令、搜索、网页、MCP、子代理、Skill、计划）和 `meta`（小段结构化事实：
  计划进度、错误首行、会话来源、结束原因、子代理类型、改动的文件、会话名）。类别由各自的适配器给出，Pulse 从不猜。
- 日志压缩会保留最近一次计划，重放后计划进度不丢。

### 各个 Agent 读得更深

- **Claude**：每步用时（`duration_ms`）、失败的错误首行、TodoWrite 的计划进度、Skill 名、子代理类型、会话来源与结束原因；
  `/rename` 起的名字（`session_title`）优先于第一句提示。**Cursor 与 VS Code 代跑 Claude 的 hook 时不再冒出假的 Claude 行**。
- **Codex**：apply_patch 显示改了哪些文件（不再是一段补丁原文）；`update_plan` 的计划进度；装上 `SubagentStart` 与
  `PostCompact`（都异步、只观察；`PreCompact` 能拦下压缩，不装）。
- **Cursor**：装上 `postToolUseFailure`——失败、被拒、超时的工具调用看得见，打断算停下；会话结束的原因和错误说出来。
- **Copilot CLI**：可恢复的错误写出错误名；设置里认出 `disableAllHooks`。
- **OpenCode**：Skill 名；子会话的步骤标成子代理（以前被丢掉）；1.x 的计划进度、改动文件、归档会话结束这一行。
- **Pi**：会话来源与退出原因。

### 点一下落到对的地方

- **WezTerm、kitty、Zellij 精确落到那个窗格**：用它们自带的命令行（`wezterm cli`、`kitten @`——需要 kitty 打开 socket
  远程控制、`zellij action`），从 app 包里的固定路径运行，不经过 shell，2 秒超时；Ghostty、Warp 没有接口，仍只激活 app。
- **没有终端的会话**（Claude 后台会话、OpenCode 托管服务、Codex.app / IDE 扩展里的 app-server、VS Code 里的 Copilot）
  落到宿主 app；认不出宿主就打开这一行的详情，不再落到错的终端。
- 长驻的服务进程（`codex app-server`、`opencode serve`）不再让它服务过的会话一直挂着，也不再单独占一行。
- 修正 Antigravity 的 bundle id；认出 ChatGPT/Codex、Claude、OpenCode Desktop、GitHub Copilot 这几个 app。

### 已知限制

- **仍没有在真机上验证过**；`scripts/smoke.sh` 是第一次真机验收的入口。
- 后台会话与服务进程的落地、WezTerm / kitty / Zellij 的精确落地，只能在真机上确认。
- Cursor 的官网在开发环境里打不开，新字段来自第三方绑定，标为「未验证」。
- OpenCode 2.x 在当前版本没有计划、改动文件和归档事件；Copilot 的计划工具参数没有文档，只记一步、不算进度。
- 只报步骤、不报开始与结束的子代理（OpenCode 子会话）不会出现在「正在进行」里——Pulse 不猜它是否还活着。

## 32.0.0 — Proof（证）

一次求证的版本：修掉会让灯卡住的问题，删掉靠猜的提示，并且第一次让 hook → 灯这条真实链路在 CI 里整条跑起来。
**事件日志仍是 v8，升级不会清空日志。**

### 灯不再卡住

- Claude 子代理请求权限后，主界面紧跟的那条通知不再把阻塞抢成主代理的：你批准后灯会熄，不会再红几分钟。
- 主代理的一步不再清掉子代理的阻塞；只有那个子代理自己、你的新提示、回合结束、停下或会话结束能答它。
- 回合结束后后台子代理才提出的阻塞，答完回到「轮到你」，不再一直「运行中」。
- OpenCode：两个并行的询问要各自答完才熄（一个工具的结束不再替它答）；被中止的回合留下的询问在回合结束时
  忘掉，不再挡住之后的回答。
- 同时在跑的几个工具各自到自己结束为止：短的先结束，不会让还在跑的构建变橙；「当前：…」说最近开始、还没结束的那个。
- Pi 退出时丢掉排队中的事件、立刻发出结束，不再出现「结束之后又冒出一步」把会话救活；结束之前盖章的回合、
  提示、步骤都不会让已结束的会话复活。
- 日志压缩与重放对「什么时候算答了」完全一致：压缩改为把日志在 `SessionBook` 里重放一遍，保留它说要保留的行，
  不再另写一份规则。最新的提示锚点保留说了话的那一行。

### 只说事实

- **只有会报告「工具开始」的 Agent 会停滞（橙）**：Pi、OpenCode。Claude、Codex、Cursor、Copilot 不报工具开始，
  长命令和卡住分不开，它们的行从不变橙，只陈述事实。
- **删掉 Codex「还没信任 hook」的提示**：它是根据进程启动时间推测的。
- 「装好以来什么也没听到」只在日志保留了每一行时才说；压缩过的日志证明不了沉默，就不说。
- **删掉设置里的「能力」行**：每个版本都是同一句话。只留真正有用的一句——不报告等待的 Agent 写「这个 Agent
  不报告等待」。复制报告同样只写这一句。
- 菜单栏提示回到灯的那一句规则，不再点名等得最久的会话（和弹窗内容重复）。

### 证明真实链路（都不随 app 发布）

- **录制的事件样本**：每个已安装的 hook 事件至少一份（`PulseBar/Tests/Fixtures/hooks/`，共 95 份），`catalog_check`
  拦下没有样本的事件；每份样本都要变成 `expected.json` 写明的那一行。没有一手来源的 Cursor 字段标为「未验证」。
- **端到端**（`scripts/e2e.sh`，CI 与发布都跑）：在临时 HOME 里用真实安装器装好 hook，把样本送进安装好的
  `pulse-hook` → 打包好的 `PulseBar --hook`，再按 `ScanEngine` 的方式重放：Claude 与 Pi 各自 变红 + 一条横幅 →
  回答后运行中、横幅撤回 → 结束后没有活的行；所有样本过一遍打包的 app。
- **在 Node 里真的跑 JS**（`scripts/js_adapters_test.mjs`）：Pi 扩展和 OpenCode 插件（1.x、2.x）对着各自 API 的替身
  回放一轮工具、一次提问与回答、并行提问、子代理、退出，逐条比对发给 `pulse-hook` 的调用；CI 里比对 Python 与
  编译后代码渲染的模块，两者必须一字不差。
- **真机冒烟脚本**（`scripts/smoke.sh`）：约 10 分钟，检查隔离属性、签名、已装的 hook（只读），再引导你触发一次
  真实的 Claude 权限请求和一次 Pi 提问、回答、点击落地，每一步对照 `events.tsv` 新增的行确认，最后输出一份中文报告。

### 更精简

- 一个会话的事实只存一份（`SessionFacts` 不再复制 14 个字段），只留最后一步。
- 时间线的「一步」只有一种写法，它的文字、色调和报告用词都放在它自己身上。
- `HooksSupport.Status` 只说连接状态说不了的；各 Agent 装没装、失败在哪由 `Connection` 得出。
  缺了启动器的 Agent 显示为「需要更新」。
- 意思相同的文案合并；OpenCode 插件的工具阶段并成一张表；测试改成表驱动（删掉与 `SessionBookTests` 重复的
  真值表），QA 截图从 29 张减到 27 张。
- 行数：PulseKit 11.3k → 11.1k，测试 10.0k → 9.7k（新加的证明脚本与样本另计）。

### 已知限制

- **仍没有在真机上验证过**：端到端测试跑的是真的安装器、启动器和打包的 app，但 hook 事件是重建的样本，不是
  真实 Agent 发出来的。`scripts/smoke.sh` 是第一次真机验收的入口。
- 弹窗的键盘焦点与无障碍树无法在 CI 里验证（SwiftUI 只在有辅助工具时才建无障碍树），已删掉这项检查。
- Pi 退出那一刻已经在跑的那个子进程，仍可能和结束事件抢先后；下一次进程扫描会纠正。
- Cursor 的部分字段、OpenCode 2.x 仍未经真实运行确认。

## 31.0.0 — Deep（深）

一次往深处做的版本：每个 Agent 报得出的都读出来，读出来的在托盘、详情页、设置里说同一句话。
**事件日志升到 v8，升级后旧的 v7 日志会被清空重来**（只丢以前的时间线，不影响 hook）。

### 协议 v8

- 新增三列：`sub`（哪个子代理说的）、`err`（这一步失败了）、`took`（这一步用了多久）。
- 新增两种事件：`stopped`（你在 Agent 自己的提示符前按 Esc 停下：什么也不欠，不算「轮到你」，不把半截的话当最后
  的话）、`title`（Agent 自己给会话起的名字，优先于第一句提示）。
- **子代理不是你**：子代理的事件不回答主 Agent 的提问，不让已结束的回合重新「运行中」，它的任务不当标题；
  它自己的开始与结束只进时间线。

### 各个 Agent

- **Pi**：步骤带参数、失败与用时；`tool_execution_start` 是「当前在跑的工具」，长构建不再变橙；会话名当标题；
  Esc 停下是 `stopped`；回合出错带上错误；子进程模式（`--mode json` / print）不发事件；事件按发生顺序逐个写入。
- **Claude**：没人看得见的请求不变红（`dontAsk`、没有权限宿主的 `claude -p`）；可能属于另一个会话的
  `agent_needs_input` 不变红；打断工具（`is_interrupt`）是停下；`SubagentStart` / `SubagentStop` 进时间线；
  `Agent` / `Skill` / MCP 步骤写清做了什么；自动压缩与 auto 模式拒绝算工作在继续；`disableAllHooks` 与管理策略
  关掉 hook 时设置里说出来。
- **Codex**：`Interrupt` 是停下，`SubagentStop` 只属于子代理；装好后 Codex 还没信任改动过的 hook 时，设置里提示
  去 `/hooks` 信任。
- **OpenCode**：一个插件同时支持 1.x 与 2.x：步骤、标题、你的提示、出错与停下；同时开着的两个提问要都答完才熄。
- **Copilot CLI**：直接运行启动器（`exec` + `args`，不经过 shell）；子代理、`-p` 运行的 `initialPrompt` 当标题、
  自动压缩。
- **Cursor**：以 `conversation_id` 认会话；命令、改动的文件、MCP 工具是步骤；最后一次回复是最后的话；
  回合出错与停下分开说。

### 看得清（可观测性）

- **一个等待一个说法，到处一样**：横幅、行的第二行、「为什么」、时间线都说「请求权限」「在问你」「等待输入」。
  不再有「变红」「需要授权」这类 Pulse 自己的说法。
- **「为什么」不再夹厂商事件名**：「请求权限 · 4分钟前」「回合出错 · 2分钟前」「你中止了 · 刚刚」。事件名留在
  详情页时间线的等宽列、设置 → Hooks 和报告里。VoiceOver 也不再念事件名。
- **失败看得见**：回合出错的「轮到你」写「回合出错：错误的第一行」；失败的一步写「Bash · swift test · 失败 ·
  1分钟前」；子代理的一步标「子代理 · 」。
- **正在跑的工具**：Agent 报了开始、还没报结束的工具，行上写「当前：Bash · npm test · 3分钟」——只来自 Agent
  自己的「开始了」，已经结束的一步从不这样写（门禁守着）。
- **时间线合并连续的步骤**：「Edit ×4 · Bash ×2 · 1 步失败」，12 条能盖住整个回合；单独一步写用时「2.3秒」。
- **详情页**：「本轮：14分钟 · 23 步（2 步失败）」；Codex、Cursor 的详情页安静地说「这个 Agent 不报告等待」；
  只看到进程时说清是「在 Pulse 之前启动」还是「Pulse 还没有连接它」。
- **菜单栏提示**点名等得最久的：「红：Claude 在等你——app · 8分钟。2 个运行中。」VoiceOver 对灰灯读「轮到你」
  「仅进程」「空闲」，不再一律「空闲」。
- **设置 → Hooks** 每个 Agent 多一行能力，由适配器的契约得出：「报告等待、步骤、最后一句话和标题」，Cursor 是
  「报告回合、步骤和最后一句话——不报告等待」。英文把「Ignore」（你搁置一个等待）和「Not used」（接收器没用
  一个事件）分开。
- **复制报告**多了每个 Agent 的 `capabilities` 和每个会话这一轮的步数；仍不含路径、提示、会话 id 和项目名。
- 文案：仅进程的行写「终端会话 · 尚未收到事件」，不再说「正在运行」；没有标题的会话写「会话 · 暂无标题」；
  中文时长前后不加空格（「已经23分钟没有新动静」）。

### 已知限制

- **没有在真机上验证过**，以上全部只在 CI 里编译和测试。
- **Cursor 的文档打不开**：部分字段（`conversation_id`、`stop` 的 `status`、`afterAgentResponse`）来自论坛和公开的
  类型定义，可能与实际版本不符。
- **OpenCode 2.x 没有实际跑过**，按源码适配。
- **Copilot 的 `exec` 写法需要较新的 Copilot CLI**；旧版本可能不加载这个 hook。
- **Codex 的「还没信任」提示是推测**：hook 文件改动后有 Codex 进程启动、却一个事件也没听到时才这样说。
- **仍是 ad-hoc 签名、未公证的 `preview` 包。**
- **升级会清空 v7 事件日志**，以前的时间线不保留。

## 30.0.0 — Lamp（灯）

一次彻底重构：内核、协议、可观测性、品牌和安装方式都重做了一遍。目标是简洁、易用、优雅，
看得清 Pulse 为什么这样说，并且适配当下主流的 Agent。不考虑旧版本。

### Agent 名单

- **六个 Agent**：Claude Code、Codex、Cursor、Pi、Copilot CLI、OpenCode。**删掉 Gemini CLI**（Google 已把个人用户
  迁往 Antigravity；按维护者决定不引入 Antigravity）。
- **Pi 适配新版**（earendil-works/pi）：
  - 步骤重新带上参数：新版的 `tool_execution_end` 不再带参数，旧扩展的步骤目标一直是空的。
  - 你发的消息给 Pi 行一个标题。
  - 回合结束时带上最后一句话或出错原因。
  - Pi 会影响行为的事件一律不订阅。

### 看得清（可观测性）

- **每个 Agent 一行连接状态**（设置 → Hooks），分以下几种：
  - 完整；
  - 需要更新（N/M 个事件）；
  - 指向旧的 Pulse；
  - 失败及原因；
  - 未安装。

  每行还写着最后听到的是哪个事件、多久以前，最后一次被忽略的事件和原因，以及它会不会报告「在等你」。
  需要修复时，「全部安装」一键补齐。
- **每行的说明写明原因事件**：例如「请求权限（PermissionRequest）· 4 分钟前」「回合结束（Stop）· 2 分钟前」。
- **详情页的事件时间线**：最近 12 个事件，时间 · 原始事件名 · 它起了什么作用（变红、已回答、轮到你、一步、被忽略……），
  取代原来的「最近步骤」。
- **听到了但没用，也看得见**：未安装的事件、解析不了的数据、不会报告等待的 Agent 发来的阻塞，都写一行 `ignored` 说明原因。
  只写原因，从不写数据内容。
- **复制报告**：连接状态，加上每个会话最近 3 个事件。报告里不含路径、提示词、会话 id 和项目名。

### 内核与协议

- **`PulseKit`**：原来的 PulseCore、PulseHarvest，以及 PulseApp 里所有不碰界面的逻辑，合成一个只依赖 Foundation 的内核。
  「规约和投影保持纯」从约定变成了编译期保证。
- **一个 Agent 一个文件**（`PulseKit/Agents/`）：hook 格式是封闭的四种，安装器里不再有按 Agent 分支的代码。
  门禁保证 `Agents/` 以外不出现 Agent 判断、不写 Agent 自己的事件名。
- **事件日志协议 v7**：
  - 每行有一个 `seq` 序号，读取时只应用序号更大的行；原来按位置匹配重写后日志的那一整套随之删除。
  - 新增 `event` 列，记录 Agent 的原始事件名。
  - `status`、`dismiss`、`failed`、`ignored` 成为真正的事件种类，不再借用 `tool` 列做标记。
  - 不是 v7 的日志视为不存在，从头开始。
- **一种行状态**、一种会话标识 `SessionKey`。投影只带状态；步骤、最后一句话和时钟在画行时才从账本读取，
  「同一个世界不重复宣告」靠普通的相等比较就能成立。
- **文案表中英成对，一行一条**。
- **Bundle ID 改为 `io.github.hxddh.pulse`**：设置和通知授权会重置一次。

### 品牌与安装

- **新 logo「Live Lamp」**：图标就是那盏运行中的灯，白色圆环加绿色中心点，App 图标、空托盘标记和菜单栏用同一个轮廓。
  - 按 macOS 的 824 网格绘制，圆角处透明，不会被关进灰色方框。
  - 所有图标文件都由 `scripts/make_brand.py` 生成，门禁检查生成结果是否一致。
  - 在 macOS 26 上会额外编译 Liquid Glass 图标层，编译失败时退回 icns。
- **标准 DMG**：打开就是「Pulse → Applications」的拖拽窗口，配生成的背景；未公证版附「首次打开必读」。
  布局工具出问题时退回普通 DMG，里面仍有 Applications 链接。
- **构建来源证明**：每个 DMG 都附 GitHub 构建证明，可以用 `gh attestation verify` 验证，`.sha256` 保留。
- **升级**：下载新的 DMG，替换 App 即可。hook 调用的是固定位置的启动器，不需要重装 hook。

### 已知限制

- **没有在真机上验证过。** 尤其是以下几点只能在真 Mac 上确认：
  - DMG 窗口的布局和深色模式下的可读性；
  - Liquid Glass 图标的显示效果；
  - 托盘弹窗的键盘焦点；
  - 新版未公证 App 在第一次「仍要打开」之前，hook 是否会被拦下。
- **仍是 ad-hoc 签名、未公证的 `preview` 包。**
- **Codex 和 Cursor 仍然不会报告「在等你」。** 它们的 hook 没有这样的事件，Pulse 不推测。
- **自己写的 hook 命令**（例如 `sh a.sh && …/pulse-hook`）会被当成另一个启动器，显示为「指向旧的 Pulse」。

## 29.0.1

两处修正，都来自 29.0 的代码评审：

- **横幅一次只发一条。** 同一次扫描里出现好几个等待时，以前会同时弹出多条横幅和提示音，违反了“两条横幅至少间隔 3 秒”的规则。现在先发第一条，其余排队，每 3 秒一条；间隔从横幅交给通知中心那一刻算起，不等它回复。
- **托盘和详情页的“停滞”灯补上缺口。** 以前只有菜单栏的停滞灯有右上角缺口，行旁和详情页只靠橙色和绿色区分。现在三处都用菜单栏那一套画法，不看颜色也能认出停滞。

仍是 ad-hoc 签名、未公证的 `preview` 包，没有在真机上验证过。

## 29.0.0 — Lean（减）

维护者的原则：**简洁、优雅、易用；不考虑旧版本。** 这一版几乎只做减法 —— 一个状态灯不该有那么多开关。
能交给 macOS 的交给 macOS，能删的删掉，留下的每一样都更好用。

### 删掉的

- **更新检查** → 设置页脚只剩「版本发布…」，在浏览器里打开 Releases 页。**Pulse 不再发起任何网络连接**（门禁把守）。
- **全局快捷键** → 在 Spotlight / Raycast 里再打开 Pulse 就是打开托盘；想要按键，用启动器给它设。
- **按 Agent 静音**、**通知开关** → 交给 macOS 的通知设置与专注模式。
- **语言选择器** → 界面语言跟随系统。
- **终端自动化开关与「开启」按钮** → 总是尝试确切落地；第一次前往时 macOS 自己的「自动化」询问就是同意。
- **「卸载 Pulse…」按钮** → 卸载步骤写在 README；**逐个 Agent 的安装 / 移除按钮** → 只留「全部安装」「全部移除」。
- **汇总横幅** → 一个等待一条横幅，按会话归入各自的通知线程。
- **「Dismiss / Ignore」** → 处处统一为「忽略」。设置卡上的「登录时打开」复选框也删了（登录项只在设置里）。
- **所有旧版本兼容**：旧 LaunchAgent 的迁移、设置迁移、旧 hook 标记的识别、旧文件清理，全部删除。

### 改了的

- **托盘是系统的 `NSPopover`**：系统材质、箭头指着按钮、点外面就关，不再自己画面板。
- **一种灯**：菜单栏、托盘行、计数与提示用同一个 `Lamp`。
- **时长交给系统格式化**：一个单位、向下取整；不到一分钟一律写「刚刚」。
- **事件日志协议 v6**（10 列，去掉保留的空列）。表头不是 v6 的旧日志不读、不迁移：首次启动时清空，从新日志开始。
- **文档、门禁与测试只留守住真事实的部分**：删除场景表与它的门禁、changelog 归档；观测矩阵并入 EXPERIENCE，
  安装政策并入 vendor-formats，落地说明并入 architecture；删掉只钉实现的测试（尺寸预算、夹具清单、历史标签）
  并合并重复的，每张行为真值表都保留。

### 数字

| | 28.0.0 | 29.0.0 |
| --- | --- | --- |
| `PulseApp` 代码行 | 12,735 | 10,253 |
| `PulseApp` 源文件 | 48 | 33 |
| 文案键（`L10n.Key`） | 196 | 133 |
| 文档（`.md`，不含 CHANGELOG） | 11 个 · 6,923 行 | 6 个 · 1,056 行 |
| 测试代码行 | 7,925 | 7,590 |

### 已知限制 / 注意

- **没有在真机上跑过。** 只在 CI（macos-26）上编译和测试。弹出框在配件型 App 里能否拿到键盘焦点、关掉后焦点
  是否交还给原来的 App、行的高亮、弹出框的尺寸，都需要一台真的 Mac 确认。
- **升级的人请注意：**
  - 旧的 `events.tsv` 会在首次启动时被清空：已经开着的等待、上一步与标题从新事件重新开始。
  - 很老的 Pulse 用旧标记写下的 hook 条目不再被认出，「全部移除」不会动它们 —— 请在各 Agent 的配置里手动删掉。
  - 用过全局快捷键、按 Agent 静音或语言选择器的，这些设置没有了。
- **仍是 ad-hoc 签名、未公证的 `preview` 包。**

## 28.0.0 — Reach（触手可及）

这一版让托盘里的每件事**用鼠标也够得着**。之前点一行永远是去终端，详情页唯一的鼠标入口是一个只在
悬停时出现、14 pt 宽的「›」——看不见就点不着；列表过了 12 行要再点「另有 N 个」；终端自动化的提示只能
告诉你去设置里找开关；横幅只能「前往」；全局快捷键只有两个预设。现在：点行身前往，点行尾常驻的「›」
（或 ⌥-点）看详情，指针指到哪行就选中哪行；列表列出每个会话并在面板里滚动；「开启」就在提示旁边；
横幅能直接「忽略」；快捷键自己录。另外修了 27.0 留下的七个问题。

它是一个大版本：事件日志 `tool` 列的**保留值变了**——Pulse 自己的标记以 `:` 开头（`:status`、
`:dismiss`），这是一次协议变更（旧的裸 `status` 只在读 Copilot / OpenCode 的旧行时认）。

### 读对（修复）

1. **只有 Pulse 里的忽略会吞掉回声。** 「同一次提问 20 秒内的补发不重新变红」只在 Pulse 自己写的忽略
   （`done` 行 tool 列为 `:dismiss`）之后生效；厂商自己说「已回答」（OpenCode `permission.replied` /
   `question.replied`、Pi `ui_prompt_end`、Claude `elicitation_complete`）之后又问同一件事，是真的又问了
   一次，照常变红、发横幅——之前它会被当成回声吞掉。
2. **登录项先注册，再卸旧的。** 旧版本写的 LaunchAgent 只在 macOS 接受了登录项（开着或待批准）之后才卸掉、
   删除；注册失败就留着它、设置不动，开关旁说 macOS 没有接受——人的选择从不丢。
3. **卸载总是注销登录项。** 「卸载 Pulse…」不再依赖可能过时的读数，总是向 macOS 注销（本来关着的注销
   什么都不做）。
4. **右键菜单不会自己套自己。** 菜单开着时再点状态项，不会在菜单里面再弹一次菜单。
5. **⌘W 关托盘。** 托盘开着时 ⌘W 是托盘自己的键（列表上同 Esc，详情页上也直接关），不再落到无边框面板
   上响一声。
6. **主菜单跟着语言。** 在设置里换语言，隐藏的主菜单立刻按新语言重装，不等下次打开设置。
7. **保留标记不撞工具名。** 事件日志 tool 列里 Pulse 自己的标记是 `:status`（只说还在干活）与 `:dismiss`
   （Pulse 里的忽略）；接收端去掉厂商工具名开头的 `:`，所以厂商工具名永远拼不出标记，一个真叫 `status`
   的工具不再被读成状态行。为了重放旧日志，Copilot / OpenCode 行里的裸 `status` 仍按 `:status` 读（只有这两个
   Agent 的旧接收端这样写过）。

### 够得着（新的）

- **点一行去哪儿，一眼就知道。** 点行身（两行都算）= 前往（没有终端可落就打开详情）；行尾一列「›」
  约 28 pt 宽、与整行等高，**始终画着、始终能点**，点它 = 详情；⌥-点行上任何地方 = 详情。键盘不变：
  ↩ 前往，→ / 空格 详情，← / Esc 返回。行上 Agent 名的 tooltip 去掉了（VoiceOver 标签里仍有）。
- **指针指到哪行，哪行就是选中。** 只剩一个高亮，像菜单：指针和键盘移动同一个选中；只有键盘的移动会让
  列表滚动。VoiceOver 里行的默认动作仍是前往，「›」是它自己的「详情」按钮。
- **详情页每件事只说一次。** 主行成了页面头部的标题（至多两行、可选中），下面不再重复；只留一个时钟
  「本回合」（去掉头部的「状态 · 时长」和「开始于」）；停滞行的「为什么」就是行的第二行，不再说第二遍。
  问题全文、最近 5 步、最后的消息、错误、目录、落地提示与前往按钮都在。
- **列表不再折叠。** 去掉 12 行上限和「另有 N 个… / 收起」：每个会话都列出，在面板原有的高度上限内滚动；
  打开期间顺序照旧冻结，新行追加在末尾。
- **「开启」就在提示旁边。** 前往只落到 App、而挡在确切落地前的正是关着的终端自动化时，行上和详情页上的
  那句提示旁有一个「开启」：它改的就是设置 → 通用里同一个开关，需要的那一刻征得同意；下一次前往时 macOS
  仍会弹出它自己的「自动化」询问。带按钮的提示停留 20 秒。
- **横幅上的「忽略」。** 「需要你」横幅除了「前往」多了「忽略」：与托盘的 ⌘D 走同一条路（Pulse 自己的
  `done`，tool 列 `:dismiss`，横幅撤回），只忽略横幅点名、仍开着的等待；**从不回答厂商的提示**，也不把
  Pulse 带到前台。
- **快捷键自己录。** 设置 → 快捷键从两个预设换成录制器：点它，按下一个带 ⌘、⌃ 或 ⌥ 的组合（Esc 取消，
  Delete 清除），按 macOS 的写法显示（⌃⌥⇧⌘ + 键）；存成 key code + Carbon 修饰键（`settings.json` 的
  `globalShortcut`），用 `RegisterEventHotKey` 注册，不需要任何隐私权限。macOS 自己占着的（⌘Space、⌘Q、
  系统键盘快捷键里开着的那些）或注册不上的，直说「不能使用这个快捷键」，旧的保留。旧设置里的 ⌃⌥Space、
  ⌥⌘P 读作同样的按键；默认仍是关闭。

### 删掉的

- 托盘底部的「另有 N 个… / 收起」、`TrayState.maxVisibleRows`、`showAllAgents` 与它们的文案。
- 详情页的「开始于」和它唯一的用户 `LogClock`（按区域格式化时刻的三个测试随之删除）。
- 悬停才出现的 14 pt「›」、单独的悬停底色、行上的 Agent 名 tooltip。
- 快捷键的两个预设（`HotkeyChoice`）与设置里的「关闭」选项。

### 已知限制 / 注意

- **这一版没有在真机上验证过。** 代码只在 CI（macos-26）上编译和测试：行尾「›」的点按区域、⌥-点、
  指针选中、横幅的「忽略」、快捷键录制器、「开启」按钮，都没有在一台真的 Mac 上和真的 Agent 一起跑过。
- **仍是 ad-hoc 签名、未公证的 `preview` 包。** Developer ID 还没到位。
- **27.0 写下的忽略没有标记。** 27.0 的忽略行 tool 列是空的：升级后启动重放日志时，它们读作厂商的
  「已回答」。于是一个极窄的情况会重新变红：27.0 里忽略了一个等待、Claude 随后对同一次提问的补发也已在
  日志里、而那之后这个会话再没有别的行——重放后它亮红（是启动基线，不发横幅），直到被回答或再忽略一次。
- **不是每个被占用的全局快捷键都能事先看出来。** Pulse 读 macOS 自己开着的键盘快捷键并拒绝一小份保留
  组合；别的 App 占着的组合只有注册失败时才知道，某些 App 用别的方式截键时 Pulse 看不出来。
- **快捷键的键名按美式键盘写。** 录下的是物理按键（key code）；非美式布局上显示的字母可能与键帽不同。

## 27.0.0 — Craft（匠）

这一版把 Pulse 做成一个**像 Mac 应用的** Mac 应用，同时把它读错的地方一一修好、把不再需要的东西删掉：
八个会让托盘说错话的问题各有一个钉住它的测试；再打开 Pulse 就是打开托盘，登录项交给 macOS，菜单栏的灯
清楚、跟着菜单栏着色；设置里能一键卸载 Pulse。它是一个大版本：hook 接收器**不再接受协议词**
（`permission`、`turn`、`done`… 作为事件名，或纯文本载荷）——只读每个 Agent 自己的厂商事件；事件日志的
`kind` 只认 v5 的十个词、不认别名；`tool` 列的 `status` 成为保留值；托盘上的「终端自动化」提议没有了，
改为设置里的一个开关。

这一版先以 GitHub 预发布发出，随后按维护者的决定直接转为正式版（Latest），没有等真机冒烟。

### 读对（修复）

1. **一行只应用一次。** 一次读取落地前又被要求读一次时，两次读到的同一批行不会被应用两遍（工具步骤
   不再重复、回合时钟不再被第二遍推后）；落地时只应用游标之后的行，来自旧一代日志的读取什么都不应用。
2. **忽略就是忽略。** 在 Pulse 里忽略一个等待后，Claude 约 6 秒后对同一次提问补发的
   `Notification permission_prompt` 不再让它重新变红、再发横幅（同一种阻塞、离那次提问 20 秒内、
   忽略之后没有提示或工具行、话没说出新东西）。
3. **压缩不丢标题。** 日志压缩时，每个会话总留下它第一条不是阻塞的行、标题出自的那条提示与最新的
   一条提示——重放之后标题、开始时间与本回合时长都不变。
4. **解析不了的 payload 一行都不写。** 被截断（1 MiB 上限）或坏掉的 JSON 不再变成一个把原始 JSON
   当问题的幽灵等待。
5. **上一回合的错误不留到下一回合。** 新的提示（或回合结束后的工具行）清掉上一回合的错误。
6. **状态行从不回答等待。** Copilot 的可恢复 `errorOccurred`、OpenCode 的 `session.status`
   忙碌 / 重试写成 `tool` 行、工具列为保留值 `status`：它让会话保持在跑，但不是一步、也不熄灭红灯。
7. **先脱敏、再截断。** 凭据从整段值里抹掉之后才截到行的长度——一个跨在截断处的 token 不会留下开头几位。
8. **重写后的日志按位置认行。** 以最后应用的那一行为锚：锚之后的都是新的，即便文本和之前的某行相同；
   压缩没留下锚时，才逐行对上下一个同文的已应用行。
- **从 hook 到横幅的端到端测试**：七个 Agent 各自的厂商载荷 → `pulse-hook` 写行 → 引擎按游标读入 →
  灯 → 欠的横幅 → 厂商的回答 → 灯熄、横幅撤回；Codex 与 Cursor 的「像授权的」事件从不让它们变红。

### 像 Mac 应用（新的）

- **再打开一次就是打开托盘。** 在访达或 Spotlight 里再打开 Pulse、或启动第二份副本：托盘打开并选中
  最久的等待，不造窗口；第二份副本只发一个不带内容的分布式通知就退出。
- **登录项交给 macOS。** 「登录时打开」是 `SMAppService.mainApp`，出现在系统设置 → 登录项；开关显示
  macOS 的回答（待批准时给「打开登录项」）。旧版本自己写的 LaunchAgent 启动时卸掉，并改为向 macOS
  注册，你的选择保留。设置卡多一个「登录时打开」复选框，默认不勾。
- **菜单栏的灯清楚了。** 按按钮自己的尺寸绘制（不再先画 16 再缩到 15 发虚）；灰灯是 template、跟着
  菜单栏着色，红 / 绿 / 橙保留颜色；托盘开着时按钮保持按下；按下鼠标就打开；右键是「打开 Pulse ·
  设置… · 退出 Pulse」。
- **隐藏的主菜单**：⌘W 关设置、⌘C / ⌘A 作用于可选文字、⌘, 与 ⌘Q。
- **整行都能点。** 托盘行整行是一个按钮；Agent 名挪进悬停提示与 VoiceOver。
- **VoiceOver 只报新的等待**，并把时间说全（「4 minutes」「4 分钟」），不念画出来的「4m」。
- **跟随区域。** 详情页的时刻用区域自己的格式（「3:04 PM」/「15:04」）；带数量的话分单复数；英文用
  「Gray」；语言选择器照实写「简体中文」。
- **横幅按会话成线程。** 标题「Agent · 项目」、副标题是会话的任务；每个会话一个通知中心线程；只有
  macOS 说可以时才标为时间敏感。
- **逐个 Agent 安装 / 移除 hook。** 设置 → Hooks 每行有自己的「安装」或「移除」，只动那一个 Agent。
- **终端自动化是设置 → 通用里的一个开关**（默认关）；行上不再有提议。
- **卸载 Pulse。** 设置底部「卸载 Pulse…」先确认、逐条说出要移除的：装着 Pulse hook 的 Agent（经安装器
  逐字节还原）、登录项、`~/Library/Application Support/Pulse`；确认后先移除全部 hook，一个都不剩才注销
  登录项、删文件夹、退出，并在访达里显示 Pulse.app 由你拖进废纸篓。有 hook 移除失败就停下，别的都不删。
  README 新增「卸载」一节。
- **右键菜单写着按键。** 托盘底部那行静态的按键说明删了；行的右键菜单每一项旁边写着同一件事的键
  （↩ 前往、→ 详情、⌘D 忽略、⌘M 静音）。

### 分发

- **首次打开的说明改了。** macOS 15 起按住 Control 点「打开」不再能放行未公证的 App：DMG 里的说明、
  Release 说明与 README 先写「系统设置 → 隐私与安全性 →『仍要打开』」，终端里的
  `xattr -dr com.apple.quarantine /Applications/Pulse.app` 作为另一种方式。
- **每个 Release 附 DMG 的 `.sha256` 文件**，`shasum -a 256 -c` 即可校验。
- **预发布闸门。** 提交标题带 `[release] [prerelease]`（`scripts/release.sh X.Y.Z --commit --prerelease`）
  时，CI 构建同一个 DMG、同一份说明，但在 GitHub 上发成 pre-release、不设为 Latest；维护者真机验证后在
  GitHub 上把它转为正式版。
- **更新检查只读一个地址**：GitHub 的 `/releases/latest`。列表 feed、「预览版也看预发布」的分支都删了，
  所以预发布对应用内检查不可见——这正是闸门要的。
- **分发通道两态**：没有公证的构建都是 `preview`，公证并 staple 成功才是 `stable`；CI 从来产不出的
  `signed` 一档删掉了。未公证的包永远不会自称 stable。

### 删掉的

- **协议词输入**：`pulse-hook <agent> permission|question|turn|done|…` 与纯文本载荷不再被接受，只有每个
  Agent 的适配器读它自己的厂商事件；事件日志的读取也不再认 `stop`、`idle_prompt`、`agent-turn-complete`
  这类别名。`docs/samples/attention-bridge/` 与「手动上报」一节一并删除。
- **托盘底部两行**：「N 个较早的会话未显示」（连同 `staleHidden` 计数与它的单复数文案）和静态按键说明。
- **没人加载的资源**：`pulse-app-icon-1024.png`、`pulse-idle` / `pulse-running` / `pulse-waiting`（PNG、@2x、SVG）、
  `openai` 图标、所有 SVG 副本；Agent 图标只读 PNG（`make_agent_icons --check` 保证每个 Agent 都有），
  字母标的退路与 `AgentSpec.monogram` 删掉。App 图标 `AppIcon.icns` 移出资源包，只拷进 `Contents/Resources`。
- **出厂 App 里的 QA 开关**：`--appearance=` / `--language=` 挪进 `PulseQA`；`package_check.py` 在出厂
  二进制里发现它们就失败。
- **两个截图脚本合成一个** `scripts/qa_captures.sh`（`surfaces` / `status` 两种模式）；CI 只把截图上传为
  这次运行的产物，从不写进仓库或 Release。
- `script/build_and_run.sh`（重复 `package.sh`、带一段失效的 os_log 遥测）与指向它的 `.codex` 环境。
- **文档**：每个 Agent 的事实只在 `docs/vendor-formats.md`（与 `vendor-formats.json`）里写一遍，其余文档
  链接过去；`docs/architecture.md` 缩成几段英文，数据流只在 `AGENTS.md`；`attention-bridge.md` 改为英文；
  17.0.0 及以前的 CHANGELOG 段落移到 `docs/changelog-archive.md`。

### 已知限制 / 注意

- **这一版没有在真机上验证过。** 代码只在 CI（macos-26）上编译和测试：再打开、登录项、菜单栏的灯、
  右键菜单、VoiceOver、横幅线程、卸载，都没有在一台真的 Mac 上和真的 Agent 一起跑过；维护者决定
  不等真机冒烟，直接作为正式版发布。
- **仍是 ad-hoc 签名、未公证的 `preview` 包。** Developer ID 还没到位：公证、Sparkle 自动更新、时间敏感
  通知需要的 entitlement、跨更新稳定的隐私授权（每次更新 macOS 可能重新询问），都要等它。
- **繁体中文系统显示简体。** 只有一张中文表，语言选择器照实写「简体中文」。
- **一个真叫 `status` 的厂商工具**会被当成状态行读：它不算一步、也不熄灭红灯。
- **从旧版本升级**：旧日志里用别名写的行（只有外部脚本会这样写）不再被读；Pulse 自己写的行不受影响。

## 26.0.0 — Step（一步）

这一版的目标是简化、聚焦：**一行说清一个会话在做什么——上一步是什么、这一回合跑了多久——而且只凭
Agent 自己的 hook 事件。** Pulse 不再读任何厂商文件（没有 transcript），Codex 只装 `hooks.json`；
同时合并了行的几层中间值、一处计数，删掉详情页里给开发者看的块和一个门禁。源码从 15.2k 行降到 14.8k 行。
这是一个大版本：事件日志第 9 列不再是 transcript 路径（写空、永不读），「读 transcript 拿标题与最后的
话」这项能力删除了；25.0 写下的日志照常能读，但第 9 列被忽略。

### 新的

- **上一步回来了。** 会话簿按会话记下最后 5 个工具步骤（工具、目标、时间，来自 v5 `tool` 行）和本回合
  开始的时间，启动时从日志重放重建，不另存。运行中的行第二行安静地写「Bash · swift test · 12 分钟前」
  ——说的是已经发生的一步，从不写「正在」；时间位是本回合时长「14 分」。停滞的「为什么」点名上一步
  （「已经 23 分钟 没有新动静——上一步：Bash · swift test」）；详情页列最近 5 步和「本回合」。
  Copilot 的 `toolArgs` 读出命令或路径，Pi 扩展转发工具名与一个参数。
- **标题来自提示事件本身**：提交提示的那条 hook 事件带着原文（剥掉厂商信封、脱敏、至多 200 字写进日志），
  第一条说了事的提示（至多 120 字）就是标题；回合以错误结束时，hook 报的错误写进详情页。
- **为什么还是不显示 token。** 步骤、标题、最后的话都来自 hook 事件；token、上下文、费用、模型与套餐
  不是「需要你吗」这个问题的答案，而且要拿到就得读各家的会话文件或用量接口——那是另一个产品。
  `catalog_check` 仍然拒绝任何读 `usage` / `token_count` / `rate_limits` / `cost` 的代码。
- 「复制报告」多一节「sessions」：每个列出的会话一行——状态、事实来自 hook 还是只有进程、前往是否精确、
  进程是否在盯、最近事件多久前；不含路径、提示、会话 id 或项目。

### 删掉的

- **读 transcript**：标题与最后的话不再从厂商的会话文件里读，只来自事件；日志第 9 列写空、不读。
- **Codex 的 `notify` 与 `config.toml`**：Codex 只装 `~/.codex/hooks.json`，`config.toml` 一个字节都不动。
- **详情页的「来源」一行与折叠的「Pulse 如何读取这个会话」**：这些信息搬进了「复制报告」；对应文案
  （中英）一并删除。
- **`appearance_check` 门禁**，以及 `catalog_check` 里的 README 矩阵核对与「按 Agent 的表又长出来」的
  正则——它们守的是文字，不是事实。名册、只经 libproc 的进程规则、隐私与不读 token、拦截类事件、
  hook 出处这些检查照旧。
- **中间层与死代码**：`Explain` 并进 `TrayRowModel`（行的每一句话是它上面的纯函数，详情页说同样的话；
  灯的一句规则在 `TrayState`）；`Census`、`sectionTotals` 与托盘头部各自数一遍，合成投影里只数一次的
  `TrayState.Counts`；随 transcript 与 Codex notify 一起走的代码。

### 修复

1. 安装失败的 Agent 不会再在设置卡里被当作「连接」重新提供（同样会失败），而是单独一条提示说明原因、给出「打开设置」；
2. 设置卡只列这台 Mac 上装了的 Agent，不再因为一个进程在跑就列出；
3. 找不到属于 Agent 的祖先进程时，`pid` 写空，不再误记成 hook 的直接父进程（通常是随 hook 退出的 `sh -c`）；
4. 事件日志读失败会重试，从 5 秒起翻倍、最长 1 分钟，只排一个定时器；读失败不清空已应用的状态；
5. 行只在 `0x0A` 字节处断开：字段里的 U+2028、NEL 或单独的 `\r` 不再把一条记录切成两半；写入时
   NEL、U+2028、U+2029 与其他换行一样被压平成空格；
6. 压缩日志时，正在追加的那一行一定保留——追加只在这一行真的进了文件时才算成功；
7. 没有会话 id 的忽略（`done`）按 Agent + 目录认领，不再清掉同一 Agent 所有无会话的条目；
8. `docs/samples` 里的示例桥接脚本改为调用 `pulse-hook`，不再自己拼日志行；
9. 被压缩重写的日志按位置认出已应用的行，同一文本写了两次就应用两次，不再只按文本去重；
10. 语言选项里的「跟随系统」在中文界面下不再写成英文 System；
11. 改一项设置只执行它需要的副作用（例如改语言只重注册横幅按钮并重新投影，不再重装快捷键、重设登录项、重启更新检查）。

### 已知限制 / 注意

- **这一版没有在真机上验证过。** 代码只在 CI（macos-26）上编译和测试；上一步、本回合时长、设置卡、
  横幅撤回与补发、落点，都没有在一台真的 Mac 上和真的 Agent 一起跑过。
- **Pi 与 OpenCode 没有提示事件**，所以没有标题，主行退回最后的话或项目。
- **Cursor 与 OpenCode 的 hook 不报工具名**，所以没有上一步，它们的行始终一行、不会停滞变橙。
- **事件日志现在存提示原文**（脱敏、至多 200 字），文件仍是 0600、只在本机。
- **从 25.0 升级**：25.0 写进 `~/.codex/config.toml` 的 `notify` 一行，26.0 不再管理——卸载 hook 也不会
  还原它。需要的话，升级前在 25.0 里先卸载 Codex 的 hook，或手动删掉那一行。
- 没有 Apple Developer 账号时，发布的包是 `preview`、ad-hoc 签名、未公证；第一次打开要按住 Control
  点按 Pulse.app →「打开」。

## 25.0.0 — Reach（抵达）

这一版只做一件事：**每一个真正的「需要你」都到达你一次，回答了就消失，一个键就回到提示前。**
为此先做减法（Pulse 自己的记录、诊断窗口、过滤框都删了），再把 hook 事件收成一个追加式事件日志并修掉
审计出的 16 个问题，最后把「抵达」这条路从第一次打开到按下 ↩ 逐段补齐。源码从 17.5k 行降到 15.2k 行。
不兼容旧版本：旧的 `attention.tsv`、活动目录与 `session-log.json` 在启动时删除，不读、不迁移。

### 减法

- **Pulse 不再存自己的记录。** `SessionLog`（`session-log.json`）、会话时间线、活动日志、通知审计都删了；
  横幅记账改为只在内存里的 `WaitLedger`，重启从零开始，启动时已经在等的等待是基线、不补发。
- **诊断窗口删了**：设置 → Hooks 就是诊断（每个在这台 Mac 上的 Agent 一行，不在的合成一行，
  「复制报告」）。托盘头部的「新鲜度」、过滤框、设置里的「终端」一节也删了。
- **一个投影**：`SessionProjection` 与 `SnapshotBuilder` 合成一个纯值 `TrayState.project`——
  行、灯、标题、计数、新等待的边沿一次算出。
- **QA 代码不进产品**：夹具、截图与预览窗口搬进独立的 `PulseQA` 可执行目标；发布的 app 只有 `PulseBar`。
- AGENTS.md 与代码注释改为只说现在的事实；版本号只写在 CHANGELOG。

### 一个事件日志（Attention Protocol v5）

- 所有 hook 事件（包括每次工具运行）按顺序追加到一个文件 `events.tsv`：十一列 v5 行（多了 `tool`），
  只追加、0600、超过 1 MiB 按会话压缩（开着的阻塞与回答它的行永不丢）。
- **启动时先整份重放再画第一次托盘**；之后按字节偏移读新行，日志被压缩重写（新一代）时整份再读、
  只应用没应用过的行；读失败或读到空不重置任何状态。
- 审计修掉的 16 个问题：
  1. 失败的工具（Claude `PostToolUseFailure`）也算回答了它的权限请求；
  2. 重启后已回答的等待不再变红（回答它的那次工具运行也在日志里、按顺序重放）；
  3. 答案前后的并行工具不再把答案盖掉（旧的活动文件每会话只留最后一次）；
  4. 进程号被别的程序复用即算会话结束；
  5. 一个 Cursor / OpenCode 进程一整天跑着很多会话：活着的进程只留住工作中与需要你的会话，空闲、
     过期的照常离开列表；
  6. 中途被打断、永远不报 Stop 的回合不再无限橙：两小时无消息转为「最近」；
  7. Claude 的 AskUserQuestion 显示问题本身、ExitPlanMode 显示计划第一行，不再是工具名；
  8. Pi 的提示没有标题时不再显示字面的 `ui_prompt`；
  9. pid ≤ 1 永不写进事件；
  10. Pulse 的安装标记只认整段 `pulse-hook` 命令（`impulse-hook.sh` 不是）；
  11. 带注释（JSONC）的设置文件拒绝改写并说明原因；
  12. CRLF 换行原样保留；
  13. BOM 原样保留；
  14. 空的用户 hook 数组（`[]`）逐字保留；
  15. Codex 的 `notify` 按整条 TOML 语句识别与移除（跨行也一样）；
  16. Pi 的排除词只看程序本身，`pi ./pipeline.ts` 仍是 Pi。
- 另外：只提交了 prompt、还没跑过工具的会话不算停滞（停滞要有工具事件为证）。

### 抵达

- **横幅随等待撤回。** 等待被回答、被忽略或会话结束时，它的横幅从通知中心撤走（已送达与排队中的都撤）；
  汇总横幅在它点名的最后一个等待关上时撤走；送达途中就被回答的，一送达就撤。点一条等待已经不在的横幅
  只打开托盘，不再跳到一个已经没有的提示。
- **在眼前的等待补发一次。** 提示窗口当时就在最前的阻塞先只亮灯；30 秒后它还开着、而它的 App 已不在
  最前，补发一次横幅（从那时起每一拍沿会话进程的父链看一次前台 App，App 还在最前就继续等）。启动时重放出的等待永不补发。
- **第一次打开有一张设置卡。** 这台 Mac 上有没连接的 Agent 时，托盘唯一的提示是「在这台 Mac 上找到
  Claude、Codex——连接」，排在通知授权之前，空托盘里也有。一次点击：装上 hook、请求通知授权，然后列出
  剩下的事——「Codex：在 Codex 里运行 /hooks 并信任 Pulse」「已在运行的会话会在它们的下一步之后出现」，
  直到「知道了」。空态改为照实的一句「已连接的 Agent 开始工作时，会话会出现在这里」。
- **一个手势。** 点菜单栏与全局快捷键都打开托盘并选中最久的等待（没有就第一行），一个 ↩ 就到提示。
  快捷键只提供编辑器不占用的 ⌃⌥Space、⌥⌘P，仍默认关闭；存下的 ⌘⇧P、⌘⇧U、⌃⌥P 读作关闭，需要重新选（⌘⌥P 原样保留，现在写作 ⌥⌘P）。
- **一次性的自动化提议。** 第一次因终端自动化关着而只落到 App、而打开它本可以确切落到 iTerm 会话或
  Terminal 标签时，行上问「下次直接跳到那个标签页——macOS 会询问你一次」[允许] [暂不]。回答过就不再问
  （记在 `settings.json` 的 `automationOfferAnswered`）。
- **文案一遍**：一个概念一个词（设置、需要你、运行中、轮到你、最近、仅进程、停滞），「」引号与不带空格的
  「——」；「为什么」说人话、不提 hook——「Claude 请求权限 · 4 分钟前」「在 Pulse 之前启动——下一步之后
  显示详情」；汇总横幅「N 个 Agent 需要你」；preview 包写「ad-hoc 签名 · 未公证」，不再写「未签名」；
  版本不一致的提示不再让用户去跑打包脚本。`surface_check.py` 拒绝任何含 hook 的 `explain*` 文案。
- 「复制报告」多写两件事：全局快捷键与它是否注册成功、自动化提议是否已回答。

### 已知的不确定

- **没有在真机上验证。** 这一版的横幅撤回、30 秒补发、设置卡与自动化提议都只有单元测试与截图夹具，
  没有在一台真的 Mac 上跑过 Notification Center、TCC 自动化询问与各家终端。
- **Cursor 的 hook 形状最不确定**：它对照的是文档而不是源码，而那份文档在构建环境里打不开，事件名与字段
  是按第三方的类型绑定核对的；漂移时它最可能先坏。
- **20 秒宽限**：阻塞后 20 秒内结束的回合先暂存；拒绝后灯会多红到宽限期满，才落到「轮到你」。
- **30 秒补发靠时钟一拍**：30 秒内的等待让时钟每 5 秒走一拍（省电模式 10 秒），补发最多晚几秒；
  如果 App 一直在最前而你早已离开座位，它就一直不补发——Pulse 只知道前台是谁，不知道你在不在看。
- **启动前就在跑的会话**在它的下一个事件之前只显示为「仅进程」，没有标题、问题与时间。
- **自己写的桥接脚本**必须往 `events.tsv` 一次追加整行 v5（十一列）；v4 行与半行都不读。

## 24.0.0 — Exact（准确）

这一版做了取舍：只支持 7 个主流 Agent，而且只听它们自己说的话。Pulse 不再翻各家的会话文件去猜状态，
每一盏灯都来自 Agent 官方 hook 推送的事件。源码从 25.5k 行降到 17.5k 行，测试从 12.7k 行降到 7.1k 行。
不兼容旧版本。

### 7 个 Agent

- **能变红（需要你）的 5 个**：Claude Code、Gemini CLI、Copilot CLI、OpenCode、Pi —— 它们的官方 hook
  会在请求权限或向你提问时通知 Pulse。
- **只显示「运行中 / 轮到你」的 2 个**：Codex（它的权限事件在自己的自动审核之前触发，会假红）和
  Cursor（没有这个事件）。界面上直接写「不会告诉我们它在等你」，不再假装。
- 其余 26 个 Agent 移除：它们要么没有官方事件，要么只能靠解析文件猜。

### 事件驱动

- **hook 是唯一的状态来源。** 每个 Agent 装的都是厂商文档里的事件，只装不会影响 Agent 决定的那些
  （不装 PreToolUse 一类会返回决定的 hook；Claude 的 hook 全部 `async`）。OpenCode 和 Pi 各装一个
  几十行的插件 / 扩展。安装可完全撤销：Pulse 记下原文件，卸载时逐字节还原；只改配置里的 `hooks`
  一段，其余内容和格式一字不动。一个 Agent 的配置坏了，不影响其他 Agent 安装。
- **整个文件扫描层删除**（约 9k 行）：目录遍历、20 多种格式解析、SQLite 读取、新鲜度窗口、
  `ps`/`lsof` 轮询、「读取受保护的应用数据」开关都没了。
- **一个会话状态机。** 事件按顺序归约成每个会话的状态：空闲、运行中、需要你、轮到你、已结束。
  回答了请求（对应工具的下一个事件、新的提问、忽略）红灯就灭；别的并行工具的活动不会把它误灭。
- **进程只用来判断「还在不在」。** 用 libproc 找没有事件的 Agent 进程（Pulse 启动前就在跑的会话，
  先显示「仅进程」），用 kqueue 监听进程退出来结束会话。没事时不轮询，扫描间隔从 30 秒退到 5 分钟。
- **标题和最后的消息只在需要时读**：这一轮结束、等待或打开详情时，读 hook 告诉我们的那一个会话文件。

### 一键到提示符

- hook 触发时记下终端位置（tmux pane、iTerm 会话、tty、终端程序），↩ 直接落到那个 pane 或标签页。
- 能精确落点时按钮写「前往终端」，只能打开应用时写「打开应用」，并在行上说明。VS Code / Cursor 里
  会打开会话所在的文件夹，但不能选中具体终端 —— 界面会照实说。

### 修复（发布前审计出的 19 项，择要）

- Gemini、Copilot 回答权限请求后红灯不灭 —— 现在装了它们的工具完成事件。
- 没有工具级事件的 Agent（如 Cursor）长时间工作不再被误判为停滞。
- 同一会话里并行的其他工具不会让真实的等待消失。
- Claude 的 `idle_prompt` 不会让已看过的「轮到你」重新出现；第二个权限事件不会覆盖更具体的请求内容。
- 进程匹配只看可执行文件本身（`pinentry-mac` 不再被当成 Pi）。
- OpenCode 的子 Agent 并入父会话，不再单独成行。
- 安装和卸载不会并发；安装记录文件从一开始就是私有的；错误信息翻译成当前语言。

### 诚实说明

- 开发环境没有 Mac 和编译器：代码只在 CI（macos-26）上编译和测试过。**各 Agent 的 hook 是否按文档
  触发、落点是否精确，都还没在真机上验证过。**
- Cursor 的 hook 格式来自第三方类型定义（官方文档站被代理拦截），是 7 个里最不确定的。
- Pulse 启动前已经在跑的会话，要等它的下一个事件才显示任务名和状态。
- 一个请求如果在 20 秒内紧接着这一轮结束，红灯会在宽限期结束后熄灭。

## 23.0.0 — Essence（本质）

这一版继续做减法，并且把剩下的部分按「一盏灯」重新搭了一遍。不兼容任何旧版本：旧的设置、历史文件和
协议写法都不迁移，直接丢弃。源码从约 34.7k 行降到 25.5k 行，测试从 18k 行降到 12.7k 行。

### 删掉的

- **Respond 删除。** Pulse 不再替你回答任何权限请求，hook 也不再等待裁决：它写一行事件就退出。
  回答永远在 Agent 自己的提示里给出。
- **Python hooks 整套删除**，只保留原生 `pulse-hook`。hooks 安装器仍只装 Claude 和 Codex。
- **更新只检查、不安装。** 有新版本时打开 Release 页；下载、校验、原地安装、回滚、重复安装检测、
  崩溃恢复提示全部删除 —— 没有公证版本，这些路径从来没有被用户走到过。
- **「稍后」删除。** 只剩两个动词：忽略这条等待，静音这个 Agent。
- **空闲通知、实时更新开关、按 Agent 的应用数据授权删除**（合成一个开关）；Attention 桥工具包移出
  app，只在文档里给命令；多机残留（`PULSE_HOST`、主机列、v1 协议）删除，attention 行必须是 8 列。
- **离开期间的变化提示、等待历史、会话摘要（`SessionDigest`）** 删除。
- **格式未核实的 11 个 Agent 不再推断「需要你」**（Cursor、Cursor Agent、Amp、Amazon Q、Cascade、
  Windsurf、Augment、Zed、Kiro、Droid、Command Code）：它们只显示在跑。等格式核实后再逐个打开。

### 重新搭的

- **一个事件簿。** `session-log.json` 取代原来的 ledger、hook 历史、时间线和忽略列表四份文件；
  时间线、通知去向、活动记录都是它的视图。安静的扫描不写盘；重启后正确闭合会话，不把停机时间算进去。
- **状态分三块。** `ScanEngine` 负责扫描，`WaitNotifier` 负责通知，界面只观察 17 个属性的
  `StatusStore`。设置是一个 `settings.json`，9 项。
- **会话身份稳定。** 一行的 key 从出现到消失不再变化（`RowIdentity`）；只看到进程的行在会话出现后
  直接消失，不再「升级」。所有 remap 代码删除。
- **一个解释。** `Explain` 给每一行一句「在做什么」和一句「为什么是这个状态」，托盘行、详情页、
  菜单栏提示都说同一句话。原来的 `RowNarrator`、行卡片、Why 卡、诊断卡等 8 个模块删除。

### 界面与交互

- **灯按「需要什么」分形状**：实心 = 需要你，圆环 = 在跑，空心灰 = 轮到你 / 最近，虚线 = 只看到进程。
  橙色只留给停滞和出错；只看到进程不再变橙。菜单栏和托盘用同一套图形。
- **菜单栏只在需要你时出字**，例如「2 · 4 分钟」；提示框只有一句：灯为什么是这个颜色。
- **头部一行说清「为什么」和「多新」**：「2 个需要你 · 3 个运行中 · 3 秒前更新」；扫描停了会变橙说出来。
  刷新按钮删除（⌘R）。同一时间最多一条提示，每条一个动作。
- **一行只有一行**：灯、Agent、项目、正在做的事、时长；只有等待（问题）和停滞/出错（原因）才有第二行。
  去掉整行底色、「新」蓝点和重复的时间。托盘打开时行顺序冻结，不会在鼠标下移动。
- **键盘**：打字就是过滤（有可见的输入框，⌫ 只删字）；↑↓ 选择，↩ 前往，→ 详情，⌘D 忽略，⌘M 静音，
  Esc 逐层退出且在任何状态下都有效。全局热键永远是开关托盘。点横幅只聚焦终端。
- **详情页每件事只说一次**：问题和动作、原因、带刻度的 60 分钟时间条、最后的消息、计划、错误、
  通知去向、几项事实；读取方式默认折叠。
- **「健康」改为「诊断」窗口**：先列问题，再每个 Agent 一行，活动记录单独一页并带日期，一键复制报告。
- **设置一页 7 组**；文案一个概念一个词（需要你 / 运行中 / 轮到你 / 最近 / 仅进程 / 停滞）。

### 修复

- 在终端里批准了权限请求后，红灯不再一直亮到这一轮结束。
- 同一会话的第二个请求会重新通知；忽略之后的新请求不再被当成已忽略。
- 打字过滤不会再误触忽略或静音。
- 没有会话 id 的 hook 等待能正确忽略，也不会清掉同一 Agent 其他会话的等待。
- 已经解决的等待不再弹横幅，积压的通知队列不再无限增长；点旧横幅不会记到新的等待上。
- 等待期间每轮扫描不再重绘界面；只看到进程和「轮到你」的会话不再拖住高频扫描。
- hook 不会因为 stdin 没关而卡住；空事件类型不再变成红灯；一个坏字节不再让所有等待消失。
- hooks 自检不再和扫描抢同一个文件路径。
- 已完成但进程还在的会话显示灰色，不再亮绿。
- 打开托盘时头部不再闪橙；提示出现或消失时面板会重新贴合；超过当天的时间带日期。

### 工程

- gate 合并：四个目录检查合成一个 `catalog_check.py`；删除只守护已删代码的检查。
- 测试按组件重组：47 个按版本命名的文件合成 13 个（核心、采集、转录、厂商格式、attention、构建、
  解释、事件簿、通知、托盘、设置、诊断、引擎）。

### 诚实说明

- 开发环境没有 Mac 和 Swift 编译器：所有代码只在 CI（macos-26）上编译和测试过，新界面没有在真机上看过。
- 「批准后红灯熄灭」依赖同一会话随后出现的活动事件；如果 Agent 并行调用工具，灯可能提前熄灭。
- attention 协议有一处行为变化：没有会话 id 的 `done` 只清掉没有会话 id 的等待。依赖旧行为的第三方
  桥接需要带上会话 id。
- 格式未核实的 11 个 Agent 在这一版不会变红，这是有意的取舍。

## 22.0.0 — Lamp（一盏灯）

这一版是减法。Pulse 回到它最初的样子：菜单栏里一盏灯，告诉你哪个 Agent 在跑、哪个在等你。
13.0 以来加上的编排能力（Mission、候选方案、检查、派发、工作树、终端操作）、跨机器的 Respond 和
Workbench 窗口全部删除，不保留开关。留下的部分重做成一行一个会话、键盘可达，并且每一个颜色、每一条
通知都能说清来历。

### 删掉的

- **编排整体删除**：`PulseManaged` 目标（Pulse 自己启动的会话）、Mission 与候选方案对比、
  `EvidenceBook` 检查与证明卡、派发与 worktree、终端输入、工作区冲突提示。Pulse 看着编排器，
  自己不再是编排器 —— 这些能力和「一盏灯」是两个产品，放在一起让两边都平庸。
- **跨机器 Respond 与 fleet 广播删除**。Respond 只在本机：批准仍然只出现在完整请求旁边
  （`canOfferAllow`），横幅仍然只有「拒绝」；不再有远端密钥、远端裁决目录和主机列。
- **Workbench 窗口删除**。它的检查器、摘要和展开卡片合并成托盘里的一个详情页。
- 设置里删掉了分组、提示音、静默时段、按 Agent 静音列表、停滞阈值、推迟时长和历史保留 ——
  静默和声音交给 macOS 的专注模式与通知设置；静音改在行菜单里做。
- **迁移**：第一次启动 22.0 时一次性删除 `evidence/`、`managed/`、`missions/`、`fleet.d/`
  以及 `respond.d/` 下的远端请求、裁决和密钥（标记文件 `.cleanup-22.0`）。本机 Respond 的
  请求文件和 attention 记录不受影响。
- `pulse_hook.py` 只在这台 Mac 空闲超过离开阈值时才为 Respond 暂停请求；有人在用就直接放行给
  Agent 自己的提示 —— 以前远端能答时它会等。

### 一行一个会话

- **托盘每行只有一行**：灯的形状、Agent、项目、任务、时间。等待行多一行问题；停滞 / 失败多一行
  橙色原因。其余动作都在右键菜单和详情页里。
- **灯有形状，不只靠颜色**：实心（在跑、等你）、半实心（停滞、出错）、虚线（只看到进程，
  没有会话数据）、空心（轮到你、最近、空闲）。色弱和灰度下也分得开。
- **详情页**（→ 或行菜单「详情」）：任务、为什么是这个状态、最近一小时的时间条、完整的
  Respond 请求（批准就在旁边）、Agent 最后说的话、计划、事实、这条通知发生了什么、读取诊断。
  ← 或 Esc 返回。
- **键盘优先**：打开托盘直接打字就是过滤；↑↓ 选择，↩ 聚焦终端，→ 详情，⌫ 拒绝或忽略，Esc 先清
  过滤再关面板。底部一行写着这些键。
- **头部一行彩色计数**，「⋯」里是健康、设置、退出；同一时间最多一条提示（维护 / 扫描不完整 /
  已暂停）。
- **设置是一页**：通用、快捷键、通知、hooks、控制、数据访问、更新、关于；Attention 桥的开发者
  工具在「高级」折叠区里。从别处跳进设置会滚到对应的那一节。

### 看得见（可观测性）

- **每个会话有时间线**：Pulse 每次扫描记下状态变化（在跑 / 数据少 / 停滞 / 等你 / 轮到你 /
  最近）和依据（hook、会话文件里的待答、`claude agents`、会话文件、进程），保存在
  `session-timeline.json`（最多 128 个会话、每个 48 段、24 小时）。详情页把最近一小时画成一条
  时间条，并写出每种状态各几分钟。
- **灯为什么是这个颜色**：鼠标停在菜单栏图标上，提示里写出决定颜色的规则、最多三个驱动它的会话，
  以及没算进去的（已推迟、较早隐藏的）。
- **每条通知有去向**：发了、合并进汇总、被系统拒收、没发以及为什么（在最前面、已静音、已确认、
  等待中、通知关了、没授权、刚启动）、什么时候点了、确认了、推迟了、解决了。写在详情页里。
- **活动记录**（健康 → 活动）：所有会话的状态变化和通知去向，按时间倒序、可按 Agent 过滤，
  不用再翻 debug.log。
- debug.log 里每轮扫描的「apply」行只在内容变化时写，安静时不再刷屏。

### 修复

- 「N 个较早的会话未显示」只算最近 24 小时里停下的会话，不再把一个月前的记录都算进去。
- 等待通知的标题规则统一，第二轮扫描不再重写 ledger。
- 后台更新检查失败不再把「已是最新 / 有新版本」改成「检查失败」，也不再闪「正在检查」；只有手动检查
  才显示进行中。
- 下载更新失败按原因说：网络、HTTP 状态、校验失败、需要公证版本、没有可校验的安装包、系统不支持，
  不再一律说「校验失败」。
- 卸载 hooks 后，「Claude 在跑但没装 hooks」的提示不再每次都回来；重新安装会重新打开它。
- 只写了 `~/.codex/hooks.json` 的 Codex 也算已安装 hooks。
- 本机 Respond 读取请求时先读最新的，过期文件不再占用 32 个的读取额度 —— 以前一堆过期请求能把
  真正在等的那个挤出去。
- 托盘面板动画缩放后阴影和圆角会重新贴合；点菜单栏图标能正常开关面板，不会被关闭又立刻打开；
  菜单栏图标按菜单栏自己的明暗绘制。
- hooks 配置文件写出时不再把 `/` 转义成 `\/`。
- 诊断里的相对时间和「会话」标签跟随应用语言；健康页的「上次读取」用真实的扫描时间。

### 诚实说明

- 这台开发环境没有 Swift 编译器，也没有 Mac：代码只在 CI（macos-26）上编译和测试过，托盘的新
  外观（一行行、灯的形状、详情页、时间条）没有在真机上看过。
- 时间线从 22.0 开始记录，升级前的历史没有。
- Respond 的 P0-0 真机确认（决策格式被接受）仍未完成；格式不对时会被忽略并回落到 Agent 自己的提示，
  不会误批。

## 21.0.0 — Clarity（清晰）

这一版不加新能力，只做六件事：修 bug、界面现代和一致、细节、看得见、好用、简洁。依据是三路
源码审计（bug / 界面 / 可观测与易用），发现的问题逐条修掉，每一条都有测试或截图夹具。

### 修复（审计出的 21 项）

- **红灯不再自己回来或自己消失。** 忽略一条 `claude agents` 报告的等待后，下一轮扫描又把它点亮；
  「清除等待」对它不起作用 —— 都修了。Claude 在权限请求后立刻写出 Stop 的乱序情况，宽限期现在用
  两条事件各自的时间比较，不再用 Pulse 读文件的时间，所以请求没答时红灯不会在 20 秒后熄灭。
  `claude agents` 超时或失败一次，不再清空全部等待（也不再在恢复时重复弹通知）。
- **行上的内容对了。** Claude 子代理的记录不再并进主会话、抢走它的任务和最后一句话；Pi 只读当前
  分支（`/tree` 回退后不再显示已放弃分支的话）；同一会话多个文件合并时，模型、工具、token、计划
  都取最新的那个文件；Pi 不再把事件数显示成「完成 0/523」。
- **「轮到你」清得掉了。** 只有进程、还没读到会话文件的行接手了「轮到你」后，聚焦也清不掉，要等
  30 分钟 —— 现在行带上会话 id，「已看过」和「忽略」都写在 hook 自己的会话名下。
- **文件里的陈旧等待会熄灭。** Cline 的未答提问、Goose 的 elicitation、Kimi 的审批请求、
  OpenHands 的待确认：Agent 进程已经不在、记录又超过 30 分钟时，不再一直亮红。
- **聚焦终端不再替 iTerm 用户打开 Terminal.app**，只对正在运行的终端发脚本，并有超时，不会把
  菜单栏卡死在自动化授权弹窗上。
- **更新检查会重跑。** 长期不关机的 Mac 以前永远看不到新版本；失败后一小时重试，而不是等一天。
  更新失败的原因用你的语言说。原地安装后的重启不再卡在子进程上（该路径仅用于已公证版本）。
- 汇总通知的「稍后」推迟里面的每一个会话；热键优先跳到正在亮灯的等待，而不是已推迟的；按会话 id
  聚焦时只在同一个 Agent 里找；hook 事件在节流窗口里的最后一次不再丢；ledger 只在真的变化时写盘；
  attention 文件追加遇到坏字节不再清空整份文件；Goose 与 OpenHands 的读取不再吃光扫描预算。

### 一套视觉

- **`PulseTheme` 是唯一的视觉来源**：4 点网格的间距、三档圆角、几档填充、语义字号（跟随系统），
  每个状态一种颜色 —— 红（需要你）、绿（在跑）、橙（停滞 / 失败 / 只有进程）、灰，全部用系统动态色，
  暗色模式和「增强对比度」都会跟着变。审计时产品里有 7 种圆角、约 12 个字号、3 种红和 3 种绿。
  `surface_check.py` 之外，视图里散落的写死数值已经收回令牌。
- **一行只有一处红。** 等待行原来有左侧色条、红点、红色标签、红色问题文字、红框卡片五处红和六个
  按钮；现在是整行一层淡红底 + 红点与标签，问题用正文色，下面至多两个按钮（回答或聚焦、忽略），
  其余动作都在「⋯」和 VoiceOver 动作里，只出现一次。
- **不再抖。** 展开箭头和「⋯」参与布局，不再盖住时间；悬停不再改变行高；面板只在高度真的变化时
  调整、且带过渡；菜单栏标题用等宽数字；新等待只让灯暗一下（规格一直写的是「闪一次」，实际闪了
  三次），开了「减少动态效果」就不闪。
- **头部是按状态计数的胶囊**，分组标题不再重复同一个数；刷新按钮自己转圈，不再把计数换成「刷新中」。
- macOS 26 上托盘用 Liquid Glass，边缘有一条细线；更早的系统保持原来的菜单材质。

### 看得见

- **每个非绿色的行都说为什么**：停滞「已经 23 分钟没有新动静，超过你设的 20 分钟」、失败的上一次
  运行、只看到进程没有会话文件 —— 折叠状态下就显示，不用点开。
- **头部下面一行写着多久前更新、多久读一次**；关掉实时更新时明确说关了，不再看起来像是最新的。
- **看不到的会话说出来**：「3 个较早的会话未显示（Claude、Codex）」，原来只写进 debug.log。
- **「无法刷新」有自己的界面**和重试按钮，不再同时说「无法刷新」和「未检测到 Agent」。
- 通知被系统拒收、导出报告失败、写 pulse-hook 失败，都会在界面上留下痕迹。

### 好用、简洁

- **第一次打开是一张清单**，按这台 Mac 的真实状态打勾：通知、Claude/Codex hooks、受保护的应用
  数据，没做的旁边就是按钮。不再把人带进 Attention 桥的开发者工具。
- **Claude 或 Codex 在跑但没装 hooks 时**，托盘有一行提示，一键安装（仍只装 Claude/Codex）。
- **设置分成五个面板**：通用 / 提醒 / 连接 / 权限 / 关于。Attention 桥的工具收进「连接」里的折叠区；
  「快捷键」不再装着五个不相干的授权开关。全局快捷键从「开关 + 选择器」合成一个带「关闭」的选择
  （旧设置自动迁移，未开启的仍是关闭）。
- **「健康检查」一个窗口**：自检在最上面，每条下一步旁边就是按钮；下面是每个 Agent 能读到什么，
  格式漂移提到外面用橙色标出；报告与诊断收在一个菜单里；还写着上次读取的时间、频率和耗时。
- **Details 窗口并入 Workbench**：同一行原来有托盘卡片、Details、Workbench 三个检查器和两份
  Respond 实现；现在「在 Workbench 打开」直接选中那一行，「为什么」和读取诊断都在那里。
  Allow 仍只出现在显示完整请求的地方。
- **用词统一**：中文界面不再混着 `hooks` / `pending` / `Waiting`；「判决」→「你的决定」，
  「受管」→「由 Pulse 启动」，Mission / 候选 →「任务对比 / 方案」，验收 / 证据统一叫「检查」。

### 发布流程的一个修正

`version_check.py --fix` 会把 CHANGELOG 最新的标题直接改成新版本号。19.0.0 和 20.0.0 因此都把
18.0.0 的说明当成了自己的发布说明，这两节自己的内容也没有留在 CHANGELOG 里。现在 `--fix` 不再碰 CHANGELOG；下面的
18.0.0、19.0.0、20.0.0 三节已按原内容恢复。GitHub 上 v19.0.0 与 v20.0.0 两个 Release 的正文仍是
18.0 的文字，需要在网页上手动改。

### 为什么是大版本

删掉了 Details 窗口；设置里的全局快捷键从两个值合成一个（持久设置迁移）；托盘的交互（可见动作、
提示、空状态）整体改变。Attention 协议与会话状态格式不变。

### 这一版不说的话

- 没有本地编译环境，所有改动靠 CI 的构建、测试和截图夹具验证；截图我看不到，Liquid Glass 与
  新的托盘在真机上的观感需要你看一眼。
- 「子代理记录并入主会话」是按代码推断的，还没有用真实的子代理文件确认。

## 20.0.0 — Drift（照厂商源码读）

每个 Agent 的解析器都写明它依据的是厂商哪个仓库、哪个提交（14 个），或哪份文档（1 个），或诚实的
「未核实」（18 个）：`docs/vendor-formats.json`，gate 检查它，每周的漂移哨兵在被钉住的格式文件变动时
变红。对照源码审计后，11 个 Agent 的读取与格式不符，逐个按源码重写并配上按厂商格式造的夹具：
Gemini、Cline / Roo / Kilo、Goose（改读 `sessions.db`）、Kimi Code、Grok 的 `updates.jsonl`、
Copilot 的 `session-state`、Continue、OpenHands。三处会点亮假「需要你」的来源修掉了：OpenCode 的
`pending` 不是等待、Cline 系列已完成的任务不再亮红、认不出的 hook 事件不再当成等待。Grok 借
Claude hooks 的调用记在 Grok 名下；只有 Claude 走 Respond 扣留。Aider 与 Continue 如实标为没有
「需要你」来源。自检多了一行「读得比以前少」。

新的读取只用按源码造的夹具验证过，没有在装了这些 Agent 的真机上跑过；18 个闭源或没找到源码的
Agent 标为「未核实」，读取未变。

## 19.0.0 — Observe（观察）

- **状态按字段观察。** `StatusStore` 改用 Observation（`@Observable`）：一个视图只被它读过的
  属性刷新，扫描到同样的世界时什么都不刷新（`ScanQuietTests` 逐个属性核对）。
- **行下面的卡片都是值。** Respond、托管会话的权限请求与回复、展开的检查器、摘要都渲染
  `RowCardModel`；Respond 的点击带着屏幕上显示的请求 id 与摘要。
- **Mac 可以自检。** 设置 → 关于里一键运行只读自检：Claude/Codex hooks 是否装好并真的触发过、
  `claude agents --json`、Codex 会话格式、Respond 决定是否被取走，并可复制一份脱敏报告。
- 测试 target 也进入 Swift 6 模式。

## 18.0.0 — Current（跟上）

Pulse 没有第三方 Swift 包；它真正依赖的是工具链、CI 和两家厂商的契约。这一版把三者都追到
当前，并用上它们新给的能力。

### 工具链与 CI（有截止日期）

- **构建迁到 `macos-26` + Xcode 26。** 原来的 `macos-14` runner 已进入弃用期：10 月有多轮
  10 小时的计划停机，**2026-11-02 起完全停止支持**，Xcode 15.x 不在任何其它镜像上。CI 与发布
  现在跑在 macOS 26 上（目前 Swift 6.3.3）；截图墙也因此在 macOS 26 上渲染。
- **Actions 全部换到 node24 主版本。** GitHub 已于 9-23 移除 Node 20，而 checkout / cache /
  upload-artifact@v4、setup-python@v5、action-gh-release@v2 都还是 node20：现在是 checkout@v7、
  cache@v6、upload-artifact@v7、setup-python@v7、action-gh-release@v3。
- **Swift 6 语言模式。** `swift-tools-version: 6.2`；五个产品 target 都进入 Swift 6 模式，
  「警告即错误」改用官方的 `.treatAllWarnings(as: .error)`，不再靠 `unsafeFlags`。迁移只暴露了
  5 处原先编译器看不见的问题（两处日期格式化器缓存、图标缓存、通知中心、回收回调跨队列），逐一给出理由修掉。
- **Swift Testing。** 新的测试用 `import Testing`：16.0 的「轮到你」真值表改写成参数化测试，
  15 条厂商事件序列各是报告里一条有名字的用例；Codex 分页格式、Claude 自报探针也各有一组。
  XCTest 的 1205 个用例照旧；测试 target 暂留 Swift 5 模式（二十个 `@MainActor` 的 XCTestCase
  在 Swift 6 模式下是错误），随改随迁。
- 用 macOS 26 SDK 构建后，系统菜单与控件自动采用 Liquid Glass；部署目标仍是 macOS 14。

### 厂商契约

- **没装 hooks 的 Claude 也会亮「需要你」。** Claude Code 新的 `claude agents --json` 会报告
  每个会话是否在等、等什么（权限 / 需要输入 / 沙箱请求……）。这是厂商自己的报告，和 hook 一样
  可证，不是推断。Pulse 只在探测到 Claude 进程且未装 hooks 时调用它，至多每 15 秒一次、3 秒超时，
  连续失败就退避半小时；读不懂的输出一律当作「没有答案」，从不当作「仍在等」。红灯的来源标
  「Claude 自报」，「为什么」一句照实说；同一会话 hook 已报时以 hook 为准；对不上任何一行的报告
  不造行；可以像 pending 一样软忽略。
- **Claude 的提问终于到得了 Pulse。** 安装器的 Notification matcher 一直漏了 `elicitation_dialog`
  —— 所以 Claude 的澄清提问从没点亮过红灯。现在补上（含 URL 形式与完成事件）；新增
  `StopFailure`（回合因限流、认证等接口错误结束）→ 轮到你，并带上原因；经权限请求到来的
  `AskUserQuestion` 记为提问，且永不走 Respond 的扣留 —— 没有哪个「同意 / 拒绝」能回答一个问题。
  需要重新安装一次 hooks 才生效。
- **Codex 新的会话格式读得出来了。** Codex 新的「分页」历史模式不再写 `user_message` /
  `agent_message`，改写 `item_completed`；按 Codex 源码的结构补上解析，新版 Codex 会话的标题和
  最后一句话不再丢失。7 天以上的记录会被压缩成 `.jsonl.zst`，Pulse 不把它当文本读。
- **Codex 也装 hooks —— 只装不会说谎的两个。** Codex 现在有 hooks 系统（`~/.codex/hooks.json`）；
  安装器加上 `Stop`（轮到你）与 `UserPromptSubmit`（已清除）。**不装 `PermissionRequest`**：
  Codex 在自己的自动审查之前就触发它，自动批准掉的请求也会触发（openai/codex#28833），接了就是
  伪造等待。Codex 只运行用户信任过的 hook，装完需要在 Codex 里用 `/hooks` 信任一次，安装结果里
  写明了这一点。`notify` 保留给没有 hooks 的旧版 Codex。

### 为什么是大版本

构建契约变了：贡献者必须用 Xcode 26 / Swift 6.2 以上，代码处在 Swift 6 语言模式；hook 安装器
改写 Codex 的 `hooks.json`。持久状态与 Attention 协议不变（只新增别名）。

### 这一版不说的话

- `claude agents --json` 的真实输出、Codex 新格式、Tahoe 下的外观，都是按官方文档与 Codex
  源码实现、在 CI 的 macOS 26 上用夹具测试的；我没有 Mac，仍需真机确认。遇到不对的，用 17.0 的
  「复制为测试夹具」贴回来就是回归测试。
- 托盘面板没有换成自定义的 Liquid Glass 表面：面板的圆角与阴影围绕现有材质构建，看不到效果时
  贸然替换，视觉回归的风险大于收益；状态灯仍是彩色非模板图（颜色就是信号）。
- 没有采用 `Mutex`（要求 macOS 15）、`InlineArray` / `Span`（macOS 26）、`defaultIsolation`
  （会改变所有纯值模型的隔离）；`@Observable` 替换 StatusStore 留给 18.x。Xcode 27 / Swift 6.4 只在
  预览镜像上，未纳入 CI。
- 下载量仍是每版 0–1 次；手机上回答仍不做（需要 Apple 开发者账号）。
