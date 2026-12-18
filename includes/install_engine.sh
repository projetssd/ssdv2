#!/bin/bash
##############################################################################
# Première installation de SSDv2 : le « socle » (Docker, Traefik, CrowdSec,
# authentification basique, WebUI).
#
# Appelé par install.sh, seedbox.sh et autoinstall.sh. Toutes les questions
# sont posées au début, puis les étapes s'enchaînent. Chaque étape a une sonde
# (check_<étape>) et une action rejouable (run_<étape>) : après un échec, la
# relance reprend à la première étape non satisfaite. La base n'est marquée
# « installed=1 » qu'à la toute fin.
#
# Mode non interactif : SSDV2_NONINTERACTIVE=1, réponses dans les variables
# SSD_DOMAIN, SSD_EMAIL, SSD_PASSWORD, SSD_CLOUDFLARE_LOGIN,
# SSD_CLOUDFLARE_API_KEY (et SSD_USERNAME, SSD_OAUTH_*, facultatives).
##############################################################################

ENGINE_STEPS=(system runtime data account docker dns traefik crowdsec webui webui_account finalize)
ENGINE_PASSWORD_MIN=12
WEBUI_IMAGE="ghcr.io/projetssd/ssdv2-webui"
WEBUI_CONTAINER="${WEBUI_CONTAINER:-ssdv2webui}"

SETTINGS_SOURCE="${SETTINGS_SOURCE:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)}"
SETTINGS_STORAGE="${SETTINGS_STORAGE:-${HOME}/seedbox}"
ENGINE_DIR="${HOME}/.config/ssd/install"
ENGINE_STATE="${ENGINE_DIR}/state"
ENGINE_ANSWERS="${ENGINE_DIR}/answers.env"
ENGINE_LOG="${ENGINE_LOG:-${SETTINGS_SOURCE:-.}/logs/install.log}"

t() { gettext "$1" 2>/dev/null || printf '%s' "$1"; }
say() { printf '%s\n' "$(t "$1")"; }
engine_error() { printf '\033[1;31m%s\033[0m\n' "$*" >&2; }
engine_interactive() { [ "${SSDV2_NONINTERACTIVE:-0}" != "1" ]; }

#--------------------------------------------------------------------- état ---

state_is_done() { grep -qx "$1=ok" "${ENGINE_STATE}" 2>/dev/null; }

state_mark() {
  local tmp="${ENGINE_STATE}.tmp"
  { grep -v "^$1=" "${ENGINE_STATE}" 2>/dev/null || true; echo "$1=$2"; } >"${tmp}"
  mv "${tmp}" "${ENGINE_STATE}"
}

seedbox_is_installed() {
  [ -f "${SETTINGS_SOURCE}/ssddb" ] &&
    [ "$(sqlite3 "${SETTINGS_SOURCE}/ssddb" "select value from seedbox_params where param='installed'" 2>/dev/null)" = "1" ]
}

#---------------------------------------------------------------- questions ---

valid_password() {
  [ "${#1}" -ge "${ENGINE_PASSWORD_MIN}" ] && [[ "$1" != *'{{'* && "$1" != *'{%'* ]]
}

