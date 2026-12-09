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

Aucun message d'erreur ne contient de valeur : une erreur d'analyse YAML recopie
la ligne fautive (donc un mot de passe commençant par « @ » ou « % »), et ces
messages remontent jusqu'à la WebUI.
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


VAULT_HEADER = b"$ANSIBLE_VAULT"


def vault_read(path):
    with open(path, "rb") as fh:
        raw = fh.read()
    if not raw.startswith(VAULT_HEADER):
        # Coffre resté en clair (interruption de l'ancien code) : il est lu tel
        # quel et sera chiffré à l'écriture.
        return raw.decode()
    try:  # en processus : évite trois démarrages d'ansible-vault (~2 s)
        from ansible.parsing.vault import VaultLib, VaultSecret
    except ImportError:
        return vault("view", path)
    lib = VaultLib([("default", VaultSecret(_secret()))])
    return lib.decrypt(raw).decode()


def vault_write(path, text):
    try:
        from ansible.parsing.vault import VaultLib, VaultSecret
    except ImportError:
        vault("encrypt", "--output", path, "-", data=text)
        return
    lib = VaultLib([("default", VaultSecret(_secret()))])
    with open(path, "wb") as fh:
        fh.write(lib.encrypt(text.encode()))
        fh.flush()
        os.fsync(fh.fileno())


def vault(*args, data=None):
    res = subprocess.run(
        ["ansible-vault", *args], input=data, capture_output=True, text=True
    )
    if res.returncode:
        raise RuntimeError("ansible-vault : " + res.stderr.strip().splitlines()[-1:][0]
                           if res.stderr.strip() else "ansible-vault a échoué")
    return res.stdout


def load(text):
    """PyYAML seul : même analyseur qu'Ansible (YAML 1.1), donc « yes », « 0123 »
    ou « 1:20 » sont relus exactement comme ils ont été écrits. ruamel (YAML 1.2)
    les écrirait sans guillemets selon l'environnement."""
    return yaml.safe_load(text) or {}


def dump(data):
    return yaml.safe_dump(data, default_flow_style=False, allow_unicode=True)


def parse_value(raw):
    if raw == "":
        return ""
    try:
        return yaml.safe_load(raw)
    except yaml.YAMLError:
        raise RuntimeError("valeur illisible en YAML (détail masqué : elle peut être secrète)") from None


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

    # Verrou sur le dossier : aucun fichier .lock dont le propriétaire (root dans le
    # conteneur de la WebUI, par exemple) empêcherait les autres de verrouiller.
    lock = os.open(os.path.dirname(path) or ".", os.O_RDONLY)
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        data = load(vault_read(path))
        if raw == " ":
            del_key(data, parts)
        else:
            set_key(data, parts, parse_value(raw))
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".account-")
        os.close(fd)
        try:
            vault_write(tmp, dump(data))
            os.chmod(tmp, 0o600)
            if os.geteuid() == 0:  # lancé en root : le fichier reste à son propriétaire
                st = os.stat(path)
                os.chown(tmp, st.st_uid, st.st_gid)
            os.replace(tmp, path)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
    finally:
        fcntl.flock(lock, fcntl.LOCK_UN)
        os.close(lock)


if __name__ == "__main__":
    try:
        main()
    except yaml.YAMLError:  # le message d'origine recopie la ligne fautive
        print("account.yml : YAML invalide (détail masqué)", file=sys.stderr)
        sys.exit(1)
    except Exception as exc:  # message sans valeur
        print("account.yml : %s" % exc, file=sys.stderr)
        sys.exit(1)
