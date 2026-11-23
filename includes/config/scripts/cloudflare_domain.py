#!/usr/bin/env python3
"""Gestion Cloudflare pour le changement de domaine SSDV2.

Trois modes :

- ``preflight`` : vérifie que la zone existe et que les identifiants peuvent
  créer puis supprimer un enregistrement TXT temporaire. Aucun changement
  durable n'est laissé.
- ``cleanup`` : supprime les enregistrements A/AAAA/CNAME des sous-domaines
  SSDV2 de l'ancien domaine, ainsi que l'apex et le joker ``*.domaine``
  lorsqu'ils pointent encore vers l'IP du serveur.
- ``create`` : crée (ou corrige) les enregistrements A des sous-domaines du
  nouveau domaine vers l'IP du serveur, en reprenant le réglage « proxied »
  de l'enregistrement équivalent de l'ancien domaine.

Les identifiants ne sont jamais passés en ligne de commande : ils sont lus
depuis un fichier JSON temporaire en 0600, lui-même supprimé par l'appelant.
"""
from __future__ import annotations

import argparse
import json
import secrets
import sys
from pathlib import Path
from urllib import error, parse, request

API_BASE = "https://api.cloudflare.com/client/v4"
TIMEOUT = 20
DELETABLE_TYPES = {"A", "AAAA", "CNAME"}


class CloudflareError(RuntimeError):
    """Erreur fonctionnelle ou réseau côté Cloudflare."""


def _headers(config: dict, mode: str = "key") -> dict[str, str]:
    headers = {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "User-Agent": "SSDV2-domain-change/1.0",
    }
    login = str(config.get("login") or "").strip()
    api = str(config.get("api") or "").strip()
    if not api:
        raise CloudflareError("clé API Cloudflare absente")
    if mode == "bearer":
        headers["Authorization"] = f"Bearer {api}"
    else:
        if login:
            headers["X-Auth-Email"] = login
        headers["X-Auth-Key"] = api
    return headers


def _error_message(body: dict, fallback: str) -> str:
    messages = [
        str(item.get("message", item)) if isinstance(item, dict) else str(item)
        for item in (body.get("errors") or [])
    ]
    return "; ".join(messages) or fallback


def _request(config: dict, method: str, path: str, payload: dict | None = None):
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    login = str(config.get("login") or "").strip()
    modes = ["key", "bearer"] if login else ["bearer"]
    last_error: CloudflareError | None = None

    for mode in modes:
        req = request.Request(
            f"{API_BASE}{path}",
            data=data,
            headers=_headers(config, mode),
            method=method,
        )
        try:
            with request.urlopen(req, timeout=TIMEOUT) as response:
                raw = response.read()
        except error.HTTPError as exc:
            raw = exc.read()
            try:
                body = json.loads(raw or b"{}")
            except json.JSONDecodeError:
                body = {}
            message = _error_message(body, f"HTTP {exc.code} renvoyé par Cloudflare")
            last_error = CloudflareError(message)
            # Un jeton API Cloudflare n'accepte pas X-Auth-Key : on réessaie en
            # Bearer. Une clé globale valide ne passe jamais par cette branche.
            if exc.code in (400, 401, 403) and mode == "key":
                continue
            raise last_error from exc
        except error.URLError as exc:
            raise CloudflareError(f"Cloudflare injoignable : {exc.reason}") from exc

        try:
            body = json.loads(raw or b"{}")
        except json.JSONDecodeError as exc:
            raise CloudflareError("réponse Cloudflare invalide (JSON)") from exc

        if not body.get("success"):
            message = _error_message(body, "requête Cloudflare refusée")
            last_error = CloudflareError(message)
            if mode == "key" and login:
                continue
            raise last_error

        return body.get("result"), body.get("result_info") or {}

    raise last_error or CloudflareError("authentification Cloudflare refusée")


def zone_id(config: dict, domain: str) -> str:
    """Retourne la zone Cloudflare qui héberge ``domain``.

    Un domaine de seedbox peut être un sous-domaine (ex. ``seed.example.com``)
    géré dans la zone ``example.com``. On remonte donc les labels jusqu'à
    trouver une zone active.
    """
    labels = str(domain or "").strip().lower().strip(".").split(".")
    if len(labels) < 2:
        raise CloudflareError(f"domaine invalide : {domain}")

    for index in range(len(labels) - 1):
        candidate = ".".join(labels[index:])
        query = parse.urlencode(
            {"name": candidate, "status": "active", "match": "all"}
        )
        result, _ = _request(config, "GET", f"/zones?{query}")
        if result:
            return str(result[0]["id"])

    raise CloudflareError(f"aucune zone Cloudflare active pour {domain}")