valid_mail() { [[ "$1" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]; }

# Les en-têtes passent par stdin : la clé n'apparaît pas dans la liste des
# processus.
cloudflare_zone_ok() {
  local login="$1" key="$2" domain="$3"
  printf 'X-Auth-Email: %s\nX-Auth-Key: %s\n' "${login}" "${key}" |
    curl -s --max-time 20 -H @- \
      "https://api.cloudflare.com/client/v4/zones?name=${domain}&status=active" |
    python3 -c 'import json,sys
data = json.load(sys.stdin)
sys.exit(0 if data.get("success") and data.get("result") else 1)' 2>/dev/null
}

ask() { # variable invite
  # Nom propre à cette fonction : un « local reply » masquerait la variable
  # « reply » de l'appelant.
  local _input=""
  read -r -p "$(t "$2") " _input || return 1
  printf -v "$1" '%s' "${_input}"
}

ask_password() {
  local first second
  while true; do
    read -r -s -p "$(t "Mot de passe (12 caractères minimum) :") " first || return 1
    echo
    if ! valid_password "${first}"; then
      engine_error "$(t "Mot de passe trop court, ou contenant une séquence interdite.")"
      continue
    fi
    read -r -s -p "$(t "Confirmez le mot de passe :") " second || return 1
    echo
    [ "${first}" = "${second}" ] && break
    engine_error "$(t "Les deux saisies sont différentes.")"
  done
  A_PASSWORD="${first}"
}

set_language() {
  local locale="fr_FR.UTF-8"
  [ "${A_LANG}" = "en" ] && locale="en_US.UTF-8"
  sudo localectl set-locale "LANG=${locale}" >/dev/null 2>&1 || true
  export LANG="${locale}" LANGUAGE="${A_LANG}"
}

save_answers() {
  local name
  (
    umask 077
    for name in A_LANG A_DOMAIN A_MAIL A_PASSWORD A_CF A_CF_LOGIN A_CF_KEY; do
      printf '%s=%q\n' "${name}" "${!name:-}"
    done >"${ENGINE_ANSWERS}"
  )
}

load_answers() {
  # shellcheck disable=SC1090
  [ -f "${ENGINE_ANSWERS}" ] && source "${ENGINE_ANSWERS}"
  return 0
}

# Reprise d'une installation commencée : valeurs déjà présentes dans le compte.
prefill_from_account() {
  local pair value
  [ -x "${SETTINGS_SOURCE}/venv/bin/ansible-vault" ] && [ -f "${ANSIBLE_VARS}" ] || return 0
  for pair in A_DOMAIN:user.domain A_MAIL:user.mail A_PASSWORD:user.pass A_CF_LOGIN:cloudflare.login A_CF_KEY:cloudflare.api; do
    [ -n "$(eval "printf '%s' \"\${${pair%%:*}:-}\"")" ] && continue
    value=$(get_from_account_yml "${pair#*:}")
    [ "${value}" != notfound ] && [ "${value}" != None ] && printf -v "${pair%%:*}" '%s' "${value}"
  done
  [ -n "${A_CF_KEY:-}" ] && A_CF="${A_CF:-1}"
  return 0
}

answers_from_environment() {
  A_LANG="${SSD_LANG:-fr}"
  A_DOMAIN="${SSD_DOMAIN:-${A_DOMAIN:-}}"
  A_MAIL="${SSD_EMAIL:-${A_MAIL:-}}"
  A_PASSWORD="${SSD_PASSWORD:-${A_PASSWORD:-}}"
  A_CF_LOGIN="${SSD_CLOUDFLARE_LOGIN:-${A_CF_LOGIN:-}}"
  A_CF_KEY="${SSD_CLOUDFLARE_API_KEY:-${A_CF_KEY:-}}"
  A_CF=0
  [ -n "${A_CF_KEY}" ] && A_CF=1
  local missing=()
  validate_domain_name "${A_DOMAIN}" || missing+=(SSD_DOMAIN)
  valid_mail "${A_MAIL}" || missing+=(SSD_EMAIL)
  [ -n "${A_PASSWORD}" ] || missing+=(SSD_PASSWORD)
  if [ "${#missing[@]}" -gt 0 ]; then
    engine_error "$(t "Variables absentes ou invalides :") ${missing[*]}"
    return 1
  fi
}

ask_questions() {
  local choice reply
  while true; do
    if [ -z "${A_LANG:-}" ]; then
      ask choice "Langue / Language : 1. Français  2. English [1] :" || return 1
      A_LANG=fr
      [ "${choice}" = "2" ] && A_LANG=en
    fi
    set_language

    while ! validate_domain_name "${A_DOMAIN:-}"; do
      ask A_DOMAIN "Nom de domaine (exemple.fr) :" || return 1
      A_DOMAIN="${A_DOMAIN,,}"
    done
    while ! valid_mail "${A_MAIL:-}"; do
      ask A_MAIL "Adresse e-mail :" || return 1
    done
    valid_password "${A_PASSWORD:-}" || ask_password || return 1

    if [ -z "${A_CF:-}" ]; then
      ask reply "Utiliser Cloudflare pour les DNS ? (O/n) :" || return 1
      A_CF=1
      [[ "${reply,,}" == n* ]] && A_CF=0
    fi
    if [ "${A_CF}" = 1 ]; then
      while ! cloudflare_zone_ok "${A_CF_LOGIN:-}" "${A_CF_KEY:-}" "${A_DOMAIN}"; do
        [ -n "${A_CF_KEY:-}" ] &&
          engine_error "$(t "Cloudflare refuse ces identifiants, ou le domaine n'y est pas actif.")"
        ask A_CF_LOGIN "E-mail du compte Cloudflare :" || return 1
        read -r -s -p "$(t "Global API Key (vide : continuer sans Cloudflare) :") " A_CF_KEY || return 1
        echo
        if [ -z "${A_CF_KEY}" ]; then
          A_CF=0
          break
        fi
      done
    fi

    echo
    say "Récapitulatif"
    echo "  $(t "Domaine") : ${A_DOMAIN}"
    echo "  $(t "E-mail") : ${A_MAIL}"
    echo "  $(t "Identifiant") : ${USER}"
    echo "  Cloudflare : $([ "${A_CF}" = 1 ] && t "oui" || t "non")"
    echo "  $(t "Installation : Docker, Traefik, CrowdSec, WebUI")"
    echo "  $(t "Des statistiques d'usage pseudonymes sont envoyées (désactivables, voir docs/telemetry.md).")"
    echo
    ask reply "Lancer l'installation ? (O/n) :" || return 1
    [[ "${reply,,}" != n* ]] && return 0
    A_DOMAIN="" A_MAIL="" A_CF="" A_CF_LOGIN="" A_CF_KEY=""
  done
}

collect_answers() {
  state_is_done account && return 0
  load_answers
  prefill_from_account
  if engine_interactive; then
    ask_questions || return 1
  else
    answers_from_environment || return 1
    # Sans SSD_LANG, la langue du serveur n'est pas modifiée.
    [ -z "${SSD_LANG:-}" ] || set_language
  fi
  save_answers
}

#------------------------------------------------------------- vérifications ---

# Nouvelles installations : Ubuntu 24.04 ou 26.04. La réparation d'un serveur
# déjà installé (--repair) reste possible sur son système.
supported_os() {
  [ -e "${ENGINE_DIR}/repair" ] && return 0
  (
    # shellcheck disable=SC1090
    . "${OS_RELEASE:-/etc/os-release}" 2>/dev/null
    [ "${ID}:${VERSION_ID}" = "ubuntu:24.04" ] || [ "${ID}:${VERSION_ID}" = "ubuntu:26.04" ]
  )
}

preflight() {
  local arch free port
  command -v curl >/dev/null 2>&1 || sudo apt-get install -y curl >/dev/null || return 1
  if ! supported_os; then
    engine_error "$(t "Système non pris en charge : Ubuntu 24.04 ou 26.04 requis pour une nouvelle installation.")"
    return 1
  fi
  arch=$(dpkg --print-architecture)
  case "${arch}" in
    amd64 | arm64) ;;
    *) engine_error "$(t "Architecture non prise en charge :") ${arch}"; return 1 ;;
  esac
  free=$(df -Pk "${HOME}" | awk 'NR==2 {print int($4/1048576)}')
  # Avant la première étape seulement : à la reprise, l'installation a déjà
  # consommé une partie de cet espace.
  if ! state_is_done system && [ "${free}" -lt 5 ]; then
    engine_error "$(t "Moins de 5 Go libres sur le disque.")"
    return 1
  fi
  # Ports web libres, sauf s'ils sont tenus par un Docker déjà en place (reprise).
  for port in 80 443; do
    if ss -Hltn "sport = :${port}" 2>/dev/null | grep -q . &&
      ! sudo docker ps --format '{{.Names}}' 2>/dev/null | grep -qx traefik; then
      engine_error "$(t "Un service occupe déjà le port") ${port}."
      return 1
    fi
  done
}

