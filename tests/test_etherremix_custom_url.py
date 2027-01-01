#!/usr/bin/env python3
"""URL publiée dans Ether-Remix : ajout et retrait sans toucher au reste."""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "includes/config/scripts/etherremix_custom_url.py"
URL = "https://direct.example.test:9443"


class CustomUrl(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = Path(self.dir.name) / "config.json"
        self.path.write_text(json.dumps({"plex": {"customUrls": ["https://a.test"], "publicHost": "p"}, "x": 1}))
        os.chmod(self.path, 0o600)

    def tearDown(self):
        self.dir.cleanup()

    def run_script(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), *args, str(self.path)]).returncode

    def urls(self):
        return json.loads(self.path.read_text())["plex"]["customUrls"]

    def test_ajout_puis_retrait(self):
        before = self.path.read_text()
        self.assertEqual(self.run_script("--check", "add", URL), 0)
        self.assertEqual(self.path.read_text(), before)
        self.assertEqual(self.run_script("add", URL), 0)
        self.assertEqual(self.urls(), ["https://a.test", URL])
        self.assertEqual(self.run_script("add", URL + "/"), 3)
        self.assertEqual(self.run_script("remove", URL), 0)
        self.assertEqual(self.urls(), ["https://a.test"])
        config = json.loads(self.path.read_text())
        self.assertEqual((config["x"], config["plex"]["publicHost"]), (1, "p"))
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)


class Menu(unittest.TestCase):
    def test_entree(self):
        with sqlite3.connect(f"file:{ROOT / 'menu'}?mode=ro", uri=True) as db:
            rows = db.execute("select parent_id, ordre from menu where action='menu_etherremix_direct'").fetchall()
            same = db.execute("select count(*) from menu where parent_id=6 and ordre=13").fetchone()[0]
        self.assertEqual((rows, same), ([(6, 13)], 1))


if __name__ == "__main__":
    unittest.main()
