#!/usr/bin/env bats

# Moteur de première installation : reprise, questions, secrets, points d'entrée.

setup() {
  ROOT="$BATS_TEST_DIRNAME/../.."
  export HOME="$BATS_TEST_TMPDIR/home"
  export SETTINGS_SOURCE="$BATS_TEST_TMPDIR/source" SETTINGS_STORAGE="$BATS_TEST_TMPDIR/storage"
  mkdir -p "$HOME/.config/ssd/install" "$SETTINGS_SOURCE" "$SETTINGS_STORAGE" "$BATS_TEST_TMPDIR/bin"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH" CALLS="$BATS_TEST_TMPDIR/calls"
  : >"$CALLS"
  source "$ROOT/includes/install_engine.sh"
  source <(awk '/^function validate_domain_name\(\)/,/^}/' "$ROOT/includes/functions.sh")
}

stub() { # nom corps
  printf '#!/bin/bash\n%s\n' "$2" >"$BATS_TEST_TMPDIR/bin/$1"
  chmod +x "$BATS_TEST_TMPDIR/bin/$1"
}

fake_steps() {
  local step
  for step in "${ENGINE_STEPS[@]}"; do
    eval "check_$step() { [ -f '$BATS_TEST_TMPDIR/done_$step' ]; }"
    eval "run_$step() { echo $step >>'$CALLS'; [ \"\$FAIL_AT\" != $step ] || return 1; touch '$BATS_TEST_TMPDIR/done_$step'; }"
  done
}

@test "reprise : un échec à chaque étape repart de cette étape, sans refaire les précédentes" {
  local step
  fake_steps
  for step in "${ENGINE_STEPS[@]}"; do
    rm -f "$BATS_TEST_TMPDIR"/done_* "$ENGINE_STATE"
    : >"$CALLS"
    FAIL_AT=$step
    run engine_run_steps
    [ "$status" -eq 1 ]
    grep -qx "$step=failed" "$ENGINE_STATE"
    [ "$(tail -1 "$CALLS")" = "$step" ]
    : >"$CALLS"
    FAIL_AT=none
    run engine_run_steps
    [ "$status" -eq 0 ]
    [ "$(head -1 "$CALLS")" = "$step" ]
  done
}

@test "durées : chaque étape exécutée est chronométrée, le résumé est recopié dans logs/" {
  local step
  fake_steps
  rm -f "$BATS_TEST_TMPDIR"/done_* "$ENGINE_DIR/durees"
  mkdir -p "$SETTINGS_SOURCE/logs" "$ENGINE_DIR"
  run engine_run_steps
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$ENGINE_DIR/durees")" -eq "${#ENGINE_STEPS[@]}" ]
  for step in "${ENGINE_STEPS[@]}"; do grep -q "^$step"$'\t'"[0-9]*"$'\t'ok "$ENGINE_DIR/durees"; done
  run engine_duration_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"Total"* ]]
  [ "$(grep -c '^finalize' "$SETTINGS_SOURCE/logs/install-durees.log")" -eq 1 ]
}

@test "la finalisation est la dernière étape, seule à marquer installed=1" {
  [ "${ENGINE_STEPS[-1]}" = finalize ]
  [ "$(grep -c "update_seedbox_param installed 1" "$ROOT/includes/install_engine.sh")" -eq 1 ]
}

@test "mot de passe : 12 caractères et aucune séquence Jinja" {
  valid_password "abcdefghijkl"
  ! valid_password "abcdefghijk"
  ! valid_password 'abcdefgh{{ x }}'
  ! valid_password 'abcdefgh{% x %}'
}

@test "non interactif : les variables manquantes sont nommées" {
  SSD_DOMAIN="" SSD_EMAIL="a@b.fr" SSD_PASSWORD="" run answers_from_environment
  [ "$status" -eq 1 ]
  [[ "$output" == *"SSD_DOMAIN SSD_PASSWORD"* ]]
}

@test "questions : saisies fausses refusées, réponses enregistrées en 0600" {
  stub sudo 'exit 0'
  printf '1\nfaux\nexemple.fr\nmail\nmoi@exemple.fr\ncourt\nmot-de-passe-long\nautre-chose-longue\nmot-de-passe-long\nmot-de-passe-long\nn\no\n' >"$BATS_TEST_TMPDIR/in"
  ask_questions <"$BATS_TEST_TMPDIR/in"
  [ "$A_DOMAIN" = exemple.fr ]
  [ "$A_MAIL" = moi@exemple.fr ]
  [ "$A_PASSWORD" = mot-de-passe-long ]
  [ "$A_CF" = 0 ]
  save_answers
  [ "$(stat -c %a "$ENGINE_ANSWERS")" = 600 ]
}

@test "compte : le mot de passe n'apparaît dans aucun argument de htpasswd" {
  stub htpasswd 'echo "htpasswd $*" >>"$CALLS"; read -r p; echo "u:hash"'
  manage_account_yml() { :; }
  get_from_account_yml() { echo 1.2.3.4; }
  update_seedbox_param() { :; }
  stocke_public_ip() { :; }
  A_PASSWORD="secret-tres-long" A_CF=0 A_MAIL=a@b.fr A_DOMAIN=b.fr
  save_answers
  run_account
  ! grep -q secret-tres-long "$CALLS"
  [ ! -f "$ENGINE_ANSWERS" ]
}

