#!/usr/bin/env python3
"""Plex réessaie le pull d'image face à une limite de débit transitoire (429)."""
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


if __name__ == "__main__":
    unittest.main()
