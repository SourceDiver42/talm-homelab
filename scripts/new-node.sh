#!/usr/bin/env bash
# Add a node: record it in clusters/<cluster>/values.yaml::nodes
# (talhelper-style inventory -- hostname, static address, gateway,
# interface, role), then discover the live machine (disk/hardware
# info) and generate its modeline-only clusters/<cluster>/nodes/ file.
#
# Everything per-node lives in values.yaml::nodes: patches/
# node-identity.yaml renders the static HostnameConfig + LinkConfig
# from that entry, and the firewall patches admit every listed address
# (see presets/default/README.md, "Node inventory"). So the node file
# is just talm's modeline + rendered output -- nothing hand-appended --
# and `talm template -f <node> -I` is safe to re-run. A template finds
# "its" nodes[] entry by matching the live node's addresses (talm
# `lookup`); the discovery render below also passes `--set
# node=<hostname>` because the machine may still be on a temporary
# maintenance-mode DHCP address. Later `talm apply` runs, against the
# static address, match automatically.
#
# Which patch files apply is resolved from values.yaml::patches
# (common + controlPlane/worker) plus this node's nodes[].extraPatches
# into a chain of `-t` flags; talm records the resolved list in the
# node file's `# talm: ... templates=[...]` modeline and reuses it on
# every later apply.
#
# Usage:
#   scripts/new-node.sh <cluster> <m|w> <index 1-9> <address-cidr> \
#     [--interface NAME] [--gateway IP] [--connect-ip IP] \
#     [--no-discover | --offline] [--no-schematic] [--force]
#
# Defaults (VM fleet, consistent NIC name and gateway position):
#   --interface   omitted from the entry -> values.yaml::defaultInterface
#   --gateway     omitted from the entry -> first host of the network
#                 (10.0.10.11/24 -> 10.0.10.1), derived by the template
#   --connect-ip  the host part of address-cidr (VM already answers there)
#   --no-discover only write the values.yaml entry, skip the live
#                 `talm template` run (machine not booted yet)
#   --offline     write the node file too, but render OFFLINE (no live
#                 machine): modeline + config from values.yaml alone.
#                 install.disk falls back to talm's offline default --
#                 verify it (or re-run discovery) before first apply
#   --no-schematic skip scripts/schematic.sh (factory unreachable /
#                 schematicId already up to date)
#   --force       overwrite an existing node file (regenerate). With an
#                 identical values.yaml entry already present, that
#                 entry is kept -- so regenerating for debugging is just:
#                 scripts/new-node.sh <cluster> m 1 <addr> --offline --force
#
# Example:
#   scripts/new-node.sh talos01 m 1 10.0.10.11/24
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ $# -lt 4 ]]; then
  echo "usage: $0 <cluster> <m|w> <index 1-9> <address-cidr> [--interface NAME] [--gateway IP] [--connect-ip IP] [--no-discover | --offline] [--no-schematic] [--force]" >&2
  exit 1
fi

CLUSTER="$1"; ROLE="$2"; INDEX="$3"; ADDRESS="$4"
shift 4

IFACE=""
GATEWAY=""
IP=""
DISCOVER=1
SCHEMATIC=1
FORCE=0
NO_DISCOVER_FLAG=0
OFFLINE_FLAG=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --interface) IFACE="$2"; shift 2 ;;
    --gateway) GATEWAY="$2"; shift 2 ;;
    --connect-ip) IP="$2"; shift 2 ;;
    --no-discover) NO_DISCOVER_FLAG=1; DISCOVER=0; shift ;;
    --offline) OFFLINE_FLAG=1; DISCOVER=2; shift ;;
    --no-schematic) SCHEMATIC=0; shift ;;
    --force) FORCE=1; shift ;;
    *) break ;;
  esac
done

if [[ "$NO_DISCOVER_FLAG" -eq 1 && "$OFFLINE_FLAG" -eq 1 ]]; then
  echo "error: --no-discover and --offline are mutually exclusive (--no-discover = entry only," >&2
  echo "       --offline = entry + node file rendered without the machine). Pick one." >&2
  exit 1
