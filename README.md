# Pulse

macOS 26（Tahoe）原生的编码 Agent **外周信号灯 + 双面指挥台（Agent Cockpit）**：平时隐身在菜单栏做一盏极简灯；一按快捷键弹出 420pt 快速审批浮窗，或展开独立可缩放的原生指挥台窗口——**直接批准权限、看清 GFM 简报与可复制的代码 Diff、预览实时终端输出、发送追问、排队下一条指令、安全回滚或派生隔离 Git Worktree**。

**版本：`49.0.0`** · [下载 DMG](https://github.com/hxddh/Pulse/releases/tag/v49.0.0) · macOS 26+（Tahoe · Apple Silicon Only）

| 灯 | 含义 |
| --- | --- |
| 🔴 实心红 | **需要你** —— 停在权限或提问上（开启同步审批时可直接在弹窗或系统通知批准/拒绝） |
| 🟠 实心橙 / 🔵 实心蓝 | **待验收** —— 回合出错了（橙底叹号）或顺利完成（蓝底白勾），等你过目 |
| 🟢 绿环 / ⚪ 灰环 | 运行中（显示活跃数） / 安静（不伪造「卡住」状态；静音时附带斜杠标识） |

## 核心体验

- **双面原生 macOS 26 界面**：
  - **快速弹窗（420pt `NSGlassEffectView`）**：1 秒扫一眼与快捷审批；清晰 3 行层级、就地「批准 / 拒绝」、`/` 零卡顿秒筛、`↑↓` 选行、`↩` 瞬移终端、`⌘D` 验收、`⌘Z` 持久撤销。
  - **独立指挥台窗口（`NavigationSplitView`，默认 `1120×720`）**：自由缩放拖拽、记忆位置、可选 `.floating` 置顶（永不遮挡 Spotlight）。左侧支持 **按项目分组** 与 **14 天 SQLite 历史全文检索**；右侧为高对比不透明审阅画布（**简报与轨迹** · **代码改动** · **实时终端**）。
- **按需开启的主动控制闭环**：
  - **Claude Code 同步权限审批**：本地 `AF_UNIX SOCK_STREAM`（`0600`）决策桥，弹窗 / 指挥台 / macOS 通知中心直接批准或拒绝；超时自动安全交还终端确认。
  - **终端控制桥（tmux / WezTerm / Kitty / iTerm2）**：1Hz 实时终端输出预览、发送追问、中止 `Ctrl-C`，以及 **排队下一条指令（Queued Next Prompt）**——本轮完成后自动派发。
  - **安全 Git 审阅与 Worktree 派生**：真正独立的不可复制行号槽（点击行号直达运行中编辑器对应行）、全宽增删高亮与行内词级 Diff、单文件暂存（Stage）、`git stash create` 备份保护的安全回滚，以及一键创建隔离 Git Worktree 并启动新 Agent。
- **诚实、精准、零网络**：
  - 三态测试验证胶囊（通过 / 失败 / 已运行——未知退出码绝不伪造绿标）；跨 Worktree 撞车雷达；0ms `kqueue` 退出监听与 Codex/Claude 只读 Watchdog；自定义全局快捷键录制器与通知阈值/提示音配置；`~/.local/bin/pulse` 命令行伙伴（`pulse status / doctor / diff`）。
  - 100% 原生 Swift 6.2 + AppKit/SwiftUI + SQLite3 WAL（0600 权限）；零网络请求、零遥测、绝不冷启动未运行的 IDE。

## 支持的 Agent

采用**分层适配架构**，所有 Hook 与 JS 插件全走 stdin 管道（绝不经 `argv` 传密钥）、支持 JSONC 注释与尾逗号、卸载逐字节还原：

- **Tier 1 主力深度适配**：Claude Code · Codex（CLI + App）· Cursor · OpenCode（1.x & 2.x）
- **Tier 2 声明式扩展**：Qwen Code · Copilot CLI · Pi · Factory Droid

## 安装与开发

```bash
cd PulseBar && swift build && swift test
bash scripts/gates.sh
node scripts/js_adapters_test.mjs
./PulseBar/Scripts/package.sh    # 打包并运行 --selftest 与 package_check.py
./scripts/e2e.sh                 # 端到端安装 → stdin Hook → SQLite 状态验证
```

完整体验规格见 [`EXPERIENCE.md`](EXPERIENCE.md)，架构与代理接手说明见 [`AGENTS.md`](AGENTS.md)，更新历史见 [`CHANGELOG.md`](CHANGELOG.md)。

## 许可

[MIT](LICENSE)。
