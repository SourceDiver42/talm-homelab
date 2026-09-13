#!/usr/bin/env bash
# Offline test suite for presets/default. Layout:
#   tests/fixtures/values-overlay.yaml  test values (talm --values overlay)
#   tests/fixtures/certs/               cert files the overlay references
#   tests/cases.tsv                     the assertions (render, check, pattern, name)
#
# What it does: scaffold a throwaway talm project, copy in the preset,
# render a control-plane node and a worker offline, then run every line
# of cases.tsv against the outputs. Two negative renders (bad node
# name, no node named) are included. Needs talm in PATH; no network.
#
# Usage: tests/run.sh [-v]     (-v prints each render's doc count)
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERBOSE="${1:-}"
command -v talm >/dev/null || { echo "talm not in PATH" >&2; exit 1; }

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# ---- scaffold: talm project + preset + fixtures ----------------------
talm init -p generic -N testpreset --root "$WORK" >/dev/null 2>&1
rm -rf "$WORK/templates"
cp -r "$REPO_ROOT/presets/default/templates" "$WORK/templates"
cp "$REPO_ROOT/presets/default/values.yaml" "$WORK/values.yaml"
cp "$REPO_ROOT/presets/default/values-fleet.yaml" "$WORK/values-fleet.yaml"
python3 - "$WORK/Chart.yaml" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
open(p, "w").write(s.replace("  valueFiles: []", "  valueFiles:\n    - values-fleet.yaml", 1))
PY
cp -r "$REPO_ROOT/tests/fixtures/certs" "$WORK/certs"
sed -i 's/^  talosVersion: .*/  talosVersion: "v1.14.0"/' "$WORK/Chart.yaml"
OVERLAY="$REPO_ROOT/tests/fixtures/values-overlay.yaml"

# ---- render the four outputs cases.tsv can reference -----------------
CP_CHAIN=(-t templates/controlplane.yaml); W_CHAIN=(-t templates/worker.yaml)
for p in node-identity kubelet images registries resolvers cephrook firewall-talos-api \
         firewall-node-to-node trusted-roots security discovery talos-api-access proxy extra-config; do
  CP_CHAIN+=(-t "templates/patches/$p.yaml"); W_CHAIN+=(-t "templates/patches/$p.yaml")
done
for p in apiserver oidc vip firewall-kube-api; do CP_CHAIN+=(-t "templates/patches/$p.yaml"); done
W_CHAIN+=(-t templates/patches/firewall-ingress.yaml)

render() { ( cd "$WORK" && talm template "$@" --offline --with-secrets secrets.yaml --values "$OVERLAY" 2>&1 ); }
declare -A OUT
OUT[cp]="$(render "${CP_CHAIN[@]}" --set-string node=t-m1)"
OUT[w]="$(render "${W_CHAIN[@]}" --set-string node=t-w1)"
OUT[bad]="$(render -t templates/patches/node-identity.yaml --set-string node=nope || true)"
OUT[nonode]="$(render -t templates/patches/node-identity.yaml || true)"

for r in cp w; do
  grep -q "failed to render" <<<"${OUT[$r]}" && { echo "FATAL: $r render failed:"; head -3 <<<"${OUT[$r]}"; exit 1; }
  [[ "$VERBOSE" == "-v" ]] && echo "[$r: $(grep -c 'kind:' <<<"${OUT[$r]}") typed docs]"
done

# ---- run cases.tsv ---------------------------------------------------
PASS=0; FAIL=0
while IFS=$'\t' read -r renderer check pattern name; do
  [[ -z "$renderer" || "$renderer" == \#* ]] && continue
  hay="${OUT[$renderer]:?unknown renderer $renderer in cases.tsv}"
  n="$(grep -cF -- "$pattern" <<<"$hay" || true)"
  [[ "$pattern" == ^* ]] && n="$(grep -cE -- "$pattern" <<<"$hay" || true)"
  ok=0
  case "$check" in
    has)  [[ "$n" -ge 1 ]] && ok=1 ;;
    not)  [[ "$n" -eq 0 ]] && ok=1 ;;
    one)  [[ "$n" -eq 1 ]] && ok=1 ;;
    *) echo "cases.tsv: unknown check '$check' ($name)" >&2; exit 2 ;;
  esac
  if [[ "$ok" -eq 1 ]]; then
    echo "ok   $name"; PASS=$((PASS+1))
  else
    echo "FAIL $name  [$renderer $check '$pattern' -> $n matches]" >&2; FAIL=$((FAIL+1))
  fi
done < "$REPO_ROOT/tests/cases.tsv"

echo; echo "passed $PASS, failed $FAIL"
[[ $FAIL -eq 0 ]]
