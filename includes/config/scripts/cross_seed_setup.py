#!/usr/bin/env python3
"""Prépare la configuration de cross-seed à partir des applications installées.

Usage : cross_seed_setup.py <detect|probe|configure> ; paramètres JSON sur
l'entrée standard, résultat JSON sur la sortie standard. Les secrets ne passent
jamais en argument et ne figurent dans aucun message.

detect    clients torrent présents, Prowlarr, réglages mémorisés
probe     le client demande-t-il un identifiant ?
configure vérifie le client, écrit config.js et mémorise les réglages
"""
import base64
import http.cookiejar
import json
import os
import posixpath
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

# conteneur -> (préfixe cross-seed, port interne, chemin RPC)
CLIENTS = {
    "qbittorrent": ("qbittorrent", 8080, ""),
    "rutorrent": ("rtorrent", 8080, "/RPC2"),
    "transmission": ("transmission", 9091, "/transmission/rpc"),
}
ARRS = {"sonarr": 8989, "sonarr4k": 8989, "radarr": 7878, "radarr4k": 7878}
STATE = "ssdv2.json"


class SetupError(Exception):
    pass


def docker(*args, check=True):
    result = subprocess.run(["docker", *args], capture_output=True, text=True)
    if check and result.returncode != 0:
        raise SetupError(f"docker {args[0]} a échoué : {result.stderr.strip()}")
    return result


def inspect(name):
    result = docker("inspect", "--type", "container", name, check=False)
    return json.loads(result.stdout)[0] if result.returncode == 0 else None


def running(name):
    info = inspect(name)
    return bool(info and info["State"]["Running"])


def address(name):
    networks = inspect(name)["NetworkSettings"]["Networks"]
    network = networks.get("traefik_proxy") or next(iter(networks.values()))
    return network["IPAddress"]


def request(opener, url, data=None, headers=None):
    req = urllib.request.Request(url, data=data, headers=headers or {})
    try:
        with opener.open(req, timeout=15) as response:
            return response.status, response.read().decode(), response.headers
    except urllib.error.HTTPError as error:
        return error.code, "", error.headers
    except (urllib.error.URLError, OSError) as error:
        raise SetupError(f"{url.split('?')[0]} injoignable : {error}") from error


class Client:
    """Appels minimaux à l'API d'un client torrent : accès et dossier par défaut."""

    def __init__(self, app, host, user="", password=""):
        self.app = app
        _, port, path = CLIENTS[app]
        self.base = f"http://{host}:{port}"
        self.url = self.base + path
        self.user, self.password = user, password
        self.opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}),
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
        )

    def _basic(self):
        if not self.user:
            return {}
        token = base64.b64encode(f"{self.user}:{self.password}".encode()).decode()
        return {"Authorization": f"Basic {token}"}

    def save_path(self):
        """Dossier de téléchargement par défaut ; None si l'identifiant est refusé."""
        return getattr(self, f"_{self.app}")()

    def _qbittorrent(self):
        headers = {"Referer": self.base}
        if self.user:
            form = urllib.parse.urlencode({"username": self.user, "password": self.password})
            request(self.opener, f"{self.base}/api/v2/auth/login", form.encode(), headers)
        status, body, _ = request(self.opener, f"{self.base}/api/v2/app/preferences", headers=headers)
        if status in (401, 403):
            return None
        return json.loads(body)["save_path"]

    def _transmission(self):
        headers = self._basic()
        payload = json.dumps({"method": "session-get"}).encode()
        status, body, reply = request(self.opener, self.url, payload, headers)
        if status == 409:
            headers["X-Transmission-Session-Id"] = reply["X-Transmission-Session-Id"]
            status, body, _ = request(self.opener, self.url, payload, headers)
        if status == 401:
            return None
        return json.loads(body)["arguments"]["download-dir"]

    def _rutorrent(self):
        payload = b'<?xml version="1.0"?><methodCall><methodName>directory.default</methodName></methodCall>'
        headers = {"Content-Type": "text/xml", **self._basic()}
        status, body, _ = request(self.opener, self.url, payload, headers)
        if status == 401:
            return None
        found = re.search(r"<string>(.*?)</string>", body, re.S)
        if status != 200 or not found:
            raise SetupError(f"rTorrent : réponse inattendue (HTTP {status})")
        return found.group(1)


