"""Secrets et mots de passe par défaut (issue projetssd/ssdv2 #120, lot « secrets »).

Contrat statique : plus aucun mot de passe de base égal au nom de l'application,
plus de secret applicatif fixe, valeurs de debug et d'inscription corrigées.

Comportement réel (Ansible) des deux templates communs :

- `db_password.yml` : mot de passe aléatoire persisté pour une installation
  neuve, ancien mot de passe (`pgrole`) conservé et écrit dans le fichier pour
  une base existante, jamais affiché ;
- `persistent_secret.yml` : même règle pour les secrets applicatifs, avec la
  valeur historique conservée pour une application déjà installée.

Lancement : python3 tests/test_default_secrets.py
"""
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "includes/dockerapps"
ANSIBLE = Path(
    os.environ.get("ANSIBLE_PLAYBOOK")
    or shutil.which("ansible-playbook")
    or ROOT / "venv/bin/ansible-playbook"
)
USER = os.environ.get("USER", "fixture")
PW = "pg_db_password | default(pgrole)"

# Applications dont la base avait le nom de l'application pour mot de passe.
DB_APPS = [
    "grist", "vikunja", "baserow", "cypht", "chevereto", "kresus", "mealie",
    "n8nio", "mediawiki", "nextcloud", "vvveb", "yourls", "paperless",
    "plausible", "espocrm",
]


def load(rel):
    return yaml.safe_load((APPS / rel).read_text())


def text(rel):
    path = APPS / rel
    return path.read_text() if path.is_file() else ""


def app_sources(app):
    """Texte de tous les fichiers qui configurent l'application et sa base."""
    out = [text(f"vars/{app}.yml"), text(f"pretasks/{app}.yml"), text(f"posttasks/{app}.yml")]
    return "\n".join(out)


