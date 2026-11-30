"""Lot VPN et réseau (issue #120) : capacités, LAN_NETWORK, yamtrack, alfred.

Contrats statiques sur les fichiers d'applications, plus un test réel du
SECRET de yamtrack (Ansible sur des dossiers fictifs, sans Docker).

Lancement : python3 tests/test_vpn_network.py
"""
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "includes/dockerapps"
ANSIBLE = Path(os.environ.get("ANSIBLE_PLAYBOOK") or shutil.which("ansible-playbook")
               or ROOT / "venv/bin/ansible-playbook").resolve()


def load(kind, app):
    return yaml.safe_load((APPS / kind / f"{app}.yml").read_text())


class VpnCapabilitiesTest(unittest.TestCase):
    def test_jackettvpn_has_net_admin_and_tun(self):
        info = load("vars", "jackettvpn")["specific_docker_info"]
        self.assertIn("NET_ADMIN", info["capabilities"])
        self.assertTrue(any(d.startswith("/dev/net/tun") for d in info["devices"]))
        self.assertNotIn("privileged", info)

    def test_transmissionvpn_has_net_admin_with_create_tun_device(self):
        data = load("vars", "transmissionvpn")
        self.assertEqual(data["pg_env"]["CREATE_TUN_DEVICE"], "true")
        self.assertIn("NET_ADMIN", data["specific_docker_info"]["capabilities"])


class LanNetworkTest(unittest.TestCase):
    def test_docker_network_is_allowed(self):
        for app in ("qbitorrentvpn", "rtorrentvpn"):
            with self.subTest(app=app):
                lan = load("vars", app)["pg_env"]["LAN_NETWORK"]
                self.assertIn("172.16.0.0/12", lan.split(","))


class YamtrackTest(unittest.TestCase):
    def test_redis_and_app_share_a_dedicated_network(self):
        tasks = load("pretasks", "yamtrack")
        redis = next(t for t in tasks if "Deploy redis" in t.get("name", ""))
        module = next(v for k, v in redis.items() if k.endswith("docker_container"))
        self.assertEqual([n["name"] for n in module["networks"]], ["yamtrack-net"])
        nets = [n["name"] for n in load("vars", "yamtrack")["specific_docker_info"]["networks"]]
        self.assertIn("yamtrack-net", nets)
        self.assertIn("traefik_proxy", nets)

    def test_secret_is_not_regenerated_each_install(self):
        text = (APPS / "pretasks/yamtrack.yml").read_text()
        self.assertIn("secret_key", text)
        for task in yaml.safe_load(text):
            if "openssl rand" in json.dumps(task):
                self.assertIn("when", task)

    @unittest.skipUnless(ANSIBLE.is_file(), "Ansible requis")
    def test_secret_is_generated_once_and_reused(self):
        self.check_secret(None)

    @unittest.skipUnless(ANSIBLE.is_file(), "Ansible requis")
    def test_existing_container_secret_is_kept(self):
        self.check_secret("secret-du-conteneur-existant")

    def check_secret(self, existing):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            bindir = tmp / "bin"
            bindir.mkdir()
            # docker factice : conteneur yamtrack existant (ou non).
            body = f"echo SECRET={existing}" if existing else "exit 1"
            (bindir / "docker").write_text(f"#!/bin/sh\n{body}\n")
            (bindir / "docker").chmod(0o755)
            keep = [t for t in load("pretasks", "yamtrack")
                    if "docker_" not in json.dumps(t.get("name", "")).lower()
                    and not any(k.endswith(("docker_network", "docker_container")) for k in t)]
            play = [{"hosts": "localhost", "gather_facts": False,
                     "vars": {"settings": {"storage": str(tmp / "s")}, "pgrole": "yamtrack"},
                     "tasks": keep + [{"debug": {"msg": "{{ random_key.stdout }}"}, "no_log": False}]}]
            pb = tmp / "play.yml"
            pb.write_text(yaml.safe_dump(play))
            env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}",
                       ANSIBLE_STDOUT_CALLBACK="json", ANSIBLE_LOCALHOST_WARNING="False")
            (tmp / "s").mkdir()

            def run():
                out = subprocess.run([str(ANSIBLE), str(pb), "-i", "localhost,", "-c", "local"],
                                     env=env, capture_output=True, text=True, cwd=tmp)
                self.assertEqual(out.returncode, 0, out.stdout + out.stderr)
                res = json.loads(out.stdout)
                return res["plays"][0]["tasks"][-1]["hosts"]["localhost"]["msg"]

            first = run()
            second = run()
            if existing:
                self.assertEqual(first, existing)
            else:
                self.assertEqual(len(first), 64)
            self.assertEqual(first, second)
            secret = tmp / "s/docker" / os.environ.get("USER", "") / "yamtrack/secret_key"
            self.assertEqual(stat.S_IMODE(secret.stat().st_mode), 0o600)


class AlfredTest(unittest.TestCase):
    def test_no_zurg_and_dry_run_announced(self):
        pre = (APPS / "pretasks/alfred.yml").read_text()
        self.assertNotIn("zurg", pre.lower())
        self.assertIn("DRY_RUN", pre)

    def test_posttask_has_no_emoji(self):
        text = (APPS / "posttasks/alfred.yml").read_text()
        self.assertEqual([c for c in text if ord(c) > 0x2000 and c not in "’“”–—…"], [])


if __name__ == "__main__":
    unittest.main()
