"""Issue #120, lot « fonctionnements cassés » (applications aux vars/pretasks/posttasks erronés).

Un test par défaut corrigé : wireguard, webdav, ubooquity, chevereto, syncthing,
emby, tautulli, subsonic, scrutiny, bazarr, nzbdav, seerr, prestashop.
(gluetun.sh est couvert par tests/bats/gluetun.bats.)

Les tâches sensibles sont exécutées pour de bon avec Ansible (sans Docker) sur des
dossiers fictifs ; le reste est un contrôle statique des fichiers.

Lancement : python3 tests/test_issue120_c2.py
"""
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import jinja2
import yaml

from auth_chain import auth_chain

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "includes/dockerapps"
ANSIBLE = Path(os.environ.get("ANSIBLE_PLAYBOOK") or shutil.which("ansible-playbook")
               or ROOT / "venv/bin/ansible-playbook")


def load(kind, app):
    return yaml.safe_load((APPS / kind / f"{app}.yml").read_text())


def text(kind, app):
    return (APPS / kind / f"{app}.yml").read_text()


def find_task(tasks, name):
    for task in tasks:
        if task.get("name") == name:
            return task
    raise AssertionError(f"tâche introuvable : {name}")


def render(template, **context):
    """Rend une chaîne Jinja avec un lookup('env', X) simplifié."""
    env = jinja2.Environment()
    env.globals["lookup"] = lambda kind, key: {"USER": "u", "HOME": "/home/u",
                                               "MYUID": "1234", "MYGID": "5678"}[key]
    return env.from_string(template).render(**context)


