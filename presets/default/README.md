# default

A [talm](https://github.com/cozystack/talm) chart, forked from talm's
built-in `generic` preset, encoding the conventions every cluster in
this repo follows. See `../../README.md` for how this fits into the
rest of the repo.

talm has no "load a preset from a local path" mechanism -- `talm init
-p <name>` only resolves presets embedded in the talm binary itself
(`generic`, `cozystack`). So `default` is not a preset in the CLI
sense; it's a chart tree that `../../scripts/new-cluster.sh` copies
into every new `clusters/<name>/` project.

**Talos v1.14+ only.** This preset emits 1.14 typed documents
(`KubeletConfig`, `KubeAPIServerConfig`, `KubeClusterConfig`,
`KubeNetworkConfig`, `KubeNodeConfig`, `KubeAuthenticationConfig`,
`SysctlConfig`, `KernelModuleConfig`, ...) instead of the deprecated
v1alpha1 `cluster.*`/`machine.kubelet`/`machine.sysctls` fields --
both base templates fail the render if `Chart.yaml`'s
`templateOptions.talosVersion` is pinned older than v1.14. That field
is the **single** Talos pin: config schema + installer image tag; no
separate `values.yaml::talosVersion`. Still legacy on purpose:
`machine.type`, `machine.install` (its replacement
`UnattendedInstallConfig` is for unattended boot media, not needed
here) and `cluster.etcd` (not deprecated in 1.14).

## Design: patch files, not a template graph

Each file under `templates/patches/` is a small, independent,
plain-values-in/plain-YAML-out template -- no `include` graph, nothing
that requires reading more than one file to understand what it does.
(The one exception: the node-aware patches -- `node-identity`,
`extra-config` and the three firewall rules -- share
`templates/_nodes.tpl`, a single helper file -- see "Node inventory".) `talm template` accepts multiple `-t` flags
and **deep-merges** their output natively (verified directly: lists
from different files append, `---`-separated documents from different
files concatenate, and nested maps like `apiServer.extraArgs` merge
key-by-key) -- so composing patches is just handing talm a longer `-t`
list, not something this repo's templates implement themselves.

```
templates/
  controlplane.yaml          # base: machine.type, kubelet, install, cluster network/endpoint/etcd
  worker.yaml                # base: same, minus the controlplane-only cluster.etcd block
  patches/
    node-identity.yaml            extra-config.yaml          images.yaml
    registries.yaml               resolvers.yaml             cephrook.yaml
    oidc.yaml                     vip.yaml
    firewall-talos-api.yaml       firewall-kube-api.yaml
    firewall-node-to-node.yaml    firewall-ingress.yaml
    firewall-default-block.yaml (opt-in, see below)
  _nodes.tpl                 # shared helper: "which node am I" + node address list (see "Node inventory")
  _certs.tpl                 # shared helper: PEM bundle from cert / certFiles / certDir (paths in the cluster project)
```

Which patches apply to which role is a plain list in `values.yaml`,
the same shape talhelper uses:

```yaml
patches:
  common:        # every node
    - node-identity
    - images
    - registries
    - resolvers
    - cephrook
    - firewall-talos-api
    - firewall-node-to-node
    - extra-config
  controlPlane:   # control-plane nodes only, in addition to common
    - oidc
    - vip
    - firewall-kube-api
  worker:         # worker nodes only, in addition to common
    - firewall-ingress
```

`scripts/new-node.sh` resolves `common + <role>` into the `-t` flag
chain at node-creation time and hands it to `talm template`. The
resolved list is then recorded in the generated node file's own
`# talm: ... templates=[...]` modeline -- talm re-reads and reuses it
on every later `talm apply` / `talm template -I` automatically, so this
resolution only happens once per node. **Changing `patches:` only
affects newly created nodes by itself** -- an existing node file keeps
its recorded list until `../../scripts/verify.sh <cluster>` rewrites
stale modelines to match values.yaml (run it after editing `patches:`
or renaming patch files; `--check` is the CI form).

To add your own customization: drop a new file in `templates/patches/`
and add its name (no `.yaml`) to the right list in `values.yaml`. No
other file needs to change. A patch that should stay disabled by
default but be there when wanted -- see `firewall-default-block.yaml`
below -- just isn't listed in `patches:` at all; add it to a specific
cluster's `values.yaml` to turn it on there, or to a single node via
`nodes[].extraPatches` (`scripts/new-node.sh` honours that list when
building the node's template chain).

For one-off knobs that don't deserve a patch file at all, there's
`extraConfig` -- talhelper's `patches:` equivalent, see "Node
inventory" below.

**What each patch does, and its `values.yaml` inputs:**

| Patch | Role | Values it reads |
|---|---|---|
| `node-identity.yaml` | common | `nodes[]` (this node's entry), `defaultInterface`, `nodeMeta.<role>`, `advertisedSubnets` (renders HostnameConfig, LinkConfig and the KubeNodeConfig: nodeIP, labels, annotations, taints) |
| `extra-config.yaml` | common | `extraConfig.{common,controlPlane,worker}`, `nodes[].extraConfig` |
| `kubelet.yaml` | common | fragments: `registry.*` image, `kubelet.extraArgs` (the ONE KubeletConfig doc) |
| `images.yaml` | common | `registry.{harbor,project}`, `kubernetesVersion`, `etcdVersion`, `corednsVersion` (control-plane image docs only when this node's `nodes[]` entry says `controlPlane: true`) |
| `registries.yaml` | common | `registry.{harbor,project,mirrorUpstreams}`, `registryMirrors`, `registryTLS` |
| `resolvers.yaml` | common | `nameservers` |
| `cephrook.yaml` | common (or move to `worker` if OSDs never land on control-plane) | none |
| `vip.yaml` | controlPlane | `floatingIP`, `vipLink`, `vips` |
| `apiserver.yaml` | controlPlane | `registry.*`, `certSANs.{autoNodeHostnames,extra}`, `nodes[]` (the ONE KubeAPIServerConfig doc: image + certExtraSANs) |
| `oidc.yaml` | controlPlane | `oidc.*`, `customCA.{cert,certFiles,certDir}` (issuer CA via `_certs.tpl`) |
| `trusted-roots.yaml` | common | `trustedRoots.{cert,certFiles,certDir}` -> host trust store (Talos + containerd; NOT static pods) |
| `security.yaml` | common | `security.workloadIsolation` (explicit sandboxd posture -- 1.14 default only covers gen-config clusters) |
| `discovery.yaml` | common | `discovery.endpoints` (self-hosted discovery service; no-op -> discovery.talos.dev) |
| `firewall-talos-api.yaml` | common | `firewall.talosApi.allowedSubnets`, `firewall.includeNodes` + `nodes[]` |
| `firewall-kube-api.yaml` | controlPlane | `firewall.kubeApi.allowedSubnets`, `firewall.includeNodes` + `nodes[]` |
| `firewall-node-to-node.yaml` | common | `firewall.nodeToNode.*`, `firewall.includeNodes` + `nodes[]` |
| `firewall-ingress.yaml` | worker by default | `firewall.ingress.ports`, `firewall.ingress.allowedSubnets` |
| `firewall-default-block.yaml` | **not listed by default** -- opt in per cluster/role | none |

Every patch is a no-op (renders nothing) when its relevant values are
left empty, so leaving a patch listed costs nothing on a cluster that
doesn't use that feature.

## Node inventory (`values.yaml::nodes`) -- talhelper-style

Every node is declared once, in the cluster's `values.yaml`, the way
talhelper's `talconfig.yaml::nodes` does it:

```yaml
defaultInterface: eth0
nodes:
  - hostname: k8s-talos01-m1
    address: 10.0.10.11/24
    controlPlane: true
  - hostname: k8s-talos01-w1
    address: 10.0.10.21/24
    controlPlane: false
    # gateway: 10.0.10.254     # default: first host of the network (10.0.10.1)
    # interface: ens3          # default: defaultInterface
    # extraPatches: [firewall-default-block]   # templates/patches/ for this node only
    # extraConfig:             # raw config for this node only, see below
    #   - |
    #     machine:
    #       nodeLabels:
    #         rack: a1
```

`scripts/new-node.sh` appends that entry for you (and refuses
duplicate hostnames/addresses). Three things read it:

- `patches/node-identity.yaml` renders the node's static
  `HostnameConfig` + `LinkConfig` (address, derived-or-explicit
  gateway, interface). This is what used to be hand-appended to the
  node file's body; the node file is now **modeline-only**, which
  means `talm template -f <node> -I` is safe again.
- the three node-aware firewall patches admit every `nodes[].address`
  as a `/32` -- see "Firewall".
- `patches/extra-config.yaml` applies `nodes[].extraConfig` (see
  "Global / per-role / per-node free-form config" below).

**How a template knows which node it's rendering for.** talm exposes
no "current node" to the chart (the modeline isn't passed in, and
`--set` doesn't survive `template -I`). What it does expose is
`lookup`, which returns live Talos resources from the target machine
-- the same channel the base templates use to discover disks. So
`templates/_nodes.tpl::default.thisNode` fetches the node's live
addresses (`nodeaddress/default` + `addresses`) and matches them
against `nodes[].address`. Two escape hatches:

- `--set node=<hostname>` picks the entry explicitly. Needed with
  `--offline` (no lookup), and used by `scripts/new-node.sh` for the
  discovery render, since a maintenance-mode node may still be on a
  temporary DHCP address. It's a plain values key (`node: ""` in
  `values.yaml`), so it also works via `--values`.
- A live node whose addresses match nothing while `nodes[]` is
  non-empty is a **render error** (you forgot to add it, or it's on a
  temporary address) -- deliberately loud rather than silently
  rendering a node without hostname/address/firewall entries. With
  `nodes: []` the node-aware patches are all no-ops.

The regex-free part: addresses come straight from `.Values.nodes`
(`.address`, `.gateway`, ...) and from typed `lookup` resources
(`.spec.addresses`, `.spec.address`) -- no parsing of sibling files.

## Global / per-role / per-node free-form config (`extraConfig`)

talhelper's `patches:` (raw Talos config snippets, merged into every
node) has a direct equivalent here, with the same three scopes as
`patches:`:

```yaml
extraConfig:
  common:                       # every node
    - |
      machine:
        env:
          GRPC_GO_LOG_SEVERITY_LEVEL: error
    - apiVersion: v1alpha1      # inline map works too
      kind: UserVolumeConfig
      name: data
      provisioning:
        diskSelector:
          match: disk.transport == "sata"
  controlPlane: []              # control-plane nodes only
  worker: []                    # workers only
nodes:
  - hostname: k8s-talos01-w1
    extraConfig:                # this node only
      - |
        machine:
          nodeLabels:
            rack: a1
```

`patches/extra-config.yaml` (in `patches.common`) emits each snippet
as its own `---` document, in the order common -> role -> node, and
talm deep-merges them into the rendered config exactly like any other
patch (`machine:`/`cluster:` fragments merge into the v1alpha1
document; typed documents are appended). "Role" is read from this
node's `nodes[].controlPlane`, so per-role snippets need the node to
be in the inventory. Reach for a real patch file once a snippet
becomes a reusable feature; `extraConfig` is for the long tail.

## Firewall (Talos ingress firewall)

Talos' built-in firewall is two config document kinds:
[`NetworkRuleConfig`](https://docs.siderolabs.com/talos/v1.13/reference/configuration/network/ruleconfig)
(one document per port-selector + allowed-subnets rule) and
`NetworkDefaultActionConfig` (the catch-all fallback for anything no
rule matches -- `accept`, Talos' own default, or `block`). See
[Talos' ingress firewall docs](https://docs.siderolabs.com/talos/v1.13/networking/ingress-firewall)
for the full model.

Four narrow, always-safe patches are wired to `values.yaml::firewall`:

- `firewall-talos-api.yaml` -- port 50000 (apid), `firewall.talosApi.allowedSubnets` + the nodes
- `firewall-kube-api.yaml` -- port 6443 (kube-apiserver), `firewall.kubeApi.allowedSubnets` + the nodes
- `firewall-node-to-node.yaml` -- `firewall.nodeToNode.{tcpPorts,udpPorts}` (etcd, kubelet, trustd, CNI overlay, ...), the nodes + `firewall.nodeToNode.extraSubnets`
- `firewall-ingress.yaml` -- `firewall.ingress.ports` (default `[80, 443]`), `firewall.ingress.allowedSubnets`

Each is a no-op when it ends up with no subnets at all, and each
**only** scopes the port(s) it selects -- everything else on the node
(NodePort services, anything not listed, ...) is untouched and stays
reachable under Talos' default-accept posture.

### Fleet-wide subnets/ports (`values-fleet.yaml`)

Data every cluster should get automatically -- your admin subnet(s),
the standard intra-cluster port set (etcd 2379-2380, cilium-health
4240, kubelet 10250, apid/trustd 50000-50001, VXLAN 8472, WireGuard
51820-51821) -- lives in `values-fleet.yaml`, next to this preset's
values.yaml. Unlike values.yaml (copied once, then cluster-owned),
it is **preset-owned and auto-overwritten on every sync**, and loaded
into each cluster via `Chart.yaml templateOptions.valueFiles`. The
firewall patches render the UNION of `fleet.firewall.*` and the
cluster's own `firewall.*` lists, so:

- change the fleet admin subnet once -> next `sync-preset.sh --all`
  + re-apply carries it to every cluster;
- a cluster's `firewall.nodeToNode.tcpPorts` lists only its EXTRAS
  (a Rook OSD range, NodePorts, ...), never the standard set.

### "The nodes" come from `values.yaml::nodes` -- no second list to maintain

The first three rules above need every cluster node's address (nodes
dial each other's apid, every worker dials kube-apiserver, etcd/kubelet
/CNI traffic flows between all of them). `templates/_nodes.tpl::
default.nodeSubnets` turns every `nodes[].address` into a `/32`
(`/128` for IPv6) `ingress.subnet` entry. Since `scripts/new-node.sh`
adds the inventory entry, adding a node is exactly the existing flow:

1. `scripts/new-node.sh talos01 w 2 10.0.10.22/24` -- adds the
   `nodes[]` entry, renders `nodes/k8s-talos01-w2.yaml`.
2. `talm apply` (or `--dry-run` / `scripts/check-drift.sh`) the
   **existing** nodes: every one of them re-renders from `values.yaml`
   and now lists `10.0.10.22/32` in its talos-api / kube-api /
   node-to-node rules. Removing the entry drops it the same way.

Consequences worth knowing:

- Every node's rendered firewall depends on the whole `nodes/`
  directory, so `check-drift.sh` will (correctly) report every node as
  changed after a node is added or removed -- that's the re-apply you
  need to do.
- The new node itself renders its own address too (harmless), and it
  renders from the same `nodes/` dir, so it already admits all its
  peers on first apply.
- `firewall.includeNodes: false` turns the discovery off everywhere and
  the three rules fall back to their `allowedSubnets`/`extraSubnets`
  only (put the node subnet in there yourself, as before).
- `allowedSubnets` is now only for *non-node* sources: the admin subnet
  for apid, wherever `kubectl` runs for 6443.
- A machine that is deliberately not in `nodes[]` gets no entry -- add
  its address to `firewall.nodeToNode.extraSubnets` / the
  `allowedSubnets` lists.

`firewall-node-to-node.yaml` changes nothing under Talos' default
accept (those ports were already open); it's there so that the
`firewall-default-block.yaml` opt-in below has something to stand on.
Its default port list covers Talos (50000/50001), kubelet (10250),
etcd (2379-2380) and Cilium/Flannel-style overlays (VXLAN 8472/udp,
WireGuard 51820-51821/udp, health 4240) -- prune/extend it to what you
actually run (Rook/Ceph OSD ports, NodePorts, ...) before relying on
it.

`firewall-default-block.yaml` flips the default-accept fallback to
`block` -- deliberately **not** in any `patches:` list by default. Read
its own header comment before adding it anywhere: turning it on
without `firewall.nodeToNode` covering *every* port your cluster
actually needs between nodes (and `allowedSubnets` covering your admin
access) will break the cluster or lock you out. Test on one node with
`--dry-run` first.

## Images and registry mirrors (one flat Harbor project)

All upstream images are mirrored **flat** into a single Harbor project:
`<registry.harbor>/<registry.project>/<image>` (e.g.
`harbor.mylan/mirror/kube-scheduler`). Two patches use that:

- `images.yaml` pins the images Talos would otherwise pull by upstream
  name: kubelet on every node, and apiServer/controllerManager/
  scheduler (+ etcd when `etcdVersion` is set) on control-plane nodes.
  The role comes from this node's `nodes[]` entry, so with an empty
  inventory only the kubelet pin renders.
- `registries.yaml` (only when `registry.mirrorUpstreams: true` --
  default false) points the five standard upstream hosts
  (`docker.io`, `registry.k8s.io`, `ghcr.io`, `quay.io`, `gcr.io`) at
  the same project as `RegistryMirrorConfig` mirrors. NOTE this is
  node-level CRI config: it redirects EVERY pull of those hosts,
  workload images included -- with it off, only the explicitly pinned
  system images come from Harbor and everything else goes upstream.
  Rendered with
  `overridePath: true` -- the endpoint URL already carries
  `/v2/<project>`, and without the flag Talos appends its own
  `/v2/<image-path>` after it and Harbor 404s (see
  [Talos' RegistryMirrorConfig reference](https://docs.siderolabs.com/talos/v1.13/reference/configuration/cri/registrymirrorconfig)).
  That flag is also why these documents are rendered here directly
  instead of through the vendored library helper (which has no
  `overridePath` field). Note the flat layout means image paths lose
  their upstream prefix in the mirror: `quay.io/foo/bar` is looked up
  as `<harbor>/v2/<project>/foo/bar` -- your mirror sync must flatten
  accordingly.

Anything you declare yourself under `registryMirrors`/`registryTLS` is
rendered by the unmodified vendored library, and a host you declare
wins over the loop above (no duplicate documents). Blank
`registry.harbor` disables both patches.

The Talos **installer** image comes from the self-hosted image factory
instead: `imageFactory.registry` (`talos-image-builder.mylan`) +
`imageFactory.schematicId` compose `machine.install.image` in the base
templates; `image:` is a plain override and blank falls back to Talos'
default installer.

## Rendering for Omni instead of talm

`../../scripts/render-omni.sh <cluster>` renders the same values/
patches into `clusters/<cluster>/omni/` as static Omni config-patch
files + a cluster template (usage in the root README cheat sheet).
Patch scopes map 1:1: `patches.common` -> Cluster, `controlPlane`/
`worker` -> ControlPlane/Workers, `nodes[]` (+ `extraConfig`,
`extraPatches`) -> Machine docs. Base templates and secrets are not
exported -- Omni owns machine bootstrap and PKI.

## Do preset changes reach existing clusters automatically?

No. `scripts/new-cluster.sh` **copies** `templates/` and `values.yaml`
into `clusters/<name>/` once, at creation time. Editing this preset
only changes what the *next* `new-cluster.sh` run produces.

To propagate a change to clusters that already exist (the full
workflow, in order -- the per-cluster copy exists precisely so you can
stage this):

1. edit this preset (never a cluster's `templates/` copy)
2. `../../scripts/test.sh` -- offline suite must pass (tests/cases.tsv)
3. `../../scripts/sync-preset.sh <one-cluster>` -- canary first
4. `../../scripts/verify.sh <one-cluster>` -- modelines + render check
5. `talm apply -f clusters/<c>/nodes/<node>.yaml --dry-run`, then apply
6. `../../scripts/sync-preset.sh --all`, repeat 4-5 per cluster

What sync does per cluster:

- `templates/` (including `templates/patches/`) is fully overwritten
  from this directory -- but only after a hand-edit check: a cluster
  copy that drifted from its `.preset-templates.sha256` baseline makes
  the sync REFUSE with a diff (`--force` discards). Clusters whose
  `templates/` is a symlink to this preset (`scripts/link-preset.sh`)
  are skipped -- they are always current.
- `values.yaml` is **never** auto-overwritten (it holds real
  cluster-specific data) -- the script prints a diff so you can pull in
  new/changed keys, including a new entry in `patches:`, by hand.

Either way: `sync-preset.sh` changes what the templates *would* render
next time; it doesn't touch node files or apply anything. Step 4's
`verify.sh` is what carries a changed `patches:` list into the node
files (it rewrites stale modelines), and step 5's dry-run is your last
look before anything reaches a machine.

## Certificates: three sources, two destinations

Every cert-taking value (`customCA`, `trustedRoots`) accepts any mix of:

```yaml
customCA:
  cert: |            # inline PEM (secrets -> values-secret.yaml)
    -----BEGIN...
  certFiles:         # files in the cluster project (clusters/<name>/...)
    - certs/sso-ca.pem
  certDir: certs/roots   # every *.pem / *.crt under it, sorted by name
```

`templates/_certs.tpl` concatenates them (missing file = loud render
error). Destinations differ by consumer -- this is why one cert can
legitimately appear twice:

- `customCA` -> `patches/oidc.yaml` -> inline `certificateAuthority`
  in `KubeAuthenticationConfig` (kube-apiserver's OIDC validation --
  static pods don't see the host trust store).
- `trustedRoots` -> `patches/trusted-roots.yaml` -> `TrustedRootsConfig`
  (host `/etc/ssl/certs/ca-certificates.crt`: Talos services and
  containerd registry pulls; per-endpoint `registryTLS` overrides it).

## Singleton kinds: fragments + one emitter

talm concatenates same-kind typed documents instead of merging them,
and Talos rejects duplicate kinds, so kinds fed by several concerns
(KubeletConfig: image + extraArgs; KubeAPIServerConfig: image + SANs)
must be emitted exactly once. Instead of cramming those concerns into
one patch file, they live as named FRAGMENTS in
`templates/_singletons.tpl` (each returns a YAML fragment or nothing),
and a small emitter patch (`kubelet.yaml`, `apiserver.yaml`) deep-
merges them via `default.merged` (deepCopy + mustMergeOverwrite) and
prints the document only when non-empty. Adding kubelet knobs later =
add a fragment + one line in the emitter's list; file-level concerns
stay separate.

Merge rules (later fragment in the list wins): maps merge key-by-key;
the SAME scalar key is overwritten silently, no error; lists are
replaced whole, never appended. So keep every key owned by exactly one
fragment, and order the list least-specific first. Output key order is
alphabetical (`toYaml` sorts maps); Talos does not care about key
order, only the diff reader does.

## kube-apiserver cert SANs

`patches/apiserver.yaml` renders the single `KubeAPIServerConfig`
document (talm concatenates same-kind typed docs instead of merging,
so image + SANs must share one file): `certExtraSANs` = every
control-plane `nodes[].hostname` (when `certSANs.autoNodeHostnames`,
default) + `certSANs.extra` -- so `kubectl --server
https://k8s-<cluster>-m1:6443` just works, and extra names (a DNS
alias, a tunnel IP) are one values line.

## Template style

Control flow inside templates is indented two spaces per nesting level
-- every `{{- if }}` / `{{- range }}` / `{{- with }}` body, including
one-line `{{- fail ... }}` guards -- so the body of a condition is
visible at a glance. `-}}` / leading-`{{-` trimming keeps the
indentation out of the rendered YAML. Lines that EMIT yaml are the
exception: they stay at their real output column (their indentation is
the output's), which is why an `image:` line can sit left of the
`{{- if }}` that guards it.

## Testing a change to this preset

Scaffold a throwaway project and render with `--offline` (disables
`lookup` calls) plus the values `required` guards need:

```bash
talm init -p generic -N smoketest --root /tmp/smoketest
cp -r templates/* /tmp/smoketest/templates/
cp values.yaml /tmp/smoketest/values.yaml
cd /tmp/smoketest
talm template \
  -t templates/controlplane.yaml \
  -t templates/patches/node-identity.yaml \
  -t templates/patches/firewall-talos-api.yaml \
  --offline --with-secrets secrets.yaml \
  --set-string endpoint=https://10.0.0.1:6443 \
  --set-string 'advertisedSubnets[0]=10.0.0.0/24' \
  --set-string 'nodes[0].hostname=m1' --set-string 'nodes[0].address=10.0.0.11/24' \
  --set-string node=m1
```

(`--offline` disables `lookup`, so `--set node=<hostname>` is how the
node-aware patches find their entry there.)

Any subset of `-t` flags renders and merges independently -- you don't
need the full chain to check one patch in isolation.
