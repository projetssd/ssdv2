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

    def test_acces_distant_ecrit_dans_preferences_xml(self):
        """Plex 1.43 refuse (403) PUT /:/prefs : les réglages passent par Preferences.xml, conteneur arrêté."""
        noms = [t.get("name") for t in self.taches]
        self.assertFalse(any("uri" in t and ":/prefs" in str(t["uri"]) for t in self.taches))
        arret = noms.index("Stop Plex to set remote access preferences")
        ecriture = noms.index("Set Plex remote access preferences")
        demarrage = noms.index("Start Plex after remote access preferences")
        self.assertLess(arret, ecriture)
        self.assertLess(ecriture, demarrage)
        tache = self.taches[ecriture]
        self.assertIn("xml", tache)
        for cle in ("customConnections", "ManualPortMappingMode", "ManualPortMappingPort"):
            self.assertIn(cle, str(tache["vars"]))


if __name__ == "__main__":
    unittest.main()
