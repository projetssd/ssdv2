#!/usr/bin/env python3
"""Correctifs de sécurité : secrets hors des commandes, accès protégés."""
import importlib.util
import re
import subprocess
import tempfile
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

    def test_plausible_suivi_des_visites_reste_public(self):
        # Le tableau de bord est protégé, mais le script de suivi et l'envoi des événements
        # sont appelés par les visiteurs des sites suivis : sans compte, ils recevraient 401.
        pre = read("includes/dockerapps/pretasks/plausible.yml")
        self.assertIn("plausible-rtr.middlewares: \"{{ ssd_auth_chain }}\"", pre)
        regle = re.search(r'plausible-track-rtr\.rule: "(.*)"', pre).group(1)
        self.assertIn("PathPrefix(`/js/`)", regle)
        self.assertIn("Path(`/api/event`)", regle)
        self.assertIn('plausible-track-rtr.middlewares: "chain-no-auth@file"', pre)
        self.assertIn('plausible-track-rtr.priority: "100"', pre)

    def test_patch_authelia_differe_si_docker_inaccessible(self):
        # Convention des patchs : 75 = différé (rejoué au prochain lancement, sans bloquer les autres).
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "docker"
            fake.write_text("#!/bin/sh\nexit 1\n")
            fake.chmod(0o755)
            res = subprocess.run(["bash", str(ROOT / "patches/20261209_authelia_hash")],
                                 env={"PATH": tmp + ":/usr/bin:/bin"}, capture_output=True, text=True)
        self.assertEqual(res.returncode, 75, res.stderr)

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