fi

if [[ "$ROLE" != "m" && "$ROLE" != "w" ]]; then
  echo "error: role must be 'm' (control-plane) or 'w' (worker), got '$ROLE'" >&2
  exit 1
fi
if ! [[ "$INDEX" =~ ^[1-9]$ ]]; then
  echo "error: index must be a single digit 1-9, got '$INDEX'" >&2
  exit 1
fi
if ! [[ "$ADDRESS" =~ ^[0-9a-fA-F:.]+/[0-9]{1,3}$ ]]; then
  echo "error: address-cidr must include a prefix length (e.g. 10.0.10.11/24), got '$ADDRESS'" >&2
  exit 1
fi

HOST_IP="${ADDRESS%/*}"
[[ -z "$IP" ]] && IP="$HOST_IP"

CLUSTER_DIR="$REPO_ROOT/clusters/$CLUSTER"
if [[ ! -f "$CLUSTER_DIR/Chart.yaml" ]]; then
  echo "error: $CLUSTER_DIR is not a talm project (no Chart.yaml). Run scripts/new-cluster.sh $CLUSTER first." >&2
  exit 1
fi

if [[ "$ROLE" == "m" ]]; then
  BASE="templates/controlplane.yaml"
  ROLE_KEY="controlPlane"
else
  BASE="templates/worker.yaml"
  ROLE_KEY="worker"
fi

HOSTNAME_VALUE="k8s-${CLUSTER}-${ROLE}${INDEX}"
NODE_FILE="$CLUSTER_DIR/nodes/${HOSTNAME_VALUE}.yaml"

if [[ -e "$NODE_FILE" && "$FORCE" -ne 1 ]]; then
  echo "error: $NODE_FILE already exists -- pass --force to regenerate it." >&2
  exit 1
fi

# 1. Record the node in values.yaml::nodes. Refuses conflicting
#    duplicates; an IDENTICAL entry (same hostname+address, e.g. from
#    an earlier --no-discover run) exits 3 and is kept as-is, so
#    re-running this script to generate the node file later just works.
#    A text insert, not a YAML round-trip, so comments and ordering in
#    values.yaml survive.
set +e
python3 - "$CLUSTER_DIR/values.yaml" "$HOSTNAME_VALUE" "$ADDRESS" "$ROLE" "$IFACE" "$GATEWAY" <<'PYEOF'
import re, sys
path, host, addr, role, iface, gw = sys.argv[1:7]
s = open(path).read()
ip = addr.split("/")[0]
m = re.search(r'^\s*-\s*hostname:\s*["\']?%s["\']?\s*$' % re.escape(host), s, re.M)
if m:
    blk = s[m.end():]
    nxt = re.search(r'^\s*-\s*hostname:|^\S', blk, re.M)
    blk = blk[:nxt.start()] if nxt else blk
    if re.search(r'^\s*address:\s*["\']?%s["\']?\s*$' % re.escape(addr), blk, re.M):
        sys.exit(3)  # identical entry -- keep it
    sys.exit(f"error: values.yaml::nodes already has hostname {host} with a DIFFERENT address")
if re.search(r'^\s*address:\s*["\']?%s/' % re.escape(ip), s, re.M):
    sys.exit(f"error: values.yaml::nodes already has address {ip} under another hostname")
entry = [f"  - hostname: {host}", f"    address: {addr}",
         f"    controlPlane: {'true' if role == 'm' else 'false'}"]
if iface:
    entry.append(f"    interface: {iface}")
if gw:
    entry.append(f"    gateway: {gw}")
block = "\n".join(entry) + "\n"
m = re.search(r'^nodes:[ \t]*\[\][ \t]*$', s, re.M)
if m:  # still the empty placeholder
    s = s[:m.start()] + "nodes:\n" + block + s[m.end()+1:]
