"""db-<app> garde la version majeure de PostgreSQL de ses données.

L'image `postgres` sans version suit la dernière version majeure ; depuis la 18,
elle refuse de démarrer sur des données d'une autre version ou sur un montage
/var/lib/postgresql/data. postgresql_layout.yml choisit l'image et le montage
selon les données présentes. Les tâches réelles sont exécutées sur des
dossiers fictifs, sans Docker.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
ANSIBLE = Path(os.environ.get("ANSIBLE_PLAYBOOK") or shutil.which("ansible-playbook")
               or ROOT / "venv/bin/ansible-playbook")
LAYOUT = ROOT / "includes/dockerapps/templates/generique/postgresql_layout.yml"


@unittest.skipUnless(ANSIBLE.is_file(), "Ansible requis")
class PostgresLayoutTest(unittest.TestCase):
    def choose(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "db-fixture"
            db.mkdir()
            for rel, content in files.items():
                path = db / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content + "\n")
            tasks = yaml.safe_load(LAYOUT.read_text())
            tasks.append({"name": "Résultat", "ansible.builtin.debug": {
                "msg": "CHOIX={{ postgres_image }}|{{ postgres_mount }}"}})
            play = [{"hosts": "localhost", "gather_facts": False,
                     "vars": {"pgrole": "fixture", "pg_db_dir": str(db),
                              "settings": {"storage": tmp}, "ansible_become": False},
                     "tasks": tasks}]
            path = Path(tmp) / "play.json"
            path.write_text(json.dumps(play))
            result = subprocess.run([str(ANSIBLE), "-i", "localhost,", "-c", "local", str(path)],
                                    capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            line = next(l for l in result.stdout.splitlines() if "CHOIX=" in l)
            image, mount = line.split("CHOIX=")[1].rstrip('"').split("|")
            return image, mount.replace(str(db), "<db>")

    def test_new_install_gets_current_major_on_parent_mount(self):
        image, mount = self.choose({})
        self.assertRegex(image, r"^postgres:\d+$")
        self.assertGreaterEqual(int(image.split(":")[1]), 18)
        self.assertEqual(mount, "<db>:/var/lib/postgresql")

    def test_legacy_template_layout_keeps_its_version_and_data_mount(self):
        # kresus : données directement dans le dossier, monté sur .../data.
        image, mount = self.choose({"PG_VERSION": "16", "base/1/PG_VERSION": "16"})
        self.assertEqual((image, mount), ("postgres:16", "<db>:/var/lib/postgresql/data"))

    def test_legacy_posttask_layout_keeps_its_version(self):
        # ttrss / mattermost avant la 18 : PGDATA = /var/lib/postgresql/data.
        image, mount = self.choose({"data/PG_VERSION": "15", "data/base/5/PG_VERSION": "15"})
        self.assertEqual((image, mount), ("postgres:15", "<db>:/var/lib/postgresql"))

    def test_18_plus_layout_is_not_upgraded_by_a_newer_image(self):
        image, mount = self.choose({"18/docker/PG_VERSION": "18", "18/docker/base/1/PG_VERSION": "18"})
        self.assertEqual((image, mount), ("postgres:18", "<db>:/var/lib/postgresql"))


class PostgresHooksTest(unittest.TestCase):
    def test_single_implementation_without_floating_image(self):
        posttask = (ROOT / "includes/dockerapps/posttasks/postgresql.yml").read_text()
        self.assertIn("templates/generique/postgresql.yml", posttask)
        self.assertNotIn("docker_container", posttask)
        template = (ROOT / "includes/dockerapps/templates/generique/postgresql.yml").read_text()
        self.assertNotRegex(template, r"image:\s*['\"]?postgres['\"]?\s*$")


if __name__ == "__main__":
    unittest.main()
