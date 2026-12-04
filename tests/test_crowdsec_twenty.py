#!/usr/bin/env python3
"""Exception CrowdSec de Twenty : étroite par construction.

Les pages de Twenty répondent 404 à une requête qui ne demande pas de HTML ;
l'exception ne doit couvrir que ces URL d'interface, jamais une sonde (SQLi,
XSS, traversée, fichiers sensibles), qui doit rester visible de tous les
scénarios CrowdSec.
"""
import re
import unittest
from pathlib import Path

TEMPLATE = Path(__file__).resolve().parent.parent / "includes/dockerapps/templates/crowdsec/whitelist-ssdv2.yaml.j2"


def twenty_rule():
    lines = [l for l in TEMPLATE.read_text().splitlines() if '"twenty-rtr@docker"' in l]
    assert len(lines) == 1, lines
    return lines[0]


def twenty_regex():
    # Chaîne expr entre guillemets : \\? dans le fichier = \? pour la regex.
    raw = re.search(r'http_path matches "(.*)"\'$', twenty_rule()).group(1)
    return re.compile(raw.replace("\\\\", "\\"))


class TwentyWhitelist(unittest.TestCase):
    def test_conditions(self):
        rule = twenty_rule()
        self.assertIn('evt.Meta.http_verb == "GET"', rule)
        self.assertIn('evt.Meta.http_status == "404"', rule)
        self.assertNotIn("startsWith", rule)

    def test_pages_exemptees(self):
        rx = twenty_regex()
        for path in [
            "/", "/welcome", "/workflows", "/chat/abc", "/settings/admin-panel/config-variables/EMAIL_DRIVER",
            "/object/dashboard/53700237-6214-4a50-b353-00f19b40a971",
            "/objects/companies?viewId=cb2df098-19e4-4128&panel=%2Fobject%2FtelecomContract%2F3648c6f5%23c4315080",
        ]:
            self.assertTrue(rx.search(path), path)

    def test_sondes_detectees(self):
        rx = twenty_regex()
        for path in [
            "/objects/x?viewId=1'%20OR%201=1--", "/objects/x?viewId=<script>", "/chat?q=%3Cscript%3E",
            "/settings/..%2F..%2Fetc%2Fpasswd", "/settings/../../etc/passwd", "/workflows/..%2F",
            "/.env", "/objects/.git/config", "/wp-content/themes/x.php", "/welcome?x=%27",
            "/authorize?client_id=x", "/verify", "/objects/x%00", "/?x=%27", "/metadata",
        ]:
            self.assertFalse(rx.search(path), path)


if __name__ == "__main__":
    unittest.main()
