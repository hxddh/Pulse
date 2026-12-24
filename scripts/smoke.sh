#!/usr/bin/env bash
# The owner's ~10-minute real-Mac check; CHANGELOG records whether it ran.
# Interactive: it checks what it can read, asks you to do what only a person
# can (a real Claude permission prompt, a real Pi prompt, the answer, a
# click), watches events.tsv for the lines each step must write, and prints
# a report in Chinese to paste into the release thread.
#
#   ./scripts/smoke.sh [/path/to/Pulse.app]
#
# Read-only: it reads the app, the hook ledger, the vendor configs and the
# event log; it writes nothing but its own temp file, and makes no network
# connection. Every question can be skipped (s).
set -uo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: this script must run on macOS" >&2
  exit 2
fi

APP="${1:-/Applications/Pulse.app}"
SUPPORT="$HOME/Library/Application Support/Pulse"
LOG="$SUPPORT/events.tsv"
REPORT="$(mktemp "${TMPDIR:-/tmp}/pulse-smoke.XXXXXX")"
trap 'rm -f "$REPORT"' EXIT
WAIT_SECONDS="${PULSE_SMOKE_WAIT:-90}"

say() { printf '%s\n' "$*"; }
note() { printf '%s\n' "$*" >>"$REPORT"; }
# result <label> <ok|fail|skip> [detail]
result() {
  local mark
  case "$2" in
    ok) mark="✅" ;;
    fail) mark="❌" ;;
    *) mark="⏭️" ;;
  esac
  say "  $mark $1${3:+ — $3}"
  note "- $mark $1${3:+ — $3}"
}

# ask <question>: y / n / s, the answer in $REPLY_KIND (ok / fail / skip).
ask() {
  local answer
  while true; do
    read -r -p "$1 [y/n/s] " answer </dev/tty || answer="s"
    case "$answer" in
      y|Y|是) REPLY_KIND=ok; return ;;
      n|N|否) REPLY_KIND=fail; return ;;
      s|S|"") REPLY_KIND=skip; return ;;
    esac
  done
}

pause() {
  local answer
  read -r -p "$1 （完成后按回车，输入 s 跳过）" answer </dev/tty || answer="s"
  [[ "$answer" != "s" && "$answer" != "S" ]]
}

# The log's last seq: lines past it are this step's.
last_seq() {
  [[ -f "$LOG" ]] || { echo 0; return; }
  awk -F'\t' 'NF == 17 && $1 ~ /^[0-9]+$/ { seq = $1 } END { print seq + 0 }' "$LOG"
}

# wait_line <since-seq> <agent> <kind-regex>: the first matching line past
# <since-seq> within WAIT_SECONDS, printed as "kind event message".
wait_line() {
  local since="$1" agent="$2" kinds="$3" end=$((SECONDS + WAIT_SECONDS)) hit
  while (( SECONDS < end )); do
    if [[ -f "$LOG" ]]; then
      hit="$(awk -F'\t' -v since="$since" -v agent="$agent" -v kinds="$kinds" \
        'NF == 17 && $1 + 0 > since && $3 == agent && $4 ~ ("^(" kinds ")$") { print $4 " · " $5 " · " substr($17, 1, 80); exit }' "$LOG")"
      if [[ -n "$hit" ]]; then
        echo "$hit"
        return 0
      fi
    fi
    sleep 1
  done
  return 1
}

version="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist" 2>/dev/null || echo "?")"
note "## Pulse 真机冒烟报告"
note ""
note "- 版本：$version（$APP）"
note "- macOS：$(sw_vers -productVersion 2>/dev/null)（$(uname -m)）"
note "- 时间：$(date '+%Y-%m-%d %H:%M')"
note ""

say "== 1 · 应用 =="
note "### 应用"
if [[ ! -x "$APP/Contents/MacOS/PulseBar" ]]; then
  result "找到 Pulse.app" fail "$APP 不存在"
else
  result "找到 Pulse.app" ok "$version"
  if xattr -p com.apple.quarantine "$APP" >/dev/null 2>&1; then
    result "隔离属性 (quarantine)" skip "仍带 com.apple.quarantine：首次打开需「仍要打开」或 xattr -dr"
  else
    result "隔离属性 (quarantine)" ok "已去除"
  fi
  if codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
    authority="$(codesign -dv "$APP" 2>&1 | awk -F= '/^Authority=/{print $2; exit}')"
    result "代码签名" ok "${authority:-ad-hoc}"
  else
    result "代码签名" fail "codesign --verify 未通过"
  fi
