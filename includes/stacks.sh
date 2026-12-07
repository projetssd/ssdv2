#!/bin/bash
# Parcours : installe un ensemble cohérent d'applications et crée leurs dossiers.
# Les questions sont posées au début ; une application déjà installée est ignorée,
# ce qui permet de reprendre en relançant le même parcours.

STACK_STATE="${HOME}/.config/ssd/parcours.failed"
STACK_ANSWERS="${HOME}/.config/ssd/parcours.json"
RELAY_INTERNAL_URL="http://ssdv2-relay:1080"

# Applications du parcours, dans l'ordre d'installation.
stack_apps() { # parcours serveur 4k(0|1) relais(0|1)
  local apps=()
  case "$1" in
  streaming)
    [ "$4" = 1 ] && apps+=(ssdv2-relay)
    apps+=(streamfusion etherremix ssdv2proxy)
    ;;
  debrid)
    apps+=(decypharr prowlarr radarr sonarr)
    [ "$3" = 1 ] && apps+=(radarr4k sonarr4k)
    apps+=(decypharrgate "$2")
    ;;
  torrent)
    apps+=(qbittorrent prowlarr radarr sonarr)
    [ "$3" = 1 ] && apps+=(radarr4k sonarr4k)
    apps+=(bazarr seerr "$2")
    ;;
  *) return 1 ;;
  esac
  printf '%s\n' "${apps[@]}"
}

stack_folders() { # parcours 4k(0|1)
  [ "$1" = streaming ] && return 0
  printf '%s\n' Films Series
  [ "$2" = 1 ] && printf '%s\n' Films4K Series4K
  return 0
}

# Les applications qui ont leur propre connexion, ou que des lecteurs et des
# addons interrogent directement, ne passent pas par l'authentification Traefik.
stack_default_auth() {
  case "$1" in
  plex | jellyfin | emby | seerr | streamfusion | etherremix | ssdv2proxy) echo aucune ;;
  *) echo basique ;;
  esac
}

stack_app_installed() {
  [ "$(sqlite3 "${SETTINGS_SOURCE}/ssddb" "select count(*) from applications where name='$1'" 2>/dev/null)" = 1 ] &&
    ! grep -qx "$1" "${STACK_STATE}" 2>/dev/null
}

stack_pending() { # application présente dans la liste et pas encore installée
  printf '%s\n' "${APPS[@]}" | grep -qx "$1" && ! stack_app_installed "$1"
}

stack_secret() { # variable invite longueur_minimale
  local _value=""
  while true; do
    read -r -s -p "$(t "$2") " _value || return 1
    echo
    if [ "${#_value}" -ge "$3" ] && [[ "${_value}" != *'{{'* && "${_value}" != *'{%'* ]]; then
      break
    fi
    engine_error "$(t "Saisie trop courte ou contenant une séquence interdite.")"
  done
  printf -v "$1" '%s' "${_value}"
}

stack_yes() { # invite : vrai si la réponse commence par o ou y
  local reply=""
  ask reply "$1" || return 1
  [[ "${reply,,}" == o* || "${reply,,}" == y* ]]
}

stack_questions() {
  local choice
  echo
  say "Quel parcours voulez-vous installer ?"
  echo "  1) $(t "Streaming : Stream Fusion Reborn, Ether-Remix, Proxy Manager")"
  echo "  2) $(t "Téléchargement debrid : Decypharr, Prowlarr, Radarr, Sonarr")"
  echo "  3) $(t "Torrent classique : qBittorrent, Prowlarr, Radarr, Sonarr, Bazarr, Seerr")"
  echo "  Q) $(t "Quitter")"
  ask choice "Votre choix :" || return 1
  case "${choice}" in
  1) STACK=streaming ;;
  2) STACK=debrid ;;
  3) STACK=torrent ;;
  *) return 1 ;;
  esac

  SERVER="" FOURK=0 RELAY=0
  if [ "${STACK}" = streaming ]; then
    stack_yes "Installer aussi le relais AllDebrid (Worker Cloudflare déjà déployé) ? (o/N) :" && RELAY=1
    return 0
  fi
  while true; do
    ask choice "Serveur multimédia : 1. Plex  2. Jellyfin  3. Emby [2] :" || return 1
    case "${choice:-2}" in
    1) SERVER=plex ;;
    2) SERVER=jellyfin ;;
    3) SERVER=emby ;;
    *) continue ;;
    esac
    break
  done
  stack_yes "Ajouter des bibliothèques 4K ? (o/N) :" && FOURK=1
  return 0
}

