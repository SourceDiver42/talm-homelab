#!/usr/bin/env python3
"""Ensure the cluster's Image Factory schematic exists and its ID is
recorded in values.yaml::imageFactory.schematicId.

Builds the schematic YAML from values.yaml::imageFactory.schematic
(systemExtensions, extraKernelArgs -- ONE shared schematic per
cluster; per-node data like addresses does NOT belong in the image, it
comes from the ip= boot argument + node-identity's LinkConfig), POSTs
it to https://<imageFactory.registry>/schematics (the factory HTTP
API) and writes the returned content-addressed ID back into
values.yaml. Same content -> same ID, so re-running is a no-op.

Self-hosted factory with a private CA: imageFactory.caFile (path
relative to the cluster dir) is trusted for the POST. (Pulling the
installer IMAGE later is containerd's job on the node -- give it the
same CA via trustedRoots.*.) Optional auth: FACTORY_TOKEN env ->
Authorization: Bearer.

Usage: scripts/schematic.py <cluster> [--dry-run]
"""
import json
import os
import re
import ssl
import sys
import urllib.error
import urllib.request
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parent.parent


def build_schematic(values: dict) -> str:
    sc = (values.get("imageFactory") or {}).get("schematic") or {}
    custom = {}
    if sc.get("extraKernelArgs"):
        custom["extraKernelArgs"] = list(sc["extraKernelArgs"])
    if sc.get("systemExtensions"):
        custom["systemExtensions"] = {"officialExtensions": list(sc["systemExtensions"])}
    return yaml.safe_dump({"customization": custom}, sort_keys=True).strip()


def post_schematic(registry: str, body: str, cafile: Path | None) -> str:
    ctx = ssl.create_default_context(cafile=str(cafile) if cafile else None)
    req = urllib.request.Request(
        f"https://{registry}/schematics",
        data=body.encode(),
        method="POST",
        headers={"Content-Type": "application/yaml"},
    )
    if os.environ.get("FACTORY_TOKEN"):
        req.add_header("Authorization", f"Bearer {os.environ['FACTORY_TOKEN']}")
    with urllib.request.urlopen(req, context=ctx, timeout=30) as resp:
        return json.load(resp)["id"]


def record_id(values_path: Path, schematic_id: str) -> bool:
    """Write the ID into values.yaml (text edit -- comments survive).
    Returns True if the file changed."""
    s = values_path.read_text()
    new, n = re.subn(r'(?m)^(\s*schematicId:\s*).*$', rf'\g<1>"{schematic_id}"', s, count=1)
    if not n:
        sys.exit("error: no schematicId: line in values.yaml (imageFactory block missing?)")
    if new == s:
        return False
    values_path.write_text(new)
    return True


def main() -> int:
    if len(sys.argv) < 2:
        print(f"usage: {sys.argv[0]} <cluster> [--dry-run]", file=sys.stderr)
        return 1
    cluster, dry = sys.argv[1], "--dry-run" in sys.argv[2:]
    cluster_dir = REPO_ROOT / "clusters" / cluster
    values_path = cluster_dir / "values.yaml"
    if not values_path.is_file():
        print(f"error: {values_path} not found", file=sys.stderr)
        return 1

    v = yaml.safe_load(values_path.read_text())
    factory = v.get("imageFactory") or {}
    registry = factory.get("registry")
    if not registry:
        print("error: values.yaml::imageFactory.registry is empty", file=sys.stderr)
        return 1
    cafile = (cluster_dir / factory["caFile"]) if factory.get("caFile") else None
    if cafile and not cafile.is_file():
        print(f"error: imageFactory.caFile {cafile} not found", file=sys.stderr)
        return 1

    body = build_schematic(v)
    print(f"==> schematic for {cluster} (factory: {registry}):")
    print("\n".join(f"    {line}" for line in body.splitlines()))

    if dry:
        print("==> --dry-run: not POSTing.")
        return 0

    try:
        schematic_id = post_schematic(registry, body, cafile)
    except (urllib.error.URLError, OSError, json.JSONDecodeError, KeyError) as e:
        print(f"error: POST https://{registry}/schematics failed: {e}", file=sys.stderr)
        return 1
    if not schematic_id:
        print("error: factory returned no schematic id", file=sys.stderr)
        return 1
    print(f"==> schematic id: {schematic_id}")

    if record_id(values_path, schematic_id):
        print("==> values.yaml::imageFactory.schematicId updated -- re-apply nodes (installer image changed).")
    else:
        print("==> schematicId unchanged.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