def run_play(tasks, variables, outputs):
    """Exécute des tâches en local ; `outputs` = {nom: expression} écrits en JSON."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        play_tasks = list(tasks)
        for name, expression in outputs.items():
            play_tasks.append({"ansible.builtin.copy": {
                "content": "{{ (" + expression + ") | to_json }}", "dest": str(tmp / name)}})
        playbook = [{"hosts": "localhost", "gather_facts": False,
                     "vars": dict(variables, ansible_become=False), "tasks": play_tasks}]
        (tmp / "play.yml").write_text(yaml.safe_dump(playbook, allow_unicode=True))
        env = dict(os.environ, MYUID="1234", MYGID="5678", ANSIBLE_NOCOLOR="1",
                   ANSIBLE_HOME=str(tmp / "home"))
        result = subprocess.run([str(ANSIBLE), "-i", "localhost,", "-c", "local", str(tmp / "play.yml")],
                                capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL,
                                cwd=str(tmp))
        assert result.returncode == 0, result.stdout + result.stderr
        return {name: json.loads((tmp / name).read_text()) for name in outputs}


class StaticFixesTest(unittest.TestCase):
    def test_wireguard_has_no_radarr_port_and_no_web_route(self):
        data = load("vars", "wireguard")
        self.assertNotEqual(data.get("intport"), "7878")
        self.assertIs(data.get("traefik_labels_enabled"), False)
        self.assertIn("51820:51820/udp", data["specific_docker_info"]["ports"])

    def test_webdav_declares_its_internal_port(self):
        data = load("vars", "webdav")
        self.assertEqual(data["intport"], "8080")
        labels = data["specific_docker_info"]["labels"]
        self.assertEqual(labels["traefik.http.services.webdav-svc.loadbalancer.server.port"], "{{ intport }}")

    def test_chevereto_mounts_the_php_ini_it_writes(self):
        written = {
            Path(task["blockinfile"]["path"]).name
            for task in load("pretasks", "chevereto")
            if "blockinfile" in task
        }
        self.assertEqual(written, {"chevereto-php.ini"})
        volumes = load("vars", "chevereto")["pg_volumes"]
        self.assertTrue(any("chevereto-php.ini:/config/php/php-local.ini" in v for v in volumes), volumes)

    def test_syncthing_pretask_uses_the_storage_setting(self):
        content = text("pretasks", "syncthing")
        self.assertNotIn('"opt/seedbox', content)
        path = load("pretasks", "syncthing")[0]["stat"]["path"]
        self.assertTrue(path.startswith("{{ settings.storage }}/docker/"), path)
        post = text("posttasks", "syncthing")
        # Le pretask teste le fichier que le posttask modifie.
        self.assertIn(path.split("}}", 1)[1], post)
        self.assertEqual(path, "{{ settings.storage }}/docker/{{ lookup('env','USER') }}/{{pgrole}}/config/config.xml")

    def test_emby_pretask_and_posttask_check_the_same_file(self):
        pre = load("pretasks", "emby")[0]["stat"]["path"]
        waited = [t for t in load("posttasks", "emby")[0]["block"] if "wait_for" in t and "path" in t["wait_for"]]
        self.assertEqual(len(waited), 1)
        self.assertEqual(pre, waited[0]["wait_for"]["path"])
        self.assertTrue(pre.endswith("/config/config/system.xml"), pre)

    def test_tautulli_logs_come_from_the_plex_config_volume(self):
        plex_volumes = (APPS / "templates/plex/defaults/main.yml").read_text()
        self.assertIn("/plex/config:/config:rw", plex_volumes)
        logs = [v for v in load("vars", "tautulli")["pg_volumes"] if v.endswith(":/logs")]
        self.assertEqual(len(logs), 1)
        self.assertIn("/plex/config/Library/Application Support/Plex Media Server/Logs", logs[0])
        self.assertNotIn("/plex/database/", logs[0])

    def test_subsonic_music_path_is_valid(self):
        volume = [v for v in load("vars", "subsonic")["pg_volumes"] if v.endswith(":/music:ro")][0]
        self.assertNotIn("}}}", volume)
        self.assertEqual(render(volume), "/home/u/Medias/Musiques:/music:ro")

    def test_scrutiny_has_no_hardcoded_disk(self):
        content = text("vars", "scrutiny")
        self.assertNotIn("/dev/sda", content)
        self.assertIn("scrutiny_devices", content)

    def test_bazarr_mounts_mnt_like_sonarr_and_radarr(self):
        mnt = "/mnt:/mnt:rshared,rw"
        for app in ("sonarr", "radarr", "bazarr"):
            self.assertIn(mnt, load("vars", app)["pg_volumes"], app)

    def test_nzbdav_rclone_uses_the_real_user(self):
        content = text("pretasks", "nzbdav")
        self.assertNotIn("--uid=1000", content)
        self.assertNotIn("--gid=1000", content)
        self.assertIn("--uid={{ lookup('env','MYUID') }}", content)
        self.assertIn("--gid={{ lookup('env','MYGID') }}", content)

    def test_seerr_chown_uses_the_real_user(self):
        task = load("posttasks", "seerr")[0]["ansible.builtin.file"]
        self.assertEqual(task["owner"], "{{ lookup('env','MYUID') }}")
        self.assertEqual(task["group"], "{{ lookup('env','MYGID') }}")


class UbooquityRoutesTest(unittest.TestCase):
    TEMPLATE = APPS / "templates/generique/traefik_labels.yml.j2"

    def labels(self, auth="basique"):
        data = load("vars", "ubooquity")
        context = dict(data, sub={"ubooquity": {"ubooquity": "livres", "auth": auth}}, sub_enabled=True,
                       auth_enabled=True, user={"domain": "ex.org"}, oauth2proxy_enabled=False)
        context["ssd_auth_chain"] = auth_chain("ubooquity", context["sub"], oauth=(auth == "oauth"))  # ancien service présent
        return yaml.safe_load(render(self.TEMPLATE.read_text(), **context))

    def test_library_is_the_main_route_and_admin_has_its_own(self):
        labels = self.labels()
        self.assertEqual(labels["traefik.http.services.ubooquity-svc.loadbalancer.server.port"], "2202")
        self.assertEqual(labels["traefik.http.services.ubooquity-admin-svc.loadbalancer.server.port"], "2203")
        rule = labels["traefik.http.routers.ubooquity-admin-rtr.rule"]
        self.assertIn("Host(`livres.ex.org`)", rule)
        self.assertIn("PathPrefix(`/ubooquity/admin`)", rule)
        self.assertEqual(labels["traefik.http.routers.ubooquity-admin-rtr.service"], "ubooquity-admin-svc")

    def test_admin_keeps_the_authentication_of_the_host(self):
        for auth, chain in (("basique", "chain-basic-auth@file"), ("oauth", "chain-oauth@file")):
            labels = self.labels(auth)
            self.assertEqual(labels["traefik.http.routers.ubooquity-rtr.middlewares"], chain)
            self.assertEqual(labels["traefik.http.routers.ubooquity-admin-rtr.middlewares"], chain)

    def test_admin_router_wins_over_the_main_one(self):
        labels = self.labels()
        self.assertGreater(int(labels["traefik.http.routers.ubooquity-admin-rtr.priority"]), 20)

    def test_apps_without_extra_routes_are_unchanged(self):
        context = dict(pgrole="radarr", intport="7878", sub={"radarr": {"radarr": "r", "auth": "basique"}},
                       sub_enabled=True, auth_enabled=True, user={"domain": "ex.org"}, extra_labels="",
                       oauth2proxy_enabled=False, ssd_auth_chain="chain-basic-auth@file")
        labels = yaml.safe_load(render(self.TEMPLATE.read_text(), **context))
        self.assertEqual([k for k in labels if "admin" in k], [])


@unittest.skipUnless(ANSIBLE.is_file(), "Ansible requis")
class AnsibleBehaviourTest(unittest.TestCase):
    def test_scrutiny_devices_are_detected_not_hardcoded(self):
        pre = load("pretasks", "scrutiny")
        tasks = [{"ansible.builtin.include_vars": {"file": str(APPS / "vars/scrutiny.yml")}}] + pre
        out = run_play(tasks, {}, {"devices": "specific_docker_info.devices"})["devices"]
        expected = sorted(f"/dev/{p.name}" for p in Path("/sys/block").iterdir()
                          if re.fullmatch(r"sd[a-z]{1,2}|hd[a-z]|nvme\d+n\d+", p.name)
                          and Path(f"/dev/{p.name}").is_block_device())
        self.assertEqual(sorted(out), expected)

    def test_scrutiny_without_pretask_facts_has_no_device(self):
        tasks = [{"ansible.builtin.include_vars": {"file": str(APPS / "vars/scrutiny.yml")}}]
        out = run_play(tasks, {}, {"devices": "specific_docker_info.devices"})["devices"]
        self.assertEqual(out, [])

    def test_nzbdav_reinstall_updates_credentials_and_keeps_other_remotes(self):
        task = find_task(load("pretasks", "nzbdav"), "Set nzbdav remote in rclone.conf")
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "rclone.conf"
            conf.write_text("[zurg]\ntype = webdav\nurl = http://localhost:9999/dav\n\n"
                            "[nzbdav]\ntype = webdav\nurl = http://nzbdav:3000\nvendor = other\n"
                            "user = ancien\npass = ANCIENPASS\n\n[autre]\ntype = http\n")
            task = dict(task)
            module = dict(task["community.general.ini_file"], path=str(conf))
            task["community.general.ini_file"] = module
            run_play([task], {"login": {"user_input": "nouveau"}, "obscure_pw": {"stdout": "NOUVEAUPASS\n"}}, {})
            content = conf.read_text()
        self.assertIn("user = nouveau", content)
        self.assertIn("pass = NOUVEAUPASS", content)
        self.assertNotIn("ancien", content)
        self.assertNotIn("ANCIENPASS", content)
        self.assertEqual(content.count("[nzbdav]"), 1)
        self.assertIn("[zurg]\ntype = webdav\nurl = http://localhost:9999/dav", content)
        self.assertIn("[autre]\ntype = http", content)

    def test_nzbdav_remote_is_created_when_missing(self):
        task = find_task(load("pretasks", "nzbdav"), "Set nzbdav remote in rclone.conf")
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "rclone.conf"
            task = dict(task)
            task["community.general.ini_file"] = dict(task["community.general.ini_file"], path=str(conf))
            run_play([task], {"login": {"user_input": "bob"}, "obscure_pw": {"stdout": "XYZ"}}, {})
            content = conf.read_text()
        self.assertIn("[nzbdav]", content)
        self.assertIn("url = http://nzbdav:3000", content)
        self.assertIn("user = bob", content)

    def legacy(self, rc, stdout_lines):
        pre = load("pretasks", "prestashop")
        task = find_task(pre, "Détecter une installation sans volume")
        variables = {"prestashop_mounts": {"rc": rc, "stdout_lines": stdout_lines}}
        return run_play([task], variables, {"legacy": "prestashop_legacy | bool"})["legacy"]

    def test_prestashop_without_volume_is_detected_as_existing(self):
        self.assertTrue(self.legacy(0, []))
        self.assertTrue(self.legacy(0, ["volume:/var/lib/something"]))

    def test_prestashop_new_or_already_migrated_gets_the_volume(self):
        self.assertFalse(self.legacy(1, []))  # conteneur absent : installation neuve
        self.assertFalse(self.legacy(0, ["bind:/var/www/html"]))

    def container_args(self, legacy):
        pre = load("pretasks", "prestashop")
        env_task = find_task(pre, "Setting PG ENV")
        container = dict(find_task(pre, "Create and start prestashop container")["docker_container"])
        show = {"ansible.builtin.set_fact": {"volumes_out": container["volumes"], "env_out": container["env"]}}
        variables = {"prestashop_legacy": legacy, "user": {"name": "u", "domain": "ex.org"},
                     "settings": {"storage": "/s"}, "sub_enabled": False, "sub": {}}
        return run_play([env_task, show], variables, {"volumes": "volumes_out | default('OMITTED')", "env": "env_out"})

    def test_prestashop_new_install_persists_the_shop_and_passes_pg_env(self):
        out = self.container_args(False)
        self.assertEqual(out["volumes"], ["/s/docker/u/prestashop/html:/var/www/html"])
        self.assertEqual(out["env"]["PS_LANGUAGE"], "fr")
        self.assertEqual(out["env"]["PS_ENABLE_SSL"], "1")
        self.assertEqual(out["env"]["PS_DOMAIN"], "prestashop.ex.org")
        self.assertEqual(out["env"]["PUID"], "1234")

    def test_prestashop_existing_install_is_not_recreated(self):
        out = self.container_args(True)
        self.assertEqual(out["volumes"], "OMITTED")  # paramètre omis : pas de recréation
        self.assertEqual(out["env"], {"PUID": "1234", "PGID": "5678"})


if __name__ == "__main__":
    unittest.main()