#------------------------------------------------------------------- étapes ---

check_system() {
  state_is_done system && command -v sqlite3 >/dev/null && command -v htpasswd >/dev/null
}

run_system() {
  sudo chown -R "${USER}:" "${SETTINGS_SOURCE}" || return 1
  sudo "${SETTINGS_SOURCE}/includes/config/scripts/prerequis_root.sh" "${USER}" || return 1
  command -v sqlite3 >/dev/null && command -v htpasswd >/dev/null
}

check_runtime() {
  state_is_done runtime && [ -x "${SETTINGS_SOURCE}/venv/bin/ansible-playbook" ] &&
    [ -f "${HOME}/.vault_pass" ] && [ -f "${HOME}/.ansible.cfg" ]
}

run_runtime() {
  if [ ! -f "${HOME}/.vault_pass" ]; then
    (umask 077; tr -dc A-Za-z0-9 </dev/urandom | head -c 25 >"${HOME}/.vault_pass"; echo >>"${HOME}/.vault_pass")
  fi
  # Étape jamais terminée : on repart d'un environnement vide. Après un arrêt brutal
  # (coupure, machine figée), des fichiers restent vides et pip les croit installés.
  if ! state_is_done runtime; then
    # Il peut être déjà activé : sans cela, python3 désignerait le venv supprimé.
    declare -F deactivate >/dev/null && deactivate
    unset PYTHONPATH
    rm -rf "${SETTINGS_SOURCE:?}/venv"
    hash -r
  fi
  [ -x "${SETTINGS_SOURCE}/venv/bin/python" ] || python3 -m venv "${SETTINGS_SOURCE}/venv" || return 1
  activate_venv
  ensure_python_deps || return 1
  sync
  mkdir -p "${HOME}/.ansible/inventories/group_vars" "${SETTINGS_SOURCE}/logs"
  printf '[local]\n127.0.0.1 ansible_connection=local\n' >"${HOME}/.ansible/inventories/local"
  cat >"${HOME}/.ansible.cfg" <<EOF
[defaults]
deprecation_warnings=False
# Les tâches peuvent passer leurs arguments complets en template
# (docker_container: "{{ docker_info }}"). On désactive l'injection des facts
# comme variables pour supprimer l'avertissement args-template et le risque
# d'écrasement. Les playbooks doivent donc utiliser ansible_facts['...']
# (ex. ansible_facts['env']) et non ansible_env / ansible_default_ipv4.
inject_facts_as_vars = False
inventory = ~/.ansible/inventories/local
interpreter_python=${SETTINGS_SOURCE}/venv/bin/python
vault_password_file = ~/.vault_pass
log_path=${SETTINGS_SOURCE}/logs/ansible.log
EOF
}