fi
if pgrep -x PulseBar >/dev/null 2>&1; then
  result "Pulse 正在运行" ok
else
  result "Pulse 正在运行" fail "请先打开 Pulse 再继续"
fi

say ""
say "== 2 · 钩子 =="
note ""
note "### 钩子"
LAUNCHER="$SUPPORT/pulse-hook"
if [[ -x "$LAUNCHER" ]]; then
  if xattr -p com.apple.quarantine "$LAUNCHER" >/dev/null 2>&1; then
    result "pulse-hook 启动器" fail "带隔离属性"
  else
    result "pulse-hook 启动器" ok
  fi
  runner="$(cat "$SUPPORT/hook-runner.path" 2>/dev/null)"
  if [[ -n "$runner" && -x "$runner" ]]; then
    result "启动器指向" ok "$runner"
  else
    result "启动器指向" fail "hook-runner.path 为空或不可执行"
  fi
else
  result "pulse-hook 启动器" fail "$LAUNCHER 不存在：在 设置 → 钩子 安装"
fi
if [[ -s "$SUPPORT/hook-installs.json" ]]; then
  result "安装记录 hook-installs.json" ok
else
  result "安装记录 hook-installs.json" skip "没有记录"
fi
for pair in "Claude:.claude/settings.json" "Codex:.codex/hooks.json" "Cursor:.cursor/hooks.json" \
            "Pi:.pi/agent/extensions/pulse.js" "Copilot:.copilot/hooks/pulse.json" \
            "OpenCode:.config/opencode/plugins/pulse.js" "Antigravity:.gemini/config/hooks.json" \
            "Qwen Code:.qwen/settings.json" "Droid:.factory/settings.json"; do
  name="${pair%%:*}" file="$HOME/${pair#*:}"
  if grep -q "pulse-hook" "$file" 2>/dev/null; then
    result "$name 钩子" ok "~/${pair#*:}"
  elif [[ -e "$file" ]]; then
    result "$name 钩子" fail "~/${pair#*:} 中没有 pulse-hook"
  else
    result "$name 钩子" skip "未安装（~/${pair#*:} 不存在）"
  fi
done

say ""
say "== 3 · 真实提示 =="
say "接下来每一步请在真实的代理里操作；脚本会读取 events.tsv 中新写入的行（最多等 ${WAIT_SECONDS} 秒）。"
note ""
note "### 真实提示"

# Claude: a real permission prompt, then its answer.
mark="$(last_seq)"
if pause "① 在终端里打开 Claude Code（普通交互模式，不要 -p），让它执行一条需要你批准的命令，例如：请运行 touch /tmp/pulse-smoke 。看到 Claude 的权限提示后"; then
  if hit="$(wait_line "$mark" claude 'permission|question')"; then
    result "Claude 权限提示写入事件" ok "$hit"
  else
    result "Claude 权限提示写入事件" fail "${WAIT_SECONDS} 秒内没有 claude permission 行"
  fi
  ask "   菜单栏的灯变红了吗？"; result "Claude：灯变红" "$REPLY_KIND"
  ask "   收到「需要你」横幅了吗？（若该终端在最前面，横幅会推迟约 30 秒或不出现）"; result "Claude：横幅" "$REPLY_KIND"
  mark="$(last_seq)"
  if pause "② 在 Claude 的提示里批准这次请求"; then
    if hit="$(wait_line "$mark" claude 'tool|done|working|turn')"; then
      result "Claude 回答写入事件" ok "$hit"
    else
      result "Claude 回答写入事件" fail "批准后没有新的 claude 行"
    fi
    ask "   灯是否离开红色（运行中或熄灭），横幅是否被撤回？"; result "Claude：回答后灯与横幅" "$REPLY_KIND"
  else
    result "Claude 回答" skip
  fi
else
  result "Claude 权限提示" skip
fi