# Réponses des applications, demandées avant toute installation.
stack_app_questions() {
  W_URL="" W_TOKEN="" TMDB="" ADMIN="" ER_USER="" ER_PASS="" PM_PASS=""
  if stack_pending ssdv2-relay; then
    while [[ ! "${W_URL}" =~ ^https://[A-Za-z0-9.-]+$ ]]; do
      ask W_URL "Adresse du Worker Cloudflare (https://…) :" || return 1
      W_URL="${W_URL%/}"
    done
    stack_secret W_TOKEN "Jeton du Worker :" 16 || return 1
  fi
  if stack_pending streamfusion; then
    stack_secret TMDB "Clé TMDB :" 16 || return 1
    ADMIN=$(tr -dc A-Za-z0-9 </dev/urandom | head -c 48)
  fi
  if stack_pending etherremix; then
    while [ -z "${ER_USER}" ]; do
      ask ER_USER "Identifiant du compte Ether-Remix :" || return 1
    done
    stack_secret ER_PASS "Mot de passe Ether-Remix (12 caractères minimum) :" 12 || return 1
  fi
  if stack_pending ssdv2proxy; then
    stack_secret PM_PASS "Mot de passe du Proxy Manager (12 caractères minimum) :" 12 || return 1
  fi
}

# Variables passées à Ansible, dans un fichier privé : rien en argument.
stack_write_answers() {
  (
    umask 077
    S_RELAY="${RELAY}" S_W_URL="${W_URL}" S_W_TOKEN="${W_TOKEN}" S_TMDB="${TMDB}" S_ADMIN="${ADMIN}" \
      S_ER_USER="${ER_USER}" S_ER_PASS="${ER_PASS}" S_RELAY_URL="${RELAY_INTERNAL_URL}" \
      python3 -c 'import json, os
e = os.environ
v = {"dns_verified": True}
if e["S_W_URL"]:
    v.update(ssdv2_relay_preset_url=e["S_W_URL"], ssdv2_relay_preset_token=e["S_W_TOKEN"])
if e["S_TMDB"]:
    v.update(streamfusion_reconfigure=False, streamfusion_tmdb_api_key=e["S_TMDB"],
             streamfusion_admin_secret_key=e["S_ADMIN"], streamfusion_proxy_url="",
             streamfusion_ad_base_url=e["S_RELAY_URL"] if e["S_RELAY"] == "1" else "https://api.alldebrid.com")
if e["S_ER_USER"]:
    v.update(etherremix_preset_username=e["S_ER_USER"], etherremix_preset_password=e["S_ER_PASS"])
print(json.dumps(v))' >"${STACK_ANSWERS}"
  )
  if [ -n "${PM_PASS}" ]; then
    mkdir -p "${SETTINGS_STORAGE}/conf"
    (umask 077; printf '%s\n' "${PM_PASS}" >"${SETTINGS_STORAGE}/conf/ssdv2proxy.auth")
  fi
}

stack_prepare_app() { # sous-domaine et authentification, pour ne rien redemander
  [ "$(get_from_account_yml "sub.$1.$1")" != notfound ] || manage_account_yml "sub.$1.$1" "$1" || return 1
  [ "$(get_from_account_yml "sub.$1.auth")" != notfound ] || manage_account_yml "sub.$1.auth" "$(stack_default_auth "$1")"
}

stack_container() { # nom du conteneur d'une application
  case $1 in
    streamfusion) echo stream-fusion ;;
    *) echo "$1" ;;
  esac
}

