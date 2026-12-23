#!/usr/bin/env python3
"""Stremfin : le second sous-domaine des apps Plex (port 32400)."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "includes/dockerapps"


class StremfinPlex(unittest.TestCase):
    def test_routeur_public_vers_le_port_plex(self):
        vars_ = (ROOT / "vars/stremfin.yml").read_text()
        self.assertIn("routers.stremfin-plex-rtr.middlewares: 'chain-no-auth@file'", vars_)
        self.assertIn("routers.stremfin-plex-rtr.service: 'stremfin-plex-svc'", vars_)
        self.assertIn("services.stremfin-plex-svc.loadbalancer.server.port: '32400'", vars_)
        self.assertNotIn("published_ports", vars_)

    def test_exception_crowdsec(self):
        template = (ROOT / "templates/crowdsec/whitelist-ssdv2.yaml.j2").read_text()
        self.assertTrue(re.search(r"trusted_routers\.append\('stremfin-plex-rtr@docker'\)", template))


if __name__ == "__main__":
    unittest.main()
