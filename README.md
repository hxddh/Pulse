# Pulse

macOS 菜单栏里的一盏灯。编码 Agent 在后台干活，Pulse 告诉你：**谁做完了、改了什么、谁在等你**。

它只看，不动手：不替你批准，不往终端打字，不改你的仓库。

**版本：`52.0.0`** · [下载 DMG](https://github.com/hxddh/Pulse/releases/tag/v52.0.0) · macOS 26+（Tahoe · Apple Silicon Only）

| 灯 | 含义 |
| --- | --- |
| 🔴 红 | **需要你**：停在权限或提问上 |
| 🟠 橙 / 🔵 蓝 | **待验收**：这一轮出错了 / 做完了 |
| 🟢 绿环 / ⚪ 灰环 | 运行中 / 没事 |

## 能做什么

- **快速弹窗**：按 `⌃⌥⌘P` 扫一眼所有会话。`⌘D` 验收，`↩` 回到那个终端窗口。
- **审阅窗口**：先看这一轮的结论，再看改了哪些文件、测试过没过，点进去就是代码。点行号就在你正开着的编辑器里打开。
- **改动算得准**：只算这一轮自己改的。同目录还有别的 Agent 就写明「可能含它的改动」，分不清就直说。
- **结果不会丢**：没看过的结果一直在，关终端、重启都还在；看过的留 14 天，可以搜索。
- **命令行**：`pulse status / doctor / diff`，可以接到 tmux、SketchyBar、Raycast。
- **只在本机**：不联网、没有遥测。

## 支持的 Agent

hooks 只负责告诉 Pulse 发生了什么，从不替 Agent 做决定；断开时只去掉 Pulse 自己加的内容。

- **主力**：Claude Code · Codex（CLI + App）· Cursor · OpenCode（1.x & 2.x）
- **也支持**：Qwen Code · Copilot CLI · Pi · Factory Droid

## 安装与开发

```bash
cd PulseBar && swift build && swift test
bash scripts/gates.sh
node scripts/js_adapters_test.mjs
./PulseBar/Scripts/package.sh    # 打包并运行 --selftest 与 package_check.py
./scripts/e2e.sh                 # 端到端：安装 hooks → 事件 → 状态
./scripts/qa_captures.sh         # 画出每个窗口
```

体验规格见 [`EXPERIENCE.md`](EXPERIENCE.md)，架构见 [`AGENTS.md`](AGENTS.md)，更新历史见 [`CHANGELOG.md`](CHANGELOG.md)。

## 许可

[MIT](LICENSE)。
