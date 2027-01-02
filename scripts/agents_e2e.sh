#!/usr/bin/env bash
# The vendors' real programs against the packaged app, on macOS. After package.sh:
#
#   1. a throwaway home, where the real installer writes every hook and points the launcher at the packaged app;
#   2. the newest Claude Code, Codex, OpenCode, Qwen Code, Pi and Copilot CLI, from npm, into the work folder;
#   3. scripts/agents_e2e.py runs each in a terminal and checks what Pulse says of it at every step.
#
# The model is scripted (scripts/fake_model.py), on this machine: no key, no cost, and nothing to skip. What was not run
# did not pass.
#
# Optional env:
#   PULSE_APP=path            the packaged app (default zig-out/package/Pulse.app)
#   PULSE_QA=path             a built PulseQA (default: build it, debug)
#   PULSE_E2E_AGENTS=a,b      which agents (default: all six)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: this script must run on macOS" >&2
  exit 2
fi
APP="${PULSE_APP:-$ROOT/zig-out/package/Pulse.app}"
RUNNER="$APP/Contents/MacOS/pulse-hook"
[[ -x "$RUNNER" ]] || { echo "error: no packaged pulse-hook at $APP — run ./PulseBar/Scripts/package.sh first" >&2; exit 2; }
if [[ -n "${PULSE_QA:-}" ]]; then
  QA="$PULSE_QA"
else
  swift build --package-path "$ROOT/PulseBar" --product PulseQA >&2
  QA="$(swift build --package-path "$ROOT/PulseBar" --product PulseQA --show-bin-path)/PulseQA"
fi
AGENTS="${PULSE_E2E_AGENTS:-claude,codex,opencode,qwen,pi,copilot}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pulse-agents.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TEST_HOME="$WORK/home"
mkdir -p "$TEST_HOME"/{.claude,.codex,.qwen,.copilot,.pi/agent,.config/opencode}

NPM="$WORK/npm"
npm install --silent --no-fund --no-audit --prefix "$NPM" \
  @anthropic-ai/claude-code @openai/codex opencode-ai @qwen-code/qwen-code @github/copilot @earendil-works/pi-coding-agent
npm ls --prefix "$NPM" --depth 0

export CFFIXED_USER_HOME="$TEST_HOME" PULSE_HOME="$TEST_HOME/Library/Application Support/Pulse"
HOME="$TEST_HOME" "$QA" --install-hooks="$TEST_HOME" --runner="$RUNNER"

python3 "$ROOT/scripts/agents_e2e.py" --bin "$NPM/node_modules/.bin" --launcher "$PULSE_HOME/pulse-hook" \
  --home "$TEST_HOME" --work "$WORK" --agents "$AGENTS"
