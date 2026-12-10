#!/usr/bin/env bats

setup() {
  TESTDIR="$(mktemp -d)"
  export SETTINGS_STORAGE="$TESTDIR/storage"
  export SETTINGS_SOURCE="$TESTDIR/source"
  mkdir -p "$SETTINGS_STORAGE/vars" "$SETTINGS_SOURCE/includes/dockerapps/vars"
  source "$BATS_TEST_DIRNAME/../../includes/functions.sh"
  log_write() { :; }
  get_from_account_yml() {
    case "$1" in
      *.auth) printf '%s\n' "${TEST_AUTH:-notfound}" ;;
      *) printf '%s\n' existing ;;
    esac
  }
  manage_account_yml() { printf 'saved %s=%s\n' "$1" "$2"; }
  auth_unitaire() { printf 'asked %s\n' "$1"; }
  ansible-playbook() { :; }
}

teardown() {
  rm -rf "$TESTDIR"
}

@test "middleware sans authentification : aucun choix demandé et compte synchronisé" {
  printf "traefik_middleware_override: 'chain-no-auth@file'\n" > "$SETTINGS_SOURCE/includes/dockerapps/vars/app.yml"
  run launch_service app
  [ "$status" -eq 0 ]
  [[ "$output" == *'saved sub.app.auth=aucune'* ]]
  [[ "$output" != *'asked app'* ]]
}

@test "middleware forcé : une ancienne valeur est corrigée" {
  printf 'traefik_middleware_override: chain-no-auth@file\n' > "$SETTINGS_SOURCE/includes/dockerapps/vars/app.yml"
  TEST_AUTH=basique
  run launch_service app
  [ "$status" -eq 0 ]
  [[ "$output" == *'saved sub.app.auth=aucune'* ]]
  [[ "$output" != *'asked app'* ]]
}

@test "fichier personnalisé prioritaire sans middleware forcé : choix demandé" {
  printf "traefik_middleware_override: 'chain-no-auth@file'\n" > "$SETTINGS_SOURCE/includes/dockerapps/vars/app.yml"
  printf 'pgrole: app\n' > "$SETTINGS_STORAGE/vars/app.yml"
  run launch_service app
  [ "$status" -eq 0 ]
  [[ "$output" == *'asked app'* ]]
  [[ "$output" != *'saved sub.app.auth=aucune'* ]]
}

@test "changement d'authentification : les routes supplémentaires suivent le router principal" {
  mkdir -p "$SETTINGS_SOURCE/includes/config/scripts" "$TESTDIR/bin"
  printf 'pass\n' > "$SETTINGS_SOURCE/includes/config/scripts/recreate_app_container.py"
  # faux « python » : enregistre les arguments reçus par le helper
  printf '#!/bin/sh\nshift\nprintf "%%s\\n" "$@" >> "%s/args"\n' "$TESTDIR" > "$TESTDIR/bin/python3"
  chmod +x "$TESTDIR/bin/python3"
  PATH="$TESTDIR/bin:$PATH"
  collect_app_containers() { echo ubooquity; }
  docker() {
    case "$*" in
      *index*) echo 'chain-no-auth@file' ;;
      *range*) printf '%s\n' \
        traefik.enable \
        traefik.http.routers.ubooquity-rtr.middlewares \
        traefik.http.routers.ubooquity-admin-rtr.middlewares \
        traefik.http.routers.ubooquity-admin-api-rtr.middlewares \
        traefik.http.routers.ubooquity-api-rtr.middlewares \
        traefik.http.routers.autre-admin-rtr.middlewares ;;
    esac
  }
  TEST_AUTH=basique
  run apply_auth_label ubooquity
  [ "$status" -eq 0 ]
  grep -qx 'traefik.http.routers.ubooquity-rtr.middlewares=chain-basic-auth@file' "$TESTDIR/args"
  grep -qx 'traefik.http.routers.ubooquity-admin-rtr.middlewares=chain-basic-auth@file' "$TESTDIR/args"
  ! grep -q 'admin-api-rtr' "$TESTDIR/args"
  ! grep -q 'ubooquity-api-rtr' "$TESTDIR/args"
  ! grep -q 'autre-admin' "$TESTDIR/args"
}

# Prépare apply_auth_label : $1 = router principal, la route « torznab » est publique.
auth_label_factice() {
  mkdir -p "$SETTINGS_SOURCE/includes/config/scripts" "$TESTDIR/bin"
  printf 'pass\n' > "$SETTINGS_SOURCE/includes/config/scripts/recreate_app_container.py"
  printf '#!/bin/sh\nshift\nprintf "%%s\\n" "$@" >> "%s/args"\n' "$TESTDIR" > "$TESTDIR/bin/python3"
  chmod +x "$TESTDIR/bin/python3"
  PATH="$TESTDIR/bin:$PATH"
  collect_app_containers() { echo app; }
  ROUTER=$1
  docker() {
    case "$*" in
      *range*) printf '%s\n' traefik.http.routers.app-rtr.middlewares traefik.http.routers.app-torznab-rtr.middlewares ;;
      *app-torznab-rtr*) echo 'chain-no-auth@file' ;;
      *"routers.${ROUTER}.middlewares"*) echo 'chain-basic-auth@file' ;;
    esac
  }
}