# Pi: a real ui prompt (a confirm or a select an extension raises).
mark="$(last_seq)"
if pause "③ 在 Pi（交互模式）里触发一个确认或选择提示（任何扩展的 ctx.ui.confirm / select）。看到提示后"; then
  if hit="$(wait_line "$mark" pi 'permission|question')"; then
    result "Pi 提示写入事件" ok "$hit"
  else
    result "Pi 提示写入事件" fail "${WAIT_SECONDS} 秒内没有 pi ui_prompt_start 行"
  fi
  ask "   菜单栏的灯变红了吗？"; result "Pi：灯变红" "$REPLY_KIND"
  mark="$(last_seq)"
  if pause "④ 回答 Pi 的提示"; then
    if hit="$(wait_line "$mark" pi 'done|tool|working|turn')"; then
      result "Pi 回答写入事件" ok "$hit"
    else
      result "Pi 回答写入事件" fail "回答后没有新的 pi 行"
    fi
    ask "   灯是否离开红色？"; result "Pi：回答后灯" "$REPLY_KIND"
  else
    result "Pi 回答" skip
  fi
else
  result "Pi 提示" skip
fi

# Click to land.
if pause "⑤ 再让 Claude 提一次权限请求，然后点击托盘里那一行（或横幅）"; then
  ask "   是否跳到了提出请求的那个终端标签 / 窗口？"; result "点击落地" "$REPLY_KIND"
else
  result "点击落地" skip
fi

# A result: its last words whole, and kept past its process.
mark="$(last_seq)"
if pause "⑥ 让 Claude 做一件小事，并要求它用十几行总结、最后一行问你一个问题。它说完后不要去看过，直接关掉那个终端标签"; then
  if hit="$(wait_line "$mark" claude 'turn')"; then
    result "Claude 结果写入事件" ok "$hit"
  else
    result "Claude 结果写入事件" fail "${WAIT_SECONDS} 秒内没有 claude turn 行"
  fi
  ask "   标签关掉之后，托盘里还有这个结果（蓝灯）吗？"; result "进程没了，结果还在" "$REPLY_KIND"
  ask "   卡片上看得到最后那个问题，按空格能展开和收起全文吗？"; result "结束语留全" "$REPLY_KIND"
else
  result "结果留住" skip
fi

# Claude's background sessions.
mark="$(last_seq)"
if pause "⑦ 运行 claude --bg \"数一下当前目录有几个文件\"，等它做完"; then
  if hit="$(wait_line "$mark" claude 'turn')"; then
    result "后台会话写入事件" ok "$hit"
  else
    result "后台会话写入事件" fail "${WAIT_SECONDS} 秒内没有 claude turn 行"
  fi
  ask "   只多了一行、写着「后台」，没有多余的「已发现」行吗？"; result "后台会话只占一行" "$REPLY_KIND"
  ask "   点「复制接入命令」，粘贴到终端能接上这个会话吗？"; result "接入命令" "$REPLY_KIND"
else
  result "后台会话" skip
fi

# Codex's desktop app.
if pause "⑧ 在 Codex 桌面版里跑完一个对话，切到另一个对话，再点托盘里前一个的那一行（没装就输入 s）"; then
  ask "   Codex 打开的是托盘里那一行的对话吗？"; result "Codex 桌面版直达对话" "$REPLY_KIND"
else
  result "Codex 桌面版" skip
fi

# What a turn changed, from Git.
if pause "⑨ 在一个 Git 项目里（最好放在「文稿」下）让 Claude 用 shell 命令新建一个文件、再改一个已有文件，不要提交"; then
  ask "   结果写的是「改了 2 个文件 · +… −… · 未提交」吗？（macOS 第一次可能先问能不能读这个文件夹）"; result "Git 改动" "$REPLY_KIND"
  ask "   点「看改动」（或按 ⌘Y），窗口里能看到这两个文件和每一行吗？"; result "看改动窗口" "$REPLY_KIND"
  if pause "   再问它一个不用改文件的问题"; then
    ask "   结果写的是「这个仓库里没有文件改动」吗？"; result "没有改动就直说" "$REPLY_KIND"
  fi
  if pause "   在同一个文件夹里再开一个 Agent，让两个同时干活"; then
    ask "   两行都写着「和 … 在同一个文件夹里」吗？"; result "同一个文件夹的提醒" "$REPLY_KIND"
  fi
else
  result "Git 改动" skip
fi

say ""
say "== 报告（复制下面的内容）=="
say ""
cat "$REPORT"
