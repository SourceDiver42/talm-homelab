#!/usr/bin/env bash
# Render-verify a cluster, and keep node-file modelines honest.
#
# talm freezes each node file's template chain in its `# talm: ...
# templates=[...]` modeline at creation time -- editing values.yaml::
# patches (or renaming patch files) silently leaves existing nodes on
# the old chain. This script closes that gap and doubles as the CI
# render gate:
#
#   1. For every clusters/<c>/nodes/*.yaml: recompute the expected
#      chain from values.yaml (patches.common + role + the node's
#      extraPatches) and compare with the modeline.
#        default : rewrite a stale modeline in place (nodes/endpoints
#                  parts untouched) and say so
#        --check : fail instead of rewriting (CI)
#   2. Offline-render every node (--set node=<hostname>) so a broken
#      template/values combo fails HERE, not at apply time. Needs
#      secrets: uses secrets.yaml if present, else decrypts
#      secrets.encrypted.yaml via talm (requires talm.key).
#
# Usage: scripts/verify.sh <cluster>|--all [--check] [--no-render]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CHECK=0; RENDER=1; TARGET=""
for a in "$@"; do case "$a" in
  --check) CHECK=1 ;;
  --no-render) RENDER=0 ;;
  *) TARGET="$a" ;;
esac; done
[[ -n "$TARGET" ]] || { echo "usage: $0 <cluster>|--all [--check] [--no-render]" >&2; exit 1; }

expected_chain() { # <cluster-dir> <hostname> -> space-separated template list (or "?" if not in inventory)
  python3 - "$1/values.yaml" "$2" <<'PYEOF'
import re, sys
path, host = sys.argv[1:3]
s = open(path).read()

def list_items(section, key):
    km = re.search(r'^[ \t]+%s:[ \t]*$' % key, section, re.M)
    out = []
    if km:
        for line in section[km.end():].splitlines()[1:]:
            if not line.strip() or re.match(r'^\s*#', line): continue
            mm = re.match(r'^\s+-\s*([A-Za-z0-9_.-]+)\s*$', line)
            if not mm: break
            out.append(mm.group(1))
    return out

nm = re.search(r'^[ \t]*-[ \t]*hostname:[ \t]*["\']?%s["\']?[ \t]*$' % re.escape(host), s, re.M)
if not nm:
    print("?"); sys.exit(0)
blk = s[nm.end():]
n = re.search(r'^[ \t]*-[ \t]*hostname:|^\S', blk, re.M)
blk = blk[:n.start()] if n else blk
cp = bool(re.search(r'^\s+controlPlane:\s*true', blk, re.M))

pm = re.search(r'^patches:[ \t]*$', s, re.M)
section = ""
if pm:
    rest = s[pm.end():]
    nxt = re.search(r'^\S', rest, re.M)
    section = rest[:nxt.start()] if nxt else rest
names = list_items(section, "common") + list_items(section, "controlPlane" if cp else "worker")

em = re.search(r'^\s+extraPatches:\s*(\[([^\]]*)\])?\s*$', blk, re.M)
if em:
    if em.group(2) is not None:
        names += [x.strip().strip('"\'') for x in em.group(2).split(",") if x.strip()]
    else:
        for line in blk[em.end():].splitlines()[1:]:
            mm = re.match(r'^\s+-\s*([A-Za-z0-9_.-]+)\s*$', line)
            if not mm: break
            names.append(mm.group(1))

base = "templates/controlplane.yaml" if cp else "templates/worker.yaml"
print(" ".join([base] + [f"templates/patches/{n}.yaml" for n in names]))
PYEOF
}

verify_one() {
  local cluster="$1" dir="$REPO_ROOT/clusters/$1" status=0
  [[ -f "$dir/Chart.yaml" ]] || { echo "skip $cluster: not a talm project" >&2; return 1; }
  shopt -s nullglob
  local files=("$dir"/nodes/*.yaml)
  shopt -u nullglob

  # --- 1. modelines
  for f in "${files[@]}"; do
    local host; host="$(basename "$f" .yaml)"
    local want; want="$(expected_chain "$dir" "$host")"
    if [[ "$want" == "?" ]]; then
      echo "!! $cluster/$host: no values.yaml::nodes entry (orphan node file?)" >&2; status=1; continue
    fi
    local want_json; want_json=$(printf '"%s",' $want); want_json="[${want_json%,}]"
    local head1; head1="$(head -1 "$f")"
    local have_json; have_json="$(sed -n '1s/.*templates=\(\[[^]]*\]\).*/\1/p' "$f" | tr -d ' ')"
    if [[ "$have_json" == "$want_json" ]]; then
      echo "ok $cluster/$host: modeline matches values.yaml"
    elif [[ "$CHECK" -eq 1 ]]; then
      echo "!! $cluster/$host: modeline chain is STALE" >&2
      echo "     have: $have_json" >&2
      echo "     want: $want_json" >&2
      status=1
    else
      sed -i "1s/templates=\[[^]]*\]/templates=$(printf '%s' "$want_json" | sed 's/[&/\]/\\&/g')/" "$f"
      echo "~~ $cluster/$host: modeline REWRITTEN to match values.yaml"
      echo "     run: talm template -f clusters/$cluster/nodes/$host.yaml -I   # refresh the snapshot"
      echo "     then: talm apply -f ... --dry-run"
    fi
  done
  [[ ${#files[@]} -eq 0 ]] && echo "-- $cluster: no node files yet (modeline check skipped)"

  # --- 2. offline render of every inventory node
  if [[ "$RENDER" -eq 1 ]]; then
    command -v talm >/dev/null || { echo "!! talm not in PATH -- render check skipped" >&2; return 1; }
    local secrets="secrets.yaml"
    [[ -f "$dir/secrets.yaml" || -f "$dir/secrets.encrypted.yaml" ]] || { echo "!! $cluster: no secrets file -- render check skipped" >&2; return 1; }
    local hosts; hosts=$(python3 -c "
import re
s=open('$dir/values.yaml').read()
m=re.search(r'(?ms)^nodes:\s*\n((?:[ \t]+.*\n?)*)',s)
print('\n'.join(re.findall(r'^\s*-\s*hostname:\s*[\"\']?([\w.-]+)', m.group(1) if m else '', re.M)))")
    for host in $hosts; do
      local chain; chain="$(expected_chain "$dir" "$host")"
      local flags=(); for t in $chain; do flags+=(-t "$t"); done
      if out=$(cd "$dir" && talm template "${flags[@]}" --offline --with-secrets "$secrets" --set-string "node=$host" 2>&1 >/dev/null); then
        echo "ok $cluster/$host: renders offline"
      else
        echo "!! $cluster/$host: RENDER FAILED:" >&2
        echo "$out" | head -5 | sed 's/^/     /' >&2
        status=1
      fi
    done
  fi
  return $status
}

if [[ "$TARGET" == "--all" ]]; then
  rc=0
  for d in "$REPO_ROOT"/clusters/*/; do
    [[ -f "$d/Chart.yaml" ]] || continue
    verify_one "$(basename "$d")" || rc=1
    echo
  done
  exit $rc
else
  verify_one "$TARGET"
fi
