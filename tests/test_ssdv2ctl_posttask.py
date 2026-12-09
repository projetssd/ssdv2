#!/usr/bin/env python3
"""ssdv2ctl : une posttask en échec ne doit pas être annoncée comme une réussite."""
import subprocess
import unittest
from pathlib import Path

from test_ssdv2ctl_inspect import load_ssdv2ctl

ROOT = Path(__file__).resolve().parents[1]


def resultat(stdout, rc=0):
    return subprocess.CompletedProcess([], rc, stdout=stdout, stderr="")


class PosttaskEchec(unittest.TestCase):
    def setUp(self):
        self.ctl = load_ssdv2ctl()

    def test_posttask_en_echec_donne_ok_false(self):
        p = self.ctl.mutation_payload("coolify", "install", resultat('"SSDV2_POSTTASK_FAILED coolify"\n'))
        self.assertFalse(p["ok"])
        self.assertEqual(p["error"], "posttask_failed")
        self.assertEqual(p["exit_code"], 0)

    def test_installation_normale_reste_ok(self):
        p = self.ctl.mutation_payload("radarr", "install", resultat("tout va bien\n"))
        self.assertTrue(p["ok"])
        self.assertNotIn("error", p)

    def test_echec_ansible_inchange(self):
        p = self.ctl.mutation_payload("radarr", "install", resultat("", rc=2))
        self.assertFalse(p["ok"])
        self.assertNotIn("error", p)

    def test_le_playbook_ecrit_le_marqueur(self):
        texte = (ROOT / "includes/dockerapps/vars/generique.yml").read_text(encoding="utf-8")
        self.assertIn(f"{self.ctl.POSTTASK_FAILED_MARKER} {{{{ pgrole }}}}", texte)


if __name__ == "__main__":
    unittest.main()
