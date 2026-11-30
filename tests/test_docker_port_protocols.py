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
            helper._normalize_exposed_ports(['53/tcp/udp'])
        with self.assertRaises(ValueError):
            helper._normalize_exposed_ports(['53/udp/sctp'])

    def test_udp_ports_with_appended_tcp_keep_udp(self):
        # Vu sur Plex : l'ancien bug ajoutait /tcp quel que soit le protocole.
        ports = ['1900/udp', '1900/udp/tcp', '1900/udp/tcp/tcp/tcp/tcp',
                 '32400/tcp', '32400/tcp/tcp/tcp/tcp/tcp']
        self.assertEqual(helper._normalize_exposed_ports(ports),
                         [('1900', 'udp'), ('32400', 'tcp')])
        self.assertEqual(helper._normalize_port_bindings({'1900/udp/tcp': None}), {'1900/udp': None})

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

    def test_repair_all_skips_own_container(self):
        def container(name, cid):
            c = Mock()
            c.name, c.id = name, cid
            c.attrs = {'Config': {'ExposedPorts': {'8000/tcp/tcp': {}}}, 'HostConfig': {}}
            return c

        webui = container('ssdv2webui', 'abc123def456' + '0' * 52)
        sonarr = container('sonarr', 'fff999' + '0' * 58)
        client = Mock()
        client.containers.list.return_value = [webui, sonarr]
        calls = []
        original, own = helper.recreate_container, helper._own_container_id
        helper.recreate_container = lambda cl, c, pull=True: calls.append(c.name)
        helper._own_container_id = lambda: 'abc123def456'
        try:
            repaired = helper.repair_duplicated_ports(client, [], all_containers=True)
        finally:
            helper.recreate_container, helper._own_container_id = original, own
        self.assertEqual(repaired, ['sonarr'])
        self.assertEqual(calls, ['sonarr'])
        client.containers.list.assert_called_once_with(all=True)

    def test_migration_patch_repairs_all_containers(self):
        text = (ROOT / 'patches/20261130_ports_dupliques').read_text(encoding='utf-8')
        self.assertIn('repair_duplicated_ports.py" --all --strict', text)

    def test_generique_repairs_before_deploy(self):
        text = (ROOT / 'includes/dockerapps/vars/generique.yml').read_text(encoding='utf-8')
        repair = text.index('repair_duplicated_ports.py')
        self.assertLess(repair, text.index('- name: Prepare docker info'))


if __name__ == '__main__':
    unittest.main()
