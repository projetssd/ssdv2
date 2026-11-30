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


TEMPLATE = APPS / 'templates/generique/traefik_labels.yml.j2'


def seafile_fact(name):
    for task in load('pretasks/seafile.yml'):
        if name in (task.get('set_fact') or {}):
            return task['set_fact'][name]
    raise AssertionError(name)


def common_labels(auth=None, oauth2proxy=False):
    """Labels produits par le template commun, tel que la pretask seafile l'utilise."""
    env = jinja2.Environment()
    env.filters['bool'] = lambda value: value in (True, 1, 'true', 'True', 'yes')
    sub = {'seafile': {'auth': auth}} if auth else {'seafile': {}}
    text = env.from_string(TEMPLATE.read_text()).render(
        pgrole='seafile', intport='80', sub=sub, sub_enabled=False, user={'domain': 'exemple.fr'},
        auth_enabled=bool(auth), oauth2proxy_enabled=oauth2proxy)
    return yaml.safe_load(text)


class SeafileTest(unittest.TestCase):
    """Seafile : labels Traefik du template commun et question d'authentification posée."""

    def test_pretask_utilise_le_template_commun(self):
        tasks = load('pretasks/seafile.yml')
        templates = [t['ansible.builtin.template'] for t in tasks if 'ansible.builtin.template' in t]
        self.assertTrue(any(t['src'].endswith('/templates/generique/traefik_labels.yml.j2') for t in templates))
        render_task = next(t for t in tasks if 'ansible.builtin.template' in t)
        self.assertEqual(str(render_task['vars']['intport']), '80')
        self.assertTrue(any(t.get('ansible.builtin.include_vars', {}).get('name') == 'pg_labels' for t in tasks))
        self.assertFalse(any('pg_labels' in (t.get('set_fact') or {}) for t in tasks),
                         'plus de chaîne de middlewares recopiée à la main')

    def test_question_d_authentification_posee(self):
        text = (ROOT / 'includes/functions.sh').read_text()
        case = text[text.index('force_subdomain_auth=false\n\n    case'):]
        case = case[:case.index('esac')]
        self.assertIn('seafile', case.split('force_subdomain_auth=true')[0])

    def test_choix_utilisateur_respecte(self):
        for auth, chain in (('aucune', 'chain-no-auth@file'), ('basique', 'chain-basic-auth@file'),
                            ('oauth', 'chain-oauth@file'), ('authelia', 'chain-authelia@file'),
                            ('oauth2-proxy', 'chain-oauth2-proxy@file')):
            labels = common_labels(auth)
            self.assertEqual(labels['traefik.http.routers.seafile-rtr.middlewares'], chain, auth)
            self.assertEqual(labels['traefik.http.services.seafile-svc.loadbalancer.server.port'], '80')

    def test_oauth2_proxy_a_son_routeur_api(self):
        labels = common_labels('oauth2-proxy')
        self.assertEqual(labels['traefik.http.routers.seafile-api-rtr.middlewares'], 'chain-oauth2-proxy-api@file')

    def test_sans_choix_enregistre_pas_d_authentification_imposee(self):
        # Comme toutes les applications : sans choix, pas d'authentification Traefik
        # (installations antérieures où la question n'était pas posée).
        self.assertEqual(common_labels()['traefik.http.routers.seafile-rtr.middlewares'], 'chain-no-auth@file')

    def test_sous_domaine_lu_dans_sub_pgrole(self):
        condition = seafile_fact('sub_enabled')
        self.assertIn('sub[pgrole][pgrole]', condition)
        self.assertNotIn('sub.seafile', condition)
        self.assertEqual(render(condition, pgrole='seafile', sub={'seafile': {'seafile': 'cloud'}}).strip(), 'True')
        self.assertEqual(render(condition, pgrole='seafile', sub={'seafile': {'auth': 'basique'}}).strip(), 'False')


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
