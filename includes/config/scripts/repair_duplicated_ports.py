#!/usr/bin/env python3
"""Répare les conteneurs dont un port exposé a un protocole répété.

Une ancienne version de ``recreate_app_container.py`` (avant le 15/11/2026)
écrivait des clés comme ``8000/tcp/tcp``. ``community.docker.docker_container``
plante ensuite au redéploiement (« too many values to unpack (expected 2) »).
Appelé par ``generique.yml`` avant le déploiement de chaque application : les
conteneurs concernés sont recréés à l'identique, sans pull ; les autres ne
sont pas touchés.

Usage :
    repair_duplicated_ports.py [--app APP] [CONTENEUR]...

Sortie : un objet JSON ``{"repaired": [...]}`` sur stdout.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

try:
    import docker
except ImportError:  # pragma: no cover - SDK absent : ne pas bloquer le déploiement
    docker = None  # type: ignore[assignment]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("containers", nargs="*", help="noms de conteneurs à vérifier")
    parser.add_argument("--app", help="vérifie aussi les conteneurs au label ssdv2.app=APP")
    args = parser.parse_args(argv)
    if docker is None:
        print(json.dumps({"repaired": [], "skipped": "SDK Python docker absent"}))
        return 0
    from recreate_app_container import repair_duplicated_ports

    repaired = repair_duplicated_ports(docker.from_env(), args.containers, args.app)
    print(json.dumps({"repaired": repaired}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