class DatabasePasswordContract(unittest.TestCase):
    def test_every_database_app_generates_its_password(self):
        for app in DB_APPS:
            with self.subTest(app=app):
                data = load(f"vars/{app}.yml")
                hooks = set(data.get("posttasks") or [])
                self.assertTrue(
                    data.get("pg_db_secret") is True
                    or hooks & {"mariadb", "postgresql", "mariadb_officiel"},
                    f"{app} : pg_db_password n'est pas généré (pg_db_secret absent)",
                )

    def test_no_database_password_equals_the_app_name(self):
        # Une valeur de mot de passe de base égale à `pgrole`, `{{pgrole}}` ou au
        # nom littéral de l'application est interdite hors `default(pgrole)`.
        key = re.compile(
            r"(?:PASS(?:WORD)?|PASSWD)\b[\"']?\s*[:=]\s*[\"']?(?P<value>[^\"'\n]+)",
            re.I,
        )
        problems = []
        for app in DB_APPS:
            source = app_sources(app)
            for match in key.finditer(source):
                value = match.group("value").strip()
                bare = value.replace("{{", "").replace("}}", "").strip()
                if bare in {"pgrole", app} or value == f"password={app}":
                    problems.append(f"{app}: {match.group(0).strip()}")
            for line in source.splitlines():
                if re.search(r"^\s*-\s*password=", line) and PW not in line:
                    problems.append(f"{app}: {line.strip()}")
        self.assertEqual(problems, [])

    def test_application_and_database_read_the_same_value(self):
        # Chaque application déclare PW des deux côtés : consommateur (vars) et
        # producteur (pretask ou posttask ; Plausible fait les deux dans sa pretask).
        expectations = {
            "grist": ("vars/grist.yml", "pretasks/grist.yml"),
            "vikunja": ("vars/vikunja.yml", "pretasks/vikunja.yml"),
            "baserow": ("vars/baserow.yml", "pretasks/baserow.yml"),
            "mealie": ("vars/mealie.yml", "pretasks/mealie.yml"),
            "n8nio": ("vars/n8nio.yml", "pretasks/n8nio.yml"),
            "plausible": ("pretasks/plausible.yml",),
            "espocrm": ("vars/espocrm.yml", "pretasks/espocrm.yml"),
            "paperless": ("vars/paperless.yml", "pretasks/paperless.yml"),
            "vvveb": ("vars/vvveb.yml", "posttasks/vvveb.yml"),
        }
        for app, files in expectations.items():
            for rel in files:
                with self.subTest(app=app, file=rel):
                    self.assertIn(PW, text(rel))

    def test_template_hooks_use_the_same_expression(self):
        # cypht, chevereto, yourls, kresus, mediawiki, nextcloud : base créée par
        # un template commun qui lit `pg_db_password | default(pgrole)`.
        for template in ("mariadb", "postgresql", "mariadb_officiel"):
            self.assertIn(PW, text(f"templates/generique/{template}.yml"))
        for app, key in {
            "cypht": "CYPHT_DB_PASS",
            "chevereto": "CHEVERETO_DB_PASSWORD",
            "kresus": "KRESUS_DB_PASSWORD",
            "yourls": "YOURLS_DB_PASS",
            "vvveb": "DB_PASSWORD",
        }.items():
            with self.subTest(app=app):
                env = load(f"vars/{app}.yml")["pg_env"]
                self.assertIn(PW, env[key])

    def test_yourls_matches_the_mariadb_template(self):
        env = load("vars/yourls.yml")["pg_env"]
        template = text("templates/generique/mariadb.yml")
        self.assertIn(f'MYSQL_PASSWORD: "{{{{ {PW} }}}}"', template)
        self.assertEqual(env["YOURLS_DB_PASS"], f"{{{{ {PW} }}}}")

    def test_non_default_database_locations_are_declared(self):
        # La détection d'une base existante suit le dossier et le conteneur réels.
        self.assertTrue(load("vars/espocrm.yml")["pg_db_data_dir"].endswith("/mysql"))
        self.assertEqual(load("vars/espocrm.yml")["pg_db_container"], "mysql")
        self.assertTrue(load("vars/paperless.yml")["pg_db_data_dir"].endswith("/mariadb"))
        self.assertEqual(load("vars/paperless.yml")["pg_db_container"], "mariadb")
        self.assertTrue(load("vars/plausible.yml")["pg_db_data_dir"].endswith("/plausible/db"))

    def test_password_is_computed_before_pretasks(self):
        # Grist, vikunja, baserow, mealie, n8nio, plausible, paperless et espocrm
        # créent leur base dans une pretask : le mot de passe doit exister avant.
        playbook = (APPS / "vars/generique.yml").read_text()
        self.assertLess(playbook.index("templates/generique/db_password.yml"),
                        playbook.index("pretasks/{{ pgrole }}.yml"))
        self.assertLess(playbook.index("persistent_secret.yml"),
                        playbook.index("pretasks/{{ pgrole }}.yml"))

    def test_grist_database_network_depends_on_the_password(self):
        pretask = text("pretasks/grist.yml")
        self.assertIn("pgrole ~ '-net'", pretask)
        self.assertIn("== pgrole", pretask)
        grist = load("vars/grist.yml")
        networks = [item["name"] for item in grist["specific_docker_info"]["networks"]]
        self.assertEqual(networks, ["traefik_proxy", "{{ pgrole }}-net"])
        for key in ("APP_HOME_URL", "GRIST_ALLOWED_HOSTS", "GRIST_DOMAIN"):
            self.assertIn("sub[pgrole][pgrole]", grist["pg_env"][key])


