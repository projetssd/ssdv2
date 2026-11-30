"""ssdv2ctl : une image locale ne doit pas être prise pour un conteneur.

`docker inspect <nom>` sans `--type container` trouve aussi les images. Après la
suppression d'une application dont l'image porte le nom du conteneur (ex.
`yourls`), l'image reste en local : ssdv2ctl croyait l'application encore
installée et refusait de la réinstaller (« already_installed »).
"""
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

# Faux docker : sans « --type container », renvoie un objet image comme le vrai.
FAKE_DOCKER = """#!/bin/sh
case " $* " in
  *" --type container "*) echo '[]'; echo 'Error: No such container' >&2; exit 1 ;;
  *) echo '[{"Id": "sha256:abc", "RepoTags": ["yourls:latest"], "Config": {"Image": ""}}]'; exit 1 ;;
esac
"""


def load_ssdv2ctl():
    loader = importlib.machinery.SourceFileLoader("ssdv2ctl_under_test", str(ROOT / "ssdv2ctl"))
    spec = importlib.util.spec_from_loader("ssdv2ctl_under_test", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class InspectContainersTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        docker = Path(self.tmp.name) / "docker"
        docker.write_text(FAKE_DOCKER)
        docker.chmod(0o755)
        self.old_path = os.environ["PATH"]
        os.environ["PATH"] = f"{self.tmp.name}:{self.old_path}"
        self.ctl = load_ssdv2ctl()

    def tearDown(self):
        os.environ["PATH"] = self.old_path
        self.tmp.cleanup()

    def test_image_locale_ignoree(self):
        containers, _ = self.ctl.inspect_containers(["db-yourls", "yourls"])
        self.assertEqual(containers, [])

    def test_inspect_limite_aux_conteneurs(self):
        self.assertIn('"--type", "container"', (ROOT / "ssdv2ctl").read_text())


if __name__ == "__main__":
    unittest.main()