check_data() {
  [ -f "${SETTINGS_SOURCE}/ssddb" ] && head -1 "${ANSIBLE_VARS}" 2>/dev/null | grep -q '^\$ANSIBLE_VAULT;' &&
    state_is_done data
}

run_data() {
  sqlite3 "${SETTINGS_SOURCE}/ssddb" <<EOF || return 1
create table if not exists seedbox_params(param varchar(50) PRIMARY KEY, value varchar(50));
insert or ignore into seedbox_params (param,value) values ('installed',0);
create table if not exists applications(name varchar(50) PRIMARY KEY,
  status integer, subdomain varchar(50), port integer);
create table if not exists applications_params (appname varchar(50),
  param varchar(50), value varchar(50),
  FOREIGN KEY(appname) REFERENCES applications(name));
EOF
  mkdir -p "${SETTINGS_STORAGE}/vars" "${SETTINGS_STORAGE}/conf" "${HOME}/.ansible/inventories/group_vars"
  [ -f "${ANSIBLE_VARS}" ] || cp "${SETTINGS_SOURCE}/includes/config/account.yml" "${ANSIBLE_VARS}"
  if ! head -1 "${ANSIBLE_VARS}" | grep -q '^\$ANSIBLE_VAULT;'; then
    ansible-vault encrypt "${ANSIBLE_VARS}" >/dev/null || return 1
  fi
}

check_account() { state_is_done account; }

# Écrit une valeur, sauf si le compte en a déjà une (réglage personnalisé).
account_default() {
  local current
  current=$(get_from_account_yml "$1")
  [ "${current}" != notfound ] && [ "${current}" != None ] && return 0
  manage_account_yml "$1" "$2"
}

engine_oauth_account() {
  [ -z "${SSD_OAUTH_CLIENT:-}" ] && return 0
  configure_google_account "${SSD_OAUTH_CLIENT:-}" "${SSD_OAUTH_SECRET:-}" "${SSD_OAUTH_MAIL:-}"
}

run_account() {
  local name="${SSD_USERNAME:-${USER}}" htpwd
  htpwd=$(printf '%s\n' "${A_PASSWORD}" | htpasswd -ni "${name}") || return 1
  manage_account_yml settings.source "${SETTINGS_SOURCE}" &&
    manage_account_yml settings.storage "${SETTINGS_STORAGE}" &&
    manage_account_yml user.name "${name}" &&
    manage_account_yml user.pass "${A_PASSWORD}" &&
    manage_account_yml user.htpwd "${htpwd}" &&
    manage_account_yml user.mail "${A_MAIL}" &&
    manage_account_yml user.domain "${A_DOMAIN}" &&
    manage_account_yml user.userid "$(id -u)" &&
    manage_account_yml user.groupid "$(id -g)" || return 1
  if [ "${A_CF}" = 1 ]; then
    manage_account_yml cloudflare.login "${A_CF_LOGIN}" &&
      manage_account_yml cloudflare.api "${A_CF_KEY}" || return 1
  fi
  engine_oauth_account || return 1
  account_default sub.traefik.traefik traefik &&
    account_default sub.traefik.auth basique &&
    account_default sub.ssdv2webui.ssdv2webui ssdv2webui &&
    account_default sub.ssdv2webui.auth aucune || return 1
  update_seedbox_param name "${name}"
  update_seedbox_param mail "${A_MAIL}"
  update_seedbox_param domain "${A_DOMAIN}"
  stocke_public_ip
  [ "$(get_from_account_yml network.ipv4)" != notfound ] || {
    engine_error "$(t "Adresse IP publique introuvable.")"
    return 1
  }
  # Le compte (chiffré) fait désormais foi : les réponses en clair disparaissent.
  rm -f "${ENGINE_ANSWERS}"
}

