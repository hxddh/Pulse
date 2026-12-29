#!/usr/bin/env python3
"""Guard that PulseQA symbols/flags never leak into shipping targets."""
from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHIPPING_DIRS = [
    ROOT / "PulseBar/Sources/PulseKit",
    ROOT / "PulseBar/Sources/PulseApp",
    ROOT / "PulseBar/Sources/PulseHook",
    ROOT / "PulseBar/Sources/PulseBar",
]
FORBIDDEN = ["--install-hooks=", "--write-adapters=", "--dump-state", "--capture=", "import PulseQA"]


def main() -> int:
    errors = []
    for d in SHIPPING_DIRS:
        for f in sorted(d.rglob("*.swift")):
            text = f.read_text(encoding="utf-8")
            for marker in FORBIDDEN:
                if marker in text:
                    errors.append(f"{f.relative_to(ROOT)} contains QA-only marker {marker!r}")
    if errors:
        for e in errors:
            print(f"FAIL: {e}", file=sys.stderr)
        return 1
    print("surface_check OK (shipping targets free of PulseQA markers)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
