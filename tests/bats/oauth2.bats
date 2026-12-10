#!/usr/bin/env bats
# Tests de l'outillage OAuth2 (ssdv2ctl + menu).

setup() {
  SETTINGS_SOURCE="$BATS_TEST_DIRNAME/../.."
}

@test "oauth2: commandes ssdv2ctl disponibles" {
  run python3 "$SETTINGS_SOURCE/ssdv2ctl" security oauth2 status --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--text"* ]]
  run python3 "$SETTINGS_SOURCE/ssdv2ctl" security oauth2 --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"status"* ]]
  [[ "$output" == *"repair"* ]]
  [[ "$output" == *"rollback"* ]]
}

@test "oauth2: entrées de menu présentes" {
  run sqlite3 "$SETTINGS_SOURCE/menu" \
    "select action from menu where parent_id=96 order by ordre;"
  [ "$status" -eq 0 ]
  [[ "$output" == *"menu_secu_system_oauth2_status"* ]]
  [[ "$output" == *"menu_secu_system_oauth2_repair"* ]]
}

@test "oauth2: backend de réparation présent" {
  [ -f "$SETTINGS_SOURCE/includes/config/scripts/oauth2_repair.py" ]
}

@test "oauth2: l'activation bascule les applications restées en « oauth »" {
  source "$SETTINGS_SOURCE/includes/functions.sh"
  export SETTINGS_SOURCE="$BATS_TEST_TMPDIR" CALLS="$BATS_TEST_TMPDIR/calls"
  sqlite3 "$SETTINGS_SOURCE/ssddb" "create table applications(name varchar(50) unique); insert into applications values ('radarr'),('sonarr'),('casse'),('traefik');"
  get_from_account_yml() { case "$1" in sub.sonarr.auth) echo authelia ;; *) echo oauth ;; esac; }
  manage_account_yml() { echo "compte $1=$2" >>"$CALLS"; }
  apply_auth_label() { echo "label $1" >>"$CALLS"; [ "$1" != casse ]; }
  oauth2_repair_run() { echo "ponts" >>"$CALLS"; }
  run migrate_oauth_apps_to_proxy
  [ "$status" -ne 0 ]
  [[ "$output" == *casse* ]]
  grep -qx "label radarr" "$CALLS"
  ! grep -qE "sonarr|traefik" "$CALLS"
  # Échec : le compte revient à son état réel.
  [ "$(grep 'sub.casse.auth' "$CALLS" | tail -1)" = "compte sub.casse.auth=oauth2-proxy" ]
  grep -qx ponts "$CALLS"
}

@test "oauth2: le script d'activation appelle la bascule" {
  grep -q '^migrate_oauth_apps_to_proxy' "$BATS_TEST_DIRNAME/../../includes/config/scripts/oauth2-proxy.sh"
}

# Compte factice : un fichier clé=valeur par clé.
compte_factice() {
  source <(awk '/^# Vrai si la clé de account.yml/,/^function debug\(\)/' "$BATS_TEST_DIRNAME/../../includes/functions.sh" | sed '$d')
  source <(awk '/^function auth_type_from_choice\(\)/,/^}/' "$BATS_TEST_DIRNAME/../../includes/functions.sh")
  export COMPTE="$BATS_TEST_TMPDIR/compte" CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$COMPTE"; : >"$CALLS"
  get_from_account_yml() { if [ -f "$COMPTE/$1" ]; then cat "$COMPTE/$1"; else echo notfound; fi; }
  manage_account_yml() { if [ "$2" = " " ]; then rm -f "$COMPTE/$1"*; else echo "$2" >"$COMPTE/$1"; fi; }
  oauth2_proxy_emails_write() { echo "emails $1" >>"$CALLS"; }
  deploy_traefik() { echo traefik >>"$CALLS"; }
  migrate_oauth_apps_to_proxy() { echo bascule >>"$CALLS"; }
  google_redirect_check() { return "${GOOGLE_RC:-0}"; }
  docker() { echo "docker $*" >>"$CALLS"; }
  gettext() { printf '%s' "$1"; }
  manage_account_yml user.domain exemple.fr
}

