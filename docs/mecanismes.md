# Mécanismes SSDV2

Ce document décrit les mécanismes internes introduits pour rendre l'installation,
la réinstallation et la suppression des applications fiables et réversibles.

## Cycle de vie d'une application

1. Le menu lit `includes/config/services-available` et écrit la sélection.
2. `launch_service <app>` résout le fichier `vars/<app>.yml` (version
   personnalisée dans `~/seedbox/vars/` prioritaire sur la version source).
3. `includes/dockerapps/vars/generique.yml` exécute : pretasks → labels/DNS →
   déploiement du conteneur principal → posttasks → registres → SQLite.
4. `suppression_appli <app>` retire conteneurs, volumes, DNS et entrée SQLite.

## Marqueur `SSDV2_PROMPT`

Les applications SSDV2 sont lancées de **deux façons** :

- depuis le **menu CLI** (terminal) ;
- depuis l'**interface Web**, qui exécute `launch_service`/`relance_container` dans un
  terminal interne et doit savoir **quelle question poser** et **comment** la poser.

Sans indication, l'interface **devine** l'invite d'après le texte : c'est fragile (un libellé
modifié casse la détection) et elle ne peut pas savoir qu'un champ est **secret**.

Le marqueur `SSDV2_PROMPT` résout ça :

- **détection fiable** (identifiant stable, pas de devinette) ;
- **type de saisie** : texte, mot de passe, oui/non, choix ;
- **masquage des secrets** : le champ est masqué **et la valeur est retirée des journaux**.

### Format

Une **ligne** émise juste avant de lire :

```text
SSDV2_PROMPT {"id":"ygege.password","label":"Mot de passe YGG","kind":"secret","secret":true}
```

| Champ | Rôle |
|---|---|
| `id` (obligatoire) | Identifiant stable et unique, de préférence `app.champ` (ex. `ygege.username`) |
| `label` | Texte court affiché à l'utilisateur |
| `kind` | `text` (défaut), `secret`, `confirm` (oui/non ou Entrée), `choice` |
| `secret` | `true` pour mot de passe/token/clé → champ masqué + valeur redactée |
| `options` | Pour `choice` : `["openvpn","wireguard"]` ou `[{"value":"5","label":"oauth2-proxy"}]` |

L'interface affiche la question dans un panneau « Action requise » et renvoie la réponse ; la
ligne du marqueur est **filtrée des logs**.

### Utilisation

#### Ansible (`pause:`)

Le marqueur va en **première ligne** du `prompt` (bloc `|`). Pour un secret : `echo: no` **et**
`no_log: true`.

```yaml
- name: Demander le mot de passe YGG
  ansible.builtin.pause:
    prompt: |
      SSDV2_PROMPT {"id":"ygege.password","label":"Mot de passe YGG","kind":"secret","secret":true}
      Enter value for YGG_PASSWORD (your YGG account password)
    echo: no
  register: ygg_password
  no_log: true
```

#### Bash (`read`)

Émettre le marqueur sur **stderr** juste avant la lecture ; `read -s` pour un secret.

```bash
printf 'SSDV2_PROMPT %s\n' '{"id":"plex.login","label":"Login Plex","kind":"text","secret":false}' >&2
printf 'Votre login Plex :\n' >&2
read -r PLEX_LOGIN

printf 'SSDV2_PROMPT %s\n' '{"id":"plex.password","label":"Mot de passe Plex","kind":"secret","secret":true}' >&2
printf 'Votre mot de passe Plex :\n' >&2
read -rs PLEX_PASSWORD
```

### Erreurs à ne pas faire

- **Ne pas marquer une question.** L'interface repasse en heuristique : ça marche parfois, mais
  casse au moindre changement de libellé (constaté sur `alfred`, `ygege`).
- **`echo: yes` sur un secret.** La valeur est échotée dans les logs. Toujours `echo: no`
  (+ `no_log: true` en Ansible, `read -s` en bash).
- **Mauvais `secret`.** Un mot de passe/token/clé doit être `secret: true` ; sinon il s'affiche
  en clair. Inversement, ne pas tout marquer secret (un chemin, un email restent `text`).
- **Placer une saisie obligatoire derrière `pause()`.** `pause()` est un simple « appuyer sur
  Entrée », **sauté en contexte non interactif** ; il ne doit jamais servir à recueillir une
  information.
- **`id` instable, générique ou dupliqué.** Utiliser `app.champ` ; éviter `login`, `password`
  seuls (risque de collision/ambiguïté).
- **JSON invalide.** Guillemets doubles autour des clés/valeurs ; une ligne, pas de retour à la
  ligne dans le JSON.
- **Marqueur mal placé.** Il doit précéder **immédiatement** la lecture ; sinon l'interface peut
  l'associer à la mauvaise étape.
