#!/usr/bin/env python3
"""Plex : réessai du pull (429) et jeton du serveur pour l accès distant (401)."""
import unittest
from pathlib import Path

import yaml

PLEX = Path(__file__).resolve().parents[1] / "includes/dockerapps/vars/plex.yml"


def taches(noeud):
    if isinstance(noeud, dict):
        yield noeud
        for v in noeud.values():
            yield from taches(v)
    elif isinstance(noeud, list):
        for v in noeud:
            yield from taches(v)


class PlexPull(unittest.TestCase):
    def setUp(self):
        self.taches = list(taches(yaml.safe_load(PLEX.read_text(encoding="utf-8"))))

    def test_pull_avec_reessais(self):
        pull = next(t for t in self.taches if t.get("name") == "Pull Plex Docker image")
        self.assertGreaterEqual(pull["retries"], 5)
        self.assertIn("until", pull)

    def test_deploiement_sans_second_pull(self):
        dep = next(t for t in self.taches if "docker_container" in t and t["docker_container"].get("image"))
        self.assertIs(dep["docker_container"]["pull"], False)

    def test_acces_distant_utilise_le_jeton_du_serveur(self):
        prefs = next(t for t in self.taches if t.get("name") == "Set Plex remote access preferences")
        self.assertEqual(prefs["uri"]["headers"]["X-Plex-Token"], "{{ plex_api_token }}")
        fait = next(t for t in self.taches if t.get("name") == "Set Plex API token")
        self.assertIn("PlexOnlineToken", str(fait))
        self.assertIn("or plex.token", str(fait))


if __name__ == "__main__":
    unittest.main()
