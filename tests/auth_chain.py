"""Calcule ssd_auth_chain comme Ansible, depuis sa définition dans generique.yml."""
from pathlib import Path

import jinja2
import yaml

GENERIQUE = Path(__file__).resolve().parents[1] / "includes/dockerapps/templates/generique/generique.yml"


def auth_chain(pgrole, sub, oauth2proxy=False, oauth=False, oauth_type=None):
    data = yaml.safe_load(GENERIQUE.read_text(encoding="utf-8"))
    env = jinja2.Environment()
    env.filters["bool"] = bool
    context = dict(pgrole=pgrole, sub=sub, oauth2proxy_enabled=oauth2proxy, oauth_enabled=oauth)
    if oauth_type is not None:
        context["oauth_type"] = oauth_type
    context["ssd_auth"] = env.from_string(data["ssd_auth"]).render(**context)
    return env.from_string(data["ssd_auth_chain"]).render(**context).strip()
