#!/usr/bin/env python3
"""Changement de domaine SSDV2 sans réinstallation des applications.

Docker ne permet pas de modifier les labels (règles Traefik) d'un conteneur
existant. Ce script recrée donc chaque conteneur concerné **à l'identique**
(même image, mêmes volumes, mêmes réseaux, mêmes réglages) en remplaçant
uniquement l'ancien domaine par le nouveau, sans repasser par les playbooks
d'installation (et donc sans aucune question).

Sous-commandes (la configuration est lue dans un fichier JSON 0600) :

- ``plan``     : simulation, ne modifie rien ;
- ``apply``    : effectue la migration en tenant un journal (reprise possible) ;
- ``rollback`` : remet les anciens conteneurs et fichiers depuis le journal ;
- ``finish``   : supprime les anciens conteneurs mis de côté et le journal.

Clés de configuration : ``old``, ``new``, ``journal``, ``rules_dir``
(règles Traefik à réécrire), ``scan_dir`` (fichiers seulement signalés),
``backup_dir``, ``set_env`` (variables à forcer dans les conteneurs qui les
définissent déjà, ex. identifiants Cloudflare de Traefik).

Le résultat est écrit en JSON sur la sortie standard, la progression sur la
sortie d'erreur.
"""
from __future__ import annotations

import argparse
import copy
import json
import os
import re
import shutil
import sys
import time
from pathlib import Path

OLD_SUFFIX = "__ssdv2_old"
NEW_TOKEN = "\x00SSDV2NEWDOMAIN\x00"
COMPOSE_LABEL_PREFIX = "com.docker.compose."
HOST_RULE_RE = re.compile(r"Host\(\s*`([^`]+)`")
# Recherche des fichiers de réglages contenant l'ancien domaine : uniquement
# des fichiers de configuration, peu profonds, hors caches/journaux/sauvegardes
# (sinon le parcours d'une bibliothèque Plex ou d'un cache prendrait des
# minutes).
SCAN_CONFIG_EXT = {
    ".yml", ".yaml", ".json", ".toml", ".conf", ".ini", ".xml", ".env",
    ".cfg", ".config", ".properties", ".php", ".js", ".txt",
}
SCAN_SKIP_DIR_WORDS = ("cache", "log", "backup", "metadata", "mediacover", "media",
                       "library", "transcode", "node_modules", "swarm", "feeds")
SCAN_SKIP_FILES = {"acme.json", "package.json", "package-lock.json"}
SCAN_MAX_DEPTH = 5
RULE_EXT = {".toml", ".yml", ".yaml"}  # fichiers lus par Traefik
SCAN_MAX_FILE = 1024 * 1024
SCAN_MAX_FILES = 50000
SCAN_MAX_SECONDS = 30
SCAN_MAX_RESULTS = 100
START_GRACE = int(os.environ.get("SSDV2_DOMAIN_START_GRACE", "10"))  # secondes
HEALTH_TIMEOUT = 120


class MigrationError(RuntimeError):
    """Erreur fonctionnelle de migration."""