class ApplicationSecretContract(unittest.TestCase):
    def secrets(self, app):
        return {item["name"]: item for item in load(f"vars/{app}.yml")["pg_secrets"]}

    def test_fixed_application_secrets_are_replaced(self):
        checks = {
            "weddingshare": {
                "ACCOUNT_OWNER_PASSWORD": "weddingshare_admin_password",
                "ENCRYPTION_KEY": "weddingshare_encryption_key",
                "ENCRYPTION_SALT": "weddingshare_encryption_salt",
            },
            "librespeed": {"PASSWORD": "librespeed_stats_password"},
            "espocrm": {"ESPOCRM_ADMIN_PASSWORD": "espocrm_admin_password"},
            "paperless": {"PAPERLESS_SECRET_KEY": "paperless_secret_key"},
            "neko": {
                "NEKO_MEMBER_MULTIUSER_USER_PASSWORD": "neko_user_password",
                "NEKO_MEMBER_MULTIUSER_ADMIN_PASSWORD": "neko_admin_password",
            },
        }
        for app, keys in checks.items():
            data = load(f"vars/{app}.yml")
            facts = {item["fact"] for item in data["pg_secrets"]}
            for key, fact in keys.items():
                with self.subTest(app=app, key=key):
                    self.assertEqual(data["pg_env"][key], f"{{{{ {fact} }}}}")
                    self.assertIn(fact, facts)

    def test_plausible_secret_key_base_is_generated(self):
        pretask = text("pretasks/plausible.yml")
        self.assertIn('SECRET_KEY_BASE: "{{ plausible_secret_key_base }}"', pretask)
        self.assertNotIn("UUz8NoHVhXd3", pretask)
        self.assertEqual(self.secrets("plausible")["secret_key_base"]["fact"],
                         "plausible_secret_key_base")

    def test_existing_installations_keep_their_historical_values(self):
        legacy = {
            ("weddingshare", "admin_password"): "admin",
            ("weddingshare", "encryption_key"): "ChangeMe",
            ("weddingshare", "encryption_salt"): "ChangeMe",
            ("librespeed", "stats_password"): "PASSWORD",
            ("espocrm", "admin_password"): "password",
            ("neko", "user_password"): "neko",
            ("neko", "admin_password"): "admin",
            ("paperless", "mariadb_root_password"): "paperless",
            ("plausible", "secret_key_base"):
                "UUz8NoHVhXd3XDyS7MFshvfcWZTeQBWtpnomgJzUt2WvqceQq7kbSGXCLq2AisusGwoQ5ui",
        }
        for (app, name), value in legacy.items():
            with self.subTest(app=app, secret=name):
                self.assertEqual(self.secrets(app)[name]["legacy"], value)
        self.assertIn("user.pass", self.secrets("paperless")["secret_key"]["legacy"])

    def test_encryption_data_directories_prove_an_existing_install(self):
        for name in ("encryption_key", "encryption_salt"):
            self.assertIn("weddingshare/config",
                          self.secrets("weddingshare")[name]["existing_dir"])

    def test_neko_uses_the_public_address_of_the_server(self):
        env = load("vars/neko.yml")["pg_env"]
        self.assertEqual(env["NEKO_WEBRTC_NAT1TO1"], "{{ network.ipv4 }}")
        self.assertNotRegex(json.dumps(env), r"\b\d{1,3}(\.\d{1,3}){3}\b")

    def test_generated_credentials_are_announced_without_their_value(self):
        for app in ("weddingshare", "librespeed", "neko", "espocrm"):
            with self.subTest(app=app):
                data = load(f"vars/{app}.yml")
                self.assertIn("show_secrets", data["posttasks"])
                self.assertTrue(any(item.get("show") for item in data["pg_secrets"]))
        hook = text("posttasks/show_secrets.yml")
        self.assertIn("cat ", hook)
        self.assertNotIn("lookup('password'", hook)
        self.assertNotIn("lookup('file'", hook)


class HardeningContract(unittest.TestCase):
    def test_coolify_runs_in_production_without_debug(self):
        env = load("vars/coolify.yml")["pg_env"]
        self.assertEqual(env["APP_ENV"], "production")
        self.assertEqual(env["APP_DEBUG"], "false")

    def test_firefoxsyncserver_is_served_over_https_without_debug(self):
        self.assertIn('url_public: "https://', text("pretasks/firefoxsyncserver.yml"))
        env = load("vars/firefoxsyncserver.yml")["pg_env"]
        self.assertEqual(env["SYNCSERVER_DEBUG_ENABLED"], "false")

    def test_mediawiki_keeps_settings_and_images_for_new_installs(self):
        vars_text = text("vars/mediawiki.yml")
        self.assertIn("/var/www/html/images", vars_text)
        self.assertIn("/var/www/html/config", vars_text)
        self.assertIn("MW_CONFIG_FILE", vars_text)
        self.assertIn("mediawiki_new_layout", vars_text)
        pretask = text("pretasks/mediawiki.yml")
        # Une installation existante (conteneur sans dossier config) n'est pas recréée.
        self.assertIn("not in (ssdv2_containers_before.stdout_lines", pretask)


