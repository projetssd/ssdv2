#!/usr/bin/env python3
"""cross-seed : configuration générée à partir des applications installées."""
import importlib.util
import json
import stat
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("cs", ROOT / "includes/config/scripts/cross_seed_setup.py")
cs = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cs)
TEMPLATE = str(ROOT / "includes/dockerapps/templates/cross-seed/config.js")

MOUNTS = [
    {"Type": "bind", "Source": "/srv/qb", "Destination": "/config", "RW": True},
    {"Type": "bind", "Source": "/etc/localtime", "Destination": "/etc/localtime", "RW": False},
    {"Type": "bind", "Source": "/home/u/local/qb", "Destination": "/downloads", "RW": True},
    {"Type": "bind", "Source": "/mnt", "Destination": "/mnt", "RW": True, "Propagation": "rshared"},
    {"Type": "volume", "Source": "v", "Destination": "/cache", "RW": True},
]


class Configuration(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name) / "config"
        self.params = {"config_dir": str(self.dir), "template": TEMPLATE, "client": "qbittorrent",
                       "api_key": "k" * 32, "uid": "1000", "gid": "1000",
                       "user": "admin", "password": 'p@ss:/"x'}
        self.save_path = "/downloads"
        for target, value in (
            ("running", lambda name: name in ("qbittorrent", "prowlarr")),
            ("address", lambda name: "10.0.0.1"),
            ("inspect", lambda name: {"Mounts": MOUNTS}),
            ("docker", mock.Mock()),
            ("torznab_urls", lambda name: ["http://prowlarr:9696/1/api?apikey=a"]),
        ):
            patch = mock.patch.object(cs, target, value)
            patch.start()
            self.addCleanup(patch.stop)
        patch = mock.patch.object(cs.Client, "save_path", lambda client: self.save_path)
        patch.start()
        self.addCleanup(patch.stop)

    def test_config_volumes_et_droits(self):
        result = cs.configure(self.params)
        config = (self.dir / "config.js").read_text()
        self.assertIn('linkDirs: ["/downloads/cross-seed-link"]', config)
        self.assertIn('torrentClients: ["qbittorrent:http://admin:p%40ss%3A%2F%22x@qbittorrent:8080"]', config)
        self.assertNotIn("__", config)
        self.assertEqual(result["volumes"], [f"{self.dir}:/config:rw", "/home/u/local/qb:/downloads:rw",
                                             "/mnt:/mnt:rw,rshared"])
        # Les réglages mémorisés restent hors du montage /config.
        for path in (self.dir / "config.js", self.dir.parent / "ssdv2.json"):
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(cs.detect(self.params)["volumes"], result["volumes"])

    def test_valeur_non_relue_comme_repere(self):
        cs.configure({**self.params, "user": "__LINKDIRS__"})
        self.assertIn('"qbittorrent:http://__LINKDIRS__:', (self.dir / "config.js").read_text())

    def test_modification_garde_mot_de_passe_et_ancienne_config(self):
        cs.configure(self.params)
        (self.dir / "config.js").write_text("// perso")
        cs.configure({**self.params, "password": ""})
        self.assertEqual((self.dir / "config.js.bak").read_text(), "// perso")
        self.assertEqual(json.loads((self.dir.parent / "ssdv2.json").read_text())["password"], self.params["password"])

    def test_refus_sans_rien_ecrire(self):
        for save_path, message in ((None, "refusé"), ("/ailleurs", "aucun volume")):
            self.save_path = save_path
            with self.assertRaisesRegex(cs.SetupError, message):
                cs.configure(self.params)
        self.assertFalse((self.dir / "config.js").exists())

    def test_prowlarr_obligatoire(self):
        with mock.patch.object(cs, "running", lambda name: name == "qbittorrent"):
            with self.assertRaisesRegex(cs.SetupError, "Prowlarr"):
                cs.configure(self.params)


class Indexeurs(unittest.TestCase):
    CONFIG = {"ApiKey": "a", "Port": "9696", "UrlBase": ""}

    def test_seuls_les_indexeurs_torrent_actifs(self):
        indexers = [{"id": 1, "enable": True, "protocol": "torrent"},
                    {"id": 2, "enable": False, "protocol": "torrent"},
                    {"id": 3, "enable": True, "protocol": "usenet"}]
        with mock.patch.object(cs, "arr_config", lambda name: self.CONFIG), \
                mock.patch.object(cs, "arr_get", lambda *args: indexers):
            self.assertEqual(cs.torznab_urls("prowlarr"), ["http://prowlarr:9696/1/api?apikey=a"])

    def test_arr_injoignable_ignore(self):
        def get(name, *args):
            if name == "radarr":
                raise cs.SetupError("injoignable")
        with mock.patch.object(cs, "running", lambda name: name in ("sonarr", "radarr")), \
                mock.patch.object(cs, "arr_config", lambda name: {**self.CONFIG, "Port": "", "UrlBase": "/tv"}), \
                mock.patch.object(cs, "arr_get", get):
            self.assertEqual(cs.arr_urls({app: app for app in cs.ARRS}),
                             {"sonarr": ["http://sonarr:8989/tv?apikey=a"], "radarr": []})


if __name__ == "__main__":
    unittest.main()
