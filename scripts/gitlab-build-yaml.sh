#!/usr/bin/env bash
# GitLab CI step: turn CHANGED helm charts under $CHARTS_DIR into flat
# YAML manifests in $OUT_DIR (the shape Talos consumes via
# KubeInlineManifestConfig / KubeExternalManifestConfig, or plain
# kubectl apply -f).
#
# Plays with an existing packaging step: if $BUILD_SCRIPT is set (your
# own build-chart.sh that packages a .tgz into the repo root before
# pushing to helm museum), it is called per changed chart first, and
# the freshest matching <name>-*.tgz in $TGZ_DIR is rendered. Without
# BUILD_SCRIPT the chart dir is rendered directly with helm template.
#
# Changed = differs from the pipeline base:
#   merge request  -> $CI_MERGE_REQUEST_DIFF_BASE_SHA
#   branch push    -> $CI_COMMIT_BEFORE_SHA (unless all-zero)
#   no usable base, or FORCE_ALL=1 -> all charts
# Exclusions: $CHARTS_DIR/.buildignore, one name/glob per line.
#
# Env: CHARTS_DIR (default charts), OUT_DIR (default dist),
#      TGZ_DIR (default .), BUILD_SCRIPT (default unset), FORCE_ALL
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHARTS_DIR="${CHARTS_DIR:-charts}"
OUT_DIR="${OUT_DIR:-dist}"
TGZ_DIR="${TGZ_DIR:-.}"
BUILD_SCRIPT="${BUILD_SCRIPT:-}"
cd "$REPO_ROOT"

# ---- diff base -------------------------------------------------------
BASE=""
if [[ "${FORCE_ALL:-0}" != "1" ]]; then
  if [[ -n "${CI_MERGE_REQUEST_DIFF_BASE_SHA:-}" ]]; then
    BASE="$CI_MERGE_REQUEST_DIFF_BASE_SHA"
  elif [[ -n "${CI_COMMIT_BEFORE_SHA:-}" && ! "${CI_COMMIT_BEFORE_SHA}" =~ ^0+$ ]]; then
    BASE="$CI_COMMIT_BEFORE_SHA"
  fi
  [[ -n "$BASE" ]] && ! git cat-file -e "$BASE^{commit}" 2>/dev/null && BASE=""
fi

# ---- what changed ----------------------------------------------------
declare -A CHANGED=()
BUILD_ALL=0
if [[ -z "$BASE" ]]; then
  BUILD_ALL=1
  echo "==> no usable diff base: building ALL charts"
else
  while IFS= read -r f; do
    case "$f" in
      "$CHARTS_DIR"/*/*) d="${f#"$CHARTS_DIR"/}"; CHANGED["${d%%/*}"]=1 ;;
    esac
  done < <(git diff --name-only "$BASE"...HEAD 2>/dev/null || git diff --name-only "$BASE" HEAD)
fi

# ---- exclusions ------------------------------------------------------
excluded() {
  local name="$1" pat
  [[ -f "$CHARTS_DIR/.buildignore" ]] || return 1
  while IFS= read -r pat; do
    [[ -z "$pat" || "$pat" == \#* ]] && continue
    # shellcheck disable=SC2053
    [[ "$name" == $pat ]] && return 0
  done < "$CHARTS_DIR/.buildignore"
  return 1
}

render_yaml() { # <chart-dir> <name>: package via BUILD_SCRIPT if set, then template
  local dir="$1" name="$2" src="$dir"
  if [[ -n "$BUILD_SCRIPT" ]]; then
    "$BUILD_SCRIPT" "$dir" || return 1
    # newest tgz for this chart, wherever the build script dropped it
    src="$(ls -t "$TGZ_DIR/$name"-*.tgz 2>/dev/null | head -1)"
    [[ -n "$src" ]] || { echo "error: $BUILD_SCRIPT produced no $TGZ_DIR/$name-*.tgz" >&2; return 1; }
    # carry the chart dir's render sidecars over to the tgz sidecar names
    local base="${src%.tgz}"
    [[ -f "$dir/values-build.yaml" && ! -f "$base.values.yaml" ]] && cp "$dir/values-build.yaml" "$base.values.yaml"
    [[ -f "$dir/namespace" && ! -f "$base.namespace" ]] && cp "$dir/namespace" "$base.namespace"
  fi
  true
  scripts/build-chart.sh "$src" "$OUT_DIR"
}

# ---- build -----------------------------------------------------------
BUILT=0; SKIPPED=0; FAILED=0
shopt -s nullglob
for dir in "$CHARTS_DIR"/*/; do
  name="$(basename "$dir")"
  [[ -f "$dir/Chart.yaml" ]] || continue
  if excluded "$name"; then
    echo "skip $name (excluded via .buildignore)"; SKIPPED=$((SKIPPED+1)); continue
  fi
  if [[ "$BUILD_ALL" -ne 1 && -z "${CHANGED[$name]:-}" ]]; then
    SKIPPED=$((SKIPPED+1)); continue
  fi
  if render_yaml "$dir" "$name"; then
    BUILT=$((BUILT+1))
  else
    echo "FAILED: $name" >&2; FAILED=$((FAILED+1))
  fi
done

echo "==> built $BUILT, skipped $SKIPPED, failed $FAILED"
[[ "$FAILED" -eq 0 ]] || exit 1