- **`options` inadaptées.** Pour `choice`, `options` doit contenir **les valeurs attendues par
  le script** (`"1".."5"`), pas seulement un libellé — d'où la forme
  `{"value":"5","label":"oauth2-proxy"}`.
- **Cacher le marqueur.** Ne pas l'enfermer dans un `no_log` global : l'interface doit pouvoir
  le lire (le `no_log` se met sur la tâche de lecture, pas sur le marqueur).
- **Confondre avec une pause de courtoisie.** Un simple « press Enter » n'a pas besoin de
  marqueur ; ne pas le transformer en question.

### À retenir

- Toute **question réelle** → un marqueur `SSDV2_PROMPT` juste avant la lecture.
- Toute **donnée sensible** → `secret: true` + écho coupé.
- Le comportement reste **identique au menu CLI** : le marqueur n'est qu'une information en plus
  lue par l'interface Web.

### Masquage dans le terminal

`seedbox.sh` exporte `SSDV2_HIDE_MARKERS=1` : le menu n'affiche pas les marqueurs. La WebUI ne passe pas par ce menu et les reçoit donc toujours. Tout nouveau marqueur doit pouvoir être masqué (test `tests/bats/invites.bats`).

En Bash :

```bash
[ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || printf 'SSDV2_PROMPT %s\n' '{"id":"app.cle","label":"Libellé","kind":"text","secret":false}' >&2
```

Dans une invite Ansible :

```yaml
    prompt: |
      {% if lookup('env', 'SSDV2_HIDE_MARKERS') != '1' %}
      SSDV2_PROMPT {"id":"app.cle","label":"Libellé","kind":"text","secret":false}
      {% endif %}
      Question affichée
```

## Label `ssdv2.app`

À partir de la version courante, tout conteneur géré par SSDV2 porte le label
Docker `ssdv2.app=<pgrole>` (conteneur principal **et** compagnons). Il sert à
retrouver de façon fiable tous les conteneurs d'une application, y compris ceux
dont le nom ne suit pas les conventions.

```
docker ps -a --filter label=ssdv2.app=wordpress
```

Le label est posé par `generique.yml` (principal) et par les templates/posttasks
compagnons.

## Registres par application

Dans `~/seedbox/conf/` :

| Fichier | Contenu |
|---|---|
| `<app>.containers` | noms des conteneurs de l'app (principal + compagnons) |
| `<app>.volumes` | noms des volumes Docker créés pour l'app |
| `<app>.dns` | sous-domaines enregistrés sur Cloudflare (principal + additionnels) |

Ils sont écrits à l'installation par `generique.yml` et par le rôle Cloudflare.
La suppression lit ces registres pour tout nettoyer, puis les supprime.

La suppression combine : **label `ssdv2.app`** + **registres** + **conventions de
nommage** (`db-`, `redis-`, `memcached-`) + **fallback historique** (cas
particuliers codés).

### Persistance des bases de données

Le bind doit cibler le **datadir réel** de l'image, sinon la base part dans un
volume anonyme (supprimé par `docker rm -v` en suppression partielle ou lors
d'une recréation) :

- `lscr.io/linuxserver/mariadb` → `MYSQL_DIR=/config`, `DATADIR=/config/databases` :
  monter `{{pgrole}}/db-{{pgrole}}:/config` (corrigé par le patch
  `patches/20261015_mariadb_config_datadir`).
- `mariadb:<tag>` (image officielle) → `.../db-{{pgrole}}/data:/var/lib/mysql`.

Règle générale : vérifier `docker inspect` de l'image (`Volumes`, env
`DATADIR`) avant de choisir le point de montage.

## Cache `account.yml`

`account.yml` (chiffré par Ansible Vault) est déchiffré **une fois par session**
dans `~/seedbox/.account.cache.json` (permissions `0600`), puis lu en mémoire.

- invalidé automatiquement après chaque écriture (`manage_account_yml`) ;
- supprimé en sortie (trap) et purgé au démarrage (résidu si arrêt brutal) ;
- accès par `get_from_account_yml` / `manage_account_yml`.

Gain constaté : ~50× sur les lectures répétées.

### Écriture

`manage_account_yml` appelle `includes/config/scripts/account_yml.py`, qui lit
et écrit le coffre dans un seul processus (≈ 0,3 s par clé, contre 2,6 s avec
l'ancien playbook) : verrou sur le dossier du coffre (pas de fichier `.lock` dont
le propriétaire bloquerait les autres, par exemple root dans le conteneur de la
WebUI), déchiffrement et rechiffrement en mémoire (le clair ne touche pas le
disque), `fsync` puis remplacement atomique en `0600` (le propriétaire du fichier
est conservé si le script tourne en root). Un coffre resté en clair après une
interruption est lu tel quel puis chiffré à l'écriture.

