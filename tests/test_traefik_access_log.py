#!/usr/bin/env python3
"""Redéployer Traefik ne doit pas échouer sur un access.log appartenant à root.

La rotation recrée le journal en root, et la tâche s'exécute après la
suppression du conteneur : un échec laisse toutes les applications coupées.
"""
import unittest
from pathlib import Path

import yaml

PLAYBOOK = Path(__file__).resolve().parent.parent / "includes/dockerapps/vars/traefik.yml"


class AccessLog(unittest.TestCase):
    def test_become(self):
        tasks = yaml.safe_load(PLAYBOOK.read_text())[0]["tasks"]
        (task,) = [t for t in tasks if t.get("name") == "Create access.log empty file (touch)"]
        self.assertTrue(task.get("become"))


if __name__ == "__main__":
    unittest.main()
