"""Le mot de passe de base de l'application et celui du conteneur db-<app> concordent.

generique.yml génère `pg_db_password` pour les nouvelles installations des
applications dont les posttasks contiennent un hook de base. Si l'application
le consomme alors que le hook crée la base avec un autre mot de passe, une
nouvelle installation ne peut pas se connecter à sa base.
"""
from pathlib import Path
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "includes/dockerapps"
DB_HOOKS = ("mariadb", "postgresql", "mariadb_officiel")


def hook_sources(name):
    """Contenu du hook et des templates qu'il inclut."""
    path = APPS / "posttasks" / f"{name}.yml"
    text = path.read_text()
    for template in DB_HOOKS:
        if f"templates/generique/{template}.yml" in text:
            text += (APPS / "templates/generique" / f"{template}.yml").read_text()
    return text


class DbPasswordTests(unittest.TestCase):
    def test_db_hooks_use_the_application_password(self):
        checked = 0
        for vars_file in sorted((APPS / "vars").glob("*.yml")):
            text = vars_file.read_text()
            if "pg_db_password" not in text:
                continue
            data = yaml.safe_load(text)
            if not isinstance(data, dict):  # playbook (generique.yml)
                continue
            for hook in set(data.get("posttasks") or []) & set(DB_HOOKS):
                checked += 1
                with self.subTest(app=vars_file.stem, hook=hook):
                    self.assertTrue(
                        "pg_db_password" in hook_sources(hook),
                        f"{vars_file.stem} consomme pg_db_password mais le hook "
                        f"{hook} crée la base avec un autre mot de passe",
                    )
        self.assertGreater(checked, 0)


if __name__ == "__main__":
    unittest.main()
