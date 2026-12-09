#!/usr/bin/env python3
"""Coolify : les fichiers lus par l'utilisateur ne doivent pas passer sous l'uid 9999."""
import unittest
from pathlib import Path

import yaml

APPS = Path(__file__).resolve().parents[1] / "includes/dockerapps"


def taches(nom):
    return yaml.safe_load((APPS / nom).read_text(encoding="utf-8"))


class Coolify(unittest.TestCase):
    def test_cle_publique_lue_avec_les_droits(self):
        texte = (APPS / "posttasks/coolify.yml").read_text(encoding="utf-8")
        self.assertNotIn("lookup('file'", texte)  # exécuté en utilisateur : dossier en 9999:root 0750
        self.assertIn("ansible.builtin.slurp", texte)

    def test_secrets_rendus_a_l_utilisateur_apres_le_chown(self):
        post = taches("posttasks/coolify.yml")
        noms = [t["name"] for t in post]
        chown = next(i for i, t in enumerate(post) if "chown -R 9999" in str(t.get("command", "")))
        rendu = next(i for i, t in enumerate(post) if t["name"].startswith("Secrets rendus"))
        self.assertGreater(rendu, chown, noms)
        self.assertEqual(post[rendu]["ansible.builtin.file"]["mode"], "0700")

    def test_racine_traversable_avant_la_lecture_des_secrets(self):
        for fichier in ("pretasks/coolify.yml", "posttasks/coolify.yml"):
            racine = next(t for t in taches(fichier) if "racine" in t["name"].lower() or "traversable" in t["name"].lower())
            self.assertEqual(racine["ansible.builtin.file"]["mode"], "0751")
        post = taches("posttasks/coolify.yml")
        dossiers = next(t for t in post if t["name"].startswith("Dossiers necessaires"))
        self.assertTrue(all(not p.endswith("/{{ pgrole }}") for p in dossiers["loop"]))


if __name__ == "__main__":
    unittest.main()
