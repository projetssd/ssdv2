"""Exposition et authentification (issue #120, lot c1) : tests statiques, sans serveur ni Docker."""
from pathlib import Path
import unittest

import jinja2
import yaml

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / 'includes/dockerapps'


def load(path):
    return yaml.safe_load((APPS / path).read_text())


def render(template, **context):
    env = jinja2.Environment()
    env.filters['bool'] = lambda value: value in (True, 1, 'true', 'True', 'yes')
    return env.from_string(template).render(**context)


def seafile_labels():
    for task in load('pretasks/seafile.yml'):
        if task.get('name') == 'Ajout label traefik':
            return task['set_fact']['pg_labels']
    raise AssertionError('tâche de labels seafile introuvable')


def seafile_fact(name):
    for task in load('pretasks/seafile.yml'):
        if name in (task.get('set_fact') or {}):
            return task['set_fact'][name]
    raise AssertionError(name)


class SeafileTest(unittest.TestCase):
    def test_middleware_sur_le_routeur_existant(self):
        labels = seafile_labels()
        routers = {k.split('.')[3] for k in labels if k.startswith('traefik.http.routers.')}
        for key in labels:
            if key.endswith('.middlewares'):
                self.assertIn(key.split('.')[3], routers, key)
        self.assertIn('traefik.http.routers.seafile-rtr.middlewares', labels)

    def test_pas_de_routeur_sans_service_ni_auth(self):
        labels = seafile_labels()
        routers = {k.split('.')[3] for k in labels if k.startswith('traefik.http.routers.')}
        self.assertEqual(routers, {'seafile-rtr'})

    def middleware(self, **context):
        base = {'pgrole': 'seafile', 'check': {'stat': {'exists': False}}, 'oauth_enabled': False,
                'auth_enabled': False, 'sub': {'seafile': {}}}
        base.update(context)
        return render(seafile_labels()['traefik.http.routers.seafile-rtr.middlewares'], **base)

    def test_choix_utilisateur_respecte(self):
        for auth, chain in (('basique', 'chain-basic-auth@file'), ('oauth', 'chain-oauth@file'),
                            ('authelia', 'chain-authelia@file'), ('aucune', 'chain-no-auth@file')):
            self.assertEqual(self.middleware(auth_enabled=True, sub={'seafile': {'auth': auth}}), chain)

    def test_repli_authentifie_sans_choix(self):
        self.assertEqual(self.middleware(), 'chain-basic-auth@file')
        self.assertEqual(self.middleware(oauth_enabled=True), 'chain-oauth@file')
        self.assertEqual(self.middleware(check={'stat': {'exists': True}}), 'chain-authelia@file')

    def test_sous_domaine_lu_dans_sub_pgrole(self):
        condition = seafile_fact('sub_enabled')
        self.assertIn('sub[pgrole][pgrole]', condition)
        self.assertNotIn('sub.seafile', condition)
        self.assertEqual(render(condition, pgrole='seafile', sub={'seafile': {'seafile': 'cloud'}}).strip(), 'True')
        self.assertEqual(render(condition, pgrole='seafile', sub={'seafile': {'auth': 'basique'}}).strip(), 'False')
        rule = seafile_labels()['traefik.http.routers.seafile-rtr.rule']
        self.assertNotIn('sub.seafile', rule)


class PortsHoteTest(unittest.TestCase):
    def test_qflood_flood_sur_loopback(self):
        self.assertEqual(load('vars/qflood.yml')['specific_docker_info']['ports'], ['127.0.0.1:3000:3000'])

    def test_immich_sans_port_hote(self):
        found = False
        for task in load('pretasks/immich.yml'):
            container = task.get('community.docker.docker_container') or task.get('docker_container') or {}
            self.assertNotIn('ports', container, task.get('name'))
            self.assertNotIn('published_ports', container, task.get('name'))
            found = found or task.get('name') == 'Create immich_server'
        self.assertTrue(found)

    def test_streamfusion_sur_loopback(self):
        ports = load('vars/streamfusion.yml')['specific_docker_info']['published_ports']
        self.assertEqual(ports, ['127.0.0.1:8080:8080'])


class EspocrmTest(unittest.TestCase):
    def test_routeur_websocket_suit_auth_enabled(self):
        tasks = load('posttasks/espocrm.yml')
        task = next(t for t in tasks if t.get('name') == 'Create espocrm-websocket')
        template = task['docker_container']['labels']['traefik.http.routers.espocrm-ws.middlewares']
        self.assertNotIn('check.stat.exists', template)
        context = {'pgrole': 'espocrm', 'auth_enabled': True, 'sub': {'espocrm': {'auth': 'authelia'}}}
        self.assertEqual(render(template, **context).strip(), 'chain-authelia@file')
        context['sub'] = {'espocrm': {'auth': 'basique'}}
        self.assertEqual(render(template, **context).strip(), 'chain-basic-auth@file')


class AiostreamsTest(unittest.TestCase):
    def test_secrets_non_journalises(self):
        self.assertEqual(load('vars/aiostreams.yml')['pg_env']['LOG_SENSITIVE_INFO'], 'false')
        env = (APPS / 'templates/aiostreams/.env.j2').read_text()
        self.assertIn('\nLOG_SENSITIVE_INFO=false\n', env)


if __name__ == '__main__':
    unittest.main()
