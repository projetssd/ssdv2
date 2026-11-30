"""Régression des suffixes de protocole lors des recréations Docker."""
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import Mock
from docker.types import ContainerConfig

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('recreate', ROOT / 'includes/config/scripts/recreate_app_container.py')
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class PortProtocolsTest(unittest.TestCase):
    def test_recreation_repairs_ports_and_stays_stable(self):
        ports = {'8080/tcp': {}, '8080/tcp/tcp': {}, '8080/tcp/tcp/tcp': {}, '53/udp/udp': {}}
        for _ in range(3):
            client = Mock()
            client.api.create_container.return_value = {"Id": "fixture"}
            helper._create_container(client, {'Config': {'ExposedPorts': ports}, 'HostConfig': {}}, 'fixture')
            kwargs = client.api.create_container.call_args.kwargs
            ports = ContainerConfig('1.45', 'fixture', command=None, ports=kwargs['ports'])['ExposedPorts']
            self.assertEqual(set(ports), {'8080/tcp', '53/udp'})

    def test_ambiguous_protocol_is_rejected(self):
        with self.assertRaises(ValueError):
            helper._normalize_exposed_ports(['53/udp/tcp'])

    def test_duplicated_suffix_detection(self):
        self.assertTrue(helper.has_duplicated_port_suffix(
            {'Config': {'ExposedPorts': {'8000/tcp': {}, '8000/tcp/tcp': {}}}}))
        self.assertTrue(helper.has_duplicated_port_suffix(
            {'Config': {}, 'HostConfig': {'PortBindings': {'53/udp/udp': []}}}))
        self.assertFalse(helper.has_duplicated_port_suffix(
            {'Config': {'ExposedPorts': {'8000/tcp': {}}}, 'HostConfig': {'PortBindings': None}}))
        self.assertFalse(helper.has_duplicated_port_suffix({}))

    def test_repair_only_recreates_damaged_app_containers(self):
        def container(name, ports):
            c = Mock()
            c.name = name
            c.attrs = {'Config': {'ExposedPorts': ports}, 'HostConfig': {}}
            return c

        app = container('ssdv2webui', {'8000/tcp': {}, '8000/tcp/tcp': {}})
        sane_db = container('db-ssdv2webui', {'5432/tcp': {}})
        broken_redis = container('redis-ssdv2webui', {'6379/tcp/tcp': {}})
        client = Mock()
        client.containers.get.side_effect = lambda name: {'ssdv2webui': app}[name]
        client.containers.list.return_value = [app, sane_db, broken_redis]
        calls = []
        original = helper.recreate_container
        helper.recreate_container = lambda cl, c, pull=True: calls.append((c.name, pull))
        try:
            repaired = helper.repair_duplicated_ports(client, ['ssdv2webui'], 'ssdv2webui')
        finally:
            helper.recreate_container = original
        self.assertEqual(repaired, ['redis-ssdv2webui', 'ssdv2webui'])
        self.assertEqual(sorted(calls), [('redis-ssdv2webui', False), ('ssdv2webui', False)])
        client.containers.list.assert_called_once_with(all=True, filters={'label': 'ssdv2.app=ssdv2webui'})

    def test_generique_repairs_before_deploy(self):
        text = (ROOT / 'includes/dockerapps/vars/generique.yml').read_text(encoding='utf-8')
        repair = text.index('repair_duplicated_ports.py')
        self.assertLess(repair, text.index('- name: Prepare docker info'))


if __name__ == '__main__':
    unittest.main()
