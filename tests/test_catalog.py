import hashlib
import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from build_catalog import make_catalog
from build_ini import ROOT


class CatalogTests(unittest.TestCase):
    def test_hash_binds_the_actual_ini_bytes(self):
        catalog = make_catalog()
        self.assertEqual(catalog["ini_sha256"], hashlib.sha256((ROOT / "rdpwrap.ini").read_bytes()).hexdigest().upper())

    def test_candidate_not_promoted_to_tested(self):
        entries = make_catalog()["entries"]
        entry = next(item for item in entries if (item["version"], item["architecture"]) == ("10.0.19041.7940", "x64"))
        self.assertEqual(entry["status"], "candidate")
        self.assertIs(entry["tested"], False)
        self.assertNotIn(("10.0.19041.7940", "x86"), {(item["version"], item["architecture"]) for item in entries})

    def test_unique_pairs_and_no_slinit_pseudo_versions(self):
        entries = make_catalog()["entries"]
        self.assertEqual(len(entries), len({(item["version"], item["architecture"]) for item in entries}))
        self.assertTrue(all("-SLInit" not in item["version"] for item in entries))


if __name__ == "__main__":
    unittest.main()
