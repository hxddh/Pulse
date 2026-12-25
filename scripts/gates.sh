#!/usr/bin/env bash
# Fast source gates run on Linux + macOS CI and before packaging.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

python3 scripts/version_check.py
python3 scripts/catalog_check.py
python3 scripts/make_agent_icons.py --check
python3 scripts/make_brand.py --check
python3 scripts/make_dmg_art.py --check
python3 scripts/surface_check.py
python3 scripts/sync_js_modules.py --check
python3 -m py_compile scripts/*.py

if grep -rnE --include='*.swift' '^[^/]*[^.a-zA-Z]Bundle\.module' PulseBar/Sources; then
  echo "::error::use PulseResources instead of Bundle.module — it fatalErrors when the bundle moves"
  exit 1
fi
echo "gates OK"
