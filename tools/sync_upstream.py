#!/usr/bin/env python3
"""Download an upstream candidate for review; never adopt, install, or restart."""
from __future__ import annotations

import json
from pathlib import Path
import re
import sys
from urllib.parse import quote
from urllib.request import Request, urlopen

from build_ini import ROOT, IniError, atomic_write, build, digest, normalize


def fetch(url: str, limit: int = 4_000_000) -> str:
    request = Request(url, headers={"User-Agent": "rdpwrap-ini-maintenance", "Accept": "application/vnd.github+json"})
    with urlopen(request, timeout=30) as response:
        payload = response.read(limit + 1)
    if len(payload) > limit:
        raise IniError("Upstream response exceeded the expected size")
    return payload.decode("utf-8-sig")


def stage_candidate(root: Path, repository: str, branch: str, commit: str, text: str) -> tuple[Path, str | None]:
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise IniError("GitHub did not return a full commit SHA")
    destination = root / "upstream" / "candidates" / commit
    destination.mkdir(parents=True, exist_ok=False)
    text = normalize(text)
    provenance = {
        "schema_version": 1, "repository": repository, "branch": branch, "commit": commit,
        "path": "rdpwrap.ini", "sha256_lf": digest(text),
        "source": f"https://github.com/{repository}/blob/{commit}/rdpwrap.ini",
    }
    atomic_write(destination / "rdpwrap.ini", text)
    atomic_write(destination / "upstream.json", json.dumps(provenance, indent=2) + "\n")
    error = None
    try:
        merged = build(root, baseline=text)
        atomic_write(destination / "merged-rdpwrap.ini", merged)
    except (IniError, OSError, ValueError, KeyError) as exc:
        error = str(exc)
    report = {"status": "conflict" if error else "ready-for-review", "error": error,
              "adopted": False, "note": "Structural validation only; actual login/multisession remains unverified."}
    atomic_write(destination / "validation.json", json.dumps(report, indent=2) + "\n")
    return destination, error


def main() -> int:
    try:
        current = json.loads((ROOT / "upstream.json").read_text(encoding="utf-8"))
        repository, branch = current["repository"], current["branch"]
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
            raise IniError("Invalid GitHub repository in upstream.json")
        reference = json.loads(fetch(f"https://api.github.com/repos/{repository}/git/ref/heads/{quote(branch, safe='')}", 100_000))
        commit = reference["object"]["sha"]
        if not re.fullmatch(r"[0-9a-f]{40}", commit):
            raise IniError("GitHub did not return a full commit SHA")
        text = fetch(f"https://raw.githubusercontent.com/{repository}/{commit}/rdpwrap.ini")
        destination, error = stage_candidate(ROOT, repository, branch, commit, text)
        print(f"Candidate saved: {destination}")
        if error:
            raise IniError(f"Candidate conflicts with local patches: {error}. Baseline/output remain unchanged.")
        print("Merge checks passed. Review the candidate diff and metadata before explicitly adopting it.")
        print("Neither upstream/rdpwrap.ini, upstream.json nor the root rdpwrap.ini was changed.")
    except (OSError, ValueError, KeyError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
