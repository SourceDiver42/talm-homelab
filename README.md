# Cluster configs (talm)

Talos clusters managed with [talm](https://github.com/cozystack/talm).
`presets/default/` = shared chart (copied into each cluster);
`clusters/<name>/` = one talm project per cluster. Details:
[presets/default/README.md](presets/default/README.md).

## Cheat sheet

```bash
# --- new cluster ------------------------------------------------------
scripts/new-cluster.sh talos01 --cluster-endpoint https://10.0.10.1:6443
vi clusters/talos01/values.yaml          # endpoint, VIP, subnets, firewall, ...
cp presets/default/values-secret.yaml.example clusters/talos01/values-secret.yaml
(cd clusters/talos01 && talm init --encrypt)   # encrypt secrets (SOPS/age)

# --- nodes (talhelper-style inventory in values.yaml::nodes) ----------
scripts/new-node.sh talos01 m 1 10.0.10.11/24            # control-plane
scripts/new-node.sh talos01 w 1 10.0.10.21/24            # worker
scripts/new-node.sh talos01 w 2 10.0.10.22/24 --interface ens3 --gateway 10.0.10.254
scripts/new-node.sh talos01 w 3 10.0.10.23/24 --no-discover   # entry only, machine not booted yet
scripts/new-node.sh talos01 w 4 10.0.10.24/24 --offline       # entry + node file, rendered offline
#   (--offline can't discover disks -- check `disk:` in the file before first apply)
scripts/new-node.sh talos01 w 4 10.0.10.24/24 --offline --force   # regenerate: reuses the identical
#   values.yaml entry, overwrites the node file -- repeat as often as you like
scripts/new-node.sh talos01 m 2 10.0.10.12/24 --connect-ip 10.0.10.99  # still on DHCP

# --- apply / verify ---------------------------------------------------
talm apply -f clusters/talos01/nodes/k8s-talos01-m1.yaml --dry-run
talm apply -f clusters/talos01/nodes/k8s-talos01-m1.yaml
scripts/check-drift.sh talos01           # CI gate: live nodes vs git
scripts/check-drift.sh talos01 --against-base   # out-of-band drift only
scripts/verify.sh talos01                # offline: sync modelines + render every node
scripts/verify.sh --all --check          # CI: fail on stale modeline or broken render
scripts/test.sh                          # offline preset test suite (tests/: fixtures + cases.tsv)
scripts/summary.py talos01               # one-screen summary: nodes, firewall, image provenance (summary.sh = shim)

# after adding/removing a node: re-apply the OTHER nodes
# (their firewall rules now include/drop that node's /32)

# --- one node acting up: show config, re-apply, recover ---------------
# 1. SHOW its config (renders fresh from git; node untouched).
#    render.sh = talm template -f, with the node identified from the
#    FILENAME instead of a live lookup -- works with the node dead:
scripts/render.sh clusters/talos01/nodes/k8s-talos01-m1.yaml --offline          # patch view
scripts/render.sh clusters/talos01/nodes/k8s-talos01-m1.yaml --offline --full   # FULL machine config
#   (plain `talm template -f <file>` also works while the node is up)
#   plain  = the patch: only what OUR templates add. Secret-free -> git, review, sharing.
#   --full = patch merged onto talm's base: CAs, tokens, defaults -- what the node
#            really gets. CONTAINS SECRETS: look, don't save/commit/paste.
#   pushing never uses either output: `talm apply -f` re-renders the full config
#   in memory and sends it -- the full config never needs to be a file.
# 2. DIFF against what the node is actually running (read-only):
talm apply -f clusters/talos01/nodes/k8s-talos01-m1.yaml --dry-run
# 3. RE-APPLY (node in maintenance mode -> -i; config is re-rendered
#    fresh from values.yaml, so it comes back exactly as git says):
talm apply -f clusters/talos01/nodes/k8s-talos01-m1.yaml -i
#   node sitting on a temporary address? keep the file, override the target:
talm apply -f clusters/talos01/nodes/k8s-talos01-m1.yaml -i --nodes <temp-ip> -e <temp-ip>
# 4. only if the node was WIPED and is control-plane: first, from a
#    healthy node, remove its ghost etcd member, THEN re-apply:
talosctl -n <healthy-cp> etcd members
talosctl -n <healthy-cp> etcd remove-member <id>

# rebuild a node file. Plain values.yaml edits need NO rebuild (apply
# re-renders fresh every time); rebuild only to refresh the reviewable
# snapshot or to change the file's template chain:
talm template -f clusters/talos01/nodes/k8s-talos01-m1.yaml -I
#   ^ re-render in place from the chain in the file's modeline
# chain changed (patches:/extraPatches edited, patch files renamed)?
scripts/verify.sh talos01                # rewrites stale modelines, then -I as above

# --- image factory (self-hosted) --------------------------------------
scripts/schematic.py talos01             # POST schematic -> record ID in values.yaml
scripts/schematic.py talos01 --dry-run   # just show the schematic YAML (schematic.sh = shim)
# new-node.sh runs this automatically (skip: --no-schematic);
# factory CA: imageFactory.caFile (curl) + trustedRoots.* (containerd pulls)

# --- editing the preset: THE workflow (per-cluster copies) ------------
# a preset edit reaches NO cluster until you sync it. Always:
vi presets/default/...                  # 1. edit the preset (never a cluster's copy)
scripts/test.sh                          # 2. offline test suite must pass
scripts/sync-preset.sh talos01           # 3. sync ONE cluster (canary)
scripts/verify.sh talos01                # 4. heal modelines + offline render check
talm apply -f clusters/talos01/nodes/<node>.yaml --dry-run   # 5. dry-run a node, then apply
scripts/sync-preset.sh --all             # 6. roll out to the rest, repeat 4-5 per cluster
# values.yaml keys added/renamed by the edit: sync only prints a diff --
# merge those into each cluster's values.yaml by hand (step 3/6).
# hand-edited a cluster's templates/? sync REFUSES and shows the diff
# (fold the edit into the preset, or discard with: sync-preset.sh <c> --force)

# --- secrets ----------------------------------------------------------
(cd clusters/talos01 && talm init --decrypt)   # for local editing
(cd clusters/talos01 && talm init --encrypt)   # re-encrypt before commit
# back up clusters/<name>/talm.key OUT of the repo -- it decrypts everything

# --- k8s manifests: helm charts -> flat YAML (CI artifact) ------------
# charts live in charts/<name>/; GitLab CI renders CHANGED, non-excluded
# ones to dist/<name>.yaml, the shape Talos consumes via
# KubeInlineManifestConfig / cluster.extraManifests, or kubectl apply -f.
scripts/gitlab-build-yaml.sh             # what CI runs (locally: builds all)
# have your own packager (tgz to repo root + push to helm museum)?
#   BUILD_SCRIPT=./build-chart.sh scripts/gitlab-build-yaml.sh
# it runs per changed chart, then the freshest <name>-*.tgz is rendered
scripts/build-chart.sh charts/hello dist/       # render one chart by hand
scripts/build-chart.sh foo-1.2.3.tgz dist/      # or straight from a tgz
# exclusions: charts/.buildignore (one name/glob per line, e.g. wip-*)

# --- shell context switching (put in ~/.bashrc) -----------------------
# source ~/talos01/scripts/talosctx.sh        # then:
# talosctx                # list clusters (* = current)
# talosctx test02         # switch: exports TALOSCONFIG for this shell
# talosctx -              # previous cluster;  talosctx --show  # details
# PS1='$(talosctx_prompt)'"$PS1"              # [talos:test02] in the prompt

# --- Omni output instead of talm applies ------------------------------
scripts/render-omni.sh talos01           # -> clusters/talos01/omni/{patches/,cluster-template.yaml}
# omni.etcdBackupInterval in values.yaml -> automatic etcd backups in the
# template (features.backupConfiguration); storage backend is per-Omni-
# instance: omni/etcd-backup-s3.yaml.example -> omnictl apply (once)
# the day-to-day wrapper (all subcommands work on clusters/<c>/omni/):
scripts/omni.sh render   talos01         # regen omni/ from values.yaml; FAIL if it changed (CI gate)
scripts/omni.sh validate talos01         # template sanity check
scripts/omni.sh diff     talos01         # drift: committed template vs LIVE Omni
scripts/omni.sh sync     talos01         # shows the diff, asks, pushes (--yes for CI)
scripts/omni.sh status   talos01         # rollout status
scripts/omni.sh export   talos01         # pull as-running template -> omni/exported.yaml + diff
scripts/omni.sh backup-setup             # apply the instance-wide S3 etcd-backup backend (once)
# In simple words: values.yaml stays the truth; `render` turns it into
# the Omni files and fails when you forgot to commit them; `diff` asks
# "what would a sync change in Omni right now?" (run before every sync);
# `sync` pushes it (shows the diff and asks first); `export` goes the
# other way -- it downloads what Omni currently runs as a file, so you
# can spot changes made in the Omni UI behind the repo's back. Normal
# loop: edit values -> render (commit) -> diff -> sync -> status.
```

## Per-cluster customization (what to edit where)

`clusters/<name>/` is a **copy** (talm's vendoring model). Ownership:

- `values.yaml` -- YOURS. All per-cluster tuning goes here (nodes,
  firewall, certs, extraConfig, per-node extraPatches). Never
  auto-overwritten; `sync-preset.sh` only prints a diff to merge.
- `templates/` -- PRESET-OWNED. Editing a cluster's copy WORKS (talm
  renders whatever is there) but doesn't survive: `sync-preset.sh`
  compares against the `.preset-templates.sha256` baseline written at
  create/sync time, REFUSES when it detects hand-edits (shows the
  diff) and only `--force` discards them. Right move for a per-cluster
  patch: add the file to `presets/default/templates/patches/` and
  enable it only in that cluster's `patches:`/`extraPatches` -- an
  unlisted patch file costs the other clusters nothing.
- `Chart.yaml`, `secrets*`, `talosconfig`, `nodes/` -- per-cluster
  state; sync never touches them (bump `talosVersion` yourself).
- Preset edits follow the numbered workflow in the cheat sheet above:
  edit preset -> test.sh -> sync ONE cluster -> verify + dry-run ->
  sync --all -> verify/apply the rest. The per-cluster copy is what
  makes this staged rollout possible.
  (`scripts/link-preset.sh` can symlink a cluster to the preset
  instead -- zero sync, but edits hit it instantly; not the default.)

## Key facts

- **Nodes** live once in `clusters/<name>/values.yaml::nodes`
  (hostname, address, role, optional gateway/interface/extraPatches/
  extraConfig). `node-identity` renders HostnameConfig+LinkConfig from
  it; firewall rules admit every listed address as /32.
- **Firewall**: `firewall.*.allowedSubnets` = non-node sources only
  (admin subnet, kubectl). Nodes are added automatically
  (`firewall.includeNodes`). `firewall-default-block` = opt-in
  deny-by-default -- read its warning first.
- **Fleet-wide firewall defaults**: `presets/default/values-fleet.yaml`
  (admin subnets, the standard node-to-node port set). Preset-owned and
  auto-overwritten by `sync-preset.sh` -- edits there reach every
  cluster on the next sync. Templates render the UNION of fleet +
  cluster lists; a cluster's values.yaml lists only its extras.
- **Free-form config**: `extraConfig.{common,controlPlane,worker}` and
  `nodes[].extraConfig` -- raw Talos snippets, talhelper's `patches:`.
- **External VIPs** (kube-vip, MetalLB, ...): list in
  `externalVIPs` so kubelet nodeIP and etcd never pick them up
  (rendered as `!ip/32` filters; Talos-managed `floatingIP`/`vips`
  are excluded automatically).
- **Egress proxy**: `proxy.{httpProxy,httpsProxy}` ->
  EnvironmentConfig on every node (containerd pulls included; workload
  pods need their own env). no_proxy is GENERATED from cluster values
  (pod/service/node subnets, node IPs, VIPs, endpoint, harbor, factory,
  discovery); `proxy.noProxy` adds extras like `.mylan`.
  Maintenance-mode/first boot: kernel arg
  `talos.environment=https_proxy=...`.
- **Talos API from pods**: `talosApiAccess` (default: role
  `os:etcd:backup` from namespace `default`, for talos-backup);
  empty `allowedRoles` disables the feature.
- **Kubelet serving-cert rotation** is on by default
  (`kubelet.extraArgs.rotate-server-certificates`); deploy a CSR
  approver (e.g. kubelet-serving-cert-approver) or set it to "false".
- **Node labels/annotations/taints**: role-wide in
  `nodeMeta.{controlPlane,worker}`, per node in `nodes[].labels` etc.
  (node wins on conflict). Taint format: `{key: "value:NoSchedule"}`.
  Applied at config time via KubeNodeConfig, present from first boot.
- **Certs**: `customCA` (OIDC issuer -> apiserver) and `trustedRoots`
  (host store -> Talos/containerd) each take inline `cert`,
  `certFiles: [...]`, or `certDir:` (paths inside `clusters/<name>/`).
- **SANs**: control-plane hostnames auto-added to the apiserver cert
  (`certSANs.autoNodeHostnames`); more via `certSANs.extra`.
- **Installer**: ONE schematic per cluster (`imageFactory.schematic`,
  pushed by `schematic.py`); per-node IPs come from the `ip=` boot arg
  + `node-identity`'s LinkConfig, never from the image. Install path is
  `<factory>/metal-installer/<id>:<talos>`.
- **1.14 posture**: `security.workloadIsolation` (explicit
  SecurityProfileConfig) and optional self-hosted discovery
  (`discovery.endpoints` -> DiscoveryServiceConfig).
- **Images**: system images (kubelet, apiserver/cm/scheduler, etcd if
  pinned) pulled from `harbor.mylan/mirror/<image>`; installer from
  `talos-image-builder.mylan` (`imageFactory.schematicId`). Workload
  images go straight upstream unless `registry.mirrorUpstreams: true`
  (which redirects ALL pulls of the 5 standard hosts through Harbor).
- **Preset edits don't auto-propagate** -- `sync-preset.sh`, then
  `verify.sh` (heals stale node-file modelines + render-checks) and
  drift-check before applying.
- **One Talos pin**: `Chart.yaml templateOptions.talosVersion` (schema
  + installer tag), now `v1.14.0`. `values.yaml` pins only
  `kubernetesVersion`. Preset emits 1.14 typed documents (Kube*Config,
  SysctlConfig, ...); OIDC uses structured authn
  (KubeAuthenticationConfig) with the issuer CA inlined -- no more
  customca file-mount patch.
- **Omni mode**: repo stays source of truth for config; Omni owns
  bootstrap + PKI (no way to feed it repo-held secrets). Machine UUIDs
  in `cluster-template.yaml` are `TODO` until machines register.
