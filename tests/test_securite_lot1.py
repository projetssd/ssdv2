#!/usr/bin/env python3
"""Correctifs de sécurité : secrets hors des commandes, accès protégés."""
import importlib.util
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "includes/dockerapps"


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


class Lot1(unittest.TestCase):
    def test_plausible_demande_authentification(self):
        self.assertRegex(read("includes/functions.sh"), r"plausible\|prestashop\|seafile\)\s+force_subdomain_auth=true")
        self.assertRegex(read("ssdv2ctl"), r'FORCE_SUBDOMAIN_AUTH = .*"plausible"')

    def test_hachage_authelia_sans_conteneur_restant(self):
        for fichier in APPS.rglob("*.yml"):
            for ligne in fichier.read_text(encoding="utf-8").splitlines():
                if "docker run" in ligne and "hash-password" in ligne:
                    self.assertIn("--rm", ligne, fichier.name)

    def test_cle_cloudflare_hors_des_commandes(self):
        texte = read("includes/config/roles/cloudflare/tasks/uninstall.yml")
        self.assertNotIn("curl", texte)
        self.assertEqual(texte.count("ansible.builtin.uri"), texte.count("no_log: true"))

    def test_secrets_oauth2_proxy_hors_des_arguments(self):
        self.assertIsNone(re.search(r"--(client|cookie)-secret=", read("includes/dockerapps/templates/traefik/oauth2-proxy.yml")))
        spec = importlib.util.spec_from_file_location("repair", ROOT / "includes/config/scripts/oauth2_repair.py")
        repair = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(repair)
        inspect = {"Config": {"Env": ["OAUTH2_PROXY_CLIENT_SECRET=valeur-secrete", "PATH=/bin"]}}
        args = repair._container_run_args(inspect, "n", "h", "image", [], None, None)
        self.assertIn("OAUTH2_PROXY_CLIENT_SECRET", args)
        self.assertNotIn("valeur-secrete", " ".join(args))
        self.assertNotIn("PATH", args)


if __name__ == "__main__":
    unittest.main()