# Vrai si le processus courant (et pas seulement le compte) a le groupe docker.
process_in_docker_group() { id -nG | tr ' ' '\n' | grep -qx docker; }

check_docker() {
  command -v docker >/dev/null 2>&1 && process_in_docker_group && docker info >/dev/null 2>&1
}

# Les groupes sont relus à l'ouverture d'un processus par sudo : on relance le
# moteur, sans déconnexion. sudo conserve le groupe principal (contrairement à
# sg, qui fausserait PGID dans les conteneurs).
engine_relaunch() {
  if [ "${SSDV2_RELAUNCHED:-0}" = 1 ]; then
    engine_error "$(t "Le groupe docker reste inactif : déconnectez-vous puis relancez ./seedbox.sh")"
    return 1
  fi
  export SSDV2_RELAUNCHED=1
  # Le moteur relancé ne rejouera pas cette étape : sa durée s'arrête ici.
  [ -z "${ENGINE_CURRENT:-}" ] || engine_duration_note "${ENGINE_CURRENT}" "$((SECONDS - ${ENGINE_STEP_STARTED:-SECONDS}))" ok
  local keep
  keep=$(compgen -e | grep -E '^(SSD_|SSDV2_|LANG|LANGUAGE|TERM)' | paste -sd, -)
  spinner_stop
  flock -u 9
  # Étape silencieuse : le moteur relancé doit retrouver le terminal.
  if { true >&7; } 2>/dev/null; then exec <&6 >&7 2>&8 6<&- 7>&- 8>&-; fi
  exec sudo --preserve-env="${keep}" -u "${USER}" -H bash "${SETTINGS_SOURCE}/includes/install_engine.sh"
}

run_docker() {
  sudo groupadd -f docker || return 1
  sudo usermod -aG docker "${USER}" || return 1
  install_docker
  command -v docker >/dev/null 2>&1 || return 1
  sudo systemctl enable --now docker >/dev/null 2>&1 || true
  process_in_docker_group || engine_relaunch || return 1
  docker info >/dev/null 2>&1
}

cloudflare_used() { [ "$(get_from_account_yml cloudflare.api)" != notfound ]; }

check_dns() { state_is_done dns; }

dns_points_here() { [ "$(dig +short "$1" @1.1.1.1 | tail -1)" = "$2" ]; }

run_dns() {
  local ip domain host hosts=() tries=0 pending
  if cloudflare_used; then
    ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/cf_force_full_ssl.yml"
    return
  fi
  ip=$(get_from_account_yml network.ipv4)
  domain=$(get_from_account_yml user.domain)
  for host in traefik ssdv2webui; do
    hosts+=("$(get_from_account_yml "sub.${host}.${host}").${domain}")
  done
  say "Créez ces enregistrements DNS chez votre fournisseur :"
  for host in "${hosts[@]}"; do echo "  A  ${host}  ->  ${ip}"; done
  while true; do
    pending=0
    for host in "${hosts[@]}"; do
      dns_points_here "${host}" "${ip}" || pending=1
    done
    [ "${pending}" = 0 ] && return 0
    if engine_interactive; then
      read -r -p "$(t "Entrée pour vérifier à nouveau (q pour quitter) :") " host || return 1
      [ "${host}" = q ] && return 1
    else
      tries=$((tries + 1))
      [ "${tries}" -ge 300 ] && return 1
      sleep 10
    fi
  done
}

container_running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

# Variables supplémentaires des déploiements du socle : le DNS a déjà été
# vérifié, et le compte de la WebUI est créé par le moteur.
engine_extra_vars() {
  printf '{"dns_verified": true, "ssdv2webui_auto_account": %s}\n' "$1" >"${ENGINE_DIR}/extra-vars.json"
  echo "${ENGINE_DIR}/extra-vars.json"
}

# Un conteneur peut tourner alors que son déploiement a échoué plus loin (OAuth
# vient après Traefik) : une étape en échec se rejoue.
state_has_failed() { grep -qx "$1=failed" "${ENGINE_STATE}" 2>/dev/null; }

check_traefik() { ! state_has_failed traefik && container_running traefik; }

run_traefik() {
  ANSIBLE_EXTRA_VARS_FILE=$(engine_extra_vars false)
  export ANSIBLE_EXTRA_VARS_FILE
  deploy_traefik
}

check_crowdsec() { ! state_has_failed crowdsec && container_running crowdsec; }
run_crowdsec() { launch_service crowdsec; }