@test "changement d'authentification : une route volontairement publique le reste" {
  auth_label_factice app-rtr
  TEST_AUTH=authelia
  run apply_auth_label app
  [ "$status" -eq 0 ]
  ! grep -q torznab "$TESTDIR/args"
}

@test "changement d'authentification : aucun routeur reconnu, l'échec est signalé" {
  auth_label_factice autre-nom
  TEST_AUTH=authelia
  run apply_auth_label app
  [ "$status" -eq 1 ]
  [[ "$output" == *"réinstaller"* ]]
}

# Plausible en « aucune » : le routeur de suivi a la même chaîne que le principal, mais il doit
# rester public (script de suivi appelé par les sites suivis) quel que soit le type choisi ensuite.
@test "changement d'authentification : le routeur de suivi de Plausible reste public" {
  mkdir -p "$SETTINGS_SOURCE/includes/config/scripts" "$TESTDIR/bin"
  printf 'pass\n' > "$SETTINGS_SOURCE/includes/config/scripts/recreate_app_container.py"
  printf '#!/bin/sh\nshift\nprintf "%%s\\n" "$@" >> "%s/args"\n' "$TESTDIR" > "$TESTDIR/bin/python3"
  chmod +x "$TESTDIR/bin/python3"
  PATH="$TESTDIR/bin:$PATH"
  mkdir -p "$SETTINGS_SOURCE/includes/dockerapps/pretasks"
  cp "$BATS_TEST_DIRNAME/../../includes/dockerapps/pretasks/plausible.yml" "$SETTINGS_SOURCE/includes/dockerapps/pretasks/"
  collect_app_containers() { echo plausible; }
  docker() {
    case "$*" in
      *index*) echo 'chain-no-auth@file' ;;
      *range*) printf '%s\n' traefik.http.routers.plausible-rtr.middlewares traefik.http.routers.plausible-track-rtr.middlewares ;;
    esac
  }
  TEST_AUTH=basique
  run apply_auth_label plausible
  [ "$status" -eq 0 ]
  grep -qx 'traefik.http.routers.plausible-rtr.middlewares=chain-basic-auth@file' "$TESTDIR/args"
  ! grep -q 'track' "$TESTDIR/args"
}

@test "routeurs publics en dur : détectés dans les fichiers de chaque application, jamais l'admin d'Ubooquity" {
  SETTINGS_SOURCE="$BATS_TEST_DIRNAME/../.."
  for pair in plausible:plausible-track baserow:baserow-mcp silo:silo-jf silosffs:silosffs-jf \
    sftorznab:sftorznab-torznab nuviomanager:nuviomanager-relay mediaflowproxy:mediaflowproxy-public \
    ssdv2proxy:ssdv2proxy-public stremioaddonproxy:stremioaddonproxy-public; do
    run app_public_router_labels "${pair%%:*}"
    [[ "$output" == *"traefik.http.routers.${pair#*:}-rtr.middlewares"* ]] || { echo "manquant : $pair ($output)"; return 1; }
  done
  # Applications dont les routes supplémentaires suivent le routeur principal : rien d'exclu.
  run app_public_router_labels ubooquity
  [ -z "$output" ]
}

# « oauth » : chaîne de l'ancien service seulement s'il existe encore (même condition que son
# déploiement) ; sinon OAuth2 Proxy complet, à défaut l'authentification basique.
chaine_pour_oauth() {
  mkdir -p "$SETTINGS_SOURCE/includes/config/scripts" "$TESTDIR/bin"
  printf 'pass\n' > "$SETTINGS_SOURCE/includes/config/scripts/recreate_app_container.py"
  printf '#!/bin/sh\nshift\nprintf "%%s\\n" "$@" >> "%s/args"\n' "$TESTDIR" > "$TESTDIR/bin/python3"
  chmod +x "$TESTDIR/bin/python3"
  PATH="$TESTDIR/bin:$PATH"
  collect_app_containers() { echo app; }
  docker() { case "$*" in *range*) echo traefik.http.routers.app-rtr.middlewares ;; *index*) echo 'chain-no-auth@file' ;; esac; }
  get_from_account_yml() {
    case "$1" in
      *.auth) echo oauth ;;
      oauth_type) echo "${T_OAUTH_TYPE-notfound}" ;;
      oauth.client|oauth.secret|oauth.account) echo "${T_LEGACY:-}" ;;
      oauth2proxy.*) echo "${T_PROXY:-}" ;;
      *) echo existing ;;
    esac
  }
  run apply_auth_label app
  [ "$status" -eq 0 ]
  grep -x 'traefik.http.routers.app-rtr.middlewares=.*' "$TESTDIR/args" | head -1
}

@test "type oauth : ancien service présent, chaîne oauth" {
  T_LEGACY=x T_OAUTH_TYPE=oauth
  run chaine_pour_oauth
  [[ "$output" == *'=chain-oauth@file' ]]
}

@test "type oauth : ancien service retiré, repli OAuth2 Proxy" {
  T_LEGACY=x T_OAUTH_TYPE=oauth2-proxy T_PROXY=x
  run chaine_pour_oauth
  [[ "$output" == *'=chain-oauth2-proxy@file' ]]
}

@test "type oauth : ni ancien service ni OAuth2 Proxy complet, authentification basique" {
  T_LEGACY= T_OAUTH_TYPE=oauth2-proxy T_PROXY=
  run chaine_pour_oauth
  [[ "$output" == *'=chain-basic-auth@file' ]]
}
