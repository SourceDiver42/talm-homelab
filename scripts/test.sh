#!/usr/bin/env bash
# Thin shim: the suite lives in tests/ (fixtures + cases.tsv + run.sh).
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tests/run.sh" "$@"