check_webui() {
  ! state_has_failed webui && container_running ssdv2webui &&
    [[ "$(docker inspect -f '{{.Config.Image}}' ssdv2webui)" == "${WEBUI_IMAGE}"* ]]
}

run_webui() {
  ANSIBLE_EXTRA_VARS_FILE=$(engine_extra_vars true)
  export ANSIBLE_EXTRA_VARS_FILE
  launch_service ssdv2webui
}

webui_setup_status() { # affiche true, false ou rien (WebUI pas prête)
  docker exec "${WEBUI_CONTAINER}" python3 -c 'import json, urllib.request
with urllib.request.urlopen("http://127.0.0.1:8000/api/v1/setup/status", timeout=5) as r:
    print(str(json.load(r)["required"]).lower())' 2>/dev/null
}

webui_account_possible() {
  [[ "${USER}" =~ ^[a-z0-9][a-z0-9._-]{2,63}$ ]] && valid_password "$(get_from_account_yml user.pass)"
}

check_webui_account() { [ "$(webui_setup_status)" = false ]; }

run_webui_account() {
  local token_file="${SETTINGS_STORAGE}/docker/${USER}/ssdv2webui/data/setup-token" password
  if ! webui_account_possible; then
    # Affiché à l'écran final, l'étape pouvant être silencieuse.
    ENGINE_NOTICE="$(t "Compte WebUI non créé (identifiant ou mot de passe non conforme) : ouvrez /setup, jeton dans") ${token_file}"
    return 0
  fi
  for _ in $(seq 1 60); do
    [ -n "$(webui_setup_status)" ] && [ -f "${token_file}" ] && break
    sleep 2
  done
  [ -f "${token_file}" ] || return 1
  password=$(get_from_account_yml user.pass)
  # Jeton et mot de passe passent par stdin, jamais en argument.
  SSD_W_TOKEN="$(cat "${token_file}")" SSD_W_USER="${USER}" SSD_W_PASSWORD="${password}" python3 -c 'import json, os
print(json.dumps({"token": os.environ["SSD_W_TOKEN"].strip(), "username": os.environ["SSD_W_USER"],
                  "password": os.environ["SSD_W_PASSWORD"], "auth_mode": "internal"}))' |
    docker exec -i "${WEBUI_CONTAINER}" python3 -c 'import sys, urllib.request
request = urllib.request.Request("http://127.0.0.1:8000/api/v1/setup", data=sys.stdin.buffer.read(),
                                 headers={"Content-Type": "application/json"})
urllib.request.urlopen(request, timeout=30)' || return 1
  check_webui_account
}

check_finalize() { seedbox_is_installed; }

