#!/usr/bin/env python3
"""ssdv2ctl : « oauth » (ancien traefik-forward-auth) n'est accepté que sur les serveurs qui l'utilisent encore."""
import unittest
from pathlib import Path

from test_ssdv2ctl_inspect import load_ssdv2ctl

SRC = STO = Path("/nonexistent")


def compte(ctl, valeurs):
    ctl.read_account_value = lambda _s, _t, cle: valeurs.get(cle)


class OauthHérité(unittest.TestCase):
    def setUp(self):
        self.ctl = load_ssdv2ctl()

    def test_serveur_oauth2_proxy_refuse_oauth(self):
        compte(self.ctl, {"oauth_type": "oauth2-proxy", "oauth.client": "c", "oauth.secret": "s", "oauth.account": "a"})
        with self.assertRaises(self.ctl.CtlError) as e:
            self.ctl.validate_auth(SRC, STO, "oauth")
        self.assertEqual(e.exception.code, "invalid_auth")

    def test_serveur_neuf_refuse_oauth(self):
        compte(self.ctl, {})
        with self.assertRaises(self.ctl.CtlError):
            self.ctl.validate_auth(SRC, STO, "oauth")

    def test_serveur_reste_en_oauth_l_accepte(self):
        compte(self.ctl, {"oauth.client": "c", "oauth.secret": "s", "oauth.account": "a"})
        self.ctl.validate_auth(SRC, STO, "oauth")  # type absent = ancien service
        compte(self.ctl, {"oauth_type": "oauth", "oauth.client": "c", "oauth.secret": "s", "oauth.account": "a"})
        self.ctl.validate_auth(SRC, STO, "oauth")

    def test_les_autres_types_ne_lisent_pas_le_compte(self):
        def interdit(*_a):
            raise AssertionError("lecture inutile du compte")
        self.ctl.read_account_value = interdit
        for auth in ("aucune", "basique", "authelia", "oauth2-proxy", None):
            self.ctl.validate_auth(SRC, STO, auth)

    def test_type_inconnu(self):
        with self.assertRaises(self.ctl.CtlError):
            self.ctl.validate_auth(SRC, STO, "n-importe-quoi")


if __name__ == "__main__":
    unittest.main()
