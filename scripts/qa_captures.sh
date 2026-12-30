#!/usr/bin/env bash
# Pictures of the popover, the review window and settings, in zh/en × light/dark (macOS only).
# PulseQA runs the app's real store on a throwaway home; it fails when a picture is missing or when
# the changes shown are not the ones made. Output: zig-out/qa-captures/ (never committed).
#
# Optional env: PULSE_QA=path to a built PulseQA. PULSE_QA_SCREEN=1 reads the windows off the screen, glass and all,
# even where macOS might ask for permission first (CI).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ "$(uname -s)" == "Darwin" ]] || { echo "error: this script must run on macOS" >&2; exit 2; }
if [[ -z "${PULSE_QA:-}" ]]; then
  swift build --package-path "$ROOT/PulseBar" --product PulseQA >&2
  PULSE_QA="$(swift build --package-path "$ROOT/PulseBar" --product PulseQA --show-bin-path)/PulseQA"
fi

OUT="$ROOT/zig-out/qa-captures"
HOME_DIR="$(mktemp -d)"
trap 'rm -rf "$HOME_DIR"' EXIT
rm -rf "$OUT"
mkdir -p "$OUT"

# Keys pressed in the real windows first: a picture cannot tell whether ↓ works.
FAILED=0
echo "--- keys ---"
HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" "$PULSE_QA" --interact && KEYS=ok || KEYS=failed

export PULSE_QA_ICON="$ROOT/PulseBar/Packaging/AppIcon.icns"
for language in zh-Hans en; do
  for appearance in "" --dark; do
    echo "--- $language ${appearance:---light} ---"
    # shellcheck disable=SC2086
    HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" \
      "$PULSE_QA" --capture="$OUT" $appearance -AppleLanguages "($language)" || FAILED=1
  done
done
COUNT="$(find "$OUT" -name '*.png' | wc -l | tr -d ' ')"
[[ "$FAILED" == 0 ]] || { echo "error: some pictures are not right" >&2; exit 1; }
[[ "$COUNT" == 64 ]] || { echo "error: $COUNT of 64 pictures" >&2; exit 1; }
# Reported last, so the pictures are there to look at either way.
[[ "$KEYS" == ok ]] || { echo "error: the keys above did not all work" >&2; exit 1; }
