#!/usr/bin/env python3
"""Régénère includes/config/python-requirements.txt avec les dernières versions.

Pour chaque paquet du venv SSDV2 et chaque version de Python que peut avoir un
serveur, on retient la version la plus récente publiée sur PyPI compatible avec
ce Python (champ ``requires_python``). Le fichier obtenu épingle donc des
versions exactes, avec un marqueur ``python_version`` par tranche : un serveur
en Python 3.12 reçoit ansible 14, un serveur en 3.11 reçoit ansible 12, etc.

Usage :
    python3 includes/config/scripts/update_python_requirements.py [--check]

Le moindre changement du fichier déclenche la mise à jour du venv sur chaque
serveur au prochain lancement (``ensure_python_deps``).
"""
import argparse
import json
import sys
import urllib.request
from pathlib import Path

from packaging.specifiers import InvalidSpecifier, SpecifierSet
from packaging.version import InvalidVersion, Version

ROOT = Path(__file__).resolve().parents[3]
TARGET = ROOT / "includes/config/python-requirements.txt"

# Paquets installés dans le venv SSDV2 (autoinstall.sh et premier_lancement).
PACKAGES = [
    "ansible",
    "blessed",
    "colorama",
    "configparser",
    "dnspython",
    "docker",
    "inquirer",
    "jsons",
    "netaddr",
    "python-debian",
    "requests",
    "shyaml",
]

# Versions de Python des distributions encore rencontrées sur les serveurs.
PYTHONS = ["3.8", "3.9", "3.10", "3.11", "3.12", "3.13", "3.14"]

HEADER = """\
# Dépendances Python du venv SSDV2 — fichier GÉNÉRÉ, ne pas éditer à la main.
# Régénérer : python3 includes/config/scripts/update_python_requirements.py
#
# Chaque paquet est épinglé à sa dernière version compatible avec le Python du
# serveur (marqueur python_version). Toute modification de ce fichier met à
# jour le venv de chaque serveur au prochain lancement (ensure_python_deps).
"""


def releases(package):
    url = f"https://pypi.org/pypi/{package}/json"
    with urllib.request.urlopen(url, timeout=30) as response:
        data = json.load(response)
    result = []
    for raw, files in data["releases"].items():
        try:
            version = Version(raw)
        except InvalidVersion:
            continue
        if version.is_prerelease or not files or all(f.get("yanked") for f in files):
            continue
        spec = next((f.get("requires_python") for f in files if not f.get("yanked")), None)
        try:
            specifier = SpecifierSet(spec or "")
        except InvalidSpecifier:
            continue
        result.append((version, specifier))
    return sorted(result, reverse=True)


def latest_per_python(package):
    available = releases(package)
    chosen = {}
    for python in PYTHONS:
        for version, specifier in available:
            if specifier.contains(python, prereleases=True):
                chosen[python] = version
                break
    return chosen


def marker(start, end):
    """Marqueur couvrant les Python de ``start`` à ``end`` inclus."""
    first, last = PYTHONS.index(start), PYTHONS.index(end)
    parts = []
    if first > 0:
        parts.append(f'python_version >= "{start}"')
    if last < len(PYTHONS) - 1:
        parts.append(f'python_version < "{PYTHONS[last + 1]}"')
    return " and ".join(parts)


def lines_for(package, chosen):
    lines = []
    groups = []
    for python in PYTHONS:
        version = chosen.get(python)
        if version is None:
            continue
        if groups and groups[-1][0] == version and PYTHONS.index(groups[-1][2]) == PYTHONS.index(python) - 1:
            groups[-1][2] = python
        else:
            groups.append([version, python, python])
    for version, start, end in groups:
        if start == PYTHONS[0] and end == PYTHONS[-1]:
            lines.append(f"{package}=={version}")
        else:
            lines.append(f"{package}=={version} ; {marker(start, end)}")
    return lines


def render():
    body = [HEADER]
    for package in PACKAGES:
        body.extend(lines_for(package, latest_per_python(package)))
    return "\n".join(body) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true",
                        help="code 1 si des versions plus récentes existent")
    args = parser.parse_args()
    content = render()
    if args.check:
        current = TARGET.read_text() if TARGET.exists() else ""
        if current != content:
            print("Des versions plus récentes sont disponibles.")
            return 1
        print("Les dépendances sont à jour.")
        return 0
    TARGET.write_text(content)
    print(f"{TARGET.relative_to(ROOT)} mis à jour.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
