#!/usr/bin/env bash
# Switch a cluster between VENDORED templates (a copy, the default) and
# LINKED templates (a symlink to presets/default/templates -- central
# templating, no copy, no sync step; preset edits are live immediately
# for EVERY linked cluster, so a bad preset edit breaks them all at
# once -- scripts/test.sh is your gate).
#
# Usage: scripts/link-preset.sh <cluster> [--unlink]
#   --unlink  go back to a vendored copy (snapshot of the preset now)
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER="${1:?usage: $0 <cluster> [--unlink]}"
DIR="$REPO_ROOT/clusters/$CLUSTER"
[[ -f "$DIR/Chart.yaml" ]] || { echo "error: $DIR is not a talm project" >&2; exit 1; }

if [[ "${2:-}" == "--unlink" ]]; then
  [[ -L "$DIR/templates" ]] || { echo "$CLUSTER: templates/ is not a symlink -- nothing to do"; exit 0; }
  rm "$DIR/templates"
  cp -r "$REPO_ROOT/presets/default/templates" "$DIR/templates"
  ( cd "$DIR/templates" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1 ) > "$DIR/.preset-templates.sha256"
  echo "==> $CLUSTER: templates/ is a vendored copy again (sync-preset.sh applies)."
  exit 0
fi

if [[ -L "$DIR/templates" ]]; then
  echo "$CLUSTER: templates/ already linked."
  exit 0
fi
if [[ -f "$DIR/.preset-templates.sha256" ]]; then
  have="$( cd "$DIR/templates" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1 )"
  if [[ "$have" != "$(cat "$DIR/.preset-templates.sha256")" ]]; then
    echo "error: clusters/$CLUSTER/templates/ has local edits (vs .preset-templates.sha256)." >&2
    echo "       Fold them into presets/default first, or discard them -- linking would lose them." >&2
    exit 1
  fi
fi
rm -rf "$DIR/templates" "$DIR/.preset-templates.sha256"
ln -s ../../presets/default/templates "$DIR/templates"
echo "==> $CLUSTER: templates/ -> presets/default/templates (live; sync-preset.sh will skip it)."