run_finalize() {
  local patch_path marker="${SETTINGS_STORAGE}/conf/.ssdv2-patches"
  # Une installation neuve n'a pas d'ancien état à migrer ; un serveur réparé, si.
  mkdir -p "${SETTINGS_STORAGE}/conf"
  if [ ! -e "${ENGINE_DIR}/repair" ]; then
    for patch_path in "${SETTINGS_SOURCE}"/patches/*; do
      grep -qxF -- "$(basename "${patch_path}")" "${marker}" 2>/dev/null || basename "${patch_path}" >>"${marker}"
    done
  fi
  mkdir -p "${HOME}"/local/{radarr,radarr4k,sonarr,sonarr4k} "${HOME}/Medias"
  update_logrotate || return 1
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/roles/user_environment/tasks/main.yml" || return 1
  update_seedbox_param installed 1
  rm -f "${ENGINE_DIR}/repair"
  if [ -f "${SETTINGS_SOURCE}/includes/config/scripts/install_telemetry_timer.sh" ]; then
    sudo -n env SSDV2_OWNER="${USER}" SETTINGS_SOURCE="${SETTINGS_SOURCE}" \
      bash "${SETTINGS_SOURCE}/includes/config/scripts/install_telemetry_timer.sh" >/dev/null 2>&1 || true
    python3 "${SETTINGS_SOURCE}/includes/config/scripts/telemetry.py" sync >/dev/null 2>&1 9>&- &
  fi
}

final_screen() {
  local domain webui traefik
  domain=$(get_from_account_yml user.domain)
  webui=$(get_from_account_yml sub.ssdv2webui.ssdv2webui)
  traefik=$(get_from_account_yml sub.traefik.traefik)
  echo
  say "L'installation est maintenant terminée."
  echo
  echo "  WebUI   : https://${webui}.${domain}"
  echo "  Traefik : https://${traefik}.${domain}"
  echo "  $(t "Identifiant") : $(get_from_account_yml user.name) $(t "(mot de passe choisi à l'installation)")"
  echo
  say "Et maintenant ? Quelques idées, à mettre en place si vous le souhaitez :"
  echo "  - $(t "Streaming : Stream Fusion Reborn et Ether-Remix")"
  echo "  - $(t "Médiathèque : Decypharr, Radarr, Sonarr")"
  echo "  - $(t "Site web : WordPress ou PrestaShop")"
  echo "  - $(t "Entreprise : Vaultwarden, Nextcloud, n8n")"
  echo
  echo "  https://www.ssdv2.win/documentation/"
  echo
  say "À la prochaine connexion, la commande seedbox ouvrira le menu."
  [ -z "${ENGINE_NOTICE:-}" ] || engine_error "${ENGINE_NOTICE}"
}

#------------------------------------------------------------------- moteur ---

#---------------------------------------------------------------- affichage ---

# En terminal, seules les étapes s'affichent ; le détail va dans un journal.
# SSDV2_VERBOSE=1 montre tout ; le mode sans question reste détaillé.
engine_quiet() {
  [ -n "${ENGINE_QUIET:-}" ] && { [ "${ENGINE_QUIET}" = 1 ]; return; }
  engine_interactive && [ "${SSDV2_VERBOSE:-0}" != 1 ] && [ -t 1 ]
}

spinner_start() { # libellé
  SPINNER_PID=""
  [ -t 1 ] || return 0
  (
    start=${SECONDS}
    while sleep 1; do printf '\r%s … %ds ' "$1" "$((SECONDS - start))"; done
  ) 9>&- &
  SPINNER_PID=$!
}

spinner_stop() {
  [ -n "${SPINNER_PID:-}" ] || return 0
  kill "${SPINNER_PID}" 2>/dev/null
  wait "${SPINNER_PID}" 2>/dev/null
  SPINNER_PID=""
  printf '\r\033[K'
}

# Exécute une étape. L'étape DNS reste visible : elle peut demander d'agir.
run_step() { # étape libellé
  local started=${SECONDS} rc=0
  if ! engine_quiet || { [ "$1" = dns ] && ! cloudflare_used; }; then
    printf '\n\033[1;36m%s\033[0m\n' "$2"
    "run_$1"
    return
  fi
  printf '\n=== %s (%s)\n' "$2" "$(date -Is)" >>"${ENGINE_LOG}"
  # Descripteurs du terminal, pour la relance après l'ajout au groupe docker.
  exec 6<&0 7>&1 8>&2
  printf '%s … ' "$2"
  spinner_start "$2"
  # Entrée fermée : une question inattendue échoue au lieu d'attendre sans se voir.
  "run_$1" </dev/null >>"${ENGINE_LOG}" 2>&1 || rc=$?
  spinner_stop
  if [ "${rc}" = 0 ]; then
    printf '\r%s \033[1;32m✔\033[0m %ds\n' "$2" "$((SECONDS - started))"
  else
    printf '\r%s \033[1;31m✘\033[0m\n' "$2"
  fi
  exec 6<&- 7>&- 8>&-
  return "${rc}"
}

activate_venv() {
  local lib
  # shellcheck disable=SC1091
  source "${SETTINGS_SOURCE}/venv/bin/activate"
  for lib in "${SETTINGS_SOURCE}"/venv/lib/python*/site-packages; do
    export PYTHONPATH="${lib}"
  done
}

engine_run_steps() {
  local step index=0 total="${#ENGINE_STEPS[@]}" started
  for step in "${ENGINE_STEPS[@]}"; do
    index=$((index + 1))
    if "check_${step}"; then
      # La relance a interrompu l'affichage de l'étape Docker : la clore.
      if [ "${step}" = docker ] && [ "${SSDV2_RELAUNCHED:-0}" = 1 ] && ! state_is_done docker && engine_quiet; then
        printf '[%d/%d] %s \033[1;32m✔\033[0m\n' "${index}" "${total}" "$(step_label docker)"
      fi
      state_mark "${step}" ok
      continue
    fi
    ENGINE_CURRENT="${step}"
    started=${SECONDS}
    ENGINE_STEP_STARTED=${SECONDS}
    if ! run_step "${step}" "[${index}/${total}] $(step_label "${step}")"; then
      engine_duration_note "${step}" "$((SECONDS - started))" échec
      state_mark "${step}" failed
      return 1
    fi
    engine_duration_note "${step}" "$((SECONDS - started))" ok
    state_mark "${step}" ok
  done
  ENGINE_CURRENT=""
}

# Durée de chaque étape : conservée entre les relances (le fichier vit dans
# ENGINE_DIR), recopiée dans logs/ pour comparer les installations entre elles.
engine_duration_note() {
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"${ENGINE_DIR}/durees"
}

