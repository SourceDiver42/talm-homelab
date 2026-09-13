#!/usr/bin/env bash
# Scaffold clusters/<name>/ as a real talm project seeded from
# presets/default/. talm itself only knows about presets embedded in
# its own binary (generic, cozystack) -- there is no "load a preset
# from a local path" flag -- so default is not a talm preset in the
# CLI sense. It's a chart tree we author once and copy into every new
# cluster project, the same way a fork of `generic` is meant to be
# reused (see presets/default/README.md).
#
# Usage: scripts/new-cluster.sh <cluster-name> [extra talm init flags...]
# Example: scripts/new-cluster.sh talos01 --cluster-endpoint https://10.0.10.1:6443
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRESET_DIR="$REPO_ROOT/presets/default"

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <cluster-name> [extra talm init flags...]" >&2
  exit 1
fi

CLUSTER="$1"
shift

CLUSTER_DIR="$REPO_ROOT/clusters/$CLUSTER"

if [[ -e "$CLUSTER_DIR" ]]; then
  echo "error: $CLUSTER_DIR already exists -- refusing to overwrite an existing cluster project." >&2
  exit 1
fi

mkdir -p "$REPO_ROOT/clusters"

echo "==> talm init -p generic -N $CLUSTER --root clusters/$CLUSTER"
( cd "$REPO_ROOT" && talm init -p generic -N "$CLUSTER" --root "clusters/$CLUSTER" "$@" )

echo "==> overlaying presets/default onto clusters/$CLUSTER"

# talm init (against the generic preset) may have already written
# `endpoint` into values.yaml -- from --cluster-endpoint, or from
# --endpoints when it single-target auto-derives one (see talm's
# README). Carry that over before values.yaml gets replaced wholesale
# below, or a --cluster-endpoint passed to this script would silently
# have no effect.
GENERIC_ENDPOINT="$(python3 -c "
import re
c = open('$CLUSTER_DIR/values.yaml').read()
m = re.search(r'^endpoint:\s*\"([^\"]*)\"', c, re.M)
print(m.group(1) if m else '')
")"

rm -rf "$CLUSTER_DIR/templates"
cp -r "$PRESET_DIR/templates" "$CLUSTER_DIR/templates"
cp "$PRESET_DIR/values.yaml" "$CLUSTER_DIR/values.yaml"
cp "$PRESET_DIR/values-fleet.yaml" "$CLUSTER_DIR/values-fleet.yaml"

# talm init wrote Chart.yaml from the generic preset (name: <cluster>,
# generic's templateOptions). Re-point templateOptions at default's
# pinned talosVersion/kubernetesVersion, but keep the name/apiVersion/
# type/globalOptions/applyOptions/upgradeOptions talm init already
# wrote for this project (talosconfig path, secrets file, etc).
python3 - "$CLUSTER_DIR/Chart.yaml" "$PRESET_DIR/Chart.yaml" "$CLUSTER_DIR/values.yaml" "$GENERIC_ENDPOINT" <<'PYEOF'
import sys
import re

project_chart_path, preset_chart_path, project_values_path, generic_endpoint = sys.argv[1:5]

project = open(project_chart_path).read()
preset = open(preset_chart_path).read()

talos_version = re.search(r'^\s*talosVersion:\s*"?([^"\n]+)"?', preset, re.M).group(1)
k8s_version = re.search(r'^\s*kubernetesVersion:\s*"?([^"\n]+)"?', preset, re.M).group(1)

project = re.sub(r'(?m)^(\s*talosVersion:\s*).*$', lambda m: m.group(1) + '"%s"' % talos_version, project, count=1)
project = re.sub(r'(?m)^(\s*kubernetesVersion:\s*).*$', lambda m: m.group(1) + '"%s"' % k8s_version, project, count=1)

open(project_chart_path, "w").write(project)

if generic_endpoint:
    values = open(project_values_path).read()
    values = re.sub(r'(?m)^(endpoint:\s*).*$', lambda m: m.group(1) + '"%s"' % generic_endpoint, values, count=1)
    open(project_values_path, "w").write(values)
PYEOF

# The generic-preset baseline this lock pins is meaningless once
# templates/ has been replaced by default -- drop it rather than have
# `talm init --update --preset generic` try to re-diff against a preset
# this project no longer follows.
rm -f "$CLUSTER_DIR/.talm-preset.lock"

# Baseline for scripts/sync-preset.sh's local-edit guard.
( cd "$CLUSTER_DIR/templates" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1 ) > "$CLUSTER_DIR/.preset-templates.sha256"

cat <<EOF

==> clusters/$CLUSTER is ready.

Next steps:
  1. Edit clusters/$CLUSTER/values.yaml -- at minimum: endpoint, floatingIP,
     vipLink, advertisedSubnets, nameservers, registry.harbor,
     imageFactory.{registry,schematicId} (or image), firewall.*.allowedSubnets.
     Also review the \`patches:\` section -- it decides which optional
     patches (templates/patches/*.yaml) apply to this cluster's
     control-plane/worker nodes. See presets/default/README.md.
  2. Put OIDC + custom CA values in clusters/$CLUSTER/values-secret.yaml,
     then run: (cd clusters/$CLUSTER && talm init --encrypt)
     and add values-secret.encrypted.yaml to Chart.yaml's
     templateOptions.valueFiles.
  3. Generate each node with (boot it into Talos maintenance mode first):
       scripts/new-node.sh $CLUSTER m 1 <address-cidr>
       scripts/new-node.sh $CLUSTER w 1 <address-cidr>
     e.g. scripts/new-node.sh $CLUSTER m 1 10.0.10.11/24
     Each call adds a talhelper-style entry to values.yaml::nodes
     (interface defaults to values.yaml::defaultInterface, gateway to
     the CIDR's .1 -- override with --interface/--gateway/--connect-ip;
     --no-discover if the machine isn't booted yet).
  4. Cluster-wide / per-role / per-node raw config: values.yaml::extraConfig
     and nodes[].extraConfig (see presets/default/README.md).
EOF