def list_dns_records(config: dict, zone: str) -> list[dict]:
    records: list[dict] = []
    page = 1
    while True:
        result, info = _request(
            config,
            "GET",
            f"/zones/{zone}/dns_records?per_page=100&page={page}",
        )
        records.extend(result or [])
        total_pages = int(info.get("total_pages") or 1)
        if page >= total_pages:
            break
        page += 1
    return records


def preflight(config: dict) -> dict:
    domain = str(config.get("domain") or "").strip().lower().strip(".")
    if not domain:
        raise CloudflareError("domaine cible absent")
    zone = zone_id(config, domain)

    name = f"_ssdv2-preflight.{domain}"
    content = f"ssdv2-preflight-{secrets.token_hex(8)}"
    created, _ = _request(
        config,
        "POST",
        f"/zones/{zone}/dns_records",
        {
            "type": "TXT",
            "name": name,
            "content": content,
            "ttl": 60,
        },
    )
    record_id = (created or {}).get("id")
    if not record_id:
        raise CloudflareError("création du TXT de préflight impossible")

    try:
        _request(config, "DELETE", f"/zones/{zone}/dns_records/{record_id}")
    except CloudflareError as exc:
        raise CloudflareError(
            f"le TXT de préflight {name} n'a pas pu être supprimé : {exc}"
        ) from exc

    return {"domain": domain, "zone_id": zone, "test_record": name}


def target_names(config: dict) -> set[str]:
    domain = str(config.get("domain") or "").strip().lower().strip(".")
    targets: set[str] = set()
    for raw in config.get("names") or []:
        name = str(raw or "").strip().lower().strip(".")
        if not name:
            continue
        if name == domain or name.endswith(f".{domain}"):
            targets.add(name)
        else:
            targets.add(f"{name}.{domain}")
    return targets


def should_delete(
    record: dict,
    targets: set[str],
    domain: str,
    ipv4: str,
    new_domain: str = "",
) -> bool:
    name = str(record.get("name") or "").strip().lower().rstrip(".")
    record_type = str(record.get("type") or "").upper()

    # Ne jamais supprimer le nouveau domaine ni un de ses parents : le
    # changement peut se faire vers un sous-domaine de l'ancien domaine.
    if new_domain:
        if name == new_domain or new_domain.endswith(f".{name}"):
            return False

    if name in targets and record_type in DELETABLE_TYPES:
        return True

    if (
        name in {domain, f"*.{domain}"}
        and record_type in {"A", "AAAA"}
        and ipv4
        and str(record.get("content") or "").strip() == ipv4
    ):
        # Un joker *.ancien-domaine sert aussi le nouveau domaine lorsqu'il
        # est un sous-domaine de l'ancien : on le conserve dans ce cas.
        if new_domain.endswith(f".{domain}"):
            return False
        return True
    return False


def cleanup(config: dict) -> dict:
    domain = str(config.get("domain") or "").strip().lower().strip(".")
    ipv4 = str(config.get("ip") or "").strip()
    new_domain = str(config.get("new_domain") or "").strip().lower().strip(".")
    if not domain:
        raise CloudflareError("ancien domaine absent")

    zone = zone_id(config, domain)
    targets = target_names(config)
    deleted: list[str] = []
    failed: list[dict[str, str]] = []

    for record in list_dns_records(config, zone):
        if not should_delete(record, targets, domain, ipv4, new_domain):
            continue
        try:
            _request(
                config,
                "DELETE",
                f"/zones/{zone}/dns_records/{record['id']}",
            )
            deleted.append(str(record.get("name") or ""))
        except CloudflareError as exc:
            failed.append(
                {
                    "name": str(record.get("name") or ""),
                    "type": str(record.get("type") or ""),
                    "error": str(exc),
                }
            )

    return {
        "domain": domain,
        "zone_id": zone,
        "targets": sorted(targets),
        "deleted": deleted,
        "failed": failed,
    }


