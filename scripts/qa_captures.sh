#!/usr/bin/env bash
# Pictures of the popover, the review window and settings, in zh/en × light/dark (macOS only).
# PulseQA runs the app's real store on a throwaway home; it fails when a picture is missing or when
# the changes shown are not the ones made. Output: zig-out/qa-captures/ (never committed).
#
# Optional env: PULSE_QA=path to a built PulseQA.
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

for language in zh-Hans en; do
  for appearance in "" --dark; do
    echo "--- $language ${appearance:---light} ---"
    # shellcheck disable=SC2086
    HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" \
      "$PULSE_QA" --capture="$OUT" $appearance -AppleLanguages "($language)"
  done
done
COUNT="$(find "$OUT" -name '*.png' | wc -l | tr -d ' ')"
[[ "$COUNT" == 28 ]] || { echo "error: $COUNT of 28 pictures" >&2; exit 1; }