def client_url(app, name, user="", password=""):
    prefix, port, path = CLIENTS[app]
    auth = ""
    if user:
        auth = f"{urllib.parse.quote(user, safe='')}:{urllib.parse.quote(password, safe='')}@"
    return f"{prefix}:http://{auth}{name}:{port}{path}"


def data_volumes(info):
    """Montages du client, repris aux mêmes chemins (hors configuration et système)."""
    volumes = []
    for mount in info["Mounts"]:
        target = mount["Destination"]
        if mount["Type"] != "bind" or target == "/config" or re.match(r"/(etc|run|var/run)(/|$)", target):
            continue
        options = ["rw" if mount.get("RW", True) else "ro"]
        if mount.get("Propagation") in ("rshared", "rslave", "shared", "slave"):
            options.append(mount["Propagation"])
        volumes.append(f"{mount['Source']}:{target}:{','.join(options)}")
    return volumes


def mounted(path, volumes):
    targets = [volume.split(":")[1].rstrip("/") for volume in volumes]
    return any(path == target or path.startswith(target + "/") for target in targets)


def arr_config(name):
    result = docker("exec", name, "cat", "/config/config.xml", check=False)
    if result.returncode != 0:
        return None
    fields = {}
    for tag in ("ApiKey", "Port", "UrlBase"):
        found = re.search(rf"<{tag}>(.*?)</{tag}>", result.stdout)
        fields[tag] = found.group(1) if found else ""
    return fields if fields["ApiKey"] else None


def arr_base(name, port, config, host=None):
    base = config["UrlBase"].strip("/")
    return f"http://{host or name}:{config['Port'] or port}" + (f"/{base}" if base else "")


def arr_get(name, port, config, path):
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    url = arr_base(name, port, config, address(name)) + path
    status, body, _ = request(opener, url, headers={"X-Api-Key": config["ApiKey"]})
    if status != 200:
        raise SetupError(f"{name} : réponse HTTP {status}")
    return json.loads(body)


def torznab_urls(prowlarr):
    config = arr_config(prowlarr)
    if not config:
        raise SetupError("clé d'API de Prowlarr introuvable (config.xml)")
    indexers = arr_get(prowlarr, 9696, config, "/api/v1/indexer")
    base = arr_base(prowlarr, 9696, config)
    return [
        f"{base}/{indexer['id']}/api?apikey={config['ApiKey']}"
        for indexer in indexers
        if indexer.get("enable") and indexer.get("protocol") == "torrent"
    ]


def arr_urls(names):
    """URL des Sonarr et Radarr qui répondent ; cross-seed refuse de démarrer sinon."""
    found = {"sonarr": [], "radarr": []}
    for app, name in names.items():
        if not running(name):
            continue
        config = arr_config(name)
        try:
            if not config:
                raise SetupError("clé d'API introuvable")
            arr_get(name, ARRS[app], config, "/api/v3/system/status")
        except SetupError:
            continue
        kind = "sonarr" if app.startswith("sonarr") else "radarr"
        found[kind].append(f"{arr_base(name, ARRS[app], config)}?apikey={config['ApiKey']}")
    return found


def state_path(config_dir):
    """Hors du montage /config : le conteneur ne doit pas pouvoir choisir ses volumes."""
    return os.path.join(os.path.dirname(config_dir), STATE)


