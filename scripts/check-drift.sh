#!/usr/bin/env bash
# CI safety gate: before anything runs `talm apply` for real, check
# whether the LIVE node already differs from what git thinks is
# running. `talm apply --dry-run` is read-only (it never mutates the
# node) and prints exactly that diff -- this script just runs it for
# every node in a cluster and turns "there is a diff" into a CI
# failure, so a manual/out-of-band change on a box never gets silently
# reverted by the next merge.
#
# Two modes:
#
#   scripts/check-drift.sh <cluster> [node-file ...]
#     Plain mode. Dry-runs the given node files (default: every
#     clusters/<cluster>/nodes/*.yaml) as they are on the current
#     checkout and prints the diff. Any diff -- intentional PR change
#     or manual drift, this script cannot tell them apart -- fails the
#     check so a human looks at it before merging. Good as a
#     required-review gate on every PR that touches clusters/<cluster>.
#
#   scripts/check-drift.sh <cluster> --against-base [base-ref] [node-file ...]
#     Baseline-isolating mode, for a scheduled/periodic CI job rather
#     than a PR gate. base-ref defaults to the merge-base of HEAD and
#     origin/main. For each node it dry-runs the node file AS IT
#     EXISTED AT base-ref (via a throwaway git worktree) against the
#     live node. If THAT already shows a diff, the live node had
#     already drifted from git before your current changes touched
#     anything -- i.e. genuine out-of-band drift, not this PR's own
#     intended change -- and the script fails specifically on that.
#
# Prerequisites (neither of these is something this script sets up):
#   - clusters/<cluster>/talm.key present (or TALM_KEY_FILE env, see
#     talm docs) so talm can decrypt talosconfig.encrypted /
#     secrets.encrypted.yaml in memory. In CI this is normally injected
#     from a secret store at pipeline start -- never commit talm.key.
#   - Network reachability from the CI runner to the live nodes.
#
# Caveat on the auto-fail heuristic: this script greps talm's dry-run
# output for lines that look like a changed/removed entry (leading
# `~ ` or `- `), per the format documented in talm's README ("+/-/~/=
# diff ... keyed by (kind, name)"). That's a best-effort text match,
# not a documented machine-readable contract -- verify it against your
# own talm version's actual dry-run output before relying on the exit
# code alone, and treat the printed diff (always shown, regardless of
# the heuristic) as the source of truth.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <cluster> [--against-base [base-ref]] [node-file ...]" >&2
  exit 1
fi

CLUSTER="$1"; shift
CLUSTER_DIR="$REPO_ROOT/clusters/$CLUSTER"

if [[ ! -f "$CLUSTER_DIR/Chart.yaml" ]]; then
  echo "error: $CLUSTER_DIR is not a talm project (no Chart.yaml)." >&2
  exit 1
fi