def _proxied_by_prefix(config: dict, old_domain: str) -> dict[str, bool]:
    """Réglage « proxied » des enregistrements A de l'ancien domaine.

    La clé est le préfixe (``plex`` pour ``plex.ancien.fr``, ``*`` pour le
    joker, ``@`` pour l'apex). Si l'ancienne zone n'est pas accessible avec ces
    identifiants, on retourne un dictionnaire vide (valeur par défaut : true).
    """
    if not old_domain:
        return {}
    try:
        zone = zone_id(config, old_domain)
        records = list_dns_records(config, zone)
    except CloudflareError:
        return {}

    result: dict[str, bool] = {}
    for record in records:
        if str(record.get("type") or "").upper() not in {"A", "AAAA", "CNAME"}:
            continue
        name = str(record.get("name") or "").strip().lower().rstrip(".")
        if name == old_domain:
            prefix = "@"
        elif name.endswith(f".{old_domain}"):
            prefix = name[: -len(old_domain) - 1]
        else:
            continue
        result[prefix] = bool(record.get("proxied", True))
    return result


def create(config: dict) -> dict:
    """Crée les enregistrements A du nouveau domaine (idempotent)."""
    domain = str(config.get("domain") or "").strip().lower().strip(".")
    old_domain = str(config.get("old_domain") or "").strip().lower().strip(".")
    ipv4 = str(config.get("ip") or "").strip()
    if not domain:
        raise CloudflareError("nouveau domaine absent")
    if not ipv4:
        raise CloudflareError("adresse IPv4 absente")

    zone = zone_id(config, domain)
    existing: dict[str, list[dict]] = {}
    for record in list_dns_records(config, zone):
        name = str(record.get("name") or "").strip().lower().rstrip(".")
        existing.setdefault(name, []).append(record)

    proxied_map = _proxied_by_prefix(config, old_domain)
    names = set(target_names(config))
    # Un joker *.ancien-domaine vers le serveur est reproduit sur le nouveau.
    if "*" in proxied_map:
        names.add(f"*.{domain}")

    created: list[str] = []
    updated: list[str] = []
    unchanged: list[str] = []
    conflicts: list[dict[str, str]] = []
    failed: list[dict[str, str]] = []

    for fqdn in sorted(names):
        if fqdn == domain:
            prefix = "@"
        else:
            prefix = fqdn[: -len(domain) - 1]
        proxied = proxied_map.get(prefix, True)
        records = existing.get(fqdn, [])
        try:
            cname = [r for r in records if str(r.get("type")).upper() == "CNAME"]
            a_records = [r for r in records if str(r.get("type")).upper() == "A"]
            if cname:
                conflicts.append({"name": fqdn, "error": "un enregistrement CNAME existe déjà"})
                continue
            if any(str(r.get("content") or "").strip() == ipv4 for r in a_records):
                unchanged.append(fqdn)
                continue
            payload = {
                "type": "A",
                "name": fqdn,
                "content": ipv4,
                "ttl": 1,
                "proxied": proxied,
            }
            if a_records:
                _request(
                    config,
                    "PUT",
                    f"/zones/{zone}/dns_records/{a_records[0]['id']}",
                    payload,
                )
                updated.append(fqdn)
            else:
                _request(config, "POST", f"/zones/{zone}/dns_records", payload)
                created.append(fqdn)
        except CloudflareError as exc:
            failed.append({"name": fqdn, "error": str(exc)})

    return {
        "domain": domain,
        "zone_id": zone,
        "created": created,
        "updated": updated,
        "unchanged": unchanged,
        "conflicts": conflicts,
        "failed": failed,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Préflight et nettoyage DNS Cloudflare pour SSDV2",
    )
    parser.add_argument("mode", choices=("preflight", "cleanup", "create"))
    parser.add_argument("--config", required=True, help="fichier JSON 0600")
    args = parser.parse_args(argv)

    try:
        config = json.loads(Path(args.config).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"configuration Cloudflare illisible : {exc}", file=sys.stderr)
        return 2

    try:
        modes = {"preflight": preflight, "cleanup": cleanup, "create": create}
        payload = modes[args.mode](config)
    except CloudflareError as exc:
        print(str(exc), file=sys.stderr)
        return 2

    print(json.dumps(payload, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
