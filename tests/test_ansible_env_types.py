"""Les valeurs `env` transmises à docker_container sont toujours des chaînes.

Depuis ansible-core 2.19, une expression comme '{{ user.userid }}' conserve son
type natif : `user.userid` est stocké en entier dans account.yml (kwoodson.yedit),
et docker_container refuse alors l'option env (« Non-string value found for env
option »). Le déploiement générique normalise donc `docker_info.env`.

Les tâches réelles de generique.yml sont exécutées ; seul l'appel Docker est
remplacé par une vérification du type des valeurs.
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
ANSIBLE = Path(os.environ.get("ANSIBLE_PLAYBOOK") or shutil.which("ansible-playbook")
               or ROOT / "venv/bin/ansible-playbook")
APPS = ROOT / "includes/dockerapps"


def deploy_tasks():
    """Tâches de « Prepare docker info » à « Deploy container » incluse."""
    generic = yaml.safe_load((APPS / "vars/generique.yml").read_text())[0]
    names = [t.get("name", "") for t in generic["tasks"]]
    start = names.index("Prepare docker info")
    end = next(i for i, n in enumerate(names) if n.startswith("Deploy container"))
    tasks = json.loads(json.dumps(generic["tasks"][start:end + 1]))
    deploy = tasks[-1]
    del deploy["community.docker.docker_container"]
    deploy["ansible.builtin.assert"] = {
        "that": [
            "docker_info.env | dict2items | map(attribute='value') | reject('string') | list | length == 0",
        ],
        "fail_msg": "valeurs env non textuelles",
    }
    return tasks


@unittest.skipUnless(ANSIBLE.is_file(), "Ansible requis")
class EnvTypesTest(unittest.TestCase):
    def run_play(self, variables):
        play = [{"hosts": "localhost", "gather_facts": False,
                 "vars": variables, "tasks": deploy_tasks()}]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "play.json"
            path.write_text(json.dumps(play))
            return subprocess.run([str(ANSIBLE), "-i", "localhost,", "-c", "local", str(path)],
                                  capture_output=True, text=True, timeout=120)

    def base_vars(self, **extra):
        variables = {
            "pgrole": "fixture", "image": "fixture:local", "pg_labels": {},
            "docker_deploy_enabled": True,
            # Types réels d'account.yml : entiers et booléens.
            "user": {"userid": 1000, "groupid": 1000, "pass": 123456},
            "vpn": {"port": 51820},
        }
        variables.update(extra)
        return variables

    def test_rutorrent_env_with_integer_uid_is_stringified(self):
        pg_env = yaml.safe_load((APPS / "vars/rutorrent.yml").read_text())["pg_env"]
        result = self.run_play(self.base_vars(pg_env=pg_env))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_native_values_of_all_kinds_are_stringified(self):
        pg_env = {
            "UID": "{{ user.userid }}",
            "PASS": "{{ user.pass }}",
            "FLAG": "{{ true }}",
            "PORT": "{{ vpn.port }}",
            "TEXT": "valeur",
        }
        result = self.run_play(self.base_vars(pg_env=pg_env,
                                              specific_docker_info={"env": {"EXTRA": 42}}))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_quoted_false_disables_deployment(self):
        # Un fichier vars personnalisé peut contenir "false" entre guillemets.
        result = self.run_play(self.base_vars(pg_env={"UID": "{{ user.userid }}"},
                                              docker_deploy_enabled="false"))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        deploy = result.stdout.split("TASK [Deploy container")[1].split("PLAY RECAP")[0]
        self.assertIn("skipping", deploy, result.stdout)


class DirectEnvTest(unittest.TestCase):
    """Les appels docker_container directs n'injectent pas de valeur native connue."""

    def test_gluetun_port_is_stringified(self):
        text = (APPS / "pretasks/gluetun.yml").read_text()
        self.assertIn("vpn.port | string", text)

    def test_user_pass_is_stringified_in_direct_calls(self):
        # Hors vars/ (normalisé par generique.yml), une valeur `clé: "{{ user.pass }}"`
        # est transmise telle quelle : un mot de passe numérique serait un entier.
        raw = re.compile(r"""^\s*[\w.-]+:\s*["']?\{\{\s*user\.pass\s*\}\}["']?\s*$""")
        offenders = [
            f"{path.relative_to(ROOT)}:{line_no}"
            for path in sorted(APPS.rglob("*.yml")) if path.parent.name != "vars"
            for line_no, line in enumerate(path.read_text().splitlines(), 1)
            if raw.match(line)
        ]
        self.assertEqual(offenders, [])


if __name__ == "__main__":
    unittest.main()