else:
    m = re.search(r'^nodes:[ \t]*$', s, re.M)
    if not m:
        sys.exit("error: values.yaml has no top-level `nodes:` key -- merge it in from presets/default/values.yaml first")
    # append right after the last indented line of the list (a blank
    # line or a column-0 line ends it)
    rest = s[m.end()+1:]
    end = re.search(r'^(?![ \t])', rest, re.M)
    cut = m.end()+1 + (end.start() if end else len(rest))
    s = s[:cut].rstrip("\n") + "\n" + block + s[cut:]
open(path, "w").write(s)
PYEOF
ENTRY_STATUS=$?
set -e
ENTRY_PREEXISTING=0
if [[ "$ENTRY_STATUS" -eq 3 ]]; then
  ENTRY_PREEXISTING=1
  echo "==> $HOSTNAME_VALUE already in clusters/$CLUSTER/values.yaml::nodes (same address) -- keeping it"
elif [[ "$ENTRY_STATUS" -ne 0 ]]; then
  exit "$ENTRY_STATUS"
else
  echo "==> recorded $HOSTNAME_VALUE ($ADDRESS, ${ROLE_KEY}) in clusters/$CLUSTER/values.yaml::nodes"
fi

undo_entry() {
  [[ "${ENTRY_PREEXISTING:-0}" -eq 1 ]] && return 0
  python3 - "$CLUSTER_DIR/values.yaml" "$HOSTNAME_VALUE" <<'PYEOF'
import re, sys
path, host = sys.argv[1:3]
s = open(path).read()
s = re.sub(r'^[ \t]*-[ \t]*hostname:[ \t]*["\']?%s["\']?[ \t]*\n(?:[ \t]{4,}\S.*\n?)*' % re.escape(host), '', s, count=1, flags=re.M)
s = re.sub(r'^nodes:[ \t]*\n(?=(?:\S|$))', 'nodes: []\n', s, count=1, flags=re.M)
open(path, "w").write(s)
PYEOF
}

# Make sure the shared installer schematic exists on the image factory
# and values.yaml::imageFactory.schematicId is current, BEFORE the node
# is templated (install.image embeds the ID). One schematic per
# cluster; nothing per-node in it.
if [[ "$SCHEMATIC" -eq 1 ]] && grep -qE '^\s*registry:\s*"?[^"[:space:]]' <(sed -n '/^imageFactory:/,/^\S/p' "$CLUSTER_DIR/values.yaml"); then
  "$REPO_ROOT/scripts/schematic.sh" "$CLUSTER" || {
    echo "error: schematic.sh failed -- rerun with --no-schematic to skip, or fix the factory. Rolling back the nodes[] entry." >&2
    undo_entry; exit 1
  }
fi


OFFLINE_FLAGS=()
if [[ "$DISCOVER" -eq 2 ]]; then
  OFFLINE_FLAGS=(--offline --with-secrets secrets.yaml)
elif [[ "$DISCOVER" -eq 0 ]]; then
  echo "==> --no-discover: values.yaml entry written, no node file. To generate the file:"
  echo "      scripts/new-node.sh ... --offline   # now, without the machine (delete the entry first,"
  echo "                                          # or just: run it again with --offline instead)"
  echo "    or, once the machine is booted into Talos (live disk discovery):"
  echo "      delete the values.yaml entry and re-run this script without flags."
  exit 0
fi

