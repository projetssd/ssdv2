#!/usr/bin/env python3
"""Écrit une clé du fichier account.yml (chiffré par ansible-vault).

Remplace l'ancien `ansible-playbook manage_account_yml.yml` (plusieurs secondes
par clé) : un seul processus, le clair ne touche jamais le disque (lecture et
écriture par les tubes de ansible-vault), le fichier est remplacé de façon
atomique en 0600.

Avec l'option --dump : écrit tout le compte en JSON sur la sortie standard (cache
de session du menu), sans écrire le fichier.

Entrées par l'environnement, pour ne pas exposer les valeurs dans `ps` :
  SSD_ACCOUNT_KEY    clé séparée par des points (sub.radarr.auth)
  SSD_ACCOUNT_VALUE  valeur ; un espace seul supprime la clé et ses sous-clés
  SSD_ACCOUNT_FILE   fichier (défaut ~/.ansible/inventories/group_vars/all.yml)

Sémantique identique à kwoodson.yedit : la valeur est interprétée en YAML
(« true » devient un booléen, « 12 » un entier).
"""
import fcntl
import io
import os
import subprocess
import sys
import tempfile

import yaml

def _secret():
    """Mot de passe du coffre : variable d'environnement d'Ansible, sinon ~/.vault_pass."""
    path = os.environ.get("ANSIBLE_VAULT_PASSWORD_FILE") or os.path.expanduser("~/.vault_pass")
    with open(os.path.expanduser(path), "rb") as fh:
        return fh.read().strip()


def vault_read(path):
    try:  # en processus : évite trois démarrages d'ansible-vault (~2 s)
        from ansible.parsing.vault import VaultLib, VaultSecret
    except ImportError:
        return vault("view", path)
    lib = VaultLib([("default", VaultSecret(_secret()))])
    with open(path, "rb") as fh:
        return lib.decrypt(fh.read()).decode()


def vault_write(path, text):
    try:
        from ansible.parsing.vault import VaultLib, VaultSecret
    except ImportError:
        vault("encrypt", "--output", path, "-", data=text)
        return
    lib = VaultLib([("default", VaultSecret(_secret()))])
    with open(path, "wb") as fh:
        fh.write(lib.encrypt(text.encode()))


def vault(*args, data=None):
    res = subprocess.run(
        ["ansible-vault", *args], input=data, capture_output=True, text=True
    )
    if res.returncode:
        raise RuntimeError("ansible-vault : " + res.stderr.strip().splitlines()[-1:][0]
                           if res.stderr.strip() else "ansible-vault a échoué")
    return res.stdout


def load(text):
    try:  # importé ici : la lecture seule (--dump) n'en a pas besoin
        from ruamel.yaml import YAML
    except ImportError:  # repli : PyYAML (perd l'ordre des commentaires)
        YAML = None
    if YAML:
        y = YAML()
        return y.load(text) or {}, y
    return yaml.safe_load(text) or {}, None


def dump(data, y):
    out = io.StringIO()
    if y:
        y.default_flow_style = False
        y.dump(data, out)
    else:
        yaml.safe_dump(data, out, default_flow_style=False)
    return out.getvalue()


def parse_value(raw):
    if raw == "":
        return ""
    return yaml.safe_load(raw)


def set_key(data, parts, value):
    node = data
    for part in parts[:-1]:
        child = node.get(part) if isinstance(node, dict) else None
        if not child:
            node[part] = {}
            child = node[part]
        elif not isinstance(child, dict):
            raise RuntimeError("clé intermédiaire inattendue : " + part)
        node = child
    node[parts[-1]] = value


def del_key(data, parts):
    node = data
    for part in parts[:-1]:
        node = node.get(part) if isinstance(node, dict) else None
        if node is None:
            return
    if isinstance(node, dict):
        node.pop(parts[-1], None)


def dump_json():
    import json

    path = os.environ.get("SSD_ACCOUNT_FILE") or os.path.expanduser(
        "~/.ansible/inventories/group_vars/all.yml"
    )
    json.dump(yaml.safe_load(vault_read(path)) or {}, sys.stdout)


def main():
    if sys.argv[1:] == ["--dump"]:
        return dump_json()
    key = os.environ["SSD_ACCOUNT_KEY"]
    raw = os.environ["SSD_ACCOUNT_VALUE"]
    path = os.environ.get("SSD_ACCOUNT_FILE") or os.path.expanduser(
        "~/.ansible/inventories/group_vars/all.yml"
    )
    parts = key.split(".")
    if not key or not all(parts):
        raise RuntimeError("clé invalide : " + key)

    lock = open(path + ".lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        data, y = load(vault_read(path))
        if raw == " ":
            del_key(data, parts)
        else:
            set_key(data, parts, parse_value(raw))
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".account-")
        os.close(fd)
        try:
            vault_write(tmp, dump(data, y))
            os.chmod(tmp, 0o600)
            os.replace(tmp, path)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
    finally:
        fcntl.flock(lock, fcntl.LOCK_UN)
        lock.close()


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:  # message sans valeur
        print("account.yml : %s" % exc, file=sys.stderr)
        sys.exit(1)
