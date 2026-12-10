"""Configuration-only tests. No service, installed file, or network operations."""
import copy
import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import build_ini as ini

BASE = "; original comment\n[Main]\nUpdated=2026-11-16\n\n[PatchCodes]\n; keep this comment\nnop=90\n\n"
PATCH = "[10.0.19041.7940]\nSingleUserPatch.x64=1\nSingleUserOffset.x64=1846B\nSingleUserCode.x64=nop\n\n"
META = {"version": "10.0.19041.7940", "architecture": "x64", "status": "candidate", "tested": False,
        "source": "https://github.com/stascorp/rdpwrap/issues/4584#issuecomment-7544242892"}


class IniTests(unittest.TestCase):
    def test_parse_roundtrip_preserves_comments_and_order(self):
        self.assertEqual(ini.parse(BASE)["text"], BASE)
        result = ini.merge(BASE, PATCH, META)
        self.assertTrue(result.startswith(BASE))
        self.assertIn("; keep this comment", result)

    def test_normalizes_line_endings(self):
        self.assertEqual(ini.merge(BASE.replace("\n", "\r\n"), PATCH, META), ini.merge(BASE, PATCH, META))

    def test_cli_check_requires_exact_crlf_bytes_without_bom(self):
        crlf = BASE.replace("\n", "\r\n").encode("utf-8")
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            destination = root / "rdpwrap.ini"
            with patch.object(ini, "ROOT", root), patch.object(ini, "build", return_value=BASE), \
                    patch.object(sys, "argv", ["build_ini.py", "--check"]), \
                    contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                for label, data, expected_status in (
                    ("LF", BASE.encode("utf-8"), 1),
                    ("BOM", b"\xef\xbb\xbf" + crlf, 1),
                    ("CRLF", crlf, 0),
                ):
                    with self.subTest(format=label):
                        destination.write_bytes(data)
                        self.assertEqual(ini.read(destination), BASE)
                        self.assertEqual(ini.main(), expected_status)

    def test_cli_write_emits_crlf_without_bom(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with patch.object(ini, "ROOT", root), patch.object(ini, "build", return_value=BASE), \
                    patch.object(sys, "argv", ["build_ini.py"]), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(ini.main(), 0)
            self.assertEqual((root / "rdpwrap.ini").read_bytes(), BASE.replace("\n", "\r\n").encode("utf-8"))
            ini.atomic_write(root / "catalog.json", '{"test": true}\n')
            self.assertEqual((root / "catalog.json").read_bytes(), b'{"test": true}\n')

    def test_duplicate_sections_rejected_even_if_identical(self):
        with self.assertRaisesRegex(ini.IniError, "duplicate section"):
            ini.parse("[Main]\na=1\n[main]\na=1\n")

    def test_duplicate_keys_rejected_case_insensitively(self):
        with self.assertRaisesRegex(ini.IniError, "duplicate key"):
            ini.parse("[Main]\na=1\nA=1\n")

    def test_missing_patchcode_rejected(self):
        with self.assertRaisesRegex(ini.IniError, "missing PatchCodes.missing"):
            ini.merge(BASE, PATCH.replace("=nop", "=missing"), META)

    def test_new_patchcodes_merged_into_single_section(self):
        patch = "[PatchCodes]\nnewcode=9090\n\n" + PATCH.replace("=nop", "=newcode")
        result = ini.merge(BASE, patch, META)
        self.assertEqual(result.count("[PatchCodes]"), 1)
        self.assertIn("newcode=9090", result)
        self.assertIn("; keep this comment", result)

    def test_identical_input_sections_and_codes_are_idempotent(self):
        patch = "[PatchCodes]\nnop=90\n\n" + PATCH
        first = ini.merge(BASE, patch, META)
        self.assertEqual(ini.merge(first, patch, META), first)

    def test_conflicting_patchcode_rejected(self):
        with self.assertRaisesRegex(ini.IniError, "conflicting PatchCodes"):
            ini.merge(BASE, "[PatchCodes]\nnop=CC\n\n" + PATCH, META)

    def test_conflicting_version_rejected(self):
        base = ini.merge(BASE, PATCH, META)
        with self.assertRaisesRegex(ini.IniError, "conflicting"):
            ini.merge(base, PATCH.replace("1846B", "1846C"), META)

    def test_disjoint_architectures_merge_without_overwriting(self):
        first = ini.merge(BASE, PATCH, META)
        meta = dict(META, architecture="x86")
        result = ini.merge(first, PATCH.replace(".x64", ".x86"), meta)
        section = ini.parse(result)["sections"][META["version"]]["values"]
        self.assertEqual(section["singleuseroffset.x64"], "1846B")
        self.assertEqual(section["singleuseroffset.x86"], "1846B")
        self.assertEqual(result.count("[10.0.19041.7940]"), 1)
        self.assertEqual(ini.merge(result, PATCH, META), result)

    def test_architecture_mismatch_rejected(self):
        with self.assertRaisesRegex(ini.IniError, "declared x64"):
            ini.merge(BASE, PATCH.replace(".x64", ".x86"), META)

    def test_other_version_in_overlay_rejected(self):
        with self.assertRaisesRegex(ini.IniError, "missing main"):
            ini.merge(BASE, PATCH.replace("7940", "7811"), META)

    def test_nonhex_offset_and_incomplete_bytes_rejected(self):
        with self.assertRaisesRegex(ini.IniError, "hexadecimal address"):
            ini.merge(BASE, PATCH.replace("1846B", "not-hex"), META)
        with self.assertRaisesRegex(ini.IniError, "complete hexadecimal bytes"):
            ini.merge(BASE, "[PatchCodes]\ninvalid=9\n\n" + PATCH, META)

    def test_flags_and_enabled_patch_requirements(self):
        with self.assertRaisesRegex(ini.IniError, "must be 0 or 1"):
            ini.merge(BASE, PATCH.replace("Patch.x64=1", "Patch.x64=2"), META)
        with self.assertRaisesRegex(ini.IniError, "requires offset"):
            ini.merge(BASE, PATCH.replace("SingleUserOffset.x64=1846B\n", ""), META)
        with self.assertRaisesRegex(ini.IniError, "requires code"):
            ini.merge(BASE, PATCH.replace("SingleUserCode.x64=nop\n", ""), META)

    def test_slinit_hook_fields_and_addresses(self):
        patch = PATCH + "SLInitHook.x64=1\nSLInitOffset.x64=29F1C\nSLInitFunc.x64=New_CSLQuery_Initialize\n"
        with self.assertRaisesRegex(ini.IniError, "matching -SLInit"):
            ini.merge(BASE, patch, META)
        with self.assertRaisesRegex(ini.IniError, "requires slinitfunc"):
            ini.merge(BASE, patch.replace("SLInitFunc.x64=New_CSLQuery_Initialize\n", ""), META)
        with self.assertRaisesRegex(ini.IniError, "hexadecimal address"):
            ini.merge(BASE, patch + "[10.0.19041.7940-SLInit]\nbInitialized.x64=wrong\n", META)

    def test_status_cannot_claim_tested_inconsistently(self):
        with self.assertRaisesRegex(ini.IniError, "disagree"):
            ini.merge(BASE, PATCH, dict(META, tested=True))

    def test_pinned_baseline_hash_enforced(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "upstream").mkdir()
            (root / "patches").mkdir()
            (root / "upstream" / "rdpwrap.ini").write_text(BASE, encoding="utf-8")
            (root / "upstream.json").write_text(json.dumps({"sha256_lf": ini.digest(BASE)}), encoding="utf-8")
            self.assertEqual(ini.build(root), BASE)
            (root / "upstream" / "rdpwrap.ini").write_text(BASE + "; changed\n", encoding="utf-8")
            with self.assertRaisesRegex(ini.IniError, "baseline hash differs"):
                ini.build(root)

    def test_actual_7940_candidate_preserves_provenance(self):
        generated = ini.build(ROOT)
        document = ini.parse(generated)
        section = document["sections"]["10.0.19041.7940"]["values"]
        self.assertEqual(section["localonlyoffset.x64"], "93051")
        self.assertEqual(section["defpolicyoffset.x64"], "1F455")
        self.assertIn("10.0.19041.7940-slinit", document["sections"])
        metadata = json.loads((ROOT / "patches" / "10.0.19041.7940-x64.json").read_text())
        self.assertEqual(metadata["status"], "candidate")
        self.assertFalse(metadata["tested"])
        self.assertIn(metadata["source"], generated)


if __name__ == "__main__":
    unittest.main()
