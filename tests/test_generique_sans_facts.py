#!/usr/bin/env python3
"""generique.yml ne collecte plus les faits Ansible (~2 s par opération).

Tout ce que le playbook inclut (pretasks, posttasks, templates, rôle cloudflare)
doit donc se passer de `ansible_facts` ; sinon la variable serait vide à
l'exécution et l'application échouerait ou se comporterait mal.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CHAINE = [ROOT / "includes/dockerapps", ROOT / "includes/config/roles/cloudflare"]
FAIT = re.compile(r"ansible_facts|\bansible_(?:env|hostname|distribution\w*|architecture|date_time|default_ipv4|os_family|user_id|pkg_mgr)\b")


class SansFaits(unittest.TestCase):
    def test_collecte_desactivee(self):
        texte = (ROOT / "includes/dockerapps/vars/generique.yml").read_text(encoding="utf-8")
        self.assertRegex(texte, r"(?m)^  gather_facts: false$")

    def test_aucun_fait_dans_la_chaine_de_deploiement(self):
        trouves = []
        for base in CHAINE:
            for f in base.rglob("*"):
                if f.suffix in {".yml", ".yaml", ".j2"} and f.is_file():
                    for n, ligne in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
                        if FAIT.search(ligne) and not ligne.lstrip().startswith("#"):
                            trouves.append(f"{f.relative_to(ROOT)}:{n}")
        self.assertEqual(trouves, [])


if __name__ == "__main__":
    unittest.main()
