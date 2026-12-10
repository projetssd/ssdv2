#!/usr/bin/env python3
"""account_yml.py : écriture d'une clé du coffre account.yml (sémantique yedit)."""
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "includes/config/scripts/account_yml.py"


class AccountYml(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        (self.tmp / "pass").write_text("test-pass\n")
        self.env = dict(os.environ, ANSIBLE_VAULT_PASSWORD_FILE=str(self.tmp / "pass"),
                        SSD_ACCOUNT_FILE=str(self.tmp / "all.yml"))
        self.env.pop("ANSIBLE_CONFIG", None)
        clair = self.tmp / "clair.yml"
        clair.write_text("user:\n  domain: exemple.org\nsub:\n  radarr:\n    radarr: film\n")
        subprocess.run(["ansible-vault", "encrypt", "--output", str(self.tmp / "all.yml"), str(clair)],
                       check=True, env=self.env, capture_output=True)

    def set(self, cle, valeur):
        env = dict(self.env, SSD_ACCOUNT_KEY=cle, SSD_ACCOUNT_VALUE=valeur)
        return subprocess.run([sys.executable, str(SCRIPT)], env=env, capture_output=True, text=True)

    def lire(self):
        out = subprocess.run(["ansible-vault", "view", str(self.tmp / "all.yml")], check=True,
                             env=self.env, capture_output=True, text=True).stdout
        return yaml.safe_load(out)

    def test_ecriture_types_et_cles_imbriquees(self):
        self.assertEqual(self.set("oauth_enabled", "true").returncode, 0)
        self.assertEqual(self.set("sub.sonarr.auth", "oauth2-proxy").returncode, 0)
        self.assertEqual(self.set("a.b.c", "12").returncode, 0)
        d = self.lire()
        self.assertIs(d["oauth_enabled"], True)
        self.assertEqual(d["sub"]["sonarr"]["auth"], "oauth2-proxy")
        self.assertEqual(d["a"]["b"]["c"], 12)
        self.assertEqual(d["user"]["domain"], "exemple.org")  # le reste est intact

    def test_suppression_et_cle_absente(self):
        self.assertEqual(self.set("sub.radarr", " ").returncode, 0)
        self.assertNotIn("radarr", self.lire()["sub"])
        self.assertEqual(self.set("sub.inconnu.x", " ").returncode, 0)

    def test_fichier_reste_chiffre_et_prive(self):
        self.set("x", "1")
        f = self.tmp / "all.yml"
        self.assertTrue(f.read_text().startswith("$ANSIBLE_VAULT"))
        self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        self.assertEqual([p.name for p in self.tmp.iterdir() if p.name.startswith(".account-")], [])

    def test_dump_json_pour_le_cache_du_menu(self):
        import json
        self.set("oauth_enabled", "true")
        env = dict(self.env)
        res = subprocess.run([sys.executable, str(SCRIPT), "--dump"], env=env, capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, res.stderr)
        d = json.loads(res.stdout)
        self.assertEqual(d["user"]["domain"], "exemple.org")
        self.assertIs(d["oauth_enabled"], True)
        self.assertTrue((self.tmp / "all.yml").read_text().startswith("$ANSIBLE_VAULT"))  # fichier intact

    def test_valeur_jamais_affichee_en_cas_d_erreur(self):
        (self.tmp / "pass").write_text("mauvais\n")
        res = self.set("k", "SECRET-XYZ")
        self.assertNotEqual(res.returncode, 0)
        self.assertNotIn("SECRET-XYZ", res.stdout + res.stderr)
        self.assertTrue((self.tmp / "all.yml").read_text().startswith("$ANSIBLE_VAULT"))

    def test_valeur_non_yaml_jamais_affichee(self):
        # PyYAML recopie la ligne fautive dans son message : le mot de passe fuirait
        # jusqu'à la WebUI. Valeurs qui font échouer l'analyse YAML.
        for secret in ("@SECRET-AROBASE", "`SECRET-ACCENT", "%SECRET-POURCENT", "[SECRET-CROCHET"):
            res = self.set("k", secret)
            self.assertNotEqual(res.returncode, 0, secret)
            self.assertNotIn("SECRET", res.stdout + res.stderr, secret)
        self.assertNotIn("k", self.lire())  # coffre inchangé

    def test_types_relus_comme_ansible_les_lit(self):
        # Chaînes que YAML 1.1 (Ansible) lirait autrement si elles étaient écrites sans guillemets.
        valeurs = {"v1": "'yes'", "v2": "'0123'", "v3": "'1:20'", "v4": "'on'", "v5": "'null'", "v6": "'é à ü'"}
        for cle, brut in valeurs.items():
            self.assertEqual(self.set(cle, brut).returncode, 0, cle)
        d = self.lire()
        self.assertEqual([d[c] for c in valeurs], ["yes", "0123", "1:20", "on", "null", "é à ü"])

    def test_coffre_reste_en_clair(self):
        (self.tmp / "all.yml").write_text("user:\n  domain: exemple.org\n")
        self.assertEqual(self.set("x", "1").returncode, 0)
        self.assertTrue((self.tmp / "all.yml").read_text().startswith("$ANSIBLE_VAULT"))
        d = self.lire()
        self.assertEqual((d["user"]["domain"], d["x"]), ("exemple.org", 1))

    def test_pas_de_fichier_verrou_a_posseder(self):
        # Un .lock créé par root (conteneur de la WebUI) empêcherait les autres d'écrire.
        self.set("x", "1")
        self.assertEqual([p.name for p in self.tmp.iterdir() if p.name.endswith(".lock")], [])

    def test_ecritures_paralleles_sans_perte(self):
        procs = [subprocess.Popen([sys.executable, str(SCRIPT)],
                                  env=dict(self.env, SSD_ACCOUNT_KEY="p.k%d" % i, SSD_ACCOUNT_VALUE=str(i)),
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) for i in range(12)]
        self.assertEqual([p.wait() for p in procs], [0] * 12)
        self.assertEqual(self.lire()["p"], {"k%d" % i: i for i in range(12)})
        self.assertEqual(stat.S_IMODE((self.tmp / "all.yml").stat().st_mode), 0o600)


    def test_fichier_vide_ou_tronque_refuse_sans_rien_ecrire(self):
        # Un all.yml vide (disque plein) lu comme {} ferait écrire un coffre à une seule clé.
        for contenu in ("", "\n", "[1, 2]\n", "just a string\n"):
            (self.tmp / "all.yml").write_text(contenu)
            res = self.set("x", "1")
            self.assertNotEqual(res.returncode, 0, repr(contenu))
            self.assertIn("inattendu", res.stderr)
            self.assertEqual((self.tmp / "all.yml").read_text(), contenu)

    def test_verrou_de_repli_si_flock_refuse_le_dossier(self):
        # NFS : flock sur un dossier échoue (EBADF) ; repli sur un .lock lisible par tous.
        import errno
        import fcntl
        import importlib.util
        spec = importlib.util.spec_from_file_location("account_yml", SCRIPT)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        reel = fcntl.flock
        appels = []

        def faux(fd, op):
            appels.append(fd)
            if len(appels) == 1:
                raise OSError(errno.EBADF, "descripteur invalide")
            return reel(fd, op)
        fcntl.flock = faux
        try:
            fd = mod.acquire_lock(str(self.tmp / "all.yml"))
            os.close(fd)
        finally:
            fcntl.flock = reel
        self.assertEqual(len(appels), 2)
        self.assertEqual(stat.S_IMODE((self.tmp / "all.yml.lock").stat().st_mode), 0o666)


if __name__ == "__main__":
    unittest.main()