- La valeur est interprétée comme du YAML et une valeur réduite à une espace
  supprime la clé (sémantique de `yedit`). Le fichier est lu et écrit avec
  PyYAML seul, comme Ansible (YAML 1.1) : `yes`, `0123` ou `1:20` sont relus
  exactement comme ils ont été écrits.
- Aucun message d'erreur ne contient de valeur (un mot de passe commençant par
  `@` ou `%` fait échouer l'analyse YAML, dont le message recopie la ligne).
- Un `all.yml` en clair vide ou tronqué (disque plein) est refusé : le lire
  comme `{}` ferait écrire un coffre à une seule clé. Une étiquette Ansible
  dans le fichier (`!vault`, `!unsafe`) n'est pas prise en charge (`safe_load`).
- Si le système de fichiers refuse `flock` sur un dossier (NFS), le verrou
  se replie sur `account.yml.lock`, ouvert en lecture-écriture et lisible par tous.
- Le cache de session est invalidé après chaque écriture.

Tests : `tests/test_account_yml.py`.

## Déploiement d'une application : échec d'une posttask

`generique.yml` rattrape l'échec d'une posttask pour garder l'application
enregistrée (donc réinstallable et supprimable) et écrit alors la ligne
`SSDV2_POSTTASK_FAILED <application>`. `ssdv2ctl` la détecte et répond
`ok: false`, `error: posttask_failed` au lieu de `ok: true`. Une posttask
obligatoire (`posttask_obligatoire`) échoue toujours le déploiement.

`generique.yml` ne collecte pas les faits Ansible (`gather_facts: false`,
~2 s gagnées par opération) : utiliser `now()` ou `lookup('pipe', …)` plutôt
que `ansible_facts`. Test : `tests/test_generique_sans_facts.py`.

## Durée des étapes d'installation

L'installation (`install_engine.sh`) affiche en fin d'exécution la durée de
chaque étape et l'écrit dans `logs/install-durees.log` (une ligne
`étape<TAB>secondes<TAB>statut`, précédées d'une ligne `# date`).

## Patch de backfill

`patches/20260916_backfill_registries` reconstruit les registres manquants des
applications installées avant l'introduction du mécanisme. Il est appliqué une
seule fois (`apply_patches`), de façon idempotente.

## Sécurité — points d'attention

- **Ports hôte exposés (`SEC-01`)** : certaines applications publient un port sur
  l'hôte alors que Traefik est actif (`radarr` 7878, `sonarr` 8989, `kasm` 3000,
  `emby` 8096, `jellyfin` 7359/udp, `syncthing`, clients torrent, `wireguard`…).
  Ces accès directs **contournent l'authentification Traefik**. À réserver aux
  usages LAN ou à supprimer de `specific_docker_info.ports` si non désirés.
- **`dashdot` (`SEC-02`)** : conteneur `privileged` avec montage de
  `/var/run/docker.sock` (nécessaire à ses métriques). À installer en
  connaissance de cause ; il donne un accès équivalent root à l'hôte.
- **Plex2Shell (`SEC-03`)** : CVE-2026-96652/96654/96655/96656, corrigées
  dans Plex 1.43.3.10861. Utiliser `ssdv2ctl security plex-cve scan` puis
  `report`, et `fix-plex --apply` pour ajouter `VERSION`, le middleware 443,
  retirer 32400 et les montages dangereux. Si un IoC est détecté, utiliser
  `quarantine` et non un nettoyage automatique.
- **Plex montages médias** : `/mnt:ro,rslave`, `~/Medias:ro`, `~/local:ro`.
  Ne jamais remonter `$HOME` ou `/mnt` en `rw`. Les symlinks vers
  `/mnt/decypharr/...` nécessitent `/mnt` (mode générique) ou les cibles
  spécifiques (mode strict). `ssdv2ctl security plex-cve scan` détecte
  `symlink_target_not_mounted`.
- **Plex 32400 vs 443** : les logs Plex ne donnent pas le port de destination.
  Utiliser `ssdv2ctl security plex-cve scan --json` qui corrèle avec le log
  d'accès Traefik (`attack_path`). Voir `docs/verification-32400-443.md`.
- **Plex public HTTPS (opt-in)** : `plex.public_https=true` expose Plex sur
  `https://plex.<domaine>` en DNS-only, avec `chain-plex@file` et backend
  HTTPS `plex-transport`. Les autres applications passent derrière une
  allowlist Cloudflare (`middlewares-allowlist@file`) :
  l'accès direct public renvoie `403`. 32400 reste en loopback. Activer via
  `ssdv2ctl security plex-cve public-https --apply` (ou menu, option 9).
  Voir `docs/plex-public-https.md`.
