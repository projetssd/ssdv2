"""Le menu Python n'envoie pas de requête XTGETTCAP au terminal.

blessed >= 1.31 interroge le terminal (DCS +q…) au démarrage ; les terminaux qui
n'interprètent pas ces séquences affichent « +q544e+q524742… » devant les menus.
seedbox.py désactive cette sonde avant d'importer inquirer.

Le test exécute, dans un pseudo-terminal, le correctif extrait de seedbox.py puis
crée un Terminal comme le fait inquirer, et inspecte les octets émis.
"""
import ast
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
import textwrap
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
SEEDBOX = ROOT / "includes/config/scripts/seedbox.py"
PYTHON = os.environ.get("SSDV2_TEST_PYTHON") or sys.executable


def blessed_probes():
    code = "import blessed._capabilities as c; print(hasattr(c, 'XTGETTCAP_INIT_CAPABILITIES'))"
    result = subprocess.run([PYTHON, "-c", code], capture_output=True, text=True)
    return result.stdout.strip() == "True"


def shim_source():
    tree = ast.parse(SEEDBOX.read_text())
    function = next(n for n in tree.body
                    if isinstance(n, ast.FunctionDef) and n.name == "_disable_terminal_probe")
    return ast.get_source_segment(SEEDBOX.read_text(), function)


def run_in_pty(code):
    master, slave = pty.openpty()
    env = dict(os.environ, TERM="xterm-256color", BLESSED_QUERY_TIMEOUT_SECONDS="0.3")
    env.pop("NO_COLOR", None)
    process = subprocess.Popen([PYTHON, "-c", code], stdin=slave, stdout=slave, stderr=slave,
                               env=env, close_fds=True)
    os.close(slave)
    output = b""
    deadline = time.time() + 20
    while time.time() < deadline:
        ready, _, _ = select.select([master], [], [], 0.2)
        if ready:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            output += chunk
        elif process.poll() is not None:
            break
    process.wait(timeout=10)
    os.close(master)
    return output


@unittest.skipUnless(blessed_probes(), "blessed >= 1.31 requis (sonde XTGETTCAP)")
class BlessedProbeTest(unittest.TestCase):
    TERMINAL = "import blessed; blessed.Terminal(); print('fin')"

    def test_without_shim_the_probe_is_sent(self):
        # Témoin : prouve que le test détecte bien la sonde.
        self.assertIn(b"\x1bP+q", run_in_pty(self.TERMINAL))

    def test_seedbox_shim_prevents_the_probe(self):
        code = textwrap.dedent(shim_source()) + "\n_disable_terminal_probe()\n" + self.TERMINAL
        output = run_in_pty(code)
        self.assertIn(b"fin", output)
        self.assertNotIn(b"\x1bP+q", output)


if __name__ == "__main__":
    unittest.main()
