#!/usr/bin/env python3
"""Non-régression : base du menu, santé d'Immich, adresse rclone, identifiants Beszel."""

import base64
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import re
import sqlite3
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
APPS = ROOT / "includes/dockerapps"


class Defauts(unittest.TestCase):
    def test_oauth_ne_depend_pas_de_system_arch(self):
        # system.arch n'est écrit que par les menus d'applications : absent d'un socle neuf.
        text = (APPS / "templates/traefik/oauth.yml").read_text(encoding="utf-8")
        self.assertNotIn("system.arch", text)

    def test_oauth_type_toujours_avec_une_valeur_par_defaut(self):
        # La clé n'existe pas tant que le menu n'a pas choisi le fournisseur.
        text = (APPS / "vars/traefik.yml").read_text(encoding="utf-8")
        nus = re.findall(r"oauth_type\b(?!\s*\|\s*default).*", text)
        self.assertEqual(nus, [])

    def test_aucune_application_ne_calcule_sa_chaine(self):
        # Chaque calcul local a fini par oublier un mode d'authentification.
        locaux = [str(f.relative_to(APPS)) for f in APPS.rglob("*") if f.suffix in (".yml", ".j2")
                  and re.search(r"sub\[pgrole\]\.auth(\s*\|\s*default\([^)]*\))?\s*(==|!=)", f.read_text(encoding="utf-8"))]
        self.assertEqual(locaux, [])

    def test_chaine_protegee_par_defaut(self):
        ansible = os.environ.get("ANSIBLE_PLAYBOOK") or shutil.which("ansible-playbook")
        if not ansible:
            self.skipTest("ansible-playbook absent")
        cas = {"basique": "basic-auth", "oauth": "oauth", "authelia": "authelia", "oauth2-proxy": "oauth2-proxy",
               "aucune": "no-auth", "": "basic-auth", "Basique": "basic-auth", None: "basic-auth"}
        # « oauth » n'a de chaîne que si l'ancien service existe encore ; sinon OAuth2 Proxy ou basique,
        # jamais une chaîne absente (application inaccessible).
        # Troisième valeur : oauth_type (absent, ou posé à une valeur autre que « oauth » : l'ancien
        # service n'est alors pas déployé par Traefik, la chaîne ne doit pas l'être non plus).
        absent = object()
        cas_oauth = ((False, True, absent), (True, True, absent), (False, False, absent), (True, False, absent),
                     (False, True, "oauth"), (False, True, "oauth2-proxy"), (True, True, "oauth2-proxy"),
                     (True, True, None), (False, True, ""))
        for proxy, legacy, otype in cas_oauth:
            if otype not in (absent, "oauth"):
                legacy = False
            attendu = {k: v for k, v in cas.items()}
            if proxy:
                attendu.update({k: "oauth2-proxy" for k in ("", "Basique", None)})
            if not legacy:
                attendu["oauth"] = "oauth2-proxy" if proxy else "basic-auth"
            compte = {"sub": {f"app{i}": ({} if k is None else {"auth": k}) for i, k in enumerate(attendu)}}
            compte["oauth2proxy"] = {k: "x" if proxy else "" for k in ("client", "secret", "account", "openssl")}
            compte["oauth"] = {k: "x" if (legacy or otype not in (absent, "oauth")) else "" for k in ("client", "secret", "account")}
            if otype is not absent:
                compte["oauth_type"] = otype
            taches = [{"ansible.builtin.assert": {"that": [f"ssd_auth_chain == 'chain-{v}@file'"]},
                       "vars": {"pgrole": f"app{i}"}} for i, v in enumerate(attendu.values())]
            taches.append({"ansible.builtin.assert": {"that": ["ssd_auth_chain == '%s'" % (
                "chain-oauth2-proxy@file" if proxy else "chain-basic-auth@file")]}, "vars": {"pgrole": "absente"}})
            play = [{"hosts": "localhost", "gather_facts": False, "tasks": taches,
                     "vars_files": [str(APPS / "templates/generique/generique.yml")]}]
            with tempfile.TemporaryDirectory() as tmp:
                (Path(tmp) / "p.json").write_text(json.dumps(play))
                (Path(tmp) / "v.json").write_text(json.dumps(compte))
                r = subprocess.run([ansible, "-i", "localhost,", "-c", "local", "-e", f"@{tmp}/v.json", f"{tmp}/p.json"],
                                   capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout[-1500:] + r.stderr[-800:])

    def test_verdict_google(self):
        spec = importlib.util.spec_from_file_location("grc", ROOT / "includes/config/scripts/google_redirect_check.py")
        grc = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(grc)
        erreur = base64.urlsafe_b64encode(b"\n\x15redirect_uri_mismatch").decode().rstrip("=")
        base = "https://accounts.google.com"
        self.assertEqual(grc.verdict(f"{base}/v3/signin/identifier?x=1")[0], 0)
        self.assertEqual(grc.verdict(f"{base}/signin/oauth/error?authError={erreur}")[0], 1)
        for inconnu in (None, "https://exemple.fr/signin/", f"{base}/signin/oauth/error", f"{base}/autre"):
            self.assertEqual(grc.verdict(inconnu)[0], 2, inconnu)

    def test_menu_sans_texte_null(self):
        with sqlite3.connect(f"file:{ROOT / 'menu'}?mode=ro", uri=True) as db:
            rows = db.execute("select id from menu where action = 'NULL'").fetchall()
        self.assertEqual(rows, [], "action « NULL » en texte : le menu l'exécute comme une commande")

    def test_pas_de_syntaxe_compose_dans_les_healthchecks(self):
        # docker_container ne traduit pas « $$ » : le shell y met son numéro de processus.
        fautifs = [
            f"{p.name}:{n}"
            for p in [*APPS.glob("pretasks/**/*.yml"), *APPS.glob("vars/*.yml")]
            for n, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1)
            if line.strip().startswith("test:") and "$$" in line
        ]
        self.assertEqual(fautifs, [])

    def test_accolades_des_adresses_rclone(self):
        text = (ROOT / "includes/config/roles/rclone/tasks/build_url.yml").read_text(encoding="utf-8")
        self.assertNotIn("repos/ncw/", text, "ancien dépôt : GitHub répond 301 et aucune version n'est trouvée")
        for line in re.findall(r"rclone_download_url: (.+)", text):
            self.assertEqual(len(re.findall(r"\{\{[^{}]*\}\}", line)), line.count("{{"), line)

    def test_beszel_exige_les_identifiants_a_la_premiere_installation(self):
        tasks = yaml.safe_load((APPS / "pretasks/beszel.yml").read_text(encoding="utf-8"))
        names = [t.get("name") for t in tasks]
        garde = next(t for t in tasks if t.get("name") == "Exiger les identifiants à la première installation")
        self.assertIn("not beszel_hub_db.stat.exists", garde["when"])
        self.assertLess(names.index("Chercher une base Beszel existante"), names.index(garde["name"]))


if __name__ == "__main__":
    unittest.main()
