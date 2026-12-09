#!/usr/bin/env python3
"""Dépôt APT de CrowdSec : pas de « curl | sh » en root, garde sur le bon fichier.

L'ancienne garde testait crowdsec.list alors que le dépôt s'appelle
crowdsec_crowdsec.list : le script distant était relancé à chaque installation.
"""
import re
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
POST = ROOT / "includes/dockerapps/posttasks/crowdsec.yml"


class DepotCrowdsec(unittest.TestCase):
    def setUp(self):
        self.text = POST.read_text()
        self.tasks = {t["name"]: t for t in yaml.safe_load(self.text)}

    def test_pas_de_script_distant(self):
        self.assertIsNone(re.search(r"curl[^\n]*\|\s*(ba)?sh", self.text))

    def test_garde_sur_le_fichier_cree_par_le_depot(self):
        stat = self.tasks["Vérifier si le dépôt CrowdSec est déjà présent"]
        path = stat["ansible.builtin.stat"]["path"]
        ajout = self.tasks["Ajouter le dépôt CrowdSec"]
        self.assertEqual(path, ajout["ansible.builtin.copy"]["dest"])
        self.assertEqual(path, "/etc/apt/sources.list.d/crowdsec_crowdsec.list")

    def test_depot_signe_et_idempotent(self):
        ajout = self.tasks["Ajouter le dépôt CrowdSec"]
        self.assertIn("signed-by=/etc/apt/keyrings/", ajout["ansible.builtin.copy"]["content"])
        for nom in ("Ajouter le dépôt CrowdSec", "Télécharger la clé de signature du dépôt CrowdSec"):
            self.assertEqual(self.tasks[nom]["when"], "not crowdsec_repo.stat.exists")

    def test_index_apt_jamais_perime_pour_le_bouncer(self):
        # Dépôt déjà présent : mise à jour au plus horaire (un index périmé donnerait un 404) ;
        # dépôt qui vient d'être ajouté : mise à jour immédiate (cache_valid_time 0).
        apt = self.tasks["Mettre à jour le cache APT"]["ansible.builtin.apt"]
        self.assertIs(apt["update_cache"], True)
        self.assertIn("crowdsec_repo_added is changed", str(apt["cache_valid_time"]))
        self.assertIn("3600", str(apt["cache_valid_time"]))
        self.assertNotIn("when", self.tasks["Mettre à jour le cache APT"])


if __name__ == "__main__":
    unittest.main()