AGAINST_BASE=0
BASE_REF=""
NODE_FILES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --against-base)
      AGAINST_BASE=1
      shift
      if [[ $# -gt 0 && "$1" != *.yaml && "$1" != --* ]]; then
        BASE_REF="$1"
        shift
      fi
      ;;
    *)
      NODE_FILES+=("$1")
      shift
      ;;
  esac
done

if [[ ${#NODE_FILES[@]} -eq 0 ]]; then
  shopt -s nullglob
  NODE_FILES=("$CLUSTER_DIR"/nodes/*.yaml)
  shopt -u nullglob
fi

if [[ ${#NODE_FILES[@]} -eq 0 ]]; then
  echo "no node files found under $CLUSTER_DIR/nodes/ -- nothing to check." >&2
  exit 0
fi

# A dry-run line that looks like a real change/removal entry, not a
# YAML list item or other incidental leading dash. Best-effort -- see
# the caveat in the header comment.
DRIFT_PATTERN='^[[:space:]]*[~-][[:space:]]+[A-Za-z0-9_.]+'

BASELINE_DIR=""
cleanup() {
  if [[ -n "$BASELINE_DIR" ]]; then
    git -C "$REPO_ROOT" worktree remove --force "$BASELINE_DIR" >/dev/null 2>&1 || rm -rf "$BASELINE_DIR"
  fi
}
trap cleanup EXIT

if [[ "$AGAINST_BASE" -eq 1 ]]; then
  if [[ -z "$BASE_REF" ]]; then
    BASE_REF="$(git -C "$REPO_ROOT" merge-base HEAD origin/main 2>/dev/null || true)"
    [[ -z "$BASE_REF" ]] && BASE_REF="$(git -C "$REPO_ROOT" merge-base HEAD main 2>/dev/null || true)"
  fi
  if [[ -z "$BASE_REF" ]]; then
    echo "error: --against-base given but no base-ref resolved (tried origin/main, main) -- pass one explicitly." >&2
    exit 1
  fi
  echo "==> baseline: $BASE_REF"
  BASELINE_DIR="$(mktemp -d)"
  git -C "$REPO_ROOT" worktree add --detach "$BASELINE_DIR" "$BASE_REF" >/dev/null
  # talm.key is gitignored (never in any commit) but is the same
  # decryption key across history -- copy today's into the baseline
  # checkout so it can decrypt that ref's talosconfig.encrypted /
  # secrets.encrypted.yaml too.
  if [[ -f "$CLUSTER_DIR/talm.key" ]]; then
    cp "$CLUSTER_DIR/talm.key" "$BASELINE_DIR/clusters/$CLUSTER/talm.key"
  else
    echo "warning: $CLUSTER_DIR/talm.key not found -- baseline dry-runs will fail to decrypt. Inject it before running this in CI." >&2
  fi
fi

overall_status=0

for node_file in "${NODE_FILES[@]}"; do
  rel="${node_file#"$CLUSTER_DIR"/}"
  name="$(basename "$node_file" .yaml)"

  echo "== $name (current checkout) =="
  current_out="$( (cd "$CLUSTER_DIR" && talm apply -f "$rel" --dry-run) 2>&1 )" && current_rc=0 || current_rc=$?
  echo "$current_out"
  if [[ $current_rc -ne 0 ]]; then
    echo "!! talm apply --dry-run failed for $name (exit $current_rc) -- treating as a failure, see output above."
    overall_status=1
  fi

  if [[ "$AGAINST_BASE" -eq 1 ]]; then
    base_node_file="$BASELINE_DIR/clusters/$CLUSTER/$rel"
    if [[ ! -f "$base_node_file" ]]; then
      echo "note: $name has no counterpart at $BASE_REF -- new node, nothing to isolate against, skipping baseline check."
      continue
    fi
    echo "-- $name ($BASE_REF baseline vs live) --"
    baseline_out="$( (cd "$BASELINE_DIR/clusters/$CLUSTER" && talm apply -f "$rel" --dry-run) 2>&1 )" && baseline_rc=0 || baseline_rc=$?
    if [[ $baseline_rc -ne 0 ]]; then
      echo "!! baseline talm apply --dry-run failed for $name (exit $baseline_rc):"
      echo "$baseline_out"
      overall_status=1
      continue
    fi
    if grep -qE "$DRIFT_PATTERN" <<<"$baseline_out"; then
      echo "DRIFT: live node '$name' already differs from $BASE_REF, before this change touched anything:"
      echo "$baseline_out"
      echo "-> applying today would silently fold in / overwrite whatever changed the box out-of-band. Investigate before merging."
      overall_status=1
    else
      echo "OK: '$name' matches $BASE_REF -- any diff shown above is this change's own doing."
    fi
  else
    if grep -qE "$DRIFT_PATTERN" <<<"$current_out"; then
      echo "DRIFT: '$name' would change on apply (see diff above) -- review required. Re-run with --against-base to check whether this is pre-existing drift or your own change."
      overall_status=1
    fi
  fi
done

exit $overall_status
