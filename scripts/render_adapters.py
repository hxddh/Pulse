#!/usr/bin/env python3
"""Render opencode.js and pi.js hook shims matching HookInstaller.renderJSModule."""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
JS_DIR = ROOT / "PulseBar" / "Sources" / "PulseKit" / "Agents" / "JS"


def render(launcher: str) -> dict[str, str]:
    lit = json.dumps(launcher, ensure_ascii=False)
    out = {}
    for name in ["opencode.js", "pi.js"]:
        raw = (JS_DIR / name).read_text(encoding="utf-8")
        if "__PULSE_HOOK_PATH__" not in raw:
            raise SystemExit(f"render_adapters: missing __PULSE_HOOK_PATH__ in {name}")
        out[name] = raw.replace("__PULSE_HOOK_PATH__", lit)
    return out


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: render_adapters.py <out-dir> [--launcher /path/to/stub]", file=sys.stderr)
        return 2
    out = Path(argv[0])
    launcher = "/tmp/pulse-hook"
    if "--launcher" in argv:
        launcher = argv[argv.index("--launcher") + 1]
    out.mkdir(parents=True, exist_ok=True)
    for name, text in render(launcher).items():
        (out / name).write_text(text, encoding="utf-8")
    print(f"rendered opencode.js and pi.js into {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