ancien_serveur() {
  manage_account_yml oauth.client c
  manage_account_yml oauth.secret s
  manage_account_yml oauth.account a@exemple.fr
  manage_account_yml sub.traefik.auth oauth
}

@test "oauth2: nouvelle installation, les identifiants vont à OAuth2 Proxy et « oauth » n'est pas proposé" {
  compte_factice
  configure_google_account c s a@exemple.fr
  [ "$(cat "$COMPTE/oauth_type")" = oauth2-proxy ]
  [ "$(cat "$COMPTE/oauth2proxy.client")" = c ]
  [ ! -f "$COMPTE/oauth.client" ]
  [ "$(auth_type_from_choice 2)" = oauth2-proxy ]
}

@test "oauth2: un serveur resté sur « oauth » ne change pas sans bascule demandée" {
  compte_factice
  ancien_serveur
  configure_google_account c2 s2 b@exemple.fr
  [ "$(cat "$COMPTE/oauth.client")" = c2 ]
  [ ! -f "$COMPTE/oauth2proxy.client" ]
  [ ! -f "$COMPTE/oauth_type" ]
  [ "$(auth_type_from_choice 2)" = oauth ]
}

@test "oauth2: Authelia n'est pas remplacé par les identifiants Google" {
  compte_factice
  manage_account_yml oauth_type authelia
  configure_google_account c s a@exemple.fr
  [ "$(cat "$COMPTE/oauth_type")" = authelia ]
}

@test "oauth2: la bascule ne modifie rien si Google refuse l'adresse" {
  compte_factice
  ancien_serveur
  GOOGLE_RC=1 run switch_oauth_to_proxy <<<y
  [ "$status" -eq 1 ]
  [ ! -f "$COMPTE/oauth2proxy.client" ]
  ! grep -q traefik "$CALLS"
}

@test "oauth2: la bascule reprend les identifiants puis retire l'ancien service" {
  compte_factice
  ancien_serveur
  switch_oauth_to_proxy <<<y
  [ "$(cat "$COMPTE/oauth2proxy.account")" = a@exemple.fr ]
  [ "$(cat "$COMPTE/sub.traefik.auth")" = oauth2-proxy ]
  [ "$(grep -v '^emails' "$CALLS" | tr '\n' ' ')" = "traefik bascule docker rm -f oauth " ]
}

@test "oauth2: l'ancien service reste tant qu'une application en dépend" {
  compte_factice
  ancien_serveur
  migrate_oauth_apps_to_proxy() { return 1; }
  run switch_oauth_to_proxy <<<y
  [ "$status" -eq 1 ]
  ! grep -q 'docker rm' "$CALLS"
}

@test "oauth2: échec de Traefik, retour à l'ancienne connexion" {
  compte_factice
  ancien_serveur
  deploy_traefik() { [ -f "$COMPTE/oauth_type" ] && return 1; echo retour >>"$CALLS"; }
  run switch_oauth_to_proxy <<<y
  [ "$status" -eq 1 ]
  [ "$(cat "$COMPTE/sub.traefik.auth")" = oauth ]
  [ ! -f "$COMPTE/oauth2proxy.client" ]
  grep -q retour "$CALLS"
}

@test "oauth2: l'ancien service est retiré quand plus rien n'en dépend, pas avant" {
  compte_factice
  source <(awk '/^function legacy_oauth_cleanup\(\)/,/^}/' "$BATS_TEST_DIRNAME/../../includes/functions.sh")
  docker() {
    case "$1" in
      ps) echo id ;;
      inspect) echo "${LABELS}" ;;
      rm) echo "docker $*" >>"$CALLS" ;;
    esac
  }
  LABELS=chain-oauth@file run switch_oauth_to_proxy
  ! grep -q 'docker rm' "$CALLS"
  LABELS=chain-oauth2-proxy@file run switch_oauth_to_proxy
  grep -qx 'docker rm -f oauth' "$CALLS"
}
