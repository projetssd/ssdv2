"""Tests hors-ligne : coquilles et cohérence des libellés (issue #120).

Vérifie l'absence des fautes corrigées et la forme retenue des libellés
(menu decypharrgate, invites rtorrentvpn, messages pterodactyl et
changedetection, description sftorznab). Aucun Docker ni réseau requis.
"""
from __future__ import annotations

import re
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
SERVICES = ROOT / "includes/config/services-available"
MENU = ROOT / "includes/menus-decypharrgate.sh"
RTORRENT_PRETASK = ROOT / "includes/dockerapps/pretasks/rtorrentvpn.yml"
PTERODACTYL_POSTTASK = ROOT / "includes/dockerapps/posttasks/pterodactyl.yml"
CHANGEDETECTION_PRETASK = ROOT / "includes/dockerapps/pretasks/changedetection.yml"


def service_line(name: str) -> str:
    for line in SERVICES.read_text(encoding="utf-8").splitlines():
        if line.startswith(f"{name} - "):
            return line
    raise AssertionError(f"ligne absente de services-available : {name}")


class CatalogueLibelles(unittest.TestCase):
    def test_bitwarden_sans_faute(self):
        line = service_line("bitwarden")
        self.assertNotIn("mots de passeL", line)
        self.assertIn("mots de passe", line)

    def test_kuma_sans_faute(self):
        line = service_line("kuma")
        self.assertNotIn("surveillancer", line)
        self.assertIn("Outil de surveillance", line)

    def test_sonarr_sans_troncature(self):
        line = service_line("sonarr")
        self.assertIsNone(re.search(r"BitTorren(?!t)", line), line)
        self.assertIn("BitTorrent", line)

    def test_sftorznab_decrit_les_vraies_dependances(self):
        # Le code ne déploie que PostgreSQL et Redis (broker + base) : pas de Meilisearch.
        line = service_line("sftorznab")
        self.assertNotIn("Meilisearch", line)
        self.assertIn("PostgreSQL", line)
        self.assertIn("Redis", line)


class MenuDecypharrgateLibelles(unittest.TestCase):
    def setUp(self):
        self.text = MENU.read_text(encoding="utf-8")

    def test_pas_de_mots_sans_accents(self):
        forbidden = [
            r"mettre a jour",
            r"\beligible",
            r"desinstall",
            r"\bconcerne",
            r"\bdetecte",
            r"\bselectionne",
            r"\bNumero\b",
            r"\bcree\b",
            r"questions-reponses",
            r"\bInstallee\b|\binstallee\b",
        ]
        for pattern in forbidden:
            with self.subTest(pattern=pattern):
                self.assertIsNone(re.search(pattern, self.text, re.IGNORECASE), pattern)

    def test_libelles_avec_accents(self):
        for libelle in [
            "mettre à jour",
            "éligibles",
            "Désinstaller",
            "Non concernés",
            "questions-réponses",
        ]:
            with self.subTest(libelle=libelle):
                self.assertIn(libelle, self.text)

    def test_sonarr_v5_plus_partout(self):
        # Toute mention de Sonarr v5 doit être « Sonarr v5+ ».
        self.assertIsNone(re.search(r"Sonarr v5(?!\+)", self.text, re.IGNORECASE))
        self.assertGreater(len(re.findall(r"Sonarr v5\+", self.text)), 3)


class InvitesEtMessages(unittest.TestCase):
    def test_rtorrentvpn_votre_serveur(self):
        text = RTORRENT_PRETASK.read_text(encoding="utf-8")
        self.assertNotIn("votr serveur", text)
        self.assertIn("votre serveur vpn", text)

    def test_pterodactyl_commande_complete(self):
        text = PTERODACTYL_POSTTASK.read_text(encoding="utf-8")
        self.assertIsNone(re.search(r"p:user:mak(?!e)", text))
        self.assertIn("p:user:make", text)

    def test_pterodactyl_nom_de_fichier_avec_extension(self):
        text = PTERODACTYL_POSTTASK.read_text(encoding="utf-8")
        self.assertIn("includes/dockerapps/vars/pterodactyl.yml", text)
        self.assertNotIn("includes/dockerapps/vars/pterodactyl en", text)

    def test_changedetection_pas_de_message_hors_sujet(self):
        text = CHANGEDETECTION_PRETASK.read_text(encoding="utf-8")
        self.assertNotIn("Je ne peux rien", text)
        self.assertNotIn("cet enfant", text)
        tasks = yaml.safe_load(text)
        messages = [t["debug"]["msg"] for t in tasks if "debug" in t]
        self.assertTrue(messages, "un message utile doit remplacer le message supprimé")
        for msg in messages:
            self.assertNotIn("Star", msg)
            self.assertNotIn("Yoda", msg)


if __name__ == "__main__":
    unittest.main()
