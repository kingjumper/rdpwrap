#!/usr/bin/env python3
"""Build the INI from a pinned baseline and reviewed, explicit overlays.

Only configuration files are read/written. This tool never touches a service.
Input comments/order are preserved; internal line endings are normalized to LF.
The published INI uses UTF-8 without BOM and CRLF for legacy wrapper compatibility.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
VERSION = re.compile(r"^(\d+\.\d+\.\d+\.\d+)(-SLInit)?$", re.I)
GLOBAL_SECTIONS = {"main", "slpolicy", "patchcodes", "slinit"}


class IniError(ValueError):
    """Invalid or conflicting configuration; never silently resolve it."""


def normalize(text: str) -> str:
    return text.removeprefix("\ufeff").replace("\r\n", "\n").replace("\r", "\n")


def digest(text: str) -> str:
    return hashlib.sha256(normalize(text).encode("utf-8")).hexdigest()


def read(path: Path) -> str:
    return normalize(path.read_text(encoding="utf-8-sig"))


def parse(text: str, label: str = "INI") -> dict:
    """Case-insensitive names, exact values, strict duplicates in each input."""
    lines = normalize(text).splitlines(keepends=True)
    sections: dict = {}
    current = None
    for index, line in enumerate(lines):
        stripped = line.strip()
        if not stripped or stripped.startswith((";", "#")):
            continue
        header = re.fullmatch(r"\[([^\]]+)\]", stripped)
        if header:
            name = header.group(1)
            key = name.casefold()
            if key in sections:
                raise IniError(f"{label}:{index + 1}: duplicate section [{name}]")
            if key not in GLOBAL_SECTIONS and not VERSION.fullmatch(name):
                raise IniError(f"{label}:{index + 1}: unknown section [{name}]")
            if current is not None:
                current["end"] = index
            current = {"name": name, "start": index, "end": len(lines), "values": {}, "raw": {}}
            sections[key] = current
            continue
        if current is None or "=" not in stripped:
            raise IniError(f"{label}:{index + 1}: expected a section or key=value")
        name, value = (item.strip() for item in stripped.split("=", 1))
        key = name.casefold()
        if not name or not value:
            raise IniError(f"{label}:{index + 1}: empty key/value")
        if key in current["values"]:
            raise IniError(f"{label}:{index + 1}: duplicate key {name} in [{current['name']}]")
        current["values"][key] = value
        current["raw"][key] = line if line.endswith("\n") else line + "\n"
    return {"text": normalize(text), "lines": lines, "sections": sections}


def validate(document: dict, label: str = "INI") -> None:
    sections = document["sections"]
    codes = sections.get("patchcodes", {}).get("values", {})
    for name, value in codes.items():
        if not re.fullmatch(r"(?:[0-9a-fA-F]{2})+", value):
            raise IniError(f"{label}: PatchCodes.{name} must contain complete hexadecimal bytes")
    for section in sections.values():
        if not VERSION.fullmatch(section["name"]):
            continue
        for name, value in section["values"].items():
            # Architecture is enforced for every overlay key in validate_metadata.
            # Keep unrelated upstream keys unchanged, including historical typos.
            if re.search(r"code\.(x86|x64)$", name) and value.casefold() not in codes:
                raise IniError(f"{label}: [{section['name']}] {name} references missing PatchCodes.{value}")


def validate_metadata(metadata: dict, patch: dict, label: str) -> None:
    version = metadata.get("version", "")
    architecture = metadata.get("architecture")
    if not re.fullmatch(r"\d+\.\d+\.\d+\.\d+", version) or architecture not in ("x86", "x64"):
        raise IniError(f"{label}: metadata requires a four-part DLL version and x86/x64 architecture")
    if metadata.get("status") not in ("candidate", "tested") or not isinstance(metadata.get("tested"), bool):
        raise IniError(f"{label}: metadata requires status=candidate/tested and boolean tested")
    if (metadata["status"] == "tested") != metadata["tested"]:
        raise IniError(f"{label}: tested flag and status disagree")
    if not isinstance(metadata.get("source"), str) or not metadata["source"].startswith("https://"):
        raise IniError(f"{label}: metadata requires an HTTPS source URL")
    allowed = {"patchcodes", version.casefold(), (version + "-SLInit").casefold()}
    if version.casefold() not in patch["sections"]:
        raise IniError(f"{label}: missing main [{version}] section")
    for key, section in patch["sections"].items():
        if key not in allowed:
            raise IniError(f"{label}: patch may only affect its declared version and PatchCodes")
        if key != "patchcodes":
            for name, value in section["values"].items():
                if not name.endswith("." + architecture):
                    raise IniError(f"{label}: {name} does not match declared {architecture}")
                stem = name.rsplit(".", 1)[0]
                if stem.endswith("offset") or key.endswith("-slinit"):
                    if not re.fullmatch(r"[0-9a-fA-F]+", value):
                        raise IniError(f"{label}: {name} must be a hexadecimal address")
                if stem.endswith(("patch", "hook")) and value not in ("0", "1"):
                    raise IniError(f"{label}: {name} must be 0 or 1")
    main = patch["sections"][version.casefold()]["values"]
    for feature in ("localonly", "singleuser", "defpolicy"):
        if main.get(feature + "patch." + architecture) == "1":
            for field in ("offset", "code"):
                if feature + field + "." + architecture not in main:
                    raise IniError(f"{label}: enabled {feature} patch requires {field}")
    if main.get("slinithook." + architecture) == "1":
        for field in ("slinitoffset", "slinitfunc"):
            if field + "." + architecture not in main:
                raise IniError(f"{label}: SLInitHook=1 requires {field}")
        if (version + "-SLInit").casefold() not in patch["sections"]:
            raise IniError(f"{label}: SLInitHook=1 requires the matching -SLInit section")


def merge(base_text: str, patch_text: str, metadata: dict, label: str = "patch") -> str:
    base = parse(base_text, "baseline")
    patch = parse(patch_text, label)
    validate(base, "baseline")
    validate_metadata(metadata, patch, label)
    new_sections = []
    insertions: dict[int, list[str]] = {}
    for key, section in patch["sections"].items():
        existing = base["sections"].get(key)
        if key == "patchcodes":
            if existing is None:
                new_sections.append(section)
                continue
            for code, value in section["values"].items():
                if code not in existing["values"]:
                    insertions.setdefault(existing["end"], []).append(section["raw"][code])
                elif existing["values"][code] != value:
                    raise IniError(f"{label}: conflicting PatchCodes.{code}; manual review required")
        elif existing is None:
            new_sections.append(section)
        else:
            same_arch = {name: value for name, value in existing["values"].items()
                         if name.endswith("." + metadata["architecture"])}
            if same_arch and same_arch != section["values"]:
                raise IniError(f"{label}: conflicting [{section['name']}] {metadata['architecture']}; manual review required")
            if not same_arch:
                insertions.setdefault(existing["end"], []).extend(section["raw"].values())
    output = base["text"]
    if insertions:
        lines = base["lines"].copy()
        for index, added in sorted(insertions.items(), reverse=True):
            lines[index:index] = ["\n", *added, "\n"]
        output = "".join(lines)
    if new_sections:
        first_header = min(section["start"] for section in patch["sections"].values())
        preamble = "".join(patch["lines"][:first_header])
        blocks = ["".join(patch["lines"][section["start"]:section["end"]]).strip("\n") for section in new_sections]
        output = output.rstrip("\n") + "\n\n" + preamble + "\n\n".join(blocks) + "\n\n"
    validate(parse(output, "merged INI"), "merged INI")
    return output


def build(root: Path = ROOT, baseline: str | None = None) -> str:
    if baseline is None:
        provenance = json.loads((root / "upstream.json").read_text(encoding="utf-8"))
        baseline = read(root / "upstream" / "rdpwrap.ini")
        if digest(baseline) != provenance.get("sha256_lf"):
            raise IniError("Pinned baseline hash differs from upstream.json; review provenance before adoption")
    validate(parse(baseline, "upstream/rdpwrap.ini"), "upstream/rdpwrap.ini")
    result = baseline
    for patch_path in sorted((root / "patches").glob("*.ini")):
        metadata = json.loads(patch_path.with_suffix(".json").read_text(encoding="utf-8"))
        result = merge(result, read(patch_path), metadata, patch_path.name)
    return result


def atomic_write(path: Path, text: str, *, newline: str = "\n") -> None:
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(text, encoding="utf-8", newline=newline)
    temporary.replace(path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="validate without writing; fail if root INI is stale")
    args = parser.parse_args()
    try:
        output = build()
        destination = ROOT / "rdpwrap.ini"
        if args.check:
            if destination.read_bytes() != output.replace("\n", "\r\n").encode("utf-8"):
                raise IniError("rdpwrap.ini differs from generated CRLF/UTF-8 output; run python tools/build_ini.py")
            print("OK: generated INI, patch metadata, references, and pinned baseline match")
        else:
            atomic_write(destination, output, newline="\r\n")
            print("Built rdpwrap.ini; candidate offsets still require a real RDP login/multisession test")
    except (IniError, OSError, ValueError, KeyError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
