import importlib.util
import pathlib
import unittest

PATH = pathlib.Path(__file__).parents[1] / "includes/config/scripts/decypharrgate.py"
SPEC = importlib.util.spec_from_file_location("decypharrgate", PATH)
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


class ArrBaseUrlTest(unittest.TestCase):
    def test_adresse_du_conteneur_avant_le_port_publie(self):
        module.container_ip = lambda app: "172.18.0.5"
        module.docker_host_port = lambda app, port: "http://127.0.0.1:8989"
        self.assertEqual(module.arr_base_url("sonarr", 8989), "http://172.18.0.5:8989")

    def test_port_publie_sans_adresse(self):
        module.container_ip = lambda app: None
        module.docker_host_port = lambda app, port: "http://127.0.0.1:8989"
        self.assertEqual(module.arr_base_url("sonarr", 8989), "http://127.0.0.1:8989")


if __name__ == "__main__":
    unittest.main()
