"""Tests hors ligne du changement de domaine sans réinstallation.

Docker est remplacé par un faux client en mémoire : aucun conteneur réel
n'est créé ni modifié.
"""
from __future__ import annotations

import copy
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

MODULE_PATH = (
    Path(__file__).resolve().parents[1]
    / "includes" / "config" / "scripts" / "domain_migrate.py"
)


def load_module():
    spec = importlib.util.spec_from_file_location("domain_migrate", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


dm = load_module()


def make_container(name, cid, labels=None, env=None, mode="traefik_proxy",
                   networks=None, mounts=None, binds=None, running=True,
                   image="img:latest", image_id="sha256:aaa", health=None, cmd=None):
    nets = networks if networks is not None else (
        {} if mode in ("host", "none") or mode.startswith("container:")
        else {mode: {"Aliases": [cid[:12], name], "IPAMConfig": None, "Links": None}})
    state = {"Status": "running" if running else "exited", "Running": running}
    if health:
        state["Health"] = {"Status": health}
    return {
        "Id": cid,
        "Name": "/" + name,
        "Image": image_id,
        "Config": {
            "Hostname": cid[:12],
            "Image": image,
            "Labels": labels or {},
            "Env": env or [],
            "Cmd": cmd,
            "Entrypoint": None,
            "ExposedPorts": {"80/tcp": {}},
        },
        "HostConfig": {
            "NetworkMode": mode,
            "Binds": binds,
            "RestartPolicy": {"Name": "unless-stopped", "MaximumRetryCount": 0},
        },
        "NetworkSettings": {"Networks": nets},
        "Mounts": mounts or [],
        "State": state,
    }


class FakeClient:
    """Faux APIClient Docker, suffisant pour les commandes du script."""

    def __init__(self, containers, fail_start=()):
        self.store = {c["Id"]: copy.deepcopy(c) for c in containers}
        self.fail_start = set(fail_start)
        self.counter = 0
        self.created_bodies = {}
        self.connected = []

    def _find(self, ref):
        ref = ref.lstrip("/")
        for cid, c in self.store.items():
            if cid == ref or cid.startswith(ref) and len(ref) >= 12 or c["Name"].lstrip("/") == ref:
                return c
        raise KeyError(ref)

    def containers(self, all=False):
        return [{"Id": cid} for cid in self.store]

    def inspect_container(self, ref):
        return copy.deepcopy(self._find(ref))

    def inspect_image(self, tag):
        return {"Id": "sha256:aaa"}

    def rename(self, ref, name):
        target = self._find(ref)
        for c in self.store.values():
            if c is not target and c["Name"].lstrip("/") == name:
                raise RuntimeError("nom déjà utilisé")
        target["Name"] = "/" + name

    def update_container(self, ref, restart_policy=None):
        self._find(ref)["HostConfig"]["RestartPolicy"] = restart_policy

    def stop(self, ref, timeout=10):
        c = self._find(ref)
        c["State"] = {"Status": "exited", "Running": False}

    def start(self, ref):
        c = self._find(ref)
        if c["Name"].lstrip("/") in self.fail_start and c["Id"].startswith("new"):
            c["State"] = {"Status": "exited", "Running": False}
            return
        c["State"] = {"Status": "running", "Running": True}

    def remove_container(self, ref, force=False):
        del self.store[self._find(ref)["Id"]]

    def create_container_from_config(self, body, name=None):
        for c in self.store.values():
            if c["Name"].lstrip("/") == name:
                raise RuntimeError("nom déjà utilisé")
        self.counter += 1
        cid = f"new{self.counter:061d}"
        self.created_bodies[name] = body
        config = {k: v for k, v in body.items() if k not in ("HostConfig", "NetworkingConfig")}
        self.store[cid] = {
            "Id": cid,
            "Name": "/" + name,
            "Image": body["Image"],
            "Config": config,
            "HostConfig": body["HostConfig"],
            "NetworkSettings": {"Networks": dict((body.get("NetworkingConfig") or {}).get("EndpointsConfig") or {})},
            "Mounts": [],
            "State": {"Status": "created", "Running": False},
        }
        return {"Id": cid}

    def connect_container_to_network(self, cid, net, **kwargs):
        self.connected.append((cid, net, kwargs))

    def logs(self, cid, tail=5):
        return b""

    def names(self):
        return sorted(c["Name"].lstrip("/") for c in self.store.values())


class ReplaceDomainTests(unittest.TestCase):
    def test_subdomain_is_replaced(self):
        self.assertEqual(dm.replace_domain("Host(`plex.exemple.fr`)", "exemple.fr", "neuf.com"),
                         "Host(`plex.neuf.com`)")

    def test_longer_domain_is_not_touched(self):
        value = "Host(`plex.monexemple.fr`)"
        self.assertEqual(dm.replace_domain(value, "exemple.fr", "neuf.com"), value)

    def test_domain_followed_by_label_is_not_touched(self):
        value = "https://exemple.fr.autre.com/"
        self.assertEqual(dm.replace_domain(value, "exemple.fr", "neuf.com"), value)

    def test_case_insensitive_and_url(self):
        self.assertEqual(dm.replace_domain("https://Plex.EXEMPLE.FR/web", "exemple.fr", "neuf.com"),
                         "https://Plex.neuf.com/web")

    def test_new_domain_under_old_is_idempotent(self):
        once = dm.replace_domain("plex.exemple.fr", "exemple.fr", "seed.exemple.fr")
        self.assertEqual(once, "plex.seed.exemple.fr")
        self.assertEqual(dm.replace_domain(once, "exemple.fr", "seed.exemple.fr"), once)

    def test_old_domain_under_new(self):
        self.assertEqual(dm.replace_domain("plex.seed.exemple.fr", "seed.exemple.fr", "exemple.fr"),
                         "plex.exemple.fr")

    def test_regex_rule_from_middlewares(self):
        value = "HostRegexp(`^[a-z0-9-]+[.]exemple.fr$`)"
        self.assertEqual(dm.replace_domain(value, "exemple.fr", "neuf.com"),
                         "HostRegexp(`^[a-z0-9-]+[.]neuf.com$`)")


class TransformTests(unittest.TestCase):
    def test_labels_env_and_cmd(self):
        config = {
            "Labels": {
                "traefik.http.routers.a.rule": "Host(`a.exemple.fr`)",
                "com.docker.compose.project.config_files": "/x/exemple.fr/compose.yml",
            },
            "Env": ["URL=https://a.exemple.fr", "TZ=Europe/Paris"],
            "Cmd": ["--domain=exemple.fr"],
        }
        result, changed = dm.transform_config(config, "exemple.fr", "neuf.com")
        self.assertEqual(result["Labels"]["traefik.http.routers.a.rule"], "Host(`a.neuf.com`)")
        self.assertEqual(result["Labels"]["com.docker.compose.project.config_files"],
                         "/x/exemple.fr/compose.yml")
        self.assertEqual(result["Env"], ["URL=https://a.neuf.com", "TZ=Europe/Paris"])
        self.assertEqual(result["Cmd"], ["--domain=neuf.com"])
        self.assertEqual(changed, ["labels", "env", "cmd"])
        self.assertEqual(config["Env"][0], "URL=https://a.exemple.fr")  # original intact

    def test_set_env_only_for_existing_variables(self):
        config = {"Env": ["CF_API_KEY=ancienne", "TZ=Europe/Paris"]}
        result, changed = dm.transform_config(config, "exemple.fr", "neuf.com",
                                              {"CF_API_KEY": "nouvelle", "CF_API_EMAIL": "x"})
        self.assertEqual(result["Env"], ["CF_API_KEY=nouvelle", "TZ=Europe/Paris"])
        self.assertEqual(changed, ["env"])

    def test_unrelated_container_is_unchanged(self):
        _, changed = dm.transform_config({"Labels": {"a": "b"}, "Env": ["X=1"]}, "exemple.fr", "neuf.com")
        self.assertEqual(changed, [])


class PlanTests(unittest.TestCase):
    def test_selection_dependents_and_order(self):
        containers = [
            make_container("vpn", "v" * 64, labels={
                "traefik.http.routers.qb.rule": "Host(`qbit.exemple.fr`)"}),
            make_container("qbit", "q" * 64, mode="container:" + "v" * 64),
            make_container("db", "d" * 64),
            make_container("plex", "p" * 64, labels={
                "traefik.http.routers.plex.rule": "Host(`plex.exemple.fr`) || Host(`exemple.fr`)"}),
            make_container("plex__ssdv2_old", "o" * 64, labels={
                "traefik.http.routers.plex.rule": "Host(`plex.exemple.fr`)"}),
        ]
        plan = dm.build_plan(containers, "exemple.fr", "neuf.com")
        names = [c["name"] for c in plan["containers"]]
        self.assertEqual(set(names), {"vpn", "qbit", "plex"})
        self.assertLess(names.index("vpn"), names.index("qbit"))
        self.assertEqual(plan["hosts"], ["neuf.com", "plex.neuf.com", "qbit.neuf.com"])
        qbit = next(c for c in plan["containers"] if c["name"] == "qbit")
        self.assertEqual(qbit["parent"], "vpn")
        self.assertIn("réseau partagé", qbit["reason"])


class CreateBodyTests(unittest.TestCase):
    def test_anonymous_volume_is_reattached(self):
        attrs = make_container("relay", "r" * 64, binds=["/data:/data"], mounts=[
            {"Type": "bind", "Source": "/data", "Destination": "/data"},
            {"Type": "volume", "Name": "abc123", "Destination": "/var/lib/x", "RW": True},
            {"Type": "volume", "Name": "ro1", "Destination": "/ro", "RW": False},
        ])
        body, _ = dm.build_create_body(attrs, "exemple.fr", "neuf.com", "img:latest")
        self.assertEqual(body["HostConfig"]["Binds"], ["/data:/data", "abc123:/var/lib/x", "ro1:/ro:ro"])
        self.assertNotIn("Hostname", body)

    def test_custom_hostname_is_kept(self):
        attrs = make_container("a", "a" * 64)
        attrs["Config"]["Hostname"] = "monserveur"
        body, _ = dm.build_create_body(attrs, "exemple.fr", "neuf.com", "img")
        self.assertEqual(body["Hostname"], "monserveur")

    def test_shared_network_points_to_new_parent(self):
        attrs = make_container("qbit", "q" * 64, mode="container:" + "v" * 64)
        body, extra = dm.build_create_body(attrs, "exemple.fr", "neuf.com", "img",
                                           parent_ids={"v" * 64: "n" * 64})
        self.assertEqual(body["HostConfig"]["NetworkMode"], "container:" + "n" * 64)
        self.assertNotIn("ExposedPorts", body)
        self.assertNotIn("Hostname", body)
        self.assertNotIn("NetworkingConfig", body)
        self.assertEqual(extra, [])

    def test_multiple_networks(self):
        attrs = make_container("a", "a" * 64, networks={
            "traefik_proxy": {"Aliases": ["a" * 12, "a"], "IPAMConfig": None},
            "backend": {"Aliases": ["db-alias"], "IPAMConfig": {"IPv4Address": "172.20.0.5"}},
        })
        body, extra = dm.build_create_body(attrs, "exemple.fr", "neuf.com", "img")
        self.assertEqual(body["NetworkingConfig"]["EndpointsConfig"], {"traefik_proxy": {"Aliases": ["a"]}})
        self.assertEqual(extra, [("backend", {"Aliases": ["db-alias"], "IPAMConfig": {"IPv4Address": "172.20.0.5"}})])

    def test_host_network(self):
        attrs = make_container("agent", "g" * 64, mode="host")
        body, extra = dm.build_create_body(attrs, "exemple.fr", "neuf.com", "img")
        self.assertNotIn("NetworkingConfig", body)
        self.assertEqual(extra, [])

    def test_image_tag_moved_uses_exact_id(self):
        attrs = make_container("a", "a" * 64, image="img:latest", image_id="sha256:old")
        client = mock.Mock()
        client.inspect_image.return_value = {"Id": "sha256:new"}
        self.assertEqual(dm.resolve_image(client, attrs), "sha256:old")
        client.inspect_image.return_value = {"Id": "sha256:old"}
        self.assertEqual(dm.resolve_image(client, attrs), "img:latest")


class ApplyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.rules = root / "rules"
        self.rules.mkdir()
        (self.rules / "middlewares.toml").write_text('rule = "Host(`auth.exemple.fr`)"\n')
        (self.rules / "autre.toml").write_text('rule = "Host(`x.autre.com`)"\n')
        self.config = {
            "old": "exemple.fr",
            "new": "neuf.com",
            "journal": str(root / "conf" / "domain-change.json"),
            "rules_dir": str(self.rules),
            "backup_dir": str(root / "conf" / "backup"),
        }
        patcher = mock.patch.object(dm, "START_GRACE", 0)
        patcher.start()
        self.addCleanup(patcher.stop)

    def containers(self):
        return [
            make_container("vpn", "v" * 64, labels={"traefik.http.routers.q.rule": "Host(`q.exemple.fr`)"}),
            make_container("qbit", "q" * 64, mode="container:" + "v" * 64),
            make_container("plex", "p" * 64, labels={"traefik.http.routers.p.rule": "Host(`plex.exemple.fr`)"}),
            make_container("stopped", "s" * 64, running=False,
                           labels={"traefik.http.routers.s.rule": "Host(`s.exemple.fr`)"}),
            make_container("db", "d" * 64),
        ]

    def test_apply_then_finish(self):
        client = FakeClient(self.containers())
        result = dm.cmd_apply(client, self.config)
        self.assertEqual(sorted(result["done"]), ["plex", "qbit", "stopped", "vpn"])
        self.assertEqual(result["failed"], [])
        # anciens conteneurs mis de côté, arrêtés, sans redémarrage automatique
        old = client.inspect_container("p" * 64)
        self.assertEqual(old["Name"], "/plex" + dm.OLD_SUFFIX)
        self.assertFalse(old["State"]["Running"])
        self.assertEqual(old["HostConfig"]["RestartPolicy"], {"Name": "no"})
        # nouveau conteneur : même nom, nouveau domaine, démarré
        new = client.inspect_container("plex")
        self.assertEqual(new["Config"]["Labels"]["traefik.http.routers.p.rule"], "Host(`plex.neuf.com`)")
        self.assertTrue(new["State"]["Running"])
        self.assertEqual(new["HostConfig"]["RestartPolicy"]["Name"], "unless-stopped")
        # réseau partagé vers le nouveau vpn
        new_vpn = client.inspect_container("vpn")
        self.assertEqual(client.inspect_container("qbit")["HostConfig"]["NetworkMode"],
                         "container:" + new_vpn["Id"])
        # conteneur arrêté : recréé mais pas démarré
        self.assertFalse(client.inspect_container("stopped")["State"]["Running"])
        # db non touchée
        self.assertEqual(client.inspect_container("db")["Id"], "d" * 64)
        # fichiers de règles
        self.assertIn("auth.neuf.com", (self.rules / "middlewares.toml").read_text())
        self.assertIn("x.autre.com", (self.rules / "autre.toml").read_text())
        self.assertEqual(result["files"], [str(self.rules / "middlewares.toml")])

        finished = dm.cmd_finish(client, self.config)
        self.assertEqual(finished["errors"], [])
        self.assertEqual(client.names(), ["db", "plex", "qbit", "stopped", "vpn"])
        self.assertFalse(Path(self.config["journal"]).exists())

    def test_failed_start_restores_old_container(self):
        client = FakeClient(self.containers(), fail_start={"plex"})
        result = dm.cmd_apply(client, self.config)
        self.assertEqual([f["name"] for f in result["failed"]], ["plex"])
        plex = client.inspect_container("plex")
        self.assertEqual(plex["Id"], "p" * 64)
        self.assertTrue(plex["State"]["Running"])
        self.assertEqual(plex["HostConfig"]["RestartPolicy"]["Name"], "unless-stopped")
        self.assertIn("vpn", result["done"])

    def test_rollback_restores_everything(self):
        client = FakeClient(self.containers())
        dm.cmd_apply(client, self.config)
        result = dm.cmd_rollback(client, self.config)
        self.assertEqual(result["errors"], [])
        for name, cid in (("vpn", "v"), ("qbit", "q"), ("plex", "p"), ("stopped", "s")):
            self.assertEqual(client.inspect_container(name)["Id"], cid * 64)
        self.assertTrue(client.inspect_container("plex")["State"]["Running"])
        self.assertFalse(client.inspect_container("stopped")["State"]["Running"])
        self.assertIn("auth.exemple.fr", (self.rules / "middlewares.toml").read_text())
        self.assertFalse(Path(self.config["journal"]).exists())
        self.assertEqual(client.names(), ["db", "plex", "qbit", "stopped", "vpn"])

    def test_partial_rollback_is_tracked(self):
        client = FakeClient(self.containers())
        dm.cmd_apply(client, self.config)
        original = dm.restore_one

        def flaky(client_, item):
            if item["name"] == "plex":
                raise RuntimeError("panne")
            return original(client_, item)

        with mock.patch.object(dm, "restore_one", flaky):
            result = dm.cmd_rollback(client, self.config)
        self.assertEqual([e["name"] for e in result["errors"]], ["plex"])
        journal = json.loads(Path(self.config["journal"]).read_text())
        self.assertEqual({i["name"]: i["status"] for i in journal["items"]}["vpn"], "restored")
        # ni reprise ni validation ne doivent toucher aux conteneurs restaurés
        with self.assertRaises(dm.MigrationError):
            dm.cmd_apply(client, self.config)
        with self.assertRaises(dm.MigrationError):
            dm.cmd_finish(client, self.config)
        self.assertEqual(client.inspect_container("vpn")["Id"], "v" * 64)
        self.assertIsNotNone(client.inspect_container("p" * 64))
        # deuxième annulation : termine plex
        result = dm.cmd_rollback(client, self.config)
        self.assertEqual(result["errors"], [])
        self.assertEqual(client.inspect_container("plex")["Id"], "p" * 64)
        self.assertFalse(Path(self.config["journal"]).exists())

    def test_rollback_restarts_parent_before_dependent(self):
        client = FakeClient(self.containers())
        dm.cmd_apply(client, self.config)
        order = []
        original = dm.restore_one

        def spy(client_, item):
            order.append(item["name"])
            return original(client_, item)

        with mock.patch.object(dm, "restore_one", spy):
            dm.cmd_rollback(client, self.config)
        self.assertLess(order.index("vpn"), order.index("qbit"))

    def test_resume_after_interruption(self):
        client = FakeClient(self.containers())
        original = dm.migrate_one
        calls = {"n": 0}

        def interrupted(client_, item, *args, **kwargs):
            calls["n"] += 1
            if calls["n"] == 2:
                # simulation d'une coupure : ancien conteneur mis de côté,
                # nouveau créé à moitié, puis arrêt brutal du script
                client_.rename(item["old_id"], item["name"] + dm.OLD_SUFFIX)
                item.update(status="parked", was_running=True, health="",
                            restart_policy={"Name": "unless-stopped"})
                client_.create_container_from_config({"Image": "x", "HostConfig": {}}, name=item["name"])
                raise KeyboardInterrupt
            return original(client_, item, *args, **kwargs)

        with mock.patch.object(dm, "migrate_one", interrupted):
            with self.assertRaises(KeyboardInterrupt):
                dm.cmd_apply(client, self.config)
        journal = json.loads(Path(self.config["journal"]).read_text())
        self.assertEqual(journal["items"][0]["status"], "done")

        result = dm.cmd_apply(client, self.config)
        self.assertEqual(result["failed"], [])
        self.assertEqual(sorted(result["done"]), ["plex", "qbit", "stopped", "vpn"])
        dm.cmd_finish(client, self.config)
        self.assertEqual(client.names(), ["db", "plex", "qbit", "stopped", "vpn"])

    def test_other_migration_in_progress_is_refused(self):
        client = FakeClient(self.containers(), fail_start={"plex"})
        dm.cmd_apply(client, self.config)
        other = dict(self.config, new="autre.org")
        with self.assertRaises(dm.MigrationError):
            dm.cmd_apply(client, other)


class ScanTests(unittest.TestCase):
    def test_scan_lists_text_files_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "app" / "config").mkdir(parents=True)
            (root / "app" / "config" / "settings.json").write_text('{"url": "https://app.exemple.fr"}')
            (root / "app" / "config" / "other.json").write_text('{"url": "https://app.monexemple.fr"}')
            (root / "app" / "data.db").write_text("exemple.fr")
            (root / "app" / "Cache").mkdir()
            (root / "app" / "Cache" / "x.txt").write_text("exemple.fr")
            (root / "app" / "bin.dat").write_bytes(b"\x00exemple.fr")
            found = dm.scan_files(str(root), "exemple.fr")
            self.assertEqual(found, [str(root / "app" / "config" / "settings.json")])


class MainTests(unittest.TestCase):
    def test_missing_parameter(self):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump({"old": "a.fr"}, handle)
        self.addCleanup(os.unlink, handle.name)
        self.assertEqual(dm.main(["plan", "--config", handle.name]), 2)


if __name__ == "__main__":
    unittest.main()
