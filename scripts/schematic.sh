#!/usr/bin/env bash
# Thin shim: the logic lives in scripts/schematic.py (pure data +
# one HTTPS POST -- Python). Uses the repo venv if present, system
# python3 (which has PyYAML) otherwise.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="$REPO_ROOT/.venv/bin/python"; [[ -x "$PY" ]] || PY=python3
exec "$PY" "$REPO_ROOT/scripts/schematic.py" "$@"
