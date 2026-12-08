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