engine_duration_summary() {
  [ -s "${ENGINE_DIR}/durees" ] || return 0
  local step secs total=0
  echo
  echo "$(t "Durée par étape :")"
  while IFS=$'\t' read -r step secs _; do
    printf '  %-16s %5d s\n' "$(step_label "${step}")" "${secs}"
    total=$((total + secs))
  done <"${ENGINE_DIR}/durees"
  printf '  %-16s %5d s\n' "$(t "Total")" "${total}"
  {
    date '+# %Y-%m-%d %H:%M'
    cat "${ENGINE_DIR}/durees"
  } >>"${SETTINGS_SOURCE}/logs/install-durees.log" 2>/dev/null || true
}

step_label() {
  case "$1" in
    system) t "Paquets du système" ;;
    runtime) t "Environnement Python et Ansible" ;;
    data) t "Base et compte chiffré" ;;
    account) t "Enregistrement de vos réponses" ;;
    docker) t "Docker" ;;
    dns) t "DNS" ;;
    traefik) t "Traefik" ;;
    crowdsec) t "CrowdSec" ;;
    webui) t "WebUI" ;;
    webui_account) t "Compte de la WebUI" ;;
    finalize) t "Finalisation" ;;
  esac
}

engine_on_exit() {
  local rc=$?
  spinner_stop
  # Interruption pendant une étape silencieuse : revenir au terminal.
  if { true >&7; } 2>/dev/null; then exec >&7 2>&8; fi
  rm -f "${SETTINGS_STORAGE}/.account.cache.json" "${ENGINE_DIR}/extra-vars.json"
  if [ "${rc}" -ne 0 ] && [ -n "${ENGINE_CURRENT:-}" ]; then
    echo
    engine_error "$(t "Échec à l'étape :") $(step_label "${ENGINE_CURRENT}")"
    if engine_quiet && [ -s "${ENGINE_LOG}" ]; then
      echo
      tail -n 20 "${ENGINE_LOG}"
      echo
      echo "$(t "Journal :") ${ENGINE_LOG}"
    else
      echo "$(t "Journal :") ${SETTINGS_SOURCE}/logs/ansible.log"
    fi
    echo "$(t "Pour reprendre :") cd ${SETTINGS_SOURCE} && ./seedbox.sh"
  fi
}

engine_main() {
  export SETTINGS_SOURCE SETTINGS_STORAGE
  export PATH="${HOME}/.local/bin:${PATH}"
  export TEXTDOMAINDIR="${SETTINGS_SOURCE}/i18n" TEXTDOMAIN=ks
  cd "${SETTINGS_SOURCE}" || return 1

  # Écrit avant variables.sh, qui sinon poserait ses propres questions.
  mkdir -p "${ENGINE_DIR}"
  chmod 700 "${ENGINE_DIR}"
  if [ ! -f "${HOME}/.config/ssd/env" ]; then
    printf 'SETTINGS_SOURCE=%s\nSETTINGS_STORAGE=%s\n' "${SETTINGS_SOURCE}" "${SETTINGS_STORAGE}" >"${HOME}/.config/ssd/env"
  fi
  # shellcheck source=functions.sh
  source "${SETTINGS_SOURCE}/includes/functions.sh"
  # shellcheck source=variables.sh
  source "${SETTINGS_SOURCE}/includes/variables.sh"
  SETTINGS_STORAGE="${SETTINGS_STORAGE%/}"
  mkdir -p "${SETTINGS_STORAGE}" "${SETTINGS_SOURCE}/logs"
  ENGINE_LOG="${SETTINGS_SOURCE}/logs/install.log"
  (umask 077; touch "${ENGINE_LOG}")

  exec 9>"${ENGINE_DIR}/lock"
  if ! flock -n 9; then
    engine_error "$(t "Une installation est déjà en cours.")"
    return 1
  fi
  # Verrou du compte laissé par une exécution interrompue.
  rm -f "${SETTINGS_STORAGE}/.account.lock" "${SETTINGS_STORAGE}/.account.cache.json"
  [ -x "${SETTINGS_SOURCE}/venv/bin/python" ] && activate_venv
  trap engine_on_exit EXIT

  # « sudo -v » seul redemanderait le mot de passe malgré la règle NOPASSWD.
  sudo -n true 2>/dev/null || sudo -v || return 1
  if ! state_is_done account; then
    preflight || return 1
    collect_answers || return 1
  fi
  load_answers
  [ -n "${A_LANG:-}" ] && export LANGUAGE="${A_LANG}"
  engine_run_steps || return 1
  engine_duration_summary
  final_screen
  rm -rf "${ENGINE_DIR}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  engine_main "$@"
  exit $?
fi