- **RC rclone de decypharr (`SEC-04`)** : decypharr lance son propre rclone RC
  sur le port 5572, sans authentification, accessible depuis les conteneurs du
  même réseau. Le service rclone de l'hôte n'expose plus de RC (corrigé), mais
  la configuration interne de decypharr doit être restreinte séparément
  (réseau dédié, règle `INPUT`, ou auth dans sa configuration).

## Mise à jour « image seule »

`ssdv2ctl app update <app>` (et l'entrée de menu équivalente) recrée les
conteneurs existants avec la dernière image **sans rejouer le playbook**.
`includes/config/scripts/recreate_app_container.py` rejoue la configuration
inspectée (env, labels, binds, volumes, ports, devices, healthcheck, réseau).

- Les volumes nommés déjà présents dans `HostConfig.Binds` ne sont plus
  réinjectés dans `mounts` (évite l'erreur Docker `Duplicate mount point`).
- Les volumes anonymes (ex. `VOLUME` déclaré par l'image, absent de
  `HostConfig.Binds`) sont rejoués par leur **nom** (`Name`) et non par leur
  chemin hôte (`Source` de `docker inspect`) : évite l'erreur Docker
  `invalid characters for a local volume name` et ne crée pas un nouveau
  volume orphelin à chaque mise à jour.
- Les destinations sont comparées sans slash final : un bind
  `/home/u/:/home/u/:rw` couvre bien un montage de destination `/home/u`
  (évite `Duplicate mount point`, cas `ssdv2webui`). La destination transmise
  reste celle d'origine.
- La recréation est **non destructive** : le nouveau conteneur est créé avant
  la suppression de l'ancien et l'ancien est restauré en cas d'échec.
- L'IP statique et les alias des réseaux définis par l'utilisateur sont
  conservés (ex. `warp` en `172.18.0.250`, utilisé par `decypharr`).

## Rechargement automatique après une mise à jour

Les fonctions interactives (`suppression_appli`, `launch_service`, …) sont
chargées dans le shell au login via `profile.sh`. Après un `git pull`, un shell
**déjà ouvert** garderait l'ancienne version en mémoire (un script exécuté ne
peut pas modifier le shell parent).

`profile.sh` installe donc un contrôle léger dans `PROMPT_COMMAND` : à chaque
invite, il compare une **empreinte `stat`** (mtime + taille) de
`includes/{variables,functions,menus}.sh` et de `profile.sh`. Si elle change, il
recharge automatiquement et affiche `[SSDV2] fonctions rechargées (commit X)`.

- Aucune action nécessaire après un `git pull` (au prompt suivant).
- L'enregistrement dans `PROMPT_COMMAND` est idempotent et préserve un
  `PROMPT_COMMAND` existant.
- Portée : **bash interactif** uniquement (zsh non géré).
- **Premier déploiement** : un shell déjà ouvert avant l'ajout de ce mécanisme
  doit être rechargé **une fois** (`source ~/seedbox-compose/profile.sh`) ou
  reconnecté ; ensuite, c'est automatique.

`~/.profile` charge `profile.sh` par une ligne sans `cd` : un shell de connexion
(`bash -lc`) garde son répertoire courant. Les serveurs installés avant ce
correctif sont migrés par `patches/20261214_profile_cwd` (remplacement de
l'ancienne ligne `cd … && source profile.sh && cd ~`, rien d'autre). Ce patch
ne s'applique que sur l'hôte : lancé depuis la WebUI, il est différé (code 75) car
le conteneur n'a pas le `~/.profile` de l'hôte ; il passe au prochain `seedbox.sh`.

## Application des patchs (`apply_patches`)

Les patchs de `patches/` sont appliqués **au démarrage du menu CLI**
(`./seedbox.sh`) **et à chaque action de gestion** lancée via le wrapper
`includes/config/scripts/generique.sh` (utilisé par la WebUI et les scripts
Python). Tout patch non encore tracé est donc appliqué avant l'action demandée.

- Marqueur d'état : `${SETTINGS_STORAGE}/conf/.ssdv2-patches` (partagé entre CLI
  et WebUI, la WebUI montant `${SETTINGS_STORAGE}`). L'ancien
  `~/.config/ssd/patches` est repris automatiquement au premier passage.
- Idempotent : un patch déjà tracé n'est pas réexécuté. Si le marqueur n'est
  pas inscriptible, aucun patch n'est lancé (pour éviter toute réapplication en
  boucle).
- Force : `FORCE_PATCH=<nom>` ou `FORCE_PATCH=1` (réexécution).

## Tests

- `bats tests/bats` : tests unitaires des fonctions pures.
- `python3 includes/config/scripts/validate_catalogue.py` : cohérence du
  catalogue (fichiers `vars`, casse, références pre/posttasks).
- CI : `.github/workflows/lint.yml` (shellcheck, catalogue, bats, py_compile,
  syntax-check Ansible, YAML, ansible-lint informatif).
