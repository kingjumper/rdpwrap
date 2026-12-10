import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import sync_upstream
from test_build_ini import BASE, PATCH, META


class SyncTests(unittest.TestCase):
    def prepare(self, root):
        (root / "upstream").mkdir()
        (root / "patches").mkdir()
        (root / "upstream" / "rdpwrap.ini").write_text("BASELINE SENTINEL")
        (root / "rdpwrap.ini").write_text("OUTPUT SENTINEL")
        (root / "upstream.json").write_text("PROVENANCE SENTINEL")
        (root / "patches" / "test.ini").write_text(PATCH)
        (root / "patches" / "test.json").write_text(json.dumps(META))

    def assert_unchanged(self, root):
        self.assertEqual((root / "upstream" / "rdpwrap.ini").read_text(), "BASELINE SENTINEL")
        self.assertEqual((root / "rdpwrap.ini").read_text(), "OUTPUT SENTINEL")
        self.assertEqual((root / "upstream.json").read_text(), "PROVENANCE SENTINEL")

    def test_success_is_staged_without_adoption(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.prepare(root)
            destination, error = sync_upstream.stage_candidate(root, "owner/repo", "master", "a" * 40, BASE)
            self.assertIsNone(error)
            self.assertIn("10.0.19041.7940", (destination / "merged-rdpwrap.ini").read_text())
            self.assertFalse(json.loads((destination / "validation.json").read_text())["adopted"])
            self.assert_unchanged(root)

    def test_conflicting_candidate_is_retained_without_adoption(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.prepare(root)
            conflicting = BASE + PATCH.replace("1846B", "FFFFF")
            destination, error = sync_upstream.stage_candidate(root, "owner/repo", "master", "b" * 40, conflicting)
            self.assertIn("conflicting", error)
            self.assertTrue((destination / "rdpwrap.ini").is_file())
            self.assertFalse((destination / "merged-rdpwrap.ini").exists())
            self.assertEqual(json.loads((destination / "validation.json").read_text())["status"], "conflict")
            self.assert_unchanged(root)

    def test_existing_candidate_is_not_overwritten(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.prepare(root)
            sync_upstream.stage_candidate(root, "owner/repo", "master", "c" * 40, BASE)
            with self.assertRaises(FileExistsError):
                sync_upstream.stage_candidate(root, "owner/repo", "master", "c" * 40, BASE + "; changed")
            self.assert_unchanged(root)


if __name__ == "__main__":
    unittest.main()
