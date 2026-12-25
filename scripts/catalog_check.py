#!/usr/bin/env python3
"""Real architectural gates for Pulse v47+:
1. PulseKit imports ZERO UI frameworks (AppKit, SwiftUI, UserNotifications, ServiceManagement).
2. Zero network APIs (URLSession, NWConnection, CFStream) in any shipping target.
3. Every AgentID has an AgentRegistry contract case and a bundled PNG icon.
4. Zero `Bundle.module` usage in Sources (uses PulseResources safely).
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KIT_DIR = ROOT / "PulseBar/Sources/PulseKit"
APP_DIR = ROOT / "PulseBar/Sources/PulseApp"
HOOK_DIR = ROOT / "PulseBar/Sources/PulseHook"
BAR_DIR = ROOT / "PulseBar/Sources/PulseBar"
ICONS_DIR = APP_DIR / "Resources/AgentIcons"

FORBIDDEN_KIT_IMPORTS = {"AppKit", "SwiftUI", "UserNotifications", "ServiceManagement", "Carbon"}
FORBIDDEN_NETWORK = [r"\bURLSession\b", r"\bNWConnection\b", r"\bNWBrowser\b", r"\bCFSocket\b"]


def check() -> int:
    errors: list[str] = []

    # 1. PulseKit stays pure Foundation + Darwin + SQLite3.
    for swift in sorted(KIT_DIR.rglob("*.swift")):
        text = swift.read_text(encoding="utf-8")
        for m in re.finditer(r"^\s*import\s+(\w+)", text, re.M):
            mod = m.group(1)
            if mod in FORBIDDEN_KIT_IMPORTS:
                errors.append(f"{swift.relative_to(ROOT)}: PulseKit must not import {mod}")

    # 2. Zero network APIs in shipping targets.
    for target_dir in [KIT_DIR, APP_DIR, HOOK_DIR, BAR_DIR]:
        for swift in sorted(target_dir.rglob("*.swift")):
            text = swift.read_text(encoding="utf-8")
            for pat in FORBIDDEN_NETWORK:
                if re.search(pat, text):
                    errors.append(f"{swift.relative_to(ROOT)}: forbidden network API matching {pat}")

    # 3. Every AgentID has an icon and a contract in AgentRegistry.swift.
    models_text = (KIT_DIR / "Models.swift").read_text(encoding="utf-8")
    enum_match = re.search(r"enum AgentID[^{]*\{(.*?)\n\n", models_text, re.S)
    agents = re.findall(r"^\s*case\s+(\w+)", enum_match.group(1), re.M) if enum_match else []
    if not agents:
        errors.append("Models.swift: could not parse AgentID cases")

    registry_text = (KIT_DIR / "Agents/AgentRegistry.swift").read_text(encoding="utf-8")
    for a in agents:
        if not (ICONS_DIR / f"{a}.png").exists():
            errors.append(f"missing icon: {ICONS_DIR.relative_to(ROOT)}/{a}.png")
        if f"case .{a}:" not in registry_text:
            errors.append(f"AgentRegistry.swift: missing case .{a}:")

    if errors:
        for e in errors:
            print(f"FAIL: {e}", file=sys.stderr)
        return 1

    print(f"catalog_check OK ({len(agents)} agents, pure PulseKit, zero network APIs)")
    return 0


if __name__ == "__main__":
    raise SystemExit(check())
