#!/usr/bin/env python3
"""Les entrées du menu qui installent une application visent le catalogue."""

import sqlite3
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

with sqlite3.connect(f"file:{ROOT / 'menu'}?mode=ro", uri=True) as db:
    actions = [
        row[0].split()
        for row in db.execute("select action from menu where action like 'launch_service %'")
    ]

missing = [
    app
    for _, app, *_ in actions
    if not (ROOT / "includes" / "dockerapps" / "vars" / f"{app}.yml").is_file()
]
assert not missing, f"entrées du menu sans application : {missing}"
assert ["launch_service", "ssdv2webui"] in actions, "le menu n'installe pas ssdv2webui"
print("OK")
