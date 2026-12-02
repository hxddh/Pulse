#!/usr/bin/env bash
# Real agents against the packaged app, on macOS — the part of the owner's
# smoke run (scripts/smoke.sh) a machine can do. After package.sh:
#
#   1. a throwaway home; the real installer writes every hook there and
#      points the launcher at the packaged app (as scripts/e2e.sh does);
#   2. the vendors' own CLIs are installed into the work folder (npm);
#   3. scripts/agents_e2e.py runs each agent in a pseudo-terminal and
#      checks the lamp through `pulse-hook --status --json` at every step:
#      Claude Code — a real permission prompt is red, the answer is green,
#      the turn's end is done, /exit ends it; Pi — a real run is green and
#      ends done.
#
#   ANTHROPIC_API_KEY=… ./scripts/agents_e2e.sh
#
# Without ANTHROPIC_API_KEY it says so and exits 0: the suite needs a real
# model, and the key is the owner's to give (a repository secret). It never
# pretends a run it did not do passed: the summary names what ran.
#
# Optional env:
#   PULSE_APP=path            the packaged app (default zig-out/package/Pulse.app)
#   PULSE_QA=path             a built PulseQA (default: build it, debug)
#   PULSE_E2E_AGENTS=a,b      which agents (default claude,pi)
#   PULSE_E2E_MODEL=id        the model (default claude-haiku-5-5)
#
# Pulse itself makes no network connection; the agents do (their model).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: this script must run on macOS" >&2
  exit 2
fi
if [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
  echo "::notice::agents e2e not run — no ANTHROPIC_API_KEY (add it as a repository secret to run real agents)"
  exit 0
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
AGENTS="${PULSE_E2E_AGENTS:-claude,pi}"
MODEL="${PULSE_E2E_MODEL:-claude-haiku-5-5}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pulse-agents.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TEST_HOME="$WORK/home"
SUPPORT="$TEST_HOME/Library/Application Support/Pulse"
PROJECT="$WORK/project"
mkdir -p "$TEST_HOME"/{.claude,.pi/agent} "$PROJECT"
git -C "$PROJECT" init -q

# 2 · the vendors' CLIs, before HOME moves (npm's cache stays the runner's).
NPM="$WORK/npm"
packages=()
[[ ",$AGENTS," == *",claude,"* ]] && packages+=("@anthropic-ai/claude-code")
[[ ",$AGENTS," == *",pi,"* ]] && packages+=("@earendil-works/pi-coding-agent")
npm install --silent --no-fund --no-audit --prefix "$NPM" "${packages[@]}"
BIN="$NPM/node_modules/.bin"

export HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" PULSE_HOME="$SUPPORT"
export DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1

# 1 · the hooks, by the real installer.
"$QA" --install-hooks="$TEST_HOME" --runner="$RUNNER"
LAUNCHER="$SUPPORT/pulse-hook"
[[ -x "$LAUNCHER" ]] || { echo "agents-e2e FAIL no launcher"; exit 1; }

# Claude Code's first run asks about the theme, the key and the folder:
# answered here, in its own state file, as a person would have.
python3 -I - "$TEST_HOME/.claude.json" "$PROJECT" <<'PY'
import json, os, sys
path, project = sys.argv[1], sys.argv[2]
key = os.environ["ANTHROPIC_API_KEY"]
state = {
    "hasCompletedOnboarding": True,
    "theme": "dark",
    "customApiKeyResponses": {"approved": [key[-20:]], "rejected": []},
    "projects": {project: {"hasTrustDialogAccepted": True, "allowedTools": []}},
}
with open(path, "w") as f:
    json.dump(state, f)
PY

ran=()
status=0
for agent in ${AGENTS//,/ }; do
  echo "--- $agent"
  if python3 -I "$ROOT/scripts/agents_e2e.py" "$agent" --bin "$BIN/$agent" --launcher "$LAUNCHER" \
       --project "$PROJECT" --model "$MODEL"; then
    ran+=("$agent ok")
  else
    ran+=("$agent FAILED")
    status=1
    echo "--- events.tsv (tail)"
    tail -n 30 "$SUPPORT/events.tsv" 2>/dev/null || true
  fi
done
echo "agents e2e: ${ran[*]}"
exit "$status"
