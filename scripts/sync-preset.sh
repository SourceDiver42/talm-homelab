#!/usr/bin/env bash
# Re-vendor presets/default into one or more EXISTING clusters/<name>/
# projects. Editing presets/default does NOT, by itself, change what
# any existing cluster renders -- scripts/new-cluster.sh copies the
# preset into each cluster at creation time (the same vendor-then-edit
# model talm itself uses for its built-in generic/cozystack presets,
# see talm's README "Keeping charts in sync after a binary upgrade").
# This script is the equivalent re-sync step for our own preset, since
# talm's own `init --update --preset <name>` only knows presets built
# into the talm binary, not this one.
#
#   templates/  -- ALWAYS fully overwritten from presets/default/templates/.
#                  It's preset-owned: nothing in this repo's workflow
#                  expects a cluster's templates/ to be hand-edited (all
#                  per-cluster/per-node customization goes through
#                  values.yaml or a node file's body), so a wholesale
#                  copy is safe. If you DID hand-edit a cluster's
#                  templates/, this will silently discard that edit --
#                  don't do that; extend presets/default instead.
#
#   values-fleet.yaml -- PRESET-OWNED like templates/: always
#                  overwritten. Fleet-wide additive defaults (admin
#                  subnets, standard node-to-node ports).
#
#   values.yaml -- NEVER auto-overwritten. It holds real cluster data
#                  (endpoint, registry.harbor, advertisedSubnets, ...)
#                  that a blind copy would destroy. This prints a diff
#                  against presets/default/values.yaml so you can pull
#                  in new/renamed/changed keys by hand.
#
# A .preset-templates.sha256 baseline (written at create/sync time)
# lets this script tell "preset moved forward" apart from "this
# cluster's templates/ was hand-edited": hand-edits make it REFUSE and
# show the diff instead of silently discarding them (--force discards).
#
# Usage: scripts/sync-preset.sh <cluster>|--all [--force]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRESET_DIR="$REPO_ROOT/presets/default"

tree_hash() {
  ( cd "$1" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1 )
}

sync_one() {
  local cluster="$1"
  local dir="$REPO_ROOT/clusters/$cluster"

  if [[ ! -f "$dir/Chart.yaml" ]]; then
    echo "skip $cluster: $dir is not a talm project (no Chart.yaml)" >&2
    return 1
  fi

  echo "== $cluster : templates/ =="
  if [[ -L "$dir/templates" ]]; then
    echo "   linked to the preset (scripts/link-preset.sh) -- nothing to sync"
    return 0
  fi
  local baseline_file="$dir/.preset-templates.sha256"
  if diff -rq "$PRESET_DIR/templates" "$dir/templates" >/dev/null 2>&1; then
    tree_hash "$dir/templates" > "$baseline_file"
    echo "   already up to date"
  else
    # Local-edit guard: the baseline records the templates/ hash as of
    # the last sync (or cluster creation). A mismatch NOW means someone
    # hand-edited this cluster's templates -- refuse to silently
    # discard that; --force overwrites anyway.
    if [[ -f "$baseline_file" ]] && [[ "$(tree_hash "$dir/templates")" != "$(cat "$baseline_file")" ]]; then
      if [[ "$FORCE" -ne 1 ]]; then
        echo "   REFUSED: clusters/$cluster/templates/ was hand-edited since the last sync." >&2
        echo "   Diff (cluster vs preset):" >&2
        diff -ru --label "clusters/$cluster/templates" --label "presets/default/templates" \
          "$dir/templates" "$PRESET_DIR/templates" | head -60 >&2
        echo "   Move the edit into presets/default (then re-sync), or re-run with --force to discard it." >&2
        return 1
      fi
      echo "   --force: discarding local template edits."
    fi
    rm -rf "$dir/templates"
    cp -r "$PRESET_DIR/templates" "$dir/templates"
    tree_hash "$dir/templates" > "$baseline_file"
    echo "   updated -- re-run 'talm apply --dry-run' on every node before applying for real"
  fi

  echo "== $cluster : values-fleet.yaml (preset-owned, auto-overwritten) =="
  if [[ -f "$dir/values-fleet.yaml" ]] && cmp -s "$PRESET_DIR/values-fleet.yaml" "$dir/values-fleet.yaml"; then
    echo "   already up to date"
  else
    cp "$PRESET_DIR/values-fleet.yaml" "$dir/values-fleet.yaml"
    echo "   updated -- fleet-wide firewall subnets/ports changed for this cluster"
  fi

  echo "== $cluster : values.yaml (not auto-applied -- review and merge by hand) =="
  if diff -u --label "clusters/$cluster/values.yaml" --label "presets/default/values.yaml" \
       "$dir/values.yaml" "$PRESET_DIR/values.yaml"; then
    echo "   no differences"
  fi
}

FORCE=0
ARGS=()
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    *) ARGS+=("$a") ;;
  esac
done
set -- "${ARGS[@]}"

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <cluster>|--all [--force]" >&2
  exit 1
fi

if [[ "$1" == "--all" ]]; then
  status=0
  shopt -s nullglob
  for d in "$REPO_ROOT"/clusters/*/; do
    [[ -f "$d/Chart.yaml" ]] || continue
    sync_one "$(basename "$d")" || status=1
    echo
  done
  shopt -u nullglob
  exit $status
else
  sync_one "$1"
fi
