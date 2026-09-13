#!/usr/bin/env bash
# talm template -f <node-file>, with the node identified from the
# FILENAME (nodes/<hostname>.yaml) instead of a live lookup -- the
# modeline has the target, but talm doesn't expose it to templates, so
# this passes --set-string node=<hostname> for it. Works offline and
# against dead nodes; extra args go straight to talm.
#
# Usage: scripts/render.sh clusters/<cluster>/nodes/<hostname>.yaml [talm args...]
#   scripts/render.sh clusters/test02/nodes/k8s-test02-m4.yaml --offline
#   scripts/render.sh clusters/test02/nodes/k8s-test02-m4.yaml --offline --full
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FILE="${1:?usage: $0 clusters/<cluster>/nodes/<hostname>.yaml [talm args...]}"; shift
[[ "$FILE" = /* ]] || FILE="$PWD/$FILE"
[[ -f "$FILE" ]] || { echo "error: $FILE not found" >&2; exit 1; }
CLUSTER_DIR="$(dirname "$(dirname "$FILE")")"
HOST="$(basename "$FILE" .yaml)"
exec talm template -f "$FILE" --set-string "node=$HOST" "$@" --root "$CLUSTER_DIR"
