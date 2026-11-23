"""Tests hors ligne de l'aide Cloudflare du changement de domaine."""
from __future__ import annotations

import importlib.util
import io
import json
from pathlib import Path
import unittest
from unittest import mock
from urllib import error

MODULE_PATH = (
    Path(__file__).resolve().parents[1]
    / "includes"
    / "config"
    / "scripts"
    / "cloudflare_domain.py"
)


def load_module():
    spec = importlib.util.spec_from_file_location("cloudflare_domain", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class TargetNamesTests(unittest.TestCase):
    def setUp(self):
        self.module = load_module()

    def test_prefixes_are_expanded_to_fqdn(self):
        config = {"domain": "example.com", "names": ["plex", "traefik", "oauth2-proxy"]}
        self.assertEqual(
            self.module.target_names(config),
            {
                "plex.example.com",
                "traefik.example.com",
                "oauth2-proxy.example.com",
            },
        )

    def test_fqdn_are_kept_and_domain_is_deduplicated(self):
        config = {
            "domain": "example.com",
            "names": ["Plex", "plex.example.com", "example.com", "", None],
        }
        self.assertEqual(
            self.module.target_names(config),
            {"plex.example.com", "example.com"},
        )


class ShouldDeleteTests(unittest.TestCase):
    def setUp(self):
        self.module = load_module()
        self.targets = {"plex.old.tld", "traefik.old.tld"}

    def test_known_subdomain_is_deleted(self):
        record = {"name": "plex.old.tld", "type": "A", "content": "1.2.3.4"}
        self.assertTrue(
            self.module.should_delete(record, self.targets, "old.tld", "1.2.3.4")
        )

    def test_known_cname_is_deleted(self):
        record = {"name": "traefik.old.tld", "type": "CNAME", "content": "target"}
        self.assertTrue(
            self.module.should_delete(record, self.targets, "old.tld", "1.2.3.4")
        )

    def test_known_txt_is_kept(self):
        record = {"name": "plex.old.tld", "type": "TXT", "content": "verification"}
        self.assertFalse(
            self.module.should_delete(record, self.targets, "old.tld", "1.2.3.4")
        )

    def test_unrelated_record_is_kept(self):
        record = {"name": "mail.old.tld", "type": "A", "content": "1.2.3.4"}
        self.assertFalse(
            self.module.should_delete(record, self.targets, "old.tld", "1.2.3.4")
        )

    def test_apex_and_wildcard_are_deleted_only_when_they_point_to_server(self):
        apex = {"name": "old.tld", "type": "A", "content": "1.2.3.4"}
        wildcard = {"name": "*.old.tld", "type": "A", "content": "1.2.3.4"}
        other = {"name": "*.old.tld", "type": "A", "content": "9.9.9.9"}
        self.assertTrue(
            self.module.should_delete(apex, self.targets, "old.tld", "1.2.3.4")
        )
        self.assertTrue(
            self.module.should_delete(wildcard, self.targets, "old.tld", "1.2.3.4")
        )
        self.assertFalse(
            self.module.should_delete(other, self.targets, "old.tld", "1.2.3.4")
        )

    def test_new_domain_under_old_zone_keeps_apex_and_wildcard(self):
        apex = {"name": "old.tld", "type": "A", "content": "1.2.3.4"}
        wildcard = {"name": "*.old.tld", "type": "A", "content": "1.2.3.4"}
        target = {"name": "plex.old.tld", "type": "A", "content": "1.2.3.4"}
        self.assertFalse(
            self.module.should_delete(
                apex, self.targets, "old.tld", "1.2.3.4", "box.old.tld"
            )
        )
        self.assertFalse(
            self.module.should_delete(
                wildcard, self.targets, "old.tld", "1.2.3.4", "box.old.tld"
            )
        )
        self.assertTrue(
            self.module.should_delete(
                target, self.targets, "old.tld", "1.2.3.4", "box.old.tld"
            )
        )

    def test_new_domain_is_never_deleted(self):
        record = {"name": "box.old.tld", "type": "A", "content": "1.2.3.4"}
        targets = {"box.old.tld"}
        self.assertFalse(
            self.module.should_delete(
                record, targets, "old.tld", "1.2.3.4", "box.old.tld"
            )
        )


class FakeResponse:
    def __init__(self, payload):
        self._body = json.dumps(payload).encode("utf-8")

    def read(self):
        return self._body

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class CloudflareApiTests(unittest.TestCase):
    def setUp(self):
        self.module = load_module()
        self.config = {"login": "admin@example.com", "api": "secret"}

    def test_zone_id_uses_active_zone(self):
        response = FakeResponse({"success": True, "result": [{"id": "zone-1"}]})
        with mock.patch.object(
            self.module.request, "urlopen", return_value=response
        ) as urlopen:
            self.assertEqual(
                self.module.zone_id(self.config, "example.com"), "zone-1"
            )
        url = urlopen.call_args.args[0].full_url
        self.assertIn("/zones?", url)
        self.assertIn("name=example.com", url)

    def test_zone_id_walks_up_to_parent_zone(self):
        empty = FakeResponse({"success": True, "result": []})
        found = FakeResponse({"success": True, "result": [{"id": "zone-parent"}]})
        with mock.patch.object(
            self.module.request, "urlopen", side_effect=[empty, found]
        ) as urlopen:
            self.assertEqual(
                self.module.zone_id(self.config, "seed.example.com"),
                "zone-parent",
            )
        urls = [call.args[0].full_url for call in urlopen.call_args_list]
        self.assertIn("name=seed.example.com", urls[0])
        self.assertIn("name=example.com", urls[1])

    def test_list_dns_records_follows_pagination(self):
        page1 = FakeResponse(
            {
                "success": True,
                "result": [{"id": "1", "name": "a.old.tld"}],
                "result_info": {"total_pages": 2},
            }
        )
        page2 = FakeResponse(
            {
                "success": True,
                "result": [{"id": "2", "name": "b.old.tld"}],
                "result_info": {"total_pages": 2},
            }
        )
        with mock.patch.object(
            self.module.request, "urlopen", side_effect=[page1, page2]
        ) as urlopen:
            records = self.module.list_dns_records(self.config, "zone-1")
        self.assertEqual([record["id"] for record in records], ["1", "2"])
        self.assertIn("page=1", urlopen.call_args_list[0].args[0].full_url)
        self.assertIn("page=2", urlopen.call_args_list[1].args[0].full_url)

    def test_bearer_is_used_without_login(self):
        response = FakeResponse({"success": True, "result": [{"id": "zone-1"}]})
        with mock.patch.object(
            self.module.request, "urlopen", return_value=response
        ) as urlopen:
            self.module.zone_id({"login": "", "api": "token"}, "example.com")
        request = urlopen.call_args.args[0]
        self.assertEqual(request.get_header("Authorization"), "Bearer token")

    def test_api_token_falls_back_to_bearer_auth(self):
        forbidden = error.HTTPError(
            "https://api.cloudflare.com",
            403,
            "Forbidden",
            {},
            io.BytesIO(b'{"success": false, "errors": [{"message": "bad key"}]}'),
        )
        success = FakeResponse({"success": True, "result": [{"id": "zone-1"}]})
        with mock.patch.object(
            self.module.request, "urlopen", side_effect=[forbidden, success]
        ) as urlopen:
            self.assertEqual(
                self.module.zone_id(self.config, "example.com"), "zone-1"
            )
        second_request = urlopen.call_args_list[1].args[0]
        self.assertIn("Bearer secret", second_request.get_header("Authorization"))

    def test_preflight_creates_then_deletes_txt_record(self):
        responses = [
            FakeResponse({"success": True, "result": [{"id": "zone-1"}]}),
            FakeResponse({"success": True, "result": {"id": "record-1"}}),
            FakeResponse({"success": True, "result": {"id": "record-1"}}),
        ]
        with mock.patch.object(
            self.module.request, "urlopen", side_effect=responses
        ) as urlopen:
            result = self.module.preflight(
                {"login": "admin@example.com", "api": "secret", "domain": "example.com"}
            )
        self.assertEqual(result["zone_id"], "zone-1")
        methods = [call.args[0].get_method() for call in urlopen.call_args_list]
        self.assertEqual(methods, ["GET", "POST", "DELETE"])

    def test_cleanup_deletes_only_matching_records(self):
        records = [
            {"id": "1", "name": "plex.old.tld", "type": "A", "content": "1.2.3.4"},
            {"id": "2", "name": "mail.old.tld", "type": "A", "content": "1.2.3.4"},
            {"id": "3", "name": "old.tld", "type": "A", "content": "1.2.3.4"},
        ]
        responses = [
            FakeResponse({"success": True, "result": [{"id": "zone-1"}]}),
            FakeResponse(
                {
                    "success": True,
                    "result": records,
                    "result_info": {"total_pages": 1},
                }
            ),
            FakeResponse({"success": True, "result": {"id": "1"}}),
            FakeResponse({"success": True, "result": {"id": "3"}}),
        ]
        with mock.patch.object(
            self.module.request, "urlopen", side_effect=responses
        ) as urlopen:
            result = self.module.cleanup(
                {
                    "login": "admin@example.com",
                    "api": "secret",
                    "domain": "old.tld",
                    "ip": "1.2.3.4",
                    "names": ["plex"],
                }
            )
        self.assertEqual(sorted(result["deleted"]), ["old.tld", "plex.old.tld"])
        self.assertEqual(result["failed"], [])
        deleted_urls = [
            call.args[0].full_url
            for call in urlopen.call_args_list
            if call.args[0].get_method() == "DELETE"
        ]
        self.assertEqual(len(deleted_urls), 2)
        self.assertTrue(all("/dns_records/" in url for url in deleted_urls))


class CreateTests(unittest.TestCase):
    def setUp(self):
        self.module = load_module()
        self.calls = []
        self.zones = {"new.tld": "zone-new", "old.tld": "zone-old"}
        self.records = {
            "zone-old": [
                {"id": "o1", "name": "plex.old.tld", "type": "A", "content": "1.2.3.4", "proxied": False},
                {"id": "o2", "name": "radarr.old.tld", "type": "A", "content": "1.2.3.4", "proxied": True},
                {"id": "o3", "name": "*.old.tld", "type": "A", "content": "1.2.3.4", "proxied": True},
            ],
            "zone-new": [
                {"id": "n1", "name": "radarr.new.tld", "type": "A", "content": "1.2.3.4"},
                {"id": "n2", "name": "sonarr.new.tld", "type": "A", "content": "9.9.9.9"},
                {"id": "n3", "name": "www.new.tld", "type": "CNAME", "content": "x.y"},
            ],
        }

    def fake_request(self, config, method, path, payload=None):
        self.calls.append((method, path, payload))
        if path.startswith("/zones?"):
            for name, zone in self.zones.items():
                if f"name={name}&" in path:
                    return [{"id": zone}], {}
            return [], {}
        if method == "GET" and "/dns_records" in path:
            zone = path.split("/")[2]
            return self.records[zone], {"total_pages": 1}
        return {"id": "created"}, {}

    def run_create(self, names, old_domain="old.tld"):
        with mock.patch.object(self.module, "_request", side_effect=self.fake_request):
            return self.module.create({
                "login": "a@b.c", "api": "k", "domain": "new.tld", "old_domain": old_domain,
                "ip": "1.2.3.4", "names": names,
            })

    def test_create_update_skip_and_conflict(self):
        result = self.run_create(["plex.new.tld", "radarr.new.tld", "sonarr.new.tld", "www.new.tld"])
        self.assertEqual(result["created"], ["*.new.tld", "plex.new.tld"])
        self.assertEqual(result["unchanged"], ["radarr.new.tld"])
        self.assertEqual(result["updated"], ["sonarr.new.tld"])
        self.assertEqual([c["name"] for c in result["conflicts"]], ["www.new.tld"])
        posts = {p["name"]: p for m, _, p in self.calls if m == "POST"}
        self.assertFalse(posts["plex.new.tld"]["proxied"])
        self.assertTrue(posts["*.new.tld"]["proxied"])
        puts = [path for m, path, _ in self.calls if m == "PUT"]
        self.assertEqual(puts, ["/zones/zone-new/dns_records/n2"])

    def test_old_zone_unreachable_defaults_to_proxied(self):
        del self.zones["old.tld"]
        result = self.run_create(["plex.new.tld"])
        self.assertEqual(result["created"], ["plex.new.tld"])
        post = next(p for m, _, p in self.calls if m == "POST")
        self.assertTrue(post["proxied"])


if __name__ == "__main__":
    unittest.main()