def read_state(config_dir):
    try:
        with open(state_path(config_dir), encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


def write_private(path, content):
    temporary = path + ".tmp"
    with os.fdopen(os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as handle:
        handle.write(content)
    os.replace(temporary, path)


def render(template, values):
    with open(template, encoding="utf-8") as handle:
        content = handle.read()
    # Une seule passe : une valeur insérée n'est jamais relue comme un repère.
    return re.sub(r"__([A-Z]+)__", lambda found: json.dumps(values[found.group(1)]), content)


def names(params):
    """Noms des conteneurs, surchargeables pour les tests."""
    defaults = {app: app for app in [*CLIENTS, *ARRS, "prowlarr"]}
    return {**defaults, **params.get("containers", {})}


def detect(params):
    containers = names(params)
    state = read_state(params["config_dir"])
    if not os.path.isfile(os.path.join(params["config_dir"], "config.js")):
        state = None
    return {
        "clients": [app for app in CLIENTS if running(containers[app])],
        "prowlarr": running(containers["prowlarr"]),
        "stored": {key: state[key] for key in ("client", "user")} if state else None,
        "volumes": state["volumes"] if state else [],
    }


def probe(params):
    app = params["client"]
    name = names(params)[app]
    return {"auth": Client(app, address(name)).save_path() is None}


def configure(params):
    containers, config_dir = names(params), params["config_dir"]
    app = params["client"]
    if app not in CLIENTS or not running(containers[app]):
        raise SetupError(f"client torrent « {app} » absent ou arrêté")
    if not running(containers["prowlarr"]):
        raise SetupError("Prowlarr est obligatoire : installez-le et démarrez-le, puis relancez")

    state = read_state(config_dir) or {}
    user = params.get("user") or ""
    password = params.get("password") or ""
    if not password and state.get("client") == app and user == state.get("user"):
        password = state.get("password", "")
    client = Client(app, address(containers[app]), user, password)
    save_path = client.save_path()
    if save_path is None:
        raise SetupError(f"identifiant ou mot de passe refusé par {app}")
    save_path = posixpath.normpath(save_path)

    volumes = data_volumes(inspect(containers[app]))
    if not mounted(save_path, volumes):
        raise SetupError(f"le dossier de {app} ({save_path}) n'est dans aucun volume partageable")
    link_dir = posixpath.join(save_path, "cross-seed-link")
    # Dans le conteneur du client : bons chemins, bon propriétaire, et le
    # dossier par défaut existe avant le premier téléchargement.
    docker("exec", "-u", f"{params['uid']}:{params['gid']}", containers[app], "mkdir", "-p", link_dir)

    torznab = torznab_urls(containers["prowlarr"])
    arrs = arr_urls({arr: containers[arr] for arr in ARRS})
    content = render(params["template"], {
        "APIKEY": params["api_key"],
        "TORZNAB": torznab,
        "SONARR": arrs["sonarr"],
        "RADARR": arrs["radarr"],
        "CLIENTS": [client_url(app, containers[app], user, password)],
        "LINKDIRS": [link_dir],
    })

    os.makedirs(config_dir, exist_ok=True)
    path = os.path.join(config_dir, "config.js")
    if os.path.isfile(path):
        shutil.copy2(path, path + ".bak")
        os.chmod(path + ".bak", 0o600)
    write_private(path, content)
    volumes_with_config = [f"{config_dir}:/config:rw", *volumes]
    write_private(state_path(config_dir), json.dumps(
        {"client": app, "user": user, "password": password, "volumes": volumes_with_config}))
    return {
        "volumes": volumes_with_config,
        "indexers": len(torznab),
        "sonarr": len(arrs["sonarr"]),
        "radarr": len(arrs["radarr"]),
        "link_dir": link_dir,
    }


def main(argv):
    actions = {"detect": detect, "probe": probe, "configure": configure}
    if len(argv) != 2 or argv[1] not in actions:
        print("usage : cross_seed_setup.py <detect|probe|configure>", file=sys.stderr)
        return 2
    try:
        print(json.dumps(actions[argv[1]](json.load(sys.stdin))))
    except SetupError as error:
        print(json.dumps({"error": str(error)}))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