def sudo_available():
    return subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode == 0


@unittest.skipUnless(ANSIBLE.is_file() and sudo_available(), "Ansible et sudo sans mot de passe requis")
class TemplateBehaviour(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name)
        self.storage = self.base / "storage"
        self.app_dir = self.storage / "docker" / USER / "demo"
        self.app_dir.mkdir(parents=True)

    def run_play(self, tasks, variables=None, containers=()):
        play = [{
            "hosts": "localhost",
            "gather_facts": False,
            "vars": dict(
                {
                    "pgrole": "demo",
                    "settings": {"storage": str(self.storage), "source": str(ROOT)},
                    "ssdv2_containers_before": {"stdout_lines": list(containers)},
                },
                **(variables or {}),
            ),
            "tasks": tasks + [{
                "name": "Relever les valeurs",
                "no_log": True,
                "ansible.builtin.copy": {
                    "dest": str(self.base / "facts.json"),
                    "content": "{{ {'db': pg_db_password | default(none),"
                               " 'secret': demo_secret | default(none),"
                               " 'second': demo_second | default(none)} | to_json }}",
                },
            }],
        }]
        path = self.base / "play.json"
        path.write_text(json.dumps(play))
        env = dict(os.environ, MYUID=str(os.getuid()), MYGID=str(os.getgid()), USER=USER)
        result = subprocess.run(
            [str(ANSIBLE), "-i", "localhost,", "-c", "local", str(path), "-vv"],
            capture_output=True, text=True, timeout=180, env=env,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output[-3000:])
        return output, json.loads((self.base / "facts.json").read_text())

    def db_password(self, variables=None, containers=()):
        tasks = [{"include_tasks": str(APPS / "templates/generique/db_password.yml")}]
        return self.run_play(tasks, variables, containers)

    def secrets(self, items, containers=()):
        tasks = [{
            "include_tasks": str(APPS / "templates/generique/persistent_secret.yml"),
            "loop": items,
            "loop_control": {"loop_var": "secret_item", "label": "{{ secret_item.name }}"},
        }]
        return self.run_play(tasks, None, containers)

    @property
    def password_file(self):
        return self.app_dir / "db_password"

    def test_new_installation_gets_a_persistent_random_password(self):
        output, facts = self.db_password({"pg_db_secret": True})
        password = facts["db"]
        self.assertRegex(password, r"^[A-Za-z0-9]{32}$")
        self.assertNotEqual(password, "demo")
        self.assertEqual(self.password_file.read_text().strip(), password)
        self.assertEqual(oct(self.password_file.stat().st_mode & 0o777), "0o600")
        self.assertNotIn(password, output)
        _, again = self.db_password({"pg_db_secret": True})
        self.assertEqual(again["db"], password)

    def test_existing_database_keeps_the_historical_password(self):
        data = self.app_dir / "db-demo" / "data"
        data.mkdir(parents=True)
        (data / "PG_VERSION").write_text("16\n")
        _, facts = self.db_password({"pg_db_secret": True})
        self.assertEqual(facts["db"], "demo")
        self.assertEqual(self.password_file.read_text().strip(), "demo")
        self.assertEqual(oct(self.password_file.stat().st_mode & 0o777), "0o600")
        # Les exécutions suivantes restent sur la valeur historique.
        _, again = self.db_password({"pg_db_secret": True})
        self.assertEqual(again["db"], "demo")

    def test_existing_database_container_without_visible_data_is_kept(self):
        # Données dans un volume anonyme : seul le conteneur prouve l'existence.
        _, facts = self.db_password({"pg_db_secret": True}, containers=["db-demo", "demo"])
        self.assertEqual(facts["db"], "demo")

    def test_custom_database_location_and_container(self):
        shared = self.storage / "docker" / USER / "mysql"
        shared.mkdir(parents=True)
        (shared / "ibdata1").write_text("x")
        _, facts = self.db_password({"pg_db_secret": True, "pg_db_data_dir": str(shared)})
        self.assertEqual(facts["db"], "demo")

    def test_custom_database_container_name(self):
        _, facts = self.db_password(
            {"pg_db_secret": True, "pg_db_container": "mysql"}, containers=["mysql"])
        self.assertEqual(facts["db"], "demo")
        # Un conteneur db-demo d'une autre application ne compte pas dans ce cas.

    def test_existing_password_file_wins(self):
        self.password_file.write_text("choisi-par-l-utilisateur\n")
        (self.app_dir / "db-demo").mkdir()
        (self.app_dir / "db-demo" / "data").write_text("x")
        _, facts = self.db_password({"pg_db_secret": True})
        self.assertEqual(facts["db"], "choisi-par-l-utilisateur")

    def test_application_without_database_hook_is_untouched(self):
        _, facts = self.db_password({})
        self.assertIsNone(facts["db"])
        self.assertFalse(self.password_file.exists())

    def test_hook_listed_in_posttasks_enables_the_password(self):
        _, facts = self.db_password({"posttasks": ["postgresql"]})
        self.assertRegex(facts["db"], r"^[A-Za-z0-9]{32}$")

    def test_new_application_secret_is_random_and_persistent(self):
        item = {"name": "demo_key", "fact": "demo_secret", "legacy": "ChangeMe", "length": 40}
        output, facts = self.secrets([item])
        value = facts["secret"]
        self.assertRegex(value, r"^[A-Za-z0-9]{40}$")
        self.assertNotEqual(value, "ChangeMe")
        target = self.app_dir / "demo_key"
        self.assertEqual(target.read_text().strip(), value)
        self.assertEqual(oct(target.stat().st_mode & 0o777), "0o600")
        self.assertNotIn(value, output)
        _, again = self.secrets([item])
        self.assertEqual(again["secret"], value)

    def test_installed_application_keeps_its_historical_secret(self):
        item = {"name": "demo_key", "fact": "demo_secret", "legacy": "ChangeMe"}
        _, facts = self.secrets([item], containers=["demo"])
        self.assertEqual(facts["secret"], "ChangeMe")
        self.assertEqual((self.app_dir / "demo_key").read_text().strip(), "ChangeMe")
        _, again = self.secrets([item])  # le conteneur a disparu : le fichier reste la référence
        self.assertEqual(again["secret"], "ChangeMe")

    def test_existing_data_without_container_keeps_the_historical_secret(self):
        # Réinstallation après une suppression partielle : les données chiffrées
        # avec l'ancienne clé sont toujours là.
        config = self.app_dir / "config"
        config.mkdir()
        (config / "app.db").write_text("x")
        item = {"name": "demo_key", "fact": "demo_secret", "legacy": "ChangeMe",
                "existing_dir": str(config)}
        _, facts = self.secrets([item])
        self.assertEqual(facts["secret"], "ChangeMe")

    def test_legacy_value_is_never_printed(self):
        item = {"name": "demo_key", "fact": "demo_secret", "legacy": "valeur-historique-7f3a"}
        output, facts = self.secrets([item], containers=["demo"])
        self.assertEqual(facts["secret"], "valeur-historique-7f3a")
        self.assertNotIn("valeur-historique-7f3a", output)

    def test_several_secrets_are_independent(self):
        items = [
            {"name": "demo_key", "fact": "demo_secret"},
            {"name": "demo_other", "fact": "demo_second"},
        ]
        _, facts = self.secrets(items)
        self.assertNotEqual(facts["secret"], facts["second"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
