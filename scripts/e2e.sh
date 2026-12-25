#!/usr/bin/env bash
# End-to-end verification on macOS against the packaged Pulse.app:
# 1. Installs hooks into a throwaway HOME via PulseQA --install-hooks
# 2. Pipes real Claude hook JSON over stdin into the installed pulse-hook launcher
# 3. Verifies SQLite state transitions: waiting (red) -> working (green) -> ready (blue) -> seen (quiet)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: this script must run on macOS" >&2
  exit 2
fi

APP="${PULSE_APP:-$ROOT/zig-out/package/Pulse.app}"
RUNNER="$APP/Contents/MacOS/pulse-hook"
[[ -x "$RUNNER" ]] || { echo "error: missing $RUNNER — run ./PulseBar/Scripts/package.sh first" >&2; exit 2; }

if [[ -n "${PULSE_QA:-}" ]]; then
  QA="$PULSE_QA"
else
  swift build --package-path "$ROOT/PulseBar" --product PulseQA >&2
  QA="$(swift build --package-path "$ROOT/PulseBar" --product PulseQA --show-bin-path)/PulseQA"
fi
[[ -x "$QA" ]] || { echo "error: PulseQA not found at $QA" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAKE_HOME="$TMP/home"
PULSE_DATA="$TMP/pulse"
mkdir -p "$FAKE_HOME/.claude" "$FAKE_HOME/.codex" "$FAKE_HOME/.cursor" "$FAKE_HOME/.config/opencode" \
         "$FAKE_HOME/.qwen" "$FAKE_HOME/.copilot" "$FAKE_HOME/.pi/agent" "$FAKE_HOME/.factory"

export HOME="$FAKE_HOME"
export CFFIXED_USER_HOME="$FAKE_HOME"
export PULSE_HOME="$PULSE_DATA"

# 1. Install all hooks into throwaway home pointing at packaged pulse-hook.
"$QA" --install-hooks="$FAKE_HOME" --runner="$RUNNER"
LAUNCHER="$PULSE_DATA/pulse-hook"
[[ -x "$LAUNCHER" ]] || { echo "error: launcher not created at $LAUNCHER" >&2; exit 1; }

# 2. Ping check.
"$LAUNCHER" --ping
[[ -f "$PULSE_DATA/hook-ping" ]] || { echo "error: --ping did not write hook-ping" >&2; exit 1; }

# 3. Simulate Claude turn: prompt -> permission wait -> tool answer -> stop.
printf '%s' '{"session_id":"e2e-1","cwd":"/tmp/demo","prompt":"Build Inbox UI"}' | "$LAUNCHER" claude UserPromptSubmit
printf '%s' '{"session_id":"e2e-1","cwd":"/tmp/demo","tool_name":"Bash","tool_input":{"command":"swift test"}}' | "$LAUNCHER" claude PermissionRequest

STATE1="$("$QA" --dump-state)"
python3 - "$STATE1" <<'PY'
import json, sys
s = json.loads(sys.argv[1])
assert s["lamp"] == "needs_you", f"expected needs_you, got {s}"
assert s["waiting"] == 1, s
PY

printf '%s' '{"session_id":"e2e-1","cwd":"/tmp/demo","tool_name":"Bash","tool_input":{"command":"swift test"}}' | "$LAUNCHER" claude PostToolUse
STATE2="$("$QA" --dump-state)"
python3 - "$STATE2" <<'PY'
import json, sys
s = json.loads(sys.argv[1])
assert s["lamp"] == "working", f"expected working, got {s}"
assert s["waiting"] == 0 and s["working"] == 1, s
PY

printf '%s' '{"session_id":"e2e-1","cwd":"/tmp/demo","last_assistant_message":"Inbox UI complete and all tests pass."}' | "$LAUNCHER" claude Stop
STATE3="$("$QA" --dump-state)"
python3 - "$STATE3" <<'PY'
import json, sys
s = json.loads(sys.argv[1])
assert s["lamp"] == "ready", f"expected ready, got {s}"
assert s["ready"] == 1, s
PY

# 4. Verify v48 CLI subcommands (`status --json` & `doctor`).
CLI_STATUS="$("$LAUNCHER" status --json)"
python3 - "$CLI_STATUS" <<'PY'
import json, sys
s = json.loads(sys.argv[1])
assert s["lamp"] == "ready", f"expected ready in status --json, got {s}"
assert s["ready"] == 1, s
PY

DOCTOR_OUT="$("$LAUNCHER" doctor)"
grep -q "sqlite: OK" <<<"$DOCTOR_OUT" || { echo "error: doctor missing sqlite OK: $DOCTOR_OUT" >&2; exit 1; }
grep -q "ready=1" <<<"$DOCTOR_OUT" || { echo "error: doctor missing ready=1: $DOCTOR_OUT" >&2; exit 1; }

echo "e2e OK (install -> ping -> wait -> tool -> ready -> status/doctor verified via SQLite)"
