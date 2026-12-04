"""Non-régression des cinq bugs d'installation de l'issue #120.

1. get_infos.sh : « Y » majuscule accepté pour Cloudflare.
2. seedbox.sh : un lancement en root (sans --force-root) s'arrête avant toute
   installation (premier_lancement, groupe docker, --migrate).
3. Ajout d'une adresse OAuth2 : redéploie réellement `oauth` et n'affiche le
   succès que si le playbook réussit.
4. Exemples Traefik des vars : matcher v3 `Header(...)`, plus `Headers(...)`.
5. UFW : SSH autorisé avant la politique par défaut et l'activation, pour
   toutes les installations (règles portées par le dépôt, pas par le fichier
   copié chez l'utilisateur).
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
ANSIBLE = Path(os.environ.get("ANSIBLE_PLAYBOOK") or shutil.which("ansible-playbook")
               or ROOT / "venv/bin/ansible-playbook")


class CloudflareAnswer(unittest.TestCase):
    def run_condition(self, answer):
        """Exécute la vraie condition de get_infos.sh avec la réponse donnée."""
        line = next(l for l in (ROOT / "includes/config/scripts/get_infos.sh").read_text().splitlines()
                    if "OUI" in l and l.startswith("if "))
        script = f'OUI="{answer}"\n{line}\n  echo oui\nelse\n  echo non\nfi\n'
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True).stdout.strip()

    def test_uppercase_and_lowercase_y_are_yes(self):
        self.assertEqual(self.run_condition("y"), "oui")
        self.assertEqual(self.run_condition("Y"), "oui")

    def test_other_answers_are_no(self):
        for answer in ("n", "N", "", "yes"):
            self.assertEqual(self.run_condition(answer), "non", answer)


class RootCheck(unittest.TestCase):
    def test_root_check_runs_before_any_installation_step(self):
        text = (ROOT / "seedbox.sh").read_text()
        root = text.index('if [ "$(id -u)" -eq 0 ] && [[ " $* " != *" --force-root "* ]]; then')
        for step in ("ensure_ssdv2ctl_wrapper", 'source "${SETTINGS_SOURCE}/includes/variables.sh"', "\ncheck_docker_group", "  premier_lancement\n", "\n  migrate\n", "install_gui\n\n  exit 0"):
            self.assertLess(root, text.index(step), f"le contrôle root doit précéder {step.strip()!r}")
        self.assertNotIn('"$USER" == "root"', text)

    def test_root_launch_exits_without_installing(self):
        """En root simulé (id -u = 0), seedbox.sh sort en erreur sans créer ssddb."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            src = tmp / "src"
            shutil.copytree(ROOT, src, ignore=shutil.ignore_patterns("venv", ".git", "ssddb", "tests"))
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            (bin_dir / "id").write_text('#!/bin/sh\n[ "$1" = "-u" ] && echo 0 || /usr/bin/id "$@"\n')
            (bin_dir / "id").chmod(0o755)
            home = tmp / "home"
            home.mkdir()
            env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", "HOME": str(home)}
            result = subprocess.run(["bash", str(src / "seedbox.sh")], env=env, stdin=subprocess.DEVNULL,
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("Lancement en root", result.stdout)
            self.assertFalse((src / "ssddb").exists(), "premier_lancement ne doit pas avoir tourné")


class OAuthAccounts(unittest.TestCase):
    def test_menu_redeploys_oauth_and_checks_result(self):
        text = (ROOT / "includes/menus.sh").read_text()
        body = text[text.index("menu_secu_system_ajout_adresse_oauth2()"):]
        body = body[:body.index("\n}\n")]
        self.assertNotIn("includes/dockerapps/traefik.yml", body)
        self.assertIn('if ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/oauth.yml"; then', body)
        self.assertLess(body.index("SUCCES"), body.index("else"), "le succès ne s'affiche que si le playbook réussit")

    def test_oauth_playbook_includes_the_real_template(self):
        play = yaml.safe_load((ROOT / "includes/config/playbooks/oauth.yml").read_text())[0]
        includes = [t.get("ansible.builtin.include_tasks", "") for t in play["tasks"]]
        self.assertTrue(any(i.endswith("/includes/dockerapps/templates/traefik/oauth.yml") for i in includes))
        self.assertTrue((ROOT / "includes/dockerapps/templates/traefik/oauth.yml").exists())

    @unittest.skipUnless(ANSIBLE.exists(), "ansible-playbook indisponible")
    def test_oauth_playbook_syntax(self):
        result = subprocess.run([str(ANSIBLE), "--syntax-check", str(ROOT / "includes/config/playbooks/oauth.yml")],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)


class TraefikV3Examples(unittest.TestCase):
    def test_no_traefik_v2_headers_matcher(self):
        offenders = [str(p.relative_to(ROOT)) for p in (ROOT / "includes").rglob("*.yml")
                     if "Headers(`" in p.read_text(errors="ignore")]
        self.assertEqual(offenders, [])


class UfwOrder(unittest.TestCase):
    def tasks(self):
        play = yaml.safe_load((ROOT / "includes/config/roles/ufw/tasks/apply.yml").read_text())[0]
        return play["tasks"]

    def test_ssh_allowed_before_policy_and_enable(self):
        tasks = self.tasks()
        ufw = [(i, t["community.general.ufw"]) for i, t in enumerate(tasks) if "community.general.ufw" in t]
        ssh = next(i for i, a in ufw if a.get("proto") == "tcp" and a.get("rule") == "allow")
        policy = next(i for i, a in ufw if "policy" in a)
        enable = next(i for i, a in ufw if a.get("state") == "enabled")
        self.assertLess(ssh, policy)
        self.assertLess(policy, enable)
        self.assertEqual(enable, len(tasks) - 1, "UFW doit être activé en dernier")

    def test_playbook_autonome_et_compatible_check(self):
        text = (ROOT / "includes/config/roles/ufw/tasks/apply.yml").read_text()
        self.assertIn("errors='ignore'", text, "conf/ufw.yml absent ne doit pas faire échouer")
        self.assertIn("applications.d/plexmediaserver", text, "le profil Plex doit être installé par le playbook")
        tasks = self.tasks()
        plex = next(t for t in tasks if t.get("community.general.ufw", {}).get("name") == "plexmediaserver-all")
        self.assertIn("ansible_check_mode", plex.get("when", ""))
        sshd = next(t for t in tasks if "sshd -T" in str(t.get("ansible.builtin.shell", "")))
        self.assertIs(sshd.get("check_mode"), False)

    def test_install_ufw_uses_repository_rules(self):
        text = (ROOT / "includes/functions.sh").read_text()
        body = text[text.index("function install_ufw()"):]
        body = body[:body.index("\n}\n")]
        self.assertIn("roles/ufw/tasks/apply.yml", body)
        self.assertNotIn('ansible-playbook "${SETTINGS_STORAGE}/conf/ufw.yml"', body)

    def test_default_user_file_only_holds_variables(self):
        play = yaml.safe_load((ROOT / "includes/config/roles/ufw/files/ufw.yml").read_text())[0]
        self.assertEqual(play.get("tasks"), [])
        self.assertIn(80, play["vars"]["opened_ports"])
        self.assertIn("allow_ips", play["vars"])


if __name__ == "__main__":
    unittest.main()
