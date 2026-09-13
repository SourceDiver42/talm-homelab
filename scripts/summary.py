#!/usr/bin/env python3
"""One-screen summary of a cluster's effective config: nodes, subnets,
firewall exposure, image provenance, SANs. Reads values.yaml (+
Chart.yaml) only -- no talm, no network.

Usage: scripts/summary.py <cluster>
"""
import re
import sys
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parent.parent


def sect(title: str) -> None:
    print(f"\n\033[1m{title}\033[0m")


def row(name: str, ref: str, how: str = "") -> None:
    print(f"  {name:<22} {ref:<58} {how}".rstrip())


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <cluster>", file=sys.stderr)
        return 1
    cluster = sys.argv[1]
    d = REPO_ROOT / "clusters" / cluster
    if not (d / "values.yaml").is_file():
        print(f"error: {d}/values.yaml not found", file=sys.stderr)
        return 1

    v = yaml.safe_load((d / "values.yaml").read_text())
    chart = (d / "Chart.yaml").read_text()
    talos = re.search(r'^\s*talosVersion:\s*"?([^"\n]+)"?', chart, re.M).group(1)
    k8s = v.get("kubernetesVersion")
    nodes = v.get("nodes") or []

    print(f"cluster: {v.get('clusterName') or cluster}   talos {talos}   k8s {k8s}")
    print(f"endpoint: {v.get('endpoint')}   VIP: {v.get('floatingIP') or '-'} on {v.get('vipLink') or '-'}")

    # ---------------------------------------------------------- nodes
    sect(f"nodes ({len(nodes)})")
    for n in nodes:
        extras = []
        if n.get("interface"):
            extras.append(f"if={n['interface']}")
        if n.get("gateway"):
            extras.append(f"gw={n['gateway']}")
        if n.get("extraPatches"):
            extras.append(f"patches+={','.join(n['extraPatches'])}")
        if n.get("extraConfig"):
            extras.append(f"extraConfig x{len(n['extraConfig'])}")
        role = "cp" if n.get("controlPlane") else "wk"
        print(f"  {role}  {n['hostname']:<24} {n['address']:<18} {' '.join(extras)}".rstrip())

    # -------------------------------------------------------- subnets
    sect("subnets")
    print(f"  nodes/etcd/kubelet : {v.get('advertisedSubnets')}")
    print(f"  pods               : {v.get('podSubnets')}")
    print(f"  services           : {v.get('serviceSubnets')}")
    print(f"  nameservers        : {v.get('nameservers')}")
    if v.get("externalVIPs"):
        print(f"  external VIPs      : {v['externalVIPs']} (excluded from nodeIP/etcd)")

    # ------------------------------------------------------- firewall
    fleet_path = d / "values-fleet.yaml"
    fleet = (yaml.safe_load(fleet_path.read_text()) or {}).get("fleet", {}) if fleet_path.is_file() else {}
    ffw = fleet.get("firewall") or {}
    fw = v.get("firewall") or {}
    node_ips = [f"{str(n['address']).split('/')[0]}/32" for n in nodes]
    include_nodes = fw.get("includeNodes")

    sect("firewall (who may reach what)")

    def rule(name, ports, subs, nodes_too):
        allowed = list(subs or []) + (node_ips if (nodes_too and include_nodes) else [])
        print(f"  {name:<22} {ports:<22} <- {allowed if allowed else 'UNRESTRICTED (rule not rendered)'}")

    def merged(section, key):
        return list(((ffw.get(section) or {}).get(key)) or []) + list(((fw.get(section) or {}).get(key)) or [])

    n2n_tcp = merged("nodeToNode", "tcpPorts")
    n2n_udp = merged("nodeToNode", "udpPorts")
    ing = fw.get("ingress") or {}
    rule("talos-api (apid)", "50000/tcp", merged("talosApi", "allowedSubnets"), True)
    rule("kube-api", "6443/tcp", merged("kubeApi", "allowedSubnets"), True)
    rule("node-to-node", f"tcp{n2n_tcp} udp{n2n_udp}", merged("nodeToNode", "extraSubnets"), True)
    rule("ingress", f"{ing.get('ports')}/tcp", merged("ingress", "allowedSubnets"), False)
    if ffw:
        print("  (fleet + cluster union -- fleet part from values-fleet.yaml)")
    if "firewall-default-block" in str(v.get("patches")):
        print("  default action     : BLOCK (firewall-default-block enabled)")
    else:
        print("  default action     : accept (firewall-default-block not in patches)")

    # --------------------------------------------------------- images
    reg = v.get("registry") or {}
    imf = v.get("imageFactory") or {}
    mirror = f"{reg['harbor']}/{reg.get('project')}" if reg.get("harbor") else None
    registry_mirrors = v.get("registryMirrors") or {}

    def mirror_for(host: str) -> str:
        """Effective pull endpoint for an upstream host -- an explicit
        registryMirrors entry wins over the Harbor loop (same
        precedence as patches/registries.yaml)."""
        ent = registry_mirrors.get(host)
        if ent:
            eps = ent.get("endpoints") if isinstance(ent, dict) else None
            if eps:
                url = eps[0].get("url") if isinstance(eps[0], dict) else eps[0]
                return f"via {url} (registryMirrors)"
            return "via registryMirrors entry"
        if mirror and reg.get("mirrorUpstreams"):
            return f"via https://{reg['harbor']}/v2/{reg.get('project')}/"
        return "direct from upstream"

    sect("images (what each node pulls, and from where)")
    if imf.get("schematicId"):
        row("installer (machined)", f"{imf['registry']}/metal-installer/{imf['schematicId'][:10]}..:{talos}", "image factory")
    elif v.get("image"):
        row("installer (machined)", v["image"], "explicit override")
    else:
        row("installer (machined)", f"ghcr.io/siderolabs/installer:{talos}", f"Talos default, {mirror_for('ghcr.io')}")

    if mirror or registry_mirrors:
        if mirror:
            row("kubelet", f"{mirror}/kubelet:{k8s}", "pinned")
            row("kube-apiserver", f"{mirror}/kube-apiserver:{k8s}", "pinned")
            row("kube-controller-mgr", f"{mirror}/kube-controller-manager:{k8s}", "pinned")
            row("kube-scheduler", f"{mirror}/kube-scheduler:{k8s}", "pinned")
        else:
            row("kubelet", f"<upstream>/kubelet:{k8s}", mirror_for("registry.k8s.io"))
        if mirror and v.get("etcdVersion"):
            row("etcd", f"{mirror}/etcd:{v['etcdVersion']}", "pinned")
        else:
            row("etcd", "registry.k8s.io/etcd:<talos-default>", f"Talos default, {mirror_for('registry.k8s.io')}")
        if mirror:
            row("kube-proxy", f"{mirror}/kube-proxy:{k8s}", "pinned")
            if v.get("corednsVersion"):
                row("coredns", f"{mirror}/coredns:{v['corednsVersion']}", "pinned")
            else:
                row("coredns", "registry.k8s.io/coredns/coredns:<talos-default>", f"Talos default, {mirror_for('registry.k8s.io')}")
        row("pause (sandbox)", "registry.k8s.io/pause:<talos-default>",
            f"Talos default, {mirror_for('registry.k8s.io')} (not pinnable per config)")
    else:
        print("  no mirror -- every image from its upstream (registry.k8s.io, ghcr.io, ...)")

    if mirror and reg.get("mirrorUpstreams"):
        print(f"  registry mirror     : https://{reg['harbor']}/v2/{reg.get('project')}/ (flat, overridePath, 5 upstream hosts -- ALL pulls incl. workloads)")
    elif mirror:
        print("  registry mirror     : off (mirrorUpstreams: false) -- only pinned system images via Harbor")
    else:
        print("  registry mirror     : none")
    print(f"  image factory       : {imf.get('registry') or 'factory.talos.dev (default)'}"
          f"   CA: {imf.get('caFile') or 'system trust'}")

    # ----------------------------------------------- cluster services
    sect("cluster services")
    disc = (v.get("discovery") or {}).get("endpoints")
    print(f"  discovery service   : {', '.join(disc) if disc else 'discovery.talos.dev (Talos default)'}")
    if (v.get("security") or {}).get("workloadIsolation"):
        print("  workload isolation  : on (SecurityProfileConfig)")
    else:
        print("  workload isolation  : OFF -- legacy, non-sandboxed")

    # ----------------------------------------------------------- SANs
    sect("kube-apiserver cert SANs (effective)")
    ep_host = re.sub(r'^https?://|:\d+/?$', '', str(v.get("endpoint") or ""))
    managed = sorted({ep_host, str(v.get("floatingIP") or "")} - {""})
    cs = v.get("certSANs") or {}
    extra = []
    if cs.get("autoNodeHostnames", True):
        extra += [n["hostname"] for n in nodes if n.get("controlPlane")]
    extra += [str(x) for x in cs.get("extra") or []]
    print(f"  Talos-managed + endpoint/VIP : {managed}")
    print(f"  certExtraSANs (rendered)     : {extra or '-'}")

    # ----------------------------------------------------------- auth
    oidc = v.get("oidc") or {}
    if oidc.get("issuerUrl"):
        ca = v.get("customCA") or {}
        ca_src = "inline" if ca.get("cert") else ("files" if ca.get("certFiles") else ("dir" if ca.get("certDir") else "system"))
        sect("auth")
        print(f"  OIDC issuer: {oidc['issuerUrl']} (client {oidc.get('clientId')}, "
              f"user={oidc.get('usernameClaim')}, groups={oidc.get('groupsClaim')}, CA {ca_src})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
