#!/usr/bin/env python3
"""Port HTTPS dédié à Ether Remix (opt-in etherremix.direct_https).

Désactivé : rien ne change. Activé : seul le routeur dédié est servi sur le
port, sans /ether ni IP de confiance, et l'exception CrowdSec reste étroite.
"""
import re
import unittest
from pathlib import Path

import jinja2
import yaml

ROOT = Path(__file__).resolve().parent.parent / "includes/dockerapps"
ENV = jinja2.Environment(trim_blocks=True, keep_trailing_newline=True)
ENV.filters["bool"] = lambda v: str(v).lower() in ("1", "true", "yes", "on")
ENV.filters["to_json"] = __import__("json").dumps


def render(name, **ctx):
    return ENV.from_string((ROOT / "templates" / name).read_text()).render(**ctx)


def static(enabled):
    return yaml.safe_load(render(
        "traefik/traefik.yml.j2", etherremix_direct_https=enabled, user={"mail": "a@b.c"},
        traefik_cloudflare_ips=["173.245.48.0/20"], cloudflare_enabled=True,
    ))["entryPoints"]


class Traefik(unittest.TestCase):
    def test_desactive_par_defaut(self):
        points = static(False)
        self.assertEqual(sorted(points), ["http", "https"])
        self.assertNotIn("asDefault", points["http"])
        self.assertNotIn("asDefault", points["https"])

    def test_active(self):
        points = static(True)
        self.assertEqual(points["direct"], {"address": ":9443"})
        self.assertTrue(points["http"]["asDefault"])
        self.assertTrue(points["https"]["asDefault"])

    def test_routeur(self):
        text = render("traefik/etherremix-direct.toml.j2",
                      etherremix_direct_subdomain="direct", user={"domain": "example.test"})
        self.assertIn("Host(`direct.example.test`)", text)
        self.assertIn('entryPoints = ["direct"]', text)
        self.assertIn('middlewares = ["chain-plex@file"]', text)
        regex = re.search(r"!PathRegexp\(`([^`]+)`\)", text).group(1)
        for path in ["/ether", "/ether/", "/ether/api/bootstrap", "/ETHER/api", "/ether;x"]:
            self.assertTrue(re.search(regex, path), path)
        for path in ["/identity", "/library/sections", "/etherx"]:
            self.assertFalse(re.search(regex, path), path)


def whitelist_lines(**ctx):
    text = render("crowdsec/whitelist-ssdv2.yaml.j2", crowdsec_whitelist_config={}, network={}, **ctx)
    return [l for l in text.splitlines() if "etherremix-direct-rtr@file" in l]


class CrowdSec(unittest.TestCase):
    def test_desactive(self):
        self.assertEqual(whitelist_lines(), [])

    def test_forme_stricte(self):
        (rule,) = whitelist_lines(etherremix={"direct_https": True})
        self.assertIn('http_verb in ["GET", "HEAD"]', rule)
        raw = re.search(r'http_path matches "(.*?)" && not', rule).group(1)
        allow = re.compile(raw.replace("\\\\", "\\"))
        deny = re.compile(re.search(r'not \(evt\.Meta\.http_path matches "(.*)"\)\'$', rule).group(1))

        def exempt(path):
            return bool(allow.search(path)) and not deny.search(path)

        for path in [
            "/library/metadata/12/thumb/170000", "/hubs/promoted?count=12",
            "/photo/:/transcode?width=240&url=%2Flibrary%2Fmetadata%2F1%2Fthumb&X-Plex-Token=a_b-c",
            "/web/index.html", "/video/:/transcode/universal/session/abc/base/00001.ts",
        ]:
            self.assertTrue(exempt(path), path)
        for path in [
            "/.env", "/wp-admin", "/library/.env", "/web/.git/config", "/library/../.env", "/library/..%2F.env", "/web/%2e%2e/x",
            "/library/x?id=1'%20OR%201=1", "/library/x?q=<script>", "/library/x%00",
            "/hubs/search?q=%3Cscript%3E", "/ether/api/auth", "/identity",
        ]:
            self.assertFalse(exempt(path), path)


if __name__ == "__main__":
    unittest.main()
