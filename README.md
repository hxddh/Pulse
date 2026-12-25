# Pulse

macOS 菜单栏里的编码 Agent **外周信号灯 + 5 秒交付收件箱（Agent Inbox）**：平时隐身在菜单栏做一盏极简灯；一按快捷键展开原生双栏审阅面板——**看清结论、测试过没过、改了哪几行，一键验收或瞬移回终端**。

**版本：`48.0.0`** · [下载 DMG](https://github.com/hxddh/Pulse/releases/tag/v48.0.0) · macOS 26+（Tahoe · Apple Silicon Only）

| 灯 | 含义 |
| --- | --- |
| 🔴 实心红 | **需要你** —— 停在权限或提问上。收件箱看清原话，一键回到对应终端窗格 |
| 🔵 实心蓝 | **待验收** —— 回合做完了（白勾）或出错了（白叹号），等你过目 |
| 🟢 绿环 / ⚪ 灰环 | 运行中 / 安静（不伪造「卡住」状态） |

## 核心体验

- **原生 macOS 26 Liquid Glass 双态收件箱（`NSPanel`）**：
  - **紧凑态（420pt）**：`NSGlassEffectView` 原生玻璃外壳贴靠菜单栏，`/` 秒筛、`↑↓` 选行、`↩` 瞬移、`⌘D` 验收、`⌘Z` 撤销，底部可折叠回看「今日已验收」。
  - **审阅态（880pt，按 `Space` 或点任意结果展开）**：左栏全会话平等切换，右栏完整呈现 **交付简报**——原生 Markdown 结论、自动提炼的 **测试/构建验证信号胶囊**、运行中 **最近 6 步工具轨迹**、以及带 **旧/新双行号槽、`[`/`]` hunk 跳转与运行中编辑器直开** 的原生 **Git Diff**（`NSTextView`）。支持 `⌘P` 置顶对照终端。
- **真实 Git 改动 + 跨 Worktree 撞车雷达**：Turn-Start 基线只读采样，快照缓存在本地 SQLite 永不漂移；同仓库不同 worktree 修改同一文件时自动在简报顶部预警。
- **0ms 退出与 Codex 实时 Watchdog**：`kqueue` `DispatchSource` 0ms 瞬时感知 Agent 进程退出；可选只读 `O_EVTONLY` 尾读 Watchdog 1 秒内捕获 Codex 静默报错或漏发完成事件。
- **精准瞬移终端 & `pulse` 命令行伙伴**：支持 tmux（含多客户端 `-c`）、Zellij、WezTerm、kitty、iTerm2、Terminal、Ghostty 1.4+、Warp、Codex 桌面版、Claude 后台接入，以及**仅针对运行中 IDE** 的文件/窗口定位；设置页可一键安装 `~/.local/bin/pulse`（支持 `pulse status [--json | --tmux]`、`pulse doctor`、`pulse diff`）。
- **克制、原生、零网络**：100% 原生 Swift 6.2 + AppKit/SwiftUI + SQLite3 WAL（0600 权限）；零网络请求、零遥测、不引入端侧 LLM 改写结论、无 Token/费用大盘、不替你审批。

## 支持的 Agent

采用**分层适配架构**，所有 Hook 仅观察、全走 stdin 管道（绝不经 `argv` 传密钥）、支持 JSONC 注释与尾逗号、卸载逐字节还原：

- **Tier 1 主力深度适配**：Claude Code · Codex（CLI + App）· Cursor · OpenCode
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
