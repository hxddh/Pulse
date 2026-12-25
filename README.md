# Pulse

macOS 菜单栏里的编码 Agent **外周信号灯 + 5 秒交付收件箱（Agent Inbox）**：平时隐身在菜单栏做一盏极简灯；一按快捷键展开原生双栏审阅面板——**看清结论、测试过没过、改了哪几行，一键验收或瞬移回终端**。

**版本：`47.0.0`** · [下载 DMG](https://github.com/hxddh/Pulse/releases/tag/v47.0.0) · macOS 15+（Sequoia / Tahoe · Apple Silicon + Intel 通用）

| 灯 | 含义 |
| --- | --- |
| 🔴 实心红 | **需要你** —— 停在权限或提问上。收件箱看清原话，一键回到对应终端窗格 |
| 🔵 实心蓝 | **待验收** —— 回合做完了（白勾）或出错了（白叹号），等你过目 |
| 🟢 绿环 / ⚪ 灰环 | 运行中 / 安静（不伪造「卡住」状态） |

## 核心体验

- **双态原生收件箱（`NSPanel`）**：
  - **紧凑态（420pt）**：贴靠菜单栏快速扫一眼队列，`↑↓` 选行、`↩` 瞬移、`⌘D` 验收/忽略。
  - **审阅态（880pt，按 `Space` 或点任意结果展开）**：左栏全会话平等切换，右栏完整呈现 **交付简报**——原生 Markdown 结论、自动提炼的 **测试/构建验证信号胶囊**（如 `swift test · 通过` / `pytest · 失败`）、以及内嵌可跨行框选复制的 **真实 Git Diff**（`NSTextView`）。支持 `⌘P` 置顶对照终端。
- **真实 Git 改动（Turn-Start 基线）**：每轮只读采样 2–3 次防沙箱篡改的 `git`，只算本轮改动与提交，快照缓存在本地 SQLite 中永不漂移。
- **可选只读本地会话补全**：当厂商 Hook 缺少标题或静默报错（如 Codex）时，可选以严格只读方式从本地 JSONL 尾部优雅补全（可在设置中一键关闭）。
- **精准瞬移终端**：支持 tmux（含多客户端 `-c` 与外层终端聚焦）、Zellij、WezTerm、kitty、iTerm2（含分屏）、Terminal、Ghostty 1.4+、Warp、Codex 桌面版深链、Claude 后台会话接入命令，以及**仅针对运行中 IDE** 的窗口定位（绝不误冷启动未运行的编辑器）。
- **克制、原生、零网络**：100% 原生 Swift + AppKit/SwiftUI + 系统内置 SQLite3 WAL（0600 权限）；零网络请求、零遥测、无 Token/费用大盘、不替你审批、不向终端打字；`pulse-hook --status [--json | --tmux]` 供状态栏只读嵌入。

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