@test "compte WebUI : jeton et mot de passe transmis par stdin" {
  mkdir -p "$SETTINGS_STORAGE/docker/$USER/ssdv2webui/data"
  echo jeton-secret >"$SETTINGS_STORAGE/docker/$USER/ssdv2webui/data/setup-token"
  stub docker 'echo "docker $*" >>"$CALLS"
case "$*" in *"-i ssdv2webui"*) cat >"$CALLS.stdin" ;; *) [ -f "$CALLS.stdin" ] && echo false || echo true ;; esac'
  get_from_account_yml() { echo secret-tres-long; }
  USER=alice
  mkdir -p "$SETTINGS_STORAGE/docker/alice/ssdv2webui/data"
  echo jeton-secret >"$SETTINGS_STORAGE/docker/alice/ssdv2webui/data/setup-token"
  run_webui_account
  grep -q '"password": "secret-tres-long"' "$CALLS.stdin"
  grep -q '"token": "jeton-secret"' "$CALLS.stdin"
  ! grep -q "secret-tres-long\|jeton-secret" "$CALLS"
}

@test "groupe docker : nom exact, et pas de relance en boucle" {
  stub id 'echo "alice dockerusers"'
  ! process_in_docker_group
  stub id 'echo "alice docker"'
  process_in_docker_group
  SSDV2_RELAUNCHED=1 run engine_relaunch
  [ "$status" -eq 1 ]
}

@test "install.sh tronqué : rien n'est exécuté" {
  stub apt-get 'echo apt >>"$CALLS"'
  stub sudo 'echo sudo >>"$CALLS"'
  head -n -1 "$ROOT/install.sh" | bash
  [ ! -s "$CALLS" ]
}

@test "seedbox.sh : moteur sur serveur neuf ou inachevé, jamais sur un serveur installé" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy/includes/config/scripts" "$copy/i18n"
  cp "$ROOT/seedbox.sh" "$copy/"
  echo 'echo MOTEUR' >"$copy/includes/install_engine.sh"
  echo 'echo MENU; exit 0' >"$copy/includes/functions.sh"
  run bash "$copy/seedbox.sh" --force-root
  [ "$output" = MOTEUR ]
  : >"$copy/ssddb" # base laissée vide par un arrêt brutal
  run bash "$copy/seedbox.sh" --force-root
  [ "$output" = MOTEUR ]
  sqlite3 "$copy/ssddb" "create table seedbox_params(param,value); insert into seedbox_params values('installed',0)"
  run bash "$copy/seedbox.sh" --force-root
  [ "$output" = MOTEUR ]
  sqlite3 "$copy/ssddb" "update seedbox_params set value=1"
  run bash "$copy/seedbox.sh" --force-root
  [[ "$output" != *MOTEUR* ]]
  [[ "$output" == *MENU* ]]
}

@test "espace disque : exigé avant l'installation, pas à la reprise" {
  stub df 'printf "h\nd 10 7 3000000 70%% /\n"'
  stub dpkg 'echo amd64'
  stub ss 'exit 0'
  export OS_RELEASE="$BATS_TEST_TMPDIR/os-release"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE"
  run preflight
  [ "$status" -eq 1 ]
  state_mark system ok
  run preflight
  [ "$status" -eq 0 ]
}

@test "système : Ubuntu 24.04 et 26.04 seulement, sauf réparation d'un serveur installé" {
  export OS_RELEASE="$BATS_TEST_TMPDIR/os-release"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$OS_RELEASE"
  supported_os
  printf 'ID=ubuntu\nVERSION_ID="26.04"\n' >"$OS_RELEASE"
  supported_os
  printf 'ID=ubuntu\nVERSION_ID="22.04"\n' >"$OS_RELEASE"
  run supported_os
  [ "$status" -ne 0 ]
  printf 'ID=debian\nVERSION_ID="12"\n' >"$OS_RELEASE"
  run supported_os
  [ "$status" -ne 0 ]
  touch "$ENGINE_DIR/repair"
  supported_os
}

@test "reprise : un environnement Python laissé incomplet est recréé" {
  export SETTINGS_SOURCE="$BATS_TEST_TMPDIR/src" HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  python3 -m venv --without-pip "$SETTINGS_SOURCE/venv"
  source "$SETTINGS_SOURCE/venv/bin/activate" # comme au lancement d'une reprise
  python3 -c 'pass'
  touch "$SETTINGS_SOURCE/venv/vestige"
  state_is_done() { return 1; }
  activate_venv() { :; }
  ensure_python_deps() { :; }
  run_runtime
  [ -x "$SETTINGS_SOURCE/venv/bin/python" ]
  [ ! -e "$SETTINGS_SOURCE/venv/vestige" ]
}