def log(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


# ---------------------------------------------------------------------------
# Remplacement du domaine
# ---------------------------------------------------------------------------

def domain_pattern(domain: str) -> re.Pattern:
    """Motif qui reconnaît ``domain`` comme nom entier (pas ``monexemple.fr``)."""
    return re.compile(
        r"(?<![A-Za-z0-9-])" + re.escape(domain) + r"(?![A-Za-z0-9-]|\.[A-Za-z0-9])",
        re.IGNORECASE,
    )


def replace_domain(value: str, old: str, new: str) -> str:
    if not isinstance(value, str) or not value:
        return value
    protect = new.lower().endswith("." + old.lower())
    text = value
    if protect:
        # Le nouveau domaine contient l'ancien (seed.exemple.fr -> exemple.fr) :
        # on protège ses occurrences pour ne pas remplacer deux fois.
        text = domain_pattern(new).sub(NEW_TOKEN, text)
    text = domain_pattern(old).sub(new, text)
    if protect:
        text = text.replace(NEW_TOKEN, new)
    return text


def transform_config(config: dict, old: str, new: str, set_env: dict | None = None):
    """Retourne (nouvelle_config, champs_modifiés)."""
    result = copy.deepcopy(config)
    changed: list[str] = []

    labels = result.get("Labels") or {}
    new_labels = {}
    for key, value in labels.items():
        if key.startswith(COMPOSE_LABEL_PREFIX):
            new_labels[key] = value
        else:
            new_labels[key] = replace_domain(value, old, new)
    if new_labels != labels:
        result["Labels"] = new_labels
        changed.append("labels")

    env = result.get("Env") or []
    new_env = []
    for item in env:
        name, sep, value = item.partition("=")
        if sep and set_env and name in set_env:
            value = set_env[name]
        elif sep:
            value = replace_domain(value, old, new)
        new_env.append(f"{name}{sep}{value}")
    if new_env != env:
        result["Env"] = new_env
        changed.append("env")

    for field in ("Cmd", "Entrypoint"):
        values = result.get(field)
        if isinstance(values, list):
            new_values = [replace_domain(v, old, new) for v in values]
            if new_values != values:
                result[field] = new_values
                changed.append(field.lower())

    return result, changed


def hosts_from_labels(labels: dict, domain: str) -> set[str]:
    hosts: set[str] = set()
    domain = domain.lower()
    for key, value in (labels or {}).items():
        if not key.endswith(".rule") or not isinstance(value, str):
            continue
        for host in HOST_RULE_RE.findall(value):
            host = host.strip().lower()
            if host == domain or host.endswith("." + domain):
                hosts.add(host)
    return hosts


# ---------------------------------------------------------------------------
# Analyse des conteneurs
# ---------------------------------------------------------------------------

def network_parent(attrs: dict) -> str | None:
    mode = (attrs.get("HostConfig") or {}).get("NetworkMode") or ""
    if mode.startswith("container:"):
        return mode.split(":", 1)[1]
    return None


def container_name(attrs: dict) -> str:
    return str(attrs.get("Name") or "").lstrip("/")


def build_plan(containers: list[dict], old: str, new: str, set_env: dict | None = None) -> dict:
    """Détermine les conteneurs à recréer, dans l'ordre (parents d'abord)."""
    by_name: dict[str, dict] = {}
    id_to_name: dict[str, str] = {}
    for attrs in containers:
        name = container_name(attrs)
        if not name or name.endswith(OLD_SUFFIX):
            continue
        by_name[name] = attrs
        cid = str(attrs.get("Id") or "")
        id_to_name[cid] = name
        id_to_name[cid[:12]] = name
        id_to_name[name] = name

    def parent_of(name: str) -> str | None:
        ref = network_parent(by_name[name])
        if not ref:
            return None
        if ref in id_to_name:
            return id_to_name[ref]
        for cid, cname in id_to_name.items():
            if len(ref) >= 12 and cid.startswith(ref):
                return cname
        return None

    entries: dict[str, dict] = {}
    for name, attrs in by_name.items():
        _, changed = transform_config(attrs.get("Config") or {}, old, new, set_env)
        if changed:
            entries[name] = {"name": name, "reason": "domaine", "fields": changed}

    # Les conteneurs qui utilisent le réseau d'un conteneur recréé doivent
    # être recréés à leur tour pour pointer vers le nouveau conteneur.
    grew = True
    while grew:
        grew = False
        for name in by_name:
            if name in entries:
                continue
            parent = parent_of(name)
            if parent and parent in entries:
                entries[name] = {"name": name, "reason": "réseau partagé avec " + parent, "fields": []}
                grew = True

    ordered: list[str] = []
    visiting: set[str] = set()

    def visit(name: str) -> None:
        if name in ordered or name in visiting:
            return
        visiting.add(name)
        parent = parent_of(name)
        if parent and parent in entries:
            visit(parent)
        visiting.discard(name)
        ordered.append(name)

    for name in sorted(entries):
        visit(name)

    hosts: set[str] = set()
    result = []
    for name in ordered:
        attrs = by_name[name]
        new_config, _ = transform_config(attrs.get("Config") or {}, old, new, set_env)
        hosts |= hosts_from_labels(new_config.get("Labels") or {}, new)
        entry = dict(entries[name])
        entry["state"] = (attrs.get("State") or {}).get("Status", "")
        entry["parent"] = parent_of(name)
        result.append(entry)

    return {"old": old, "new": new, "containers": result, "hosts": sorted(hosts)}


# ---------------------------------------------------------------------------
# Construction de la configuration de création
# ---------------------------------------------------------------------------

def resolve_image(client, attrs: dict) -> str:
    """Garde le tag s'il désigne toujours la même image, sinon l'ID exact."""
    image_id = str(attrs.get("Image") or "")
    tag = str((attrs.get("Config") or {}).get("Image") or "")
    if not tag or tag.startswith("sha256:"):
        return tag or image_id
    try:
        if client.inspect_image(tag).get("Id") == image_id:
            return tag
    except Exception:  # image absente ou tag invalide
        pass
    return image_id


def _bind_destination(bind: str) -> str:
    parts = bind.split(":")
    return parts[1] if len(parts) >= 2 else parts[0]


def build_create_body(attrs: dict, old: str, new: str, image: str,
                      set_env: dict | None = None,
                      parent_ids: dict | None = None) -> tuple[dict, list[tuple[str, dict]]]:
    """Retourne (corps de création Docker, réseaux supplémentaires à connecter)."""
    cid = str(attrs.get("Id") or "")
    config, _ = transform_config(attrs.get("Config") or {}, old, new, set_env)
    host_config = copy.deepcopy(attrs.get("HostConfig") or {})
    body = dict(config)
    body["Image"] = image

    mode = host_config.get("NetworkMode") or "default"
    shared_net = mode.startswith("container:")

    if body.get("Hostname") == cid[:12] or shared_net:
        body.pop("Hostname", None)
        body.pop("Domainname", None)
    if shared_net:
        body.pop("ExposedPorts", None)
        body.pop("MacAddress", None)
        ref = mode.split(":", 1)[1]
        if parent_ids and ref in parent_ids:
            host_config["NetworkMode"] = "container:" + parent_ids[ref]

    # Volumes anonymes : les rattacher explicitement, sinon Docker en créerait
    # de nouveaux, vides.
    binds = list(host_config.get("Binds") or [])
    covered = {_bind_destination(b) for b in binds}
    covered |= {m.get("Target") for m in (host_config.get("Mounts") or [])}
    for mount in attrs.get("Mounts") or []:
        if mount.get("Type") != "volume":
            continue
        dest = mount.get("Destination")
        if not dest or dest in covered or not mount.get("Name"):
            continue
        bind = f"{mount['Name']}:{dest}"
        if mount.get("RW") is False:
            bind += ":ro"
        binds.append(bind)
        covered.add(dest)
    if binds:
        host_config["Binds"] = binds
    body["HostConfig"] = host_config

    extra: list[tuple[str, dict]] = []
    networks = (attrs.get("NetworkSettings") or {}).get("Networks") or {}
    if not shared_net and mode not in ("host", "none"):
        primary = "bridge" if mode == "default" else mode
        if primary not in networks and networks:
            primary = next(iter(networks))
        endpoints = {}
        for net_name, endpoint in networks.items():
            settings = {}
            aliases = [a for a in (endpoint.get("Aliases") or []) if a not in (cid[:12], cid)]
            if aliases:
                settings["Aliases"] = aliases
            if endpoint.get("IPAMConfig"):
                settings["IPAMConfig"] = endpoint["IPAMConfig"]
            if endpoint.get("Links"):
                settings["Links"] = endpoint["Links"]
            if net_name == primary:
                endpoints[net_name] = settings
            else:
                extra.append((net_name, settings))
        body["NetworkingConfig"] = {"EndpointsConfig": endpoints}

    return body, extra


# ---------------------------------------------------------------------------
# Journal
# ---------------------------------------------------------------------------

def load_journal(path: Path) -> dict | None:
    if not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def save_journal(path: Path, journal: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(journal, ensure_ascii=False, indent=2), encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)


# ---------------------------------------------------------------------------
# Fichiers
# ---------------------------------------------------------------------------

def rewrite_rule_files(rules_dir: str, backup_dir: str, old: str, new: str, dry_run: bool) -> list[dict]:
    if not rules_dir or not os.path.isdir(rules_dir):
        return []
    done = []
    for root, _, files in os.walk(rules_dir):
        for filename in sorted(files):
            path = os.path.join(root, filename)
            if os.path.splitext(filename)[1].lower() not in RULE_EXT:
                continue
            if not os.path.isfile(path) or os.path.islink(path):
                continue
            try:
                text = Path(path).read_text(encoding="utf-8")
            except (UnicodeDecodeError, OSError):
                continue
            replaced = replace_domain(text, old, new)
            if replaced == text:
                continue
            entry = {"path": path}
            if not dry_run:
                rel = os.path.relpath(path, rules_dir)
                backup = os.path.join(backup_dir, "rules", rel)
                os.makedirs(os.path.dirname(backup), exist_ok=True)
                shutil.copy2(path, backup)
                entry["backup"] = backup
                Path(path).write_text(replaced, encoding="utf-8")
            done.append(entry)
    return done


def _skip_dir(name: str) -> bool:
    lower = name.lower()
    return name.startswith(".") or any(word in lower for word in SCAN_SKIP_DIR_WORDS)


def scan_files(scan_dir: str, old: str, exclude: str = "") -> list[str]:
    """Liste (sans modifier) des fichiers de config contenant l'ancien domaine."""
    if not scan_dir or not os.path.isdir(scan_dir):
        return []
    pattern = domain_pattern(old)
    found: list[str] = []
    seen = 0
    deadline = time.monotonic() + SCAN_MAX_SECONDS
    base = os.path.abspath(scan_dir)
    base_depth = base.rstrip(os.sep).count(os.sep)
    exclude = os.path.abspath(exclude) if exclude else ""
    for root, dirs, files in os.walk(base):
        root_abs = os.path.abspath(root)
        if exclude and (root_abs == exclude or root_abs.startswith(exclude + os.sep)):
            dirs[:] = []
            continue
        depth = root_abs.count(os.sep) - base_depth
        if depth >= SCAN_MAX_DEPTH:
            dirs[:] = []
        else:
            dirs[:] = sorted(d for d in dirs if not _skip_dir(d))
        for filename in sorted(files):
            if filename.lower() in SCAN_SKIP_FILES:
                continue
            if os.path.splitext(filename)[1].lower() not in SCAN_CONFIG_EXT:
                continue
            seen += 1
            if seen > SCAN_MAX_FILES or time.monotonic() > deadline or len(found) >= SCAN_MAX_RESULTS:
                return found
            path = os.path.join(root, filename)
            try:
                if os.path.islink(path) or os.path.getsize(path) > SCAN_MAX_FILE:
                    continue
                with open(path, "rb") as handle:
                    data = handle.read()
            except OSError:
                continue
            if b"\x00" in data:
                continue
            if pattern.search(data.decode("utf-8", "ignore")):
                found.append(path)
    return found


# ---------------------------------------------------------------------------
# Opérations Docker
# ---------------------------------------------------------------------------

def get_client():
    import docker  # importé ici pour que les tests n'en dépendent pas

    return docker.APIClient(version="auto")


def list_containers(client) -> list[dict]:
    return [client.inspect_container(c["Id"]) for c in client.containers(all=True)]


def wait_started(client, cid: str, previous_health: str) -> str:
    """Vérifie que le nouveau conteneur tourne. Retourne un avertissement éventuel."""
    time.sleep(START_GRACE)
    state = client.inspect_container(cid).get("State") or {}
    if state.get("Status") != "running":
        logs = ""
        try:
            logs = client.logs(cid, tail=5).decode("utf-8", "ignore").strip()
        except Exception:
            pass
        raise MigrationError(f"le conteneur ne tourne pas (état : {state.get('Status')}) {logs}")
    if previous_health != "healthy" or "Health" not in state:
        return ""
    deadline = time.monotonic() + HEALTH_TIMEOUT
    while time.monotonic() < deadline:
        health = ((client.inspect_container(cid).get("State") or {}).get("Health") or {}).get("Status")
        if health == "healthy":
            return ""
        if health == "unhealthy":
            raise MigrationError("le conteneur est démarré mais signalé en mauvaise santé")
        time.sleep(3)
    return "démarré, mais toujours en cours de vérification de santé"


def find_container(client, ref: str) -> dict | None:
    try:
        return client.inspect_container(ref)
    except Exception:
        return None


def restore_one(client, item: dict) -> None:
    """Remet l'ancien conteneur à sa place."""
    name = item["name"]
    current = find_container(client, name)
    if current and current.get("Id") != item["old_id"]:
        client.remove_container(current["Id"], force=True)
    old = find_container(client, item["old_id"])
    if not old:
        raise MigrationError(f"ancien conteneur {name} introuvable")
    if container_name(old) != name:
        client.rename(item["old_id"], name)
    policy = item.get("restart_policy")
    if policy:
        client.update_container(item["old_id"], restart_policy=policy)
    if item.get("was_running"):
        client.start(item["old_id"])


def migrate_one(client, item: dict, old: str, new: str, set_env: dict,
                parent_ids: dict, save) -> None:
    attrs = client.inspect_container(item["old_id"])
    name = item["name"]

    if item["status"] == "planned":
        item["was_running"] = bool((attrs.get("State") or {}).get("Running"))
        item["health"] = ((attrs.get("State") or {}).get("Health") or {}).get("Status", "")
        item["restart_policy"] = (attrs.get("HostConfig") or {}).get("RestartPolicy")
        client.rename(item["old_id"], name + OLD_SUFFIX)
        item["status"] = "renamed"
        save()
        # Empêche l'ancien conteneur de redémarrer seul (redémarrage du
        # démon Docker) pendant qu'il est mis de côté.
        client.update_container(item["old_id"], restart_policy={"Name": "no"})
        if item["was_running"]:
            client.stop(item["old_id"], timeout=int((attrs.get("Config") or {}).get("StopTimeout") or 30))
        item["status"] = "parked"
        save()

    # Reprise : supprimer un nouveau conteneur à moitié créé.
    current = find_container(client, name)
    if current and current.get("Id") != item["old_id"]:
        client.remove_container(current["Id"], force=True)

    image = resolve_image(client, attrs)
    body, extra = build_create_body(attrs, old, new, image, set_env, parent_ids)
    created = client.create_container_from_config(body, name=name)
    new_id = created["Id"]
    item["new_id"] = new_id
    save()
    for net_name, settings in extra:
        client.connect_container_to_network(
            new_id,
            net_name,
            aliases=settings.get("Aliases"),
            links=[tuple(str(l).split(":", 1)) for l in settings.get("Links") or []] or None,
            ipv4_address=(settings.get("IPAMConfig") or {}).get("IPv4Address"),
            ipv6_address=(settings.get("IPAMConfig") or {}).get("IPv6Address"),
        )
    if item["was_running"]:
        client.start(new_id)
        item["warning"] = wait_started(client, new_id, item.get("health", ""))
    item["status"] = "done"
    save()


# ---------------------------------------------------------------------------
# Commandes
# ---------------------------------------------------------------------------

def cmd_plan(client, config: dict) -> dict:
    old, new = config["old"], config["new"]
    plan = build_plan(list_containers(client), old, new, config.get("set_env"))
    plan["rule_files"] = [e["path"] for e in rewrite_rule_files(
        config.get("rules_dir", ""), "", old, new, dry_run=True)]
    plan["journal_exists"] = Path(config["journal"]).is_file()
    plan["self_container"] = os.path.exists("/.dockerenv")
    return plan


def cmd_apply(client, config: dict) -> dict:
    old, new = config["old"], config["new"]
    set_env = config.get("set_env") or {}
    journal_path = Path(config["journal"])
    journal = load_journal(journal_path)

    if journal is None:
        containers = list_containers(client)
        plan = build_plan(containers, old, new, set_env)
        ids = {container_name(c): c["Id"] for c in containers}
        journal = {
            "old": old,
            "new": new,
            "started": int(time.time()),
            "items": [
                {"name": e["name"], "old_id": ids[e["name"]], "status": "planned"}
                for e in plan["containers"]
            ],
            "files": [],
            "hosts": plan["hosts"],
            # Conservé (journal en 0600) pour qu'une reprise applique les
            # mêmes valeurs, par exemple de nouveaux identifiants Cloudflare.
            "set_env": set_env,
        }
        save_journal(journal_path, journal)
        journal["files"] = rewrite_rule_files(
            config.get("rules_dir", ""), config.get("backup_dir", ""), old, new, dry_run=False)
        save_journal(journal_path, journal)
    elif journal.get("old") != old or journal.get("new") != new:
        raise MigrationError(
            f"une migration {journal.get('old')} -> {journal.get('new')} est déjà en cours")
    elif any(i["status"] == "restored" for i in journal["items"]):
        raise MigrationError("une annulation est en cours : relancez l'annulation pour la terminer")
    else:
        set_env = journal.get("set_env") or set_env

    def save():
        save_journal(journal_path, journal)

    # Nouvel ID de chaque conteneur recréé (pour les réseaux partagés).
    parent_ids: dict[str, str] = {}
    for item in journal["items"]:
        if item.get("new_id"):
            parent_ids[item["old_id"]] = item["new_id"]
            parent_ids[item["old_id"][:12]] = item["new_id"]
            parent_ids[item["name"]] = item["new_id"]

    total = len(journal["items"])
    for index, item in enumerate(journal["items"], start=1):
        if item["status"] in ("done", "failed"):
            continue
        log(f"[{index}/{total}] {item['name']}")
        try:
            migrate_one(client, item, old, new, set_env, parent_ids, save)
            parent_ids[item["old_id"]] = item["new_id"]
            parent_ids[item["old_id"][:12]] = item["new_id"]
            parent_ids[item["name"]] = item["new_id"]
            log(f"    OK {item.get('warning') or ''}".rstrip())
        except Exception as exc:  # on remet l'ancien conteneur et on continue
            item["error"] = str(exc)
            log(f"    ÉCHEC : {exc} — remise en place de l'ancien conteneur")
            try:
                restore_one(client, item)
                item["status"] = "failed"
            except Exception as restore_exc:
                item["status"] = "failed_restore"
                item["error"] += f" ; remise en place impossible : {restore_exc}"
            item.pop("new_id", None)
            save()

    return summary(journal)


def summary(journal: dict) -> dict:
    items = journal.get("items", [])
    return {
        "old": journal.get("old"),
        "new": journal.get("new"),
        "done": [i["name"] for i in items if i["status"] == "done"],
        "warnings": [{"name": i["name"], "warning": i["warning"]} for i in items if i.get("warning")],
        "failed": [{"name": i["name"], "error": i.get("error", "")} for i in items
                   if i["status"] in ("failed", "failed_restore")],
        "pending": [i["name"] for i in items if i["status"] not in ("done", "failed", "failed_restore")],
        "files": [f["path"] for f in journal.get("files", [])],
        "hosts": journal.get("hosts", []),
    }


def cmd_rollback(client, config: dict) -> dict:
    journal_path = Path(config["journal"])
    journal = load_journal(journal_path)
    if journal is None:
        raise MigrationError("aucune migration en cours")
    restored, errors = [], []
    # Ordre du plan (parents d'abord) : une appli qui partage le réseau d'une
    # passerelle ne peut redémarrer qu'une fois l'ancienne passerelle relancée.
    for item in journal["items"]:
        if item["status"] in ("planned", "failed", "restored"):
            continue
        try:
            restore_one(client, item)
            item["status"] = "restored"
            restored.append(item["name"])
        except Exception as exc:
            errors.append({"name": item["name"], "error": str(exc)})
        save_journal(journal_path, journal)
    for entry in journal.get("files", []):
        backup = entry.get("backup")
        if backup and os.path.isfile(backup):
            shutil.copy2(backup, entry["path"])
    if not errors:
        journal_path.unlink()
        backup_dir = config.get("backup_dir")
        if backup_dir and os.path.isdir(backup_dir):
            shutil.rmtree(backup_dir, ignore_errors=True)
    return {"restored": restored, "errors": errors}


def cmd_finish(client, config: dict) -> dict:
    journal_path = Path(config["journal"])
    journal = load_journal(journal_path)
    if journal is None:
        return {"removed": [], "errors": []}
    if any(i["status"] == "restored" for i in journal["items"]):
        raise MigrationError("une annulation est en cours : relancez l'annulation pour la terminer")
    removed, errors = [], []
    for item in journal["items"]:
        if item["status"] != "done":
            continue
        try:
            if find_container(client, item["old_id"]):
                client.remove_container(item["old_id"], force=True)
            removed.append(item["name"])
        except Exception as exc:
            errors.append({"name": item["name"], "error": str(exc)})
    if not errors:
        journal_path.unlink()
        backup_dir = config.get("backup_dir")
        if backup_dir and os.path.isdir(backup_dir):
            shutil.rmtree(backup_dir, ignore_errors=True)
    return {"removed": removed, "errors": errors}


def cmd_scan(_client, config: dict) -> dict:
    return {"files": scan_files(config.get("scan_dir", ""), config["old"],
                                exclude=config.get("rules_dir", ""))}


COMMANDS = {
    "plan": cmd_plan,
    "apply": cmd_apply,
    "rollback": cmd_rollback,
    "finish": cmd_finish,
    "scan": cmd_scan,
}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Changement de domaine SSDV2 sans réinstallation")
    parser.add_argument("command", choices=sorted(COMMANDS))
    parser.add_argument("--config", required=True, help="fichier JSON 0600")
    args = parser.parse_args(argv)

    try:
        config = json.loads(Path(args.config).read_text(encoding="utf-8"))
        for key in ("old", "new", "journal"):
            if not config.get(key):
                raise MigrationError(f"paramètre manquant : {key}")
        config["old"] = str(config["old"]).strip().lower().strip(".")
        config["new"] = str(config["new"]).strip().lower().strip(".")
        client = None if args.command == "scan" else get_client()
        payload = COMMANDS[args.command](client, config)
    except (OSError, json.JSONDecodeError, MigrationError) as exc:
        print(str(exc), file=sys.stderr)
        return 2
    except Exception as exc:  # erreur Docker inattendue
        print(f"erreur inattendue : {exc}", file=sys.stderr)
        return 3

    print(json.dumps(payload, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