# Un déploiement réussi ne suffit pas : un conteneur arrêté ou qui redémarre en
# boucle est un échec.
stack_app_running() {
  local container before after
  container=$(stack_container "$1")
  before=$(docker inspect -f '{{.RestartCount}}' "${container}" 2>/dev/null)
  sleep "${STACK_SETTLE:-15}"
  after=$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' "${container}" 2>/dev/null)
  [ "${after}" = "running ${before}" ] && return 0
  echo "$(t "Le conteneur ne reste pas démarré :") ${container} (docker logs ${container})"
  docker logs --tail 15 "${container}" 2>&1
  return 1
}

run_stackapp() { # appelée par run_step
  stack_prepare_app "${STACK_APP}" || return 1
  launch_service "${STACK_APP}" || return 1
  stack_app_running "${STACK_APP}"
}

stack_install() {
  local app index=0
  for app in "${APPS[@]}"; do
    index=$((index + 1))
    if stack_app_installed "${app}"; then
      echo "[${index}/${#APPS[@]}] ${app} : $(t "déjà installée")"
      continue
    fi
    STACK_APP="${app}"
    echo "${app}" >"${STACK_STATE}"
    if ! run_step stackapp "[${index}/${#APPS[@]}] ${app}"; then
      echo
      engine_error "$(t "Échec à l'installation de") ${app}"
      engine_quiet && tail -n 20 "${ENGINE_LOG}"
      echo "$(t "Journal :") ${ENGINE_LOG}"
      say "Relancez le même parcours pour reprendre."
      return 1
    fi
    rm -f "${STACK_STATE}"
  done
}

stack_summary() {
  local app domain path
  domain=$(get_from_account_yml user.domain)
  echo
  say "Le parcours est installé."
  for app in "${APPS[@]}"; do
    case "${app}" in
    ssdv2-relay | decypharrgate) continue ;;
    esac
    path=""
    [ "${app}" = etherremix ] && path=/ether/
    echo "  ${app} : https://$(get_from_account_yml "sub.${app}.${app}").${domain}${path}"
  done
  echo
  say "Reste à relier les applications entre elles, en suivant le guide :"
  echo "  https://www.ssdv2.win/documentation/installation/configuration-des-applications/"
}

stacks_main() {
  local folder
  # shellcheck source=functions.sh
  source "${SETTINGS_SOURCE}/includes/functions.sh"
  # shellcheck source=variables.sh
  source "${SETTINGS_SOURCE}/includes/variables.sh"
  # shellcheck source=install_engine.sh
  source "${SETTINGS_SOURCE}/includes/install_engine.sh"
  ENGINE_LOG="${SETTINGS_SOURCE}/logs/parcours.log"
  mkdir -p "${SETTINGS_SOURCE}/logs" "${HOME}/.config/ssd"
  (umask 077; touch "${ENGINE_LOG}")

  stack_questions || return 0
  mapfile -t APPS < <(stack_apps "${STACK}" "${SERVER}" "${FOURK}" "${RELAY}")

  echo
  say "Récapitulatif"
  echo "  $(t "Applications") : ${APPS[*]}"
  [ "${STACK}" = streaming ] || echo "  $(t "Dossiers dans ~/Medias") : $(stack_folders "${STACK}" "${FOURK}" | paste -sd ' ' -)"
  stack_yes "Lancer l'installation ? (o/N) :" || return 0

  stack_app_questions || return 1
  trap 'rm -f "${STACK_ANSWERS}"' EXIT
  stack_write_answers || return 1
  export ANSIBLE_EXTRA_VARS_FILE="${STACK_ANSWERS}"

  while read -r folder; do
    [ -n "${folder}" ] && mkdir -p "${HOME}/Medias/${folder}"
  done < <(stack_folders "${STACK}" "${FOURK}")

  # Plex demande une connexion au compte : à faire avant les étapes silencieuses.
  if stack_pending plex; then
    plex_ensure_token || return 1
    export PLEX_TOKEN_CHECKED=1
  fi

  stack_install || return 1
  stack_summary
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  stacks_main "$@"
  exit $?
fi
