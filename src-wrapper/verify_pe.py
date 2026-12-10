#!/usr/bin/env python3
"""Inspect the wrapper PE without loading it or invoking service entry points."""
import argparse
import hashlib
import json
from pathlib import Path
import struct


def inspect(path: Path, architecture: str) -> dict:
    data = path.read_bytes()

    def unpack(fmt, offset):
        return struct.unpack_from(fmt, data, offset)

    if data[:2] != b"MZ":
        raise ValueError("Not a PE file")
    pe = unpack("<I", 0x3C)[0]
    if data[pe:pe + 4] != b"PE\0\0":
        raise ValueError("Invalid PE signature")
    machine, section_count, timestamp = unpack("<HHI", pe + 4)
    optional_size, characteristics = unpack("<HH", pe + 20)
    expected = {"x86": 0x14C, "x64": 0x8664}[architecture]
    if machine != expected or not characteristics & 0x2000:
        raise ValueError(f"Expected {architecture} DLL; machine={machine:04X}, characteristics={characteristics:04X}")
    optional = pe + 24
    magic = unpack("<H", optional)[0]
    if magic != {"x86": 0x10B, "x64": 0x20B}[architecture]:
        raise ValueError("Unexpected optional-header architecture")
    directory = optional + (96 if magic == 0x10B else 112)
    section_table = optional + optional_size
    sections = []
    for index in range(section_count):
        virtual_size, rva, raw_size, raw_offset = unpack("<IIII", section_table + index * 40 + 8)
        sections.append((rva, max(virtual_size, raw_size), raw_offset))

    def file_offset(rva):
        for start, size, raw in sections:
            if start <= rva < start + size:
                offset = raw + rva - start
                if offset >= len(data):
                    raise ValueError("RVA outside the file")
                return offset
        raise ValueError(f"Unmapped RVA {rva:X}")

    def string(rva):
        start = file_offset(rva)
        return data[start:data.index(b"\0", start)].decode("ascii")

    export_rva = unpack("<I", directory)[0]
    if not export_rva:
        raise ValueError("Missing exports")
    exports_offset = file_offset(export_rva)
    count = unpack("<I", exports_offset + 24)[0]
    names = file_offset(unpack("<I", exports_offset + 32)[0])
    exports = sorted(string(unpack("<I", names + index * 4)[0]) for index in range(count))
    required = {"ServiceMain", "SvchostPushServiceGlobals"}
    if not required.issubset(exports):
        raise ValueError(f"Required undecorated service exports missing: {required - set(exports)}")
    imports = []
    import_rva = unpack("<I", directory + 8)[0]
    if import_rva:
        descriptor = file_offset(import_rva)
        while any(unpack("<IIIII", descriptor)):
            imports.append(string(unpack("<I", descriptor + 12)[0]))
            descriptor += 20
    return {"architecture": architecture, "machine": f"0x{machine:04x}", "pe_timestamp": timestamp,
            "exports": exports, "imports": sorted(imports),
            "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--architecture", choices=("x86", "x64"), required=True)
    args = parser.parse_args()
    print(json.dumps(inspect(args.path, args.architecture), indent=2))
