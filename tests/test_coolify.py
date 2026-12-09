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

    def test_substitution_du_reseau_garde_l_indentation(self):
        """La forme amont `networks:` / `coolify:` + `aliases:` doit rester du YAML valide."""
        import re
        post = taches("posttasks/coolify.yml")
        tache = next(t for t in post if "Remplacer le nom du reseau" in t["name"])["replace"]
        amont = (
            "services:\n  coolify:\n    networks:\n      coolify:\n        aliases:\n"
            "          - coolify-realtime\nnetworks:\n  coolify:\n    external: true\n"
        )
        # Les groupes Ansible (\1) sont ceux de re.sub.
        sortie = re.sub(tache["regexp"], tache["replace"], amont, flags=re.M)
        d = yaml.safe_load(sortie)
        self.assertEqual(d["services"]["coolify"]["networks"], {"traefik_proxy": {"aliases": ["coolify-realtime"]}})
        self.assertEqual(d["networks"], {"traefik_proxy": {"external": True}})

    def test_cle_laravel_de_32_octets(self):
        """APP_KEY = base64 de 32 octets, sinon Laravel refuse de chiffrer (HTTP 500)."""
        import base64
        import jinja2
        env = yaml.safe_load((APPS / "vars/coolify.yml").read_text(encoding="utf-8"))["pg_env"]
        modele = env["APP_KEY"]
        rendu = jinja2.Environment()
        rendu.filters["b64encode"] = lambda v: base64.b64encode(v.encode()).decode()
        cle = rendu.from_string(modele).render(
            lookup=lambda _nom, chemin: "a" * int(chemin.split("length=")[1].split()[0]),
            coolify_secret_dir="/s")
        self.assertTrue(cle.startswith("base64:"))
        self.assertEqual(len(base64.b64decode(cle[7:])), 32)


if __name__ == "__main__":
    unittest.main()