# 2. Resolve values.yaml::patches.common + patches.<role> (+ this
#    node's nodes[].extraPatches) into `-t` flags, base template first.
mapfile -t TEMPLATES < <(python3 - "$CLUSTER_DIR/values.yaml" "$ROLE_KEY" "$HOSTNAME_VALUE" <<'PYEOF'
import re, sys
path, role_key, host = sys.argv[1:4]
s = open(path).read()

def items_after(match):
    out = []
    for line in s[match.end():].splitlines()[1:]:
        if not line.strip() or re.match(r'^\s*#', line):
            continue
        mm = re.match(r'^\s+-\s*([A-Za-z0-9_.-]+)\s*$', line)
        if not mm:
            break
        out.append(mm.group(1))
    return out

names = []
pm = re.search(r'^patches:[ \t]*$', s, re.M)
if pm:
    section = s[pm.end():]
    nxt = re.search(r'^\S', section, re.M)
    section = section[:nxt.start()] if nxt else section
    for key in ("common", role_key):
        km = re.search(r'^[ \t]+%s:[ \t]*$' % key, section, re.M)
        if km:
            for line in section[km.end():].splitlines()[1:]:
                if not line.strip() or re.match(r'^\s*#', line):
                    continue
                mm = re.match(r'^\s+-\s*([A-Za-z0-9_.-]+)\s*$', line)
                if not mm:
                    break
                names.append(mm.group(1))

nm = re.search(r'^[ \t]*-[ \t]*hostname:[ \t]*["\']?%s["\']?[ \t]*$' % re.escape(host), s, re.M)
if nm:
    blk = s[nm.end():]
    nxt = re.search(r'^[ \t]*-[ \t]*hostname:|^\S', blk, re.M)
    blk = blk[:nxt.start()] if nxt else blk
    em = re.search(r'^[ \t]+extraPatches:[ \t]*(\[.*\])?[ \t]*$', blk, re.M)
    if em:
        if em.group(1):
            names += [x.strip().strip('"\'') for x in em.group(1)[1:-1].split(",") if x.strip()]
        else:
            for line in blk[em.end():].splitlines()[1:]:
                mm = re.match(r'^\s+-\s*([A-Za-z0-9_.-]+)\s*$', line)
                if not mm:
                    break
                names.append(mm.group(1))

for n in names:
    print(f"templates/patches/{n}.yaml")
PYEOF
)
TEMPLATES=("$BASE" "${TEMPLATES[@]}")

TEMPLATE_FLAGS=()
for t in "${TEMPLATES[@]}"; do
  if [[ ! -f "$CLUSTER_DIR/$t" ]]; then
    echo "error: values.yaml::patches references '$t', but $CLUSTER_DIR/$t doesn't exist." >&2
    undo_entry
    exit 1
  fi
  TEMPLATE_FLAGS+=(-t "$t")
done

mkdir -p "$CLUSTER_DIR/nodes"
echo "==> discovering $IP -> $NODE_FILE"
echo "==> templates: ${TEMPLATES[*]}"
INSECURE_FLAG=(-i)
[[ "$DISCOVER" -eq 2 ]] && INSECURE_FLAG=()
if ! ( cd "$CLUSTER_DIR" && talm template --nodes "$IP" -e "$IP" "${TEMPLATE_FLAGS[@]}" "${INSECURE_FLAG[@]}" "${OFFLINE_FLAGS[@]}" --set-string "node=$HOSTNAME_VALUE" "$@" > "nodes/${HOSTNAME_VALUE}.yaml.tmp" ) \
   || ! mv "$NODE_FILE.tmp" "$NODE_FILE"; then
  echo "error: talm template failed -- rolling back (a pre-existing node file / nodes[] entry is kept)." >&2
  rm -f "$NODE_FILE.tmp"
  [[ "$FORCE" -ne 1 ]] && rm -f "$NODE_FILE"
  undo_entry
  exit 1
fi

if [[ "$DISCOVER" -eq 2 ]]; then
  echo "==> OFFLINE render -- install.disk is talm's offline fallback, NOT discovered."
  echo "    Check 'disk:' in $NODE_FILE against the real machine before the first apply."
fi
echo "==> done. Review $NODE_FILE (discovered disk comments) and the new entry in clusters/$CLUSTER/values.yaml::nodes, then:"
echo "      talm apply -f clusters/$CLUSTER/nodes/${HOSTNAME_VALUE}.yaml --dry-run"
echo
echo "    Firewall: every EXISTING node's talos-api / kube-api / node-to-node rules now render with"
echo "    ${HOST_IP}/32 included. Re-apply them (dry-run first: scripts/check-drift.sh $CLUSTER)."
