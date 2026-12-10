#!/usr/bin/env python3
"""Demande à Google si une adresse de redirection est déclarée pour un client OAuth.

Usage : google_redirect_check.py <client_id> <adresse>
Code : 0 déclarée, 1 refusée par Google, 2 vérification impossible.
"""
import base64
import sys
import urllib.error
import urllib.parse
import urllib.request

ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"


def verdict(location):
    """Lit la redirection renvoyée par la page de connexion Google."""
    url = urllib.parse.urlparse(location or "")
    if url.hostname != "accounts.google.com":
        return 2, ""
    if url.path.endswith("/oauth/error"):
        raw = urllib.parse.parse_qs(url.query).get("authError", [""])[0]
        try:
            detail = base64.urlsafe_b64decode(raw + "===")
        except ValueError:
            return 2, ""
        for code in (b"redirect_uri_mismatch", b"invalid_client", b"deleted_client"):
            if code in detail:
                return 1, code.decode()
        return 2, ""
    return (0, "") if "/signin/" in url.path else (2, "")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def check(client_id, redirect_uri):
    query = urllib.parse.urlencode({
        "client_id": client_id, "redirect_uri": redirect_uri,
        "response_type": "code", "scope": "openid email",
    })
    try:
        urllib.request.build_opener(_NoRedirect).open(f"{ENDPOINT}?{query}", timeout=15)
    except urllib.error.HTTPError as error:
        return verdict(error.headers.get("Location"))
    except OSError:
        pass
    return 2, ""


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(2)
    code, reason = check(sys.argv[1], sys.argv[2])
    if reason:
        print(f"Google : {reason}", file=sys.stderr)
    sys.exit(code)
