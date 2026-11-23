# Changer le nom de domaine

Menu : **Configuration → Changement de Domaine** (`includes/config/scripts/domain.sh`).

Le changement de domaine **ne réinstalle pas les applications** et ne pose aucune
question d'installation. Chaque conteneur qui contient l'ancien domaine est
recréé **à l'identique** : même image, mêmes volumes, mêmes réseaux et mêmes
réglages. Seul l'ancien domaine est remplacé par le nouveau. Les données ne sont
pas modifiées.

Le moteur est `includes/config/scripts/domain_migrate.py`. Il fonctionne avec
toutes les applications, y compris celles installées hors SSDV2. Une nouvelle
application n'a rien à prévoir pour être compatible.

## Déroulé

1. **Saisie du nouveau domaine** (`exemple.fr`, sans `https://` ni `/`).
2. **Simulation** : liste des conteneurs qui seront recréés et des fichiers de
   règles Traefik qui seront mis à jour. Rien n'est encore modifié.
3. **DNS** :
   - **avec Cloudflare** : vérification que les identifiants donnent accès à la
     zone du nouveau domaine (sinon, saisie d'autres identifiants) ;
   - **sans Cloudflare** : vérification que chaque nouvelle adresse pointe déjà
     vers le serveur. Sinon, la liste des enregistrements à créer est affichée
     et rien n'est modifié.
4. **Confirmation**.
5. **Application** :
   - avec Cloudflare, création des nouveaux enregistrements DNS, en reprenant le
     réglage « proxied » (nuage orange ou gris) de l'ancien enregistrement ;
   - enregistrement du domaine dans `account.yml` et dans `seedbox_params` ;
   - réécriture des fichiers `docker/traefik/rules/*.toml|yml` ;
   - recréation des conteneurs un par un. L'ancien conteneur est renommé
     `<nom>__ssdv2_old` et arrêté. Si le nouveau ne démarre pas, l'ancien est
     remis en place automatiquement.
6. **Bilan** :
   - conteneurs mis à jour et conteneurs en échec ;
   - fichiers de réglages d'applications qui contiennent encore l'ancien
     domaine (ils ne sont pas modifiés automatiquement) ;
   - actions manuelles éventuelles : URI Google OAuth2, Authelia.
7. **Validation** : une fois les applications vérifiées, les anciens conteneurs
   sont supprimés. Avec Cloudflare, la suppression des anciens enregistrements
   DNS est ensuite proposée (non par défaut).

## Reprise et annulation

L'état de la migration est conservé dans `conf/domain-change.json` (stockage
SSDV2). En relançant le menu pendant une migration, trois choix sont proposés :

- **continuer / valider** : reprend là où la migration s'était arrêtée, puis
  propose la validation ;
- **tout annuler** : remet les anciens conteneurs, les règles Traefik et
  `account.yml` dans leur état d'avant ;
- **quitter**.

Tant que la migration n'est pas validée, les anciens conteneurs restent
présents (arrêtés). L'annulation reste donc possible.

## Ce qui est recopié à l'identique

- l'image exacte : si le tag a été mis à jour entre-temps, l'image d'origine est
  conservée, sans mise à jour cachée ;
- les volumes nommés, les dossiers montés et les volumes anonymes ;
- les réseaux (y compris plusieurs réseaux, les adresses fixes et les alias) ;
- les conteneurs qui utilisent le réseau d'un autre (`network_mode: container:`,
  passerelles VPN), recréés juste après leur passerelle ;
- les ports, appareils, GPU, capacités, politique de redémarrage, healthcheck,
  etc. ;
- l'état : un conteneur arrêté reste arrêté.

Le domaine est remplacé dans les labels (sauf `com.docker.compose.*`), les
variables d'environnement et la commande. Seul le nom exact est remplacé :
`monexemple.fr` n'est pas touché quand l'ancien domaine est `exemple.fr`.

## Limites

- Le mode DNS ne change pas : on reste avec ou sans Cloudflare. Pour passer de
  l'un à l'autre, il faut reconfigurer Cloudflare puis réinstaller Traefik.
- Les réglages internes des applications (par exemple une URL saisie dans leur
  interface) ne sont pas modifiés. Ils sont listés dans le bilan.
- Le changement de domaine doit être lancé depuis le terminal du serveur, pas
  depuis l'interface Web : le conteneur de la WebUI fait lui-même partie des
  conteneurs recréés.

## Tests

- Tests unitaires (sans Docker) :
  `pytest tests/test_domain_migrate.py tests/test_cloudflare_domain.py` et
  `bats tests/bats/domain.bats`.
- Test d'intégration avec un vrai Docker : `tests/integration/domain_change.sh`.
  Il crée et supprime uniquement des conteneurs `ssdv2test-*` portant un faux
  domaine.
