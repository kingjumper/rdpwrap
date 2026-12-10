#!/usr/bin/env python3
"""Bind exact DLL versions/architectures to one reproducible INI by SHA-256."""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import sys

from build_ini import ROOT, VERSION, IniError, atomic_write, build, parse, read


def make_catalog(root: Path = ROOT) -> dict:
    generated = build(root)
    path = root / "rdpwrap.ini"
    if read(path) != generated:
        raise IniError("Generate rdpwrap.ini before building the catalog")
    provenance = json.loads((root / "upstream.json").read_text(encoding="utf-8"))
    metadata = {}
    for patch in (root / "patches").glob("*.json"):
        item = json.loads(patch.read_text(encoding="utf-8"))
        metadata[(item["version"], item["architecture"])] = item
    entries = []
    for section in parse(generated)["sections"].values():
        match = VERSION.fullmatch(section["name"])
        if not match or match.group(2):
            continue
        version = match.group(1)
        for architecture in ("x86", "x64"):
            if not any(key.endswith("." + architecture) for key in section["values"]):
                continue
            own = metadata.get((version, architecture))
            entries.append({
                "version": version,
                "architecture": architecture,
                "status": own["status"] if own else "upstream-unverified",
                "tested": own["tested"] if own else False,
                "source": own["source"] if own else provenance["source"],
            })
    entries.sort(key=lambda item: (tuple(map(int, item["version"].split("."))), item["architecture"]))
    return {
        "schema_version": 1,
        "ini_file": "rdpwrap.ini",
        "ini_sha256": hashlib.sha256(path.read_bytes()).hexdigest().upper(),
        "entries": entries,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        data = json.dumps(make_catalog(), indent=2, ensure_ascii=True) + "\n"
        output = ROOT / "catalog.json"
        if args.check:
            if not output.exists() or read(output) != data:
                raise IniError("catalog.json is stale; run python tools/build_catalog.py")
            print("OK: exact-version catalog and INI hash match")
        else:
            atomic_write(output, data)
            print("Built catalog.json; upstream entries remain unverified unless a real test is recorded")
    except (OSError, ValueError, KeyError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