@test "install.sh relancé sur un serveur installé : s'arrête sans rien demander de plus" {
  mkdir -p "$BATS_TEST_TMPDIR/h/seedbox-compose"
  sqlite3 "$BATS_TEST_TMPDIR/h/seedbox-compose/ssddb" "create table seedbox_params(param,value); insert into seedbox_params values('installed',1)"
  stub getent "echo 'bob:x:1:1::$BATS_TEST_TMPDIR/h:/bin/bash'"
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  run stop_if_installed bob
  [ "$status" -eq 0 ]
  [[ "$output" == *"déjà installé"* ]]
  sqlite3 "$BATS_TEST_TMPDIR/h/seedbox-compose/ssddb" "update seedbox_params set value=0"
  run stop_if_installed bob
  [ -z "$output" ]
}

@test "affichage : étape silencieuse, détail dans le journal, entrée fermée" {
  ENGINE_QUIET=1 ENGINE_LOG="$BATS_TEST_TMPDIR/install.log"
  run_demo() { echo bavardage; echo erreur >&2; ! read -r _; }
  run run_step demo "[1/1] Démo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[1/1] Démo"* && "$output" != *bavardage* ]]
  grep -q bavardage "$ENGINE_LOG"
  grep -q erreur "$ENGINE_LOG"
  run_demo() { return 3; }
  run run_step demo "[1/1] Démo"
  [ "$status" -eq 3 ]
}

@test "affichage : SSDV2_VERBOSE montre tout" {
  SSDV2_VERBOSE=1
  run_demo() { echo bavardage; }
  run run_step demo "[1/1] Démo"
  [[ "$output" == *bavardage* ]]
}

@test "affichage : l'étape Docker est close après la relance du moteur" {
  fake_steps
  ENGINE_QUIET=1 SSDV2_RELAUNCHED=1 ENGINE_LOG="$BATS_TEST_TMPDIR/install.log"
  touch "$BATS_TEST_TMPDIR/done_docker"
  FAIL_AT=none
  run engine_run_steps
  [[ "$output" == *"Docker "*"✔"* ]]
}

@test "reprise : une étape en échec est rejouée même si son conteneur tourne déjà" {
  docker() { echo true; }
  state_mark traefik failed
  run check_traefik
  [ "$status" -ne 0 ]
  state_mark traefik ok
  run check_traefik
  [ "$status" -eq 0 ]
}

@test "oauth : l'installation non interactive passe les identifiants Google, autoinstall compris" {
  configure_google_account() { echo "google $*" >>"$CALLS"; }
  SSD_OAUTH_CLIENT=c SSD_OAUTH_SECRET=s SSD_OAUTH_MAIL=m engine_oauth_account
  grep -qx 'google c s m' "$CALLS"
  grep -q '^configure_google_account ' "$ROOT/autoinstall.sh"
}

@test "install.sh : sudo sans mot de passe accepté même si « sudo -v » exige un mot de passe" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  stub sudo 'case "$1" in -n) exit 0 ;; -v) echo "sudo -v appelé" >>"$CALLS"; exit 1 ;; esac'
  run require_sudo
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "install.sh : sudo avec mot de passe, « sudo -v » est tenté puis accepté" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  stub sudo 'case "$1" in -n) exit 1 ;; -v) echo "sudo -v appelé" >>"$CALLS"; exit 0 ;; esac'
  run require_sudo
  [ "$status" -eq 0 ]
  grep -q "sudo -v appelé" "$CALLS"
}

@test "install.sh : sans sudo utilisable, échec explicite" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  stub sudo 'exit 1'
  run require_sudo
  [ "$status" -eq 1 ]
  [[ "$output" == *"sudo requis"* ]]
}

@test "install.sh (compte sudo) : Entrée garde le compte courant, sans créer d'utilisateur" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  prepare_user() { echo prepare >>"$CALLS"; }
  unset NEW_USER
  choose_user <<<""
  [ "$TARGET_USER" = "$(id -un)" ]
  [ ! -s "$CALLS" ]
}

@test "install.sh (compte sudo) : un autre nom déclenche la création de l'utilisateur" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  prepare_user() { echo "prepare ${NEW_USER}" >>"$CALLS"; }
  unset NEW_USER
  choose_user <<<"kezuroff"
  grep -qx "prepare kezuroff" "$CALLS"
}

@test "install.sh (compte sudo) : mode non interactif, aucune question" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  prepare_user() { echo prepare >>"$CALLS"; }
  unset NEW_USER
  SSDV2_NONINTERACTIVE=1 choose_user </dev/null
  [ "$TARGET_USER" = "$(id -un)" ]
  [ ! -s "$CALLS" ]
}

@test "install.sh : as_root passe par sudo hors root, directement en root" {
  source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
  stub sudo 'echo "sudo $*" >>"$CALLS"'
  if [ "$(id -u)" -eq 0 ]; then
    run as_root echo direct
    [ "$output" = direct ]
  else
    as_root useradd x
    grep -qx "sudo useradd x" "$CALLS"
  fi
}
