#!/usr/bin/env python3
"""Ajoute ou retire une URL de serveur personnalisée dans Ether-Remix.

Usage : etherremix_custom_url.py [--check] add|remove URL config.json
--check n'écrit rien. Code 3 : rien à changer.
"""
import json
import os
import stat
import sys
import tempfile


def main(argv):
    check = argv[:1] == ["--check"]
    action, url, path = argv[1:] if check else argv
    path = os.path.realpath(path)
    with open(path, encoding="utf-8") as handle:
        config = json.load(handle)
    plex = config.get("plex") or {}
    urls = plex.get("customUrls") or []
    others = [u for u in urls if u.rstrip("/") != url.rstrip("/")]
    if action == "add":
        new = urls if len(others) != len(urls) else urls + [url]
    elif action == "remove":
        new = others
    else:
        raise SystemExit(f"action inconnue : {action}")
    if new == urls:
        return 3
    if check:
        return 0
    config["plex"] = {**plex, "customUrls": new}
    info = os.stat(path)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(config, handle, indent=2, ensure_ascii=False)
            handle.write("\n")
        os.chmod(tmp, stat.S_IMODE(info.st_mode))
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
