#!/usr/bin/env bash
# Build ONE helm chart directory into a single flat YAML manifest --
# the shape Talos consumes via KubeInlineManifestConfig, or via
# KubeExternalManifestConfig / cluster.extraManifests when you serve
# the artifact over HTTPS.
#
#   scripts/build-chart.sh manifests/ingress-nginx dist/
#     -> dist/ingress-nginx.yaml
#
# Input: a chart DIRECTORY (Chart.yaml, templates/, ...) or a PACKAGED
# chart (.tgz from helm package). Optional sidecars:
#   dir:  values-build.yaml and namespace file next to Chart.yaml
#   tgz:  <name>.values.yaml and <name>.namespace next to the .tgz
set -euo pipefail
SRC="${1:?usage: $0 <chart-dir-or-tgz> <out-dir>}"
OUT="${2:?usage: $0 <chart-dir-or-tgz> <out-dir>}"
command -v helm >/dev/null || { echo "error: helm not in PATH" >&2; exit 1; }
mkdir -p "$OUT"

if [[ -f "$SRC" && "$SRC" == *.tgz ]]; then
  # packaged chart: helm templates tgz directly; name from the archive
  NAME="$(basename "$SRC")"; NAME="${NAME%.tgz}"; NAME="${NAME%-[0-9]*}"   # strip -<version>
  ARGS=(template "$NAME" "$SRC" --include-crds)
  BASE="${SRC%.tgz}"
  [[ -f "$BASE.values.yaml" ]] && ARGS+=(--values "$BASE.values.yaml")
  [[ -f "$BASE.namespace" ]] && ARGS+=(--namespace "$(head -1 "$BASE.namespace")")
else
  DIR="$SRC"
  [[ -f "$DIR/Chart.yaml" ]] || { echo "error: $DIR has no Chart.yaml (and is not a .tgz)" >&2; exit 1; }
  NAME="$(basename "$DIR")"
  ARGS=(template "$NAME" "$DIR" --include-crds)
  [[ -f "$DIR/values-build.yaml" ]] && ARGS+=(--values "$DIR/values-build.yaml")
  [[ -f "$DIR/namespace" ]] && ARGS+=(--namespace "$(head -1 "$DIR/namespace")")
  # vendored dependencies (charts/ or Chart.lock): make sure they are present
  if grep -q '^dependencies:' "$DIR/Chart.yaml" 2>/dev/null; then
    helm dependency build "$DIR" >/dev/null
  fi
fi

helm "${ARGS[@]}" > "$OUT/$NAME.yaml.tmp"
mv "$OUT/$NAME.yaml.tmp" "$OUT/$NAME.yaml"
echo "built $OUT/$NAME.yaml ($(grep -c '^kind:' "$OUT/$NAME.yaml" || true) resources)"
