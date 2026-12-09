#!/bin/bash
##########

function logo() {

  # ----- LOGO COLORS (inchangées) -----
  RED=$'\033[38;5;196m'
  PURPLE=$'\033[38;5;201m'
  YELLOW=$'\033[38;5;220m'

  # ----- PREMIUM PALETTE -----
  FIRE1=$'\033[38;5;196m'
  FIRE2=$'\033[38;5;202m'
  FIRE3=$'\033[38;5;220m'

  BLUE=$'\033[38;5;39m'      # bleu élégant
  GREY=$'\033[38;5;244m'     # gris discret
  RESET=$'\033[0m'

  PROJECT="${FIRE1}S${FIRE2}S${FIRE3}D${RESET} ${GREY}v2.2${RESET}"

  KERNEL="$(uname -sr)"
  OS="$(lsb_release -sd 2>/dev/null)"
  UPTIME="$(uptime -p | sed 's/up //')"

  printf "\n"

  LEFTW=34
  print_line() {
      printf " %-${LEFTW}s   %s\n" "$1" "$2"
  }

  # ----- LOGO (STRICTEMENT INTACT) -----
  L1="  ${RED}███████╗ ${PURPLE}███████╗ ${YELLOW}██████╗${RESET}"
  L2="  ${RED}██╔════╝ ${PURPLE}██╔════╝ ${YELLOW}██╔══██╗${RESET}"
  L3="  ${RED}███████╗ ${PURPLE}███████╗ ${YELLOW}██║  ██║${RESET}"
  L4="  ${RED}╚════██║ ${PURPLE}╚════██║ ${YELLOW}██║  ██║${RESET}"
  L5="  ${RED}███████║ ${PURPLE}███████║ ${YELLOW}██████╔╝${RESET}"
  L6="  ${RED}╚══════╝ ${PURPLE}╚══════╝ ${YELLOW}╚═════╝${RESET}"

  # ----- BLOC DROITE PREMIUM -----

  R2="$PROJECT"
  R3="${BLUE}Kernel${RESET}  ${GREY}${KERNEL}${RESET}"
  R4="${BLUE}OS${RESET}      ${GREY}${OS}${RESET}"
  R5="${BLUE}Uptime${RESET}  ${GREY}${UPTIME}${RESET}"

  print_line "$L1" "$R1"
  print_line "$L2" "$R2"
  print_line "$L3" "$R3"
  print_line "$L4" "$R4"
  print_line "$L5" "$R5"
  print_line "$L6" "$R6"

  printf "\n"
}


function cloudflare() {
  #####################################
  # Récupère les infos de cloudflare
  # Pour utilisation ultérieure
  ######################################
  echo -e "${BLUE}###" $(gettext "Gestion des DNS") "###${NC}"
  echo ""
  echo -e "${CCYAN}------------------------------------------------------------------${CEND}"
  echo -e "${CCYAN}"   $(gettext "CloudFlare protège et accélère les sites internet.")      "${CEND}"
  echo -e "${CCYAN}"   $(gettext "CloudFlare optimise automatiquement la déliverabilité")   "${CEND}"
  echo -e "${CCYAN}"   $(gettext "de vos pages web afin de diminuer le temps de chargement")"${CEND}"
  echo -e "${CCYAN}"   $(gettext "et d’améliorer les performances. CloudFlare bloque aussi")"${CEND}"
  echo -e "${CCYAN}"   $(gettext "les menaces et empêche certains robots illégitimes de")   "${CEND}"
  echo -e "${CCYAN}"   $(gettext "consommer votre bande passante et les ressources serveur.")"${CEND}"
  echo -e "${CCYAN}------------------------------------------------------------------${CEND}"
  echo ""
  echo >&2 -n -e "${BWHITE}"$(gettext "Souhaitez vous utiliser les DNS Cloudflare ? (y/n)") "${CEND}"
  read OUI

  if [[ "$OUI" == "y" ]] || [[ "$OUI" == "Y" ]]; then

    if [ -z "$cloud_email" ] || [ -z "$cloud_api" ]; then
      cloud_email=$1
      cloud_api=$2
    fi

    while [ -z "$cloud_email" ]; do
      echo >&2 -n -e "${BWHITE}"$(gettext "Votre Email Cloudflare:") "${CEND}"
      read cloud_email
      manage_account_yml cloudflare.login "$cloud_email"
      update_seedbox_param "cf_login" $cloud_email
    done

    while [ -z "$cloud_api" ]; do
      echo >&2 -n -e "${BWHITE}"$(gettext "Votre API Cloudflare:") "${CEND}"
      read cloud_api
      manage_account_yml cloudflare.api "$cloud_api"
    done
  fi
  echo ""
}

# Vrai si la clé de account.yml porte une valeur.
function account_has() {
  local value
  value=$(get_from_account_yml "$1")
  [[ "${value}" != notfound && "${value}" != None && -n "${value// /}" ]]
}

# Serveur resté sur l'ancien service « oauth » (traefik-forward-auth) : mêmes
# conditions que son déploiement par Traefik.
function legacy_oauth_in_use() {
  case "$(get_from_account_yml oauth_type)" in
    notfound|oauth) ;;
    *) return 1 ;;
  esac
  account_has oauth.client && account_has oauth.secret && account_has oauth.account
}

function oauth2_proxy_emails_write() {
  sudo mkdir -p /etc/oauth2_proxy &&
    printf '%s\n' "$1" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' |
      sudo tee /etc/oauth2_proxy/emails.txt >/dev/null &&
    sudo chmod 644 /etc/oauth2_proxy/emails.txt
}

# $1 : client, $2 : secret, $3 : comptes autorisés (séparés par des virgules).
function oauth2_proxy_account() {
  [ -z "$1" ] || manage_account_yml oauth2proxy.client "$1" || return 1
  [ -z "$2" ] || manage_account_yml oauth2proxy.secret "$2" || return 1
  if [ -n "$3" ]; then
    manage_account_yml oauth2proxy.account "$3" && oauth2_proxy_emails_write "$3" || return 1
  fi
  account_has oauth2proxy.openssl || manage_account_yml oauth2proxy.openssl "$(openssl rand -hex 16)" || return 1
  account_has oauth2proxy.client && account_has oauth2proxy.secret && account_has oauth2proxy.account || return 0
  case "$(get_from_account_yml oauth_type)" in
    notfound|None|oauth|oauth2-proxy)
      manage_account_yml oauth_type oauth2-proxy && manage_account_yml oauth_enabled true
      ;;
  esac
}

# Identifiants Google fournis par l'installation non interactive. Un serveur resté
# sur « oauth » n'est pas basculé à son insu ; les autres reçoivent OAuth2 Proxy.
function configure_google_account() {
  [ -z "$1" ] && return 0
  if legacy_oauth_in_use; then
    manage_account_yml oauth.client "$1" || return 1
    [ -z "$2" ] || manage_account_yml oauth.secret "$2" || return 1
    [ -z "$3" ] || manage_account_yml oauth.account "$3" || return 1
    account_has oauth.openssl || manage_account_yml oauth.openssl "$(openssl rand -hex 16)"
    return
  fi
  oauth2_proxy_account "$1" "$2" "$3"
}

function oauth2_allowed_accounts_update() {
  if legacy_oauth_in_use; then
    manage_account_yml oauth.account "$1" &&
      ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/oauth.yml"
  else
    # oauth2-proxy relit le fichier sans redémarrage.
    [ -n "$1" ] && oauth2_proxy_account "" "" "$1"
  fi
}

function oauth2_proxy_redirect_uri() {
  echo "https://oauth2-proxy.$(get_from_account_yml user.domain)/oauth2/callback"
}

# Affiché sur le menu principal tant que le serveur utilise « oauth ».
function legacy_oauth_warning() {
  legacy_oauth_in_use || return 0
  echo -e "${CRED}$(gettext "L'ancienne connexion Google (« oauth ») n'est plus maintenue.")${CEND}"
  echo -e "${CCYAN}$(gettext "Ajoutez cette adresse de redirection dans la console Google :") $(oauth2_proxy_redirect_uri)${CEND}"
  echo -e "${CCYAN}$(gettext "Puis : Sécurisation système > Sécuriser Traefik avec Google OAuth2 > Passer à OAuth2 Proxy")${CEND}"
  echo ""
}

# Bitwarden (image abandonnée, inscriptions ouvertes par défaut) a été retiré du
# catalogue ; une installation existante continue de tourner telle quelle.
function bitwarden_warning() {
  [ -n "$(docker ps -aq --filter 'name=^bitwarden$' 2>/dev/null)" ] || return 0
  echo -e "${CRED}$(gettext "Bitwarden n'est plus maintenu : son image est abandonnée et les inscriptions y sont ouvertes à tous.")${CEND}"
  echo -e "${CCYAN}$(gettext "Installez Vaultwarden (même format de données), puis supprimez Bitwarden depuis le menu Suppression.")${CEND}"
  echo ""
}

# 0 : adresse déclarée chez Google ; 1 : refusée ; autre : vérification impossible.
function google_redirect_check() {
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/google_redirect_check.py" "$1" "$2"
}

# Après les réinstallations demandées par la bascule, plus rien n'utilise « oauth ».
function legacy_oauth_cleanup() {
  [ -n "$(docker ps -aq --filter 'name=^oauth$')" ] || return 0
  docker ps -aq | xargs -r docker inspect --format '{{ if ne .Name "/oauth" }}{{ range .Config.Labels }}{{ println . }}{{ end }}{{ end }}' 2>/dev/null |
    grep -q 'chain-oauth@file' && return 0
  docker rm -f oauth >/dev/null 2>&1 && echo "$(gettext "Ancien service « oauth » retiré : plus aucune application n'en dépend.")"
}

function switch_oauth_to_proxy() {
  if ! legacy_oauth_in_use; then
    if [ "$(get_from_account_yml oauth_type)" = oauth2-proxy ]; then
      migrate_oauth_apps_to_proxy || return 1
    fi
    legacy_oauth_cleanup
    echo "$(gettext "Rien à basculer : l'ancienne connexion Google (« oauth ») n'est pas utilisée.")"
    return 0
  fi
  local client uri answer rc=0 traefik_auth
  client=$(get_from_account_yml oauth.client)
  uri=$(oauth2_proxy_redirect_uri)
  echo "$(gettext "Adresse de redirection à déclarer dans la console Google :") ${uri}"
  google_redirect_check "${client}" "${uri}" || rc=$?
  case ${rc} in
    0) echo "$(gettext "Google reconnaît cette adresse.")" ;;
    1)
      echo "$(gettext "Google refuse cette adresse : ajoutez-la puis recommencez (la prise en compte peut demander quelques minutes). Rien n'a été modifié.")" >&2
      return 1
      ;;
    *) echo "$(gettext "Impossible de vérifier l'adresse auprès de Google : contrôlez-la avant de continuer.")" ;;
  esac
  read -r -p "$(gettext "Passer à OAuth2 Proxy maintenant ? (y/N) ")" answer
  case "${answer,,}" in
    y|yes|o|oui) ;;
    *) echo "$(gettext "Annulé.")"; return 0 ;;
  esac

  traefik_auth=$(get_from_account_yml sub.traefik.auth)
  oauth2_proxy_account "${client}" "$(get_from_account_yml oauth.secret)" "$(get_from_account_yml oauth.account)" || return 1
  [ "${traefik_auth}" != oauth ] || manage_account_yml sub.traefik.auth oauth2-proxy
  if ! deploy_traefik; then
    manage_account_yml oauth2proxy " "
    manage_account_yml oauth_type " "
    [ "${traefik_auth}" != oauth ] || manage_account_yml sub.traefik.auth oauth
    deploy_traefik
    echo "$(gettext "Échec du déploiement : retour à l'ancienne connexion Google.")" >&2
    return 1
  fi
  # L'ancien service reste en place tant qu'une application dépend encore de lui.
  migrate_oauth_apps_to_proxy || return 1
  docker rm -f oauth >/dev/null 2>&1
  echo "$(gettext "OAuth2 Proxy installé et configuré")"
}

function debug() {
  echo "### DEBUG ${1}"
  pause
}

function update_logrotate() {
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/playbooks/logrotate.yml
}

function autoscan() {
  #configuration plex_autoscan avec ansible
  echo -e "${BLUE}### AUTOSCAN ###${NC}"
  echo -e " ${BWHITE}"* $(gettext "Installation") autoscan"${NC}"
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/roles/autoscan/tasks/main.yml
  checking_errors $?
}

function create_dir() {
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/create_directory.yml" \
    --extra-vars '{"DIRECTORY":"'${1}'"}'
}

function create_file() {
  TMPMYUID=$(whoami)
  MYGID=$(id -g)
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/create_file.yml" \
    --extra-vars '{"FILE":"'${1}'","UID":"'${TMPMYUID}'","GID":"'${MYGID}'"}'
}

function checking_errors() {
  if [[ "$1" == "0" ]]; then
    echo -e "	${GREEN}--> Operation success !${NC}"
    CURRENT_ERROR=0
  else
    echo -e "	${RED}--> Operation failed !${NC}"
    CURRENT_ERROR=1
  fi
}

function install_ufw() {
  #clear
  echo -e "${CCYAN}---------------------------------------------------------------${CEND}"
  echo -e "${CCYAN}" $(gettext "UFW sera installé avec les valeurs par défaut uniquement") "${CEND}"
  echo -e "${CCYAN}" $(gettext "et permettra les accès suivants :") "${CEND}"
  echo -e "${CCYAN} ssh, http, https, plex ${CEND}"
  echo -e "${CCYAN}" $(gettext "Vous pourrez le modifier en éditant le fichier")" ${SETTINGS_STORAGE}/conf/ufw.yml ""${CEND}"
  echo -e "${CCYAN}" $(gettext "pour ajouter des ports/ip supplémentaires") "${CEND}"
  echo -e "${CCYAN}" $(gettext "avant de relancer ce script") "${CEND}"
  echo -e "${CCYAN}---------------------------------------------------------------${CEND}"
  echo -e "\n $(gettext "Appuyer sur") ${GREEN}[$(gettext "ENTREE")]${CEND} $(gettext "pour continuer")"
  read -r
  echo -e "${BLUE}### UFW ###${NC}"
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/roles/ufw/tasks/main.yml"
  # Les règles sont appliquées par le dépôt (ordre sûr : SSH autorisé avant
  # l'activation) ; ${SETTINGS_STORAGE}/conf/ufw.yml ne fournit que les ports
  # et adresses (opened_ports, allow_ips).
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/roles/ufw/tasks/apply.yml"
  checking_errors $?
  echo -e "${CCYAN}"$(gettext "Garde cette session ouverte et vérifie qu'une nouvelle connexion SSH aboutit dans un second terminal.")"${CEND}"
  echo ""
}

# Déploiement de Traefik sans question : sous-domaine et authentification sont
# déjà dans account.yml.
function deploy_traefik() {
  local extra_vars_args=()
  if [[ -n "${ANSIBLE_EXTRA_VARS_FILE:-}" && -f "${ANSIBLE_EXTRA_VARS_FILE}" ]]; then
    extra_vars_args+=(--extra-vars "@${ANSIBLE_EXTRA_VARS_FILE}")
  fi
  create_dir "${SETTINGS_STORAGE}/docker/traefik/acme/"
  ansible-playbook "${SETTINGS_SOURCE}/includes/dockerapps/templates/ansible/ansible.yml" || return 1
  ansible-playbook "${SETTINGS_SOURCE}/includes/dockerapps/vars/traefik.yml" "${extra_vars_args[@]}"
}

function install_traefik() {
  create_dir "${SETTINGS_STORAGE}/docker/traefik/acme/"
  echo -e "${BLUE}### TRAEFIK ###${NC}"

  ansible-playbook "${SETTINGS_SOURCE}/includes/dockerapps/templates/ansible/ansible.yml"
  DOMAIN=$(cat "${TMPDOMAIN}")

  # choix sous domaine traefik
  echo ""
  echo -e "${BWHITE}"$(gettext "Adresse par défault:") "https://traefik.${DOMAIN} ${CEND}"
  echo ""
  echo >&2 -n -e "${BWHITE}"$(gettext "Souhaitez vous personnaliser le sous domaine ? (y/n)") "${CEND}"
  read OUI

  if [[ "$OUI" == "y" ]] || [[ "$OUI" == "Y" ]]; then

    echo >&2 -n -e "${BWHITE}"$(gettext "Sous Domaine:") "${CEND}"
    read_subdomain traefik
    manage_account_yml sub.traefik.traefik "$SUBDOMAIN"
  else
    manage_account_yml sub.traefik.traefik traefik
  fi

  # choix authentification traefik
  local hint=""
  legacy_oauth_in_use && hint="2 => oauth | "
  echo ""
  echo >&2 -n -e "${BWHITE}"$(gettext "Choix de Authentification pour traefik") "[ Enter ] 1 => basique | ${hint}3 => authelia | 5 => oauth2-proxy :${CEND}"
  read AUTH
  if [ "${AUTH}" = 4 ] || ! TYPE_AUTH=$(auth_type_from_choice "${AUTH}"); then
    TYPE_AUTH=basique
    echo -e "${BWHITE}"$(gettext "Pas de choix sélectionné, on passe sur une auth basique")"${CEND}"
  fi
  manage_account_yml sub.traefik.auth ${TYPE_AUTH}

  echo ""
  echo -e " ${BWHITE}"* $(gettext "Installation") Traefik"${NC}"
  deploy_traefik
  checking_errors $?
  if [[ ${CURRENT_ERROR} -eq 1 ]]; then
    echo -e "${CCYAN}"$(gettext "Cette étape peut ne pas aboutir lors d'une première installation")"${CEND}"
    echo -e "${CCYAN}"$(gettext "Suite à l'installation de docker, il faut se déloguer/reloguer pour que cela fonctionne")"${CEND}"
    echo -e "${CCYAN}"$(gettext "Cette erreur est bloquante, impossible de continuer")"${CEND}"
    exit 1
  fi

  echo ""
}

function install_docker() {
  echo -e "${BLUE}### DOCKER ###${NC}"
  echo -e " ${BWHITE}"* $(gettext "Installation") Docker"${NC}"
  file="/usr/bin/docker"
  if [ ! -e "$file" ]; then
    ansible-playbook ${SETTINGS_SOURCE}/includes/config/roles/docker/tasks/main.yml
  else
    echo -e " ${YELLOW}"* $(gettext "docker est déjà installé !")"${NC}"
  fi
  echo ""
}

function subdomain() {

  echo ""
  echo >&2 -n -e "${BWHITE}-->" $(gettext "Personnaliser les sous domaines: (y/n) ?") "${CEND}"
  read OUI

  echo ""
  if [[ "$OUI" == "y" ]] || [[ "$OUI" == "Y" ]]; then
    echo -e " ${CRED}-->"$(gettext "NE PAS SAISIR LE NOM DE DOMAINE - LES POINTS NE SONT PAS ACCEPTES")"${NC}"
    echo ""
    for line in $(cat $SERVICESPERUSER); do

      echo >&2 -n -e "${BWHITE}"$(gettext "Sous domaine pour") ${line} "${CEND}"
      read_subdomain "${line}"
      manage_account_yml sub.${line}.${line} $SUBDOMAIN
    done
  else
    for line in $(cat $SERVICESPERUSER); do
      SUBDOMAIN=${line}
      manage_account_yml sub.${line}.${line} $SUBDOMAIN
    done
  fi
}

function subdomain_unitaire() {
  line=$1
  echo ""
  [ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || printf 'SSDV2_PROMPT %s\n' '{"id": "app.subdomain_custom", "label": "Personnaliser le sous-domaine ?", "kind": "confirm", "secret": false}' >&2
  echo >&2 -n -e "${BWHITE}-->" $(gettext "Personnaliser le sous domaine pour") "${line} : (y/n) ?" "${CEND}"
  read OUI

  echo ""
  if [[ "$OUI" == "y" ]] || [[ "$OUI" == "Y" ]]; then
    echo -e " ${CRED}-->"$(gettext "NE PAS SAISIR LE NOM DE DOMAINE - LES POINTS NE SONT PAS ACCEPTES")"${NC}"
    echo ""
    local marker=""
    [ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || marker='SSDV2_PROMPT {"id": "app.subdomain", "label": "Sous-domaine", "kind": "text", "secret": false}'
    [ -z "${marker}" ] || printf '%s\n' "${marker}" >&2
    echo >&2 -n -e "${BWHITE}-->" $(gettext "Sous domaine pour") "${line} : " "${CEND}"
    read_subdomain "${line}" "${marker}"
  else
    SUBDOMAIN=${line}
  fi
  manage_account_yml sub.${line}.${line} $SUBDOMAIN
}

function auth() {
  local line
  echo ""
  for line in $(cat $SERVICESPERUSER); do
    auth_unitaire "${line}"
  done
}

# « oauth » (réponse 2) n'est proposé qu'aux serveurs qui l'utilisent déjà.
function auth_type_from_choice() {
  case $1 in
    1) echo basique ;;
    2) if legacy_oauth_in_use; then echo oauth; else echo oauth2-proxy; fi ;;
    3) echo authelia ;;
    4) echo aucune ;;
    5) echo oauth2-proxy ;;
    *) return 1 ;;
  esac
}

function auth_unitaire() {
  local line=$1 option="" hint="" AUTH TYPE_AUTH
  echo ""
  if legacy_oauth_in_use; then
    option='{"value": "2", "label": "oauth"}, '
    hint='2 => oauth | '
  fi

  [ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || printf 'SSDV2_PROMPT {"id": "app.auth", "label": "Authentification", "kind": "choice", "secret": false, "options": [{"value": "1", "label": "basique"}, %s{"value": "3", "label": "authelia"}, {"value": "4", "label": "aucune"}, {"value": "5", "label": "oauth2-proxy"}]}\n' "${option}" >&2
  read -rp $'\e\033[1;37m --> Authentification '"${line}"' [ Enter ] 1 => basique (défaut) | '"${hint}"'3 => authelia | 4 => aucune | 5 => oauth2-proxy: ' AUTH

  if ! TYPE_AUTH=$(auth_type_from_choice "${AUTH}"); then
    TYPE_AUTH=basique
    echo -e "${BWHITE}"$(gettext "Pas de choix sélectionné, on passe sur une auth basique")"${CEND}"
  fi

  manage_account_yml sub.${line}.auth ${TYPE_AUTH}
}

function choose_services() {
  echo -e "${BLUE}### SERVICES ###${NC}"
  echo -e " ${BWHITE}-->" $(gettext "Services en cours d'installation") ":${NC}"
  rm -Rf "${SERVICESPERUSER}" >/dev/null 2>&1
  touch $SERVICESPERUSER
  jq -r '.selected_lines[] | split(" - ")[0] | gsub("\""; "")' output.json > $SERVICESPERUSER
  echo -e "${GREEN}$(cat $SERVICESPERUSER)${NC}"
}

function install_services() {
  if [ -f "$SERVICESPERUSER" ]; then

    if [[ ! -d "${SETTINGS_STORAGE}/vars" ]]; then
      mkdir -p "${SETTINGS_STORAGE}/vars" >/dev/null 2>&1
    fi

    for line in $(cat $SERVICESPERUSER); do
      launch_service "${line}"
    done
  fi
  rm $SERVICESPERUSER
}

launch_service () {
    line=$1
    log_write "Installation de ${line}" > /dev/null 2>&1
    error=0
    rc=0

    force_subdomain_auth=false

    case "${line}" in
        plausible|prestashop|seafile)
            force_subdomain_auth=true
            ;;
        *)
            force_subdomain_auth=false
            ;;
    esac

    # Fichier effectivement utilisé par l'installation : version personnalisée
    # dans le stockage utilisateur, sinon version source.
    effective_path=""
    if [[ -f "${SETTINGS_STORAGE}/vars/${line}.yml" ]]; then
        effective_path="${SETTINGS_STORAGE}/vars/${line}.yml"
    elif [[ -f "${SETTINGS_SOURCE}/includes/dockerapps/vars/${line}.yml" ]]; then
        effective_path="${SETTINGS_SOURCE}/includes/dockerapps/vars/${line}.yml"
    fi

    if [ -n "${effective_path}" ]; then
        if ! grep -q "traefik_labels_enabled: false" "$effective_path" 2>/dev/null \
           || grep -q "labels:" "$effective_path" 2>/dev/null \
           || [ "$force_subdomain_auth" = true ]; then

            tempsubdomain=$(get_from_account_yml sub.${line}.${line})
            if [ "${tempsubdomain}" = notfound ]; then
                subdomain_unitaire ${line}
            fi

            tempauth=$(get_from_account_yml sub.${line}.auth)
            # Le middleware forcé prend le pas sur le choix stocké dans Traefik.
            # Ne pas demander un choix qui serait ignoré et garder le compte cohérent.
            if grep -Eq "^traefik_middleware_override:[[:space:]]*['\"]?chain-no-auth@file['\"]?[[:space:]]*(#.*)?$" "$effective_path"; then
                if [ "${tempauth}" != aucune ]; then
                    manage_account_yml "sub.${line}.auth" aucune
                fi
            elif [ "${tempauth}" = notfound ]; then
                auth_unitaire ${line}
            fi
        fi
    fi

    extra_vars_args=()
    if [[ -n "${ANSIBLE_EXTRA_VARS_FILE:-}" && -f "${ANSIBLE_EXTRA_VARS_FILE}" ]]; then
        extra_vars_args+=(--extra-vars "@${ANSIBLE_EXTRA_VARS_FILE}")
    fi

    if [[ "${line}" == "plex" ]]; then
        echo ""
        echo -e "${BLUE}### CONFIG POST COMPOSE PLEX ###${NC}"
        echo -e " ${BWHITE}* Processing plex config file...${NC}"
        echo ""
        echo -e " ${GREEN}"$(gettext "ATTENTION IMPORTANT - NE PAS FAIRE D'ERREUR - SINON DESINSTALLER ET REINSTALLER")"${NC}"

        rc=0
        if [ "${PLEX_TOKEN_CHECKED:-0}" != "1" ]; then
            plex_ensure_token || rc=$?
        fi
        if [ ${rc} -ne 0 ]; then
            error=1
        fi

        if [ ${error} -eq 0 ]; then
            plex_vars="${SETTINGS_SOURCE}/includes/dockerapps/vars/plex.yml"
            if [[ -f "${SETTINGS_STORAGE}/vars/plex.yml" ]]; then
                plex_vars="${SETTINGS_STORAGE}/vars/plex.yml"
            fi
            ansible-playbook "${plex_vars}" "${extra_vars_args[@]}"
            rc=$?
            if [ ${rc} -ne 0 ]; then
                error=1
            fi
        fi
    else
        if [[ -f "${SETTINGS_STORAGE}/vars/${line}.yml" ]]; then
            ansible-playbook \
                "${SETTINGS_SOURCE}/includes/dockerapps/vars/generique.yml" \
                --extra-vars "@${SETTINGS_STORAGE}/vars/${line}.yml" \
                "${extra_vars_args[@]}"
            rc=$?
            if [ ${rc} -ne 0 ]; then
                error=1
            fi
        else
            if [[ -f "${SETTINGS_SOURCE}/includes/dockerapps/vars/${line}.yml" ]]; then
                echo
                ansible-playbook \
                    "${SETTINGS_SOURCE}/includes/dockerapps/vars/generique.yml" \
                    --extra-vars "@${SETTINGS_SOURCE}/includes/dockerapps/vars/${line}.yml" \
                    "${extra_vars_args[@]}"
                rc=$?
                if [ ${rc} -ne 0 ]; then
                    error=1
                fi
            else
                log_write "Aucun fichier de configuration trouvé dans les sources, abandon"
                error=1
                rc=1
            fi
        fi
    fi

    return ${rc}
}

# Convertit une liste de valeurs en tableau JSON compact (une par ligne,
# dédupliquées). Utilisé pour transmettre les sous-domaines DNS à Ansible.
function json_array_from_lines() {
  if [ "$#" -eq 0 ]; then
    echo "[]"
  else
    printf '%s\n' "$@" | sed '/^[[:space:]]*$/d' | sort -u | jq -R . | jq -s -c .
  fi
}

# Liste les conteneurs rattachés à une application : label ssdv2.app (nouvelles
# installations), registre enregistré à l'installation, puis conventions de
# nommage SSDV2. Ne supprime rien, retourne une liste triée unique.
# ---------------------------------------------------------------------------
# Propriété des ressources avant suppression
#
# Une ressource n'est supprimée que si son appartenance exclusive à
# l'application est établie. Les statuts de la base ne sont pas utilisés : une
# application arrêtée, en échec ou en cours de réinstallation conserve le même
# statut, et une installation ancienne peut ne plus y figurer.
#
# Preuves acceptées pour un conteneur :
#   1. convention SSDV2 (`<app>`, `db-<app>`, `redis-<app>`, `memcached-<app>`) ;
#   2. nom déclaré par les hooks de l'application ;
#   3. nom présent dans son registre `conf/<app>.containers`.
# Dans les cas 2 et 3, aucune autre application ne doit déclarer ce nom ni
# l'inscrire dans son registre : sinon la ressource est partagée ou inconnue.
# ---------------------------------------------------------------------------

# Fichiers de configuration d'une application (source + surcharges utilisateur).
function app_config_files() {
  local app="$1" file
  for file in \
    "${SETTINGS_SOURCE}/includes/dockerapps/vars/${app}.yml" \
    "${SETTINGS_SOURCE}/includes/dockerapps/pretasks/${app}.yml" \
    "${SETTINGS_SOURCE}/includes/dockerapps/posttasks/${app}.yml" \
    "${SETTINGS_STORAGE}/vars/${app}.yml" \
    "${SETTINGS_STORAGE}/conf/${app}.yml"; do
    [ -f "$file" ] && printf '%s\n' "$file"
  done
}

# Tous les fichiers déclarant des ressources (hooks partagés inclus).
function all_config_files() {
  find "${SETTINGS_SOURCE}/includes/dockerapps/vars" \
       "${SETTINGS_SOURCE}/includes/dockerapps/pretasks" \
       "${SETTINGS_SOURCE}/includes/dockerapps/posttasks" \
       "${SETTINGS_SOURCE}/includes/dockerapps/templates" \
       "${SETTINGS_STORAGE}/vars" "${SETTINGS_STORAGE}/conf" \
       -type f -name '*.yml' 2>/dev/null
}

function name_is_convention() {
  local app="$1" name="$2"
  case "$name" in
    "$app"|"db-$app"|"redis-$app"|"memcached-$app") return 0 ;;
  esac
  return 1
}

# Vrai si le conteneur est déclaré dans les fichiers fournis sur stdin.
function files_declare_container() {
  local name="$1"
  xargs -r grep -lE "^[[:space:]]*(-[[:space:]]+)?name:[[:space:]]*['\"]?${name}['\"]?[[:space:]]*$|docker[[:space:]]+run[^#]*--name[= ]${name}([[:space:]]|$)" 2>/dev/null \
    | head -n1 | grep -q .
}

function app_declares_container() {
  local app="$1" name="$2"
  [ -n "$(app_config_files "$app")" ] || return 1
  app_config_files "$app" | files_declare_container "$name"
}

function others_declare_container() {
  local app="$1" name="$2" other file
  # 1. Fichiers propres à une application installée.
  while IFS= read -r other; do
    [ -n "$other" ] || continue
    [ "$other" = "$app" ] && continue
    if app_config_files "$other" | files_declare_container "$name"; then
      return 0
    fi
  done < <(installed_app_names)
  # 2. Fichiers partagés qui déclarent le nom, mais seulement s'ils sont
  #    réellement utilisés : un fichier mort ne doit pas bloquer une suppression.
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    printf '%s\n' "$file" | files_declare_container "$name" || continue
    file_referenced_by_installed_app "$file" && return 0
  done < <(all_config_files | grep -vxF -e "${SETTINGS_SOURCE}/includes/dockerapps/vars/${app}.yml" \
                                        -e "${SETTINGS_SOURCE}/includes/dockerapps/pretasks/${app}.yml" \
                                        -e "${SETTINGS_SOURCE}/includes/dockerapps/posttasks/${app}.yml" \
                                        -e "${SETTINGS_STORAGE}/vars/${app}.yml" \
                                        -e "${SETTINGS_STORAGE}/conf/${app}.yml" \
                                        | grep -v "^${SETTINGS_SOURCE}/includes/dockerapps/templates/${app}/")
  return 1
}

# Registre propre mis en cache : suppression_appli le supprime avant d'exécuter
# les branches legacy, qui doivent encore pouvoir s'appuyer sur cette preuve.
OWN_CONTAINERS_CACHE=""

function in_own_registry() {
  local app="$1" name="$2"
  local registry="${SETTINGS_STORAGE}/conf/${app}.containers"
  if [ -n "$OWN_CONTAINERS_CACHE" ]; then
    printf '%s\n' "$OWN_CONTAINERS_CACHE" | grep -qxF "$name"
    return
  fi
  [ -f "$registry" ] && grep -qxF "$name" "$registry"
}

# Applications installées : base + registres présents.
function installed_app_names() {
  {
    sqlite3 "${SETTINGS_SOURCE}/ssddb" "select name from applications;" 2>/dev/null || true
    local registry
    for registry in "${SETTINGS_STORAGE}"/conf/*.containers; do
      [ -f "$registry" ] && basename "$registry" .containers
    done
  } | sed '/^[[:space:]]*$/d' | sort -u
}

# Vrai si un fichier partagé est référencé par une application installée.
function file_referenced_by_installed_app() {
  local file="$1" app base rel
  base=$(basename "$file")
  rel=${file#"${SETTINGS_SOURCE}/"}
  while IFS= read -r app; do
    [ -n "$app" ] || continue
    app_config_files "$app" \
      | xargs -r grep -qF -e "$rel" -e "$base" 2>/dev/null && return 0
  done < <(installed_app_names)
  return 1
}

function in_other_registry() {
  local app="$1" name="$2" registry
  for registry in "${SETTINGS_STORAGE}"/conf/*.containers; do
    [ -f "$registry" ] || continue
    [ "$(basename "$registry" .containers)" = "$app" ] && continue
    grep -qxF "$name" "$registry" && return 0
  done
  return 1
}

# Propriété exclusive d'un conteneur pour cette application.
function container_owned_by_app() {
  local app="$1" name="$2" evidence=1
  # La convention de nommage est un indice, pas une preuve : un conteneur
  # `<app>` ou `db-<app>` peut être partagé. Elle ne dispense pas de vérifier
  # les registres et déclarations des autres applications.
  if name_is_convention "$app" "$name"; then evidence=0; fi
  if in_own_registry "$app" "$name"; then evidence=0; fi
  if app_declares_container "$app" "$name"; then evidence=0; fi
  [ "$evidence" -eq 0 ] || return 1
  # Preuve contraire : ressource revendiquée ailleurs.
  if in_other_registry "$app" "$name"; then return 1; fi
  if others_declare_container "$app" "$name"; then return 1; fi
  return 0
}

# Message non sensible expliquant une conservation.
function keep_resource_message() {
  local app="$1" kind="$2" name="$3" reason="$4"
  # stderr : ce message ne doit jamais entrer dans une liste de conteneurs à
  # supprimer (le nom conservé y serait interprété comme une cible).
  printf 'Ressource conservée (%s) : %s %s — %s\n' "$app" "$kind" "$name" "$reason" >&2
  log_write "Ressource conservée (${app}) : ${kind} ${name} — ${reason}" >/dev/null 2>&1
}

# Filtre sur stdin : ne garde que les conteneurs possédés par l'application.
function filter_owned_containers() {
  local app="$1" name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if container_owned_by_app "$app" "$name"; then
      printf '%s\n' "$name"
    else
      keep_resource_message "$app" conteneur "$name" "propriété non établie, ressource partagée ou héritée"
    fi
  done
}

# Supprime les conteneurs possédés par l'application, conserve les autres.
function remove_app_containers() {
  local app="$1"
  shift
  local name kept=""
  for name in "$@"; do
    if container_owned_by_app "$app" "$name"; then
      kept="${kept} ${name}"
    else
      keep_resource_message "$app" conteneur "$name" "propriété non établie, ressource partagée ou héritée"
    fi
  done
  [ -n "${kept// /}" ] || return 0
  # shellcheck disable=SC2086
  docker rm -f ${kept} >/dev/null 2>&1
}

# Supprime un réseau applicatif uniquement s'il est vide. Les réseaux ne sont
# pas suivis par le registre : on vérifie les extrémités avant toute suppression.
function cleanup_app_network() {
  local network="$1" endpoints
  [ -n "$network" ] || return 0
  docker network inspect "$network" >/dev/null 2>&1 || return 0
  endpoints=$(docker network inspect "$network" --format '{{len .Containers}}' 2>/dev/null || true)
  if [ "${endpoints:-1}" = "0" ]; then
    docker network rm "$network" >/dev/null 2>&1 || true
  else
    keep_resource_message "$APPSELECTED" réseau "$network" "encore utilisé par un conteneur"
  fi
}

# Propriété d'un dossier persistant hors du dossier applicatif.
function dir_owned_by_app() {
  local app="$1" segment="$2" pattern
  case "$segment" in
    "$app"|"$app"-*) return 0 ;;
  esac
  # Le dossier doit être un enfant direct de .../docker/<user>/ : un
  # sous-dossier d'une autre application ne prouve aucun partage.
  pattern="docker/[^/]+/${segment}([:/\"']|$)"
  # Référencé par l'application elle-même ?
  if ! app_config_files "$app" | xargs -r grep -lE "$pattern" 2>/dev/null | grep -q .; then
    return 1
  fi
  # Référencé ailleurs ?
  if all_config_files | grep -vxF -e "${SETTINGS_SOURCE}/includes/dockerapps/vars/${app}.yml" \
                                       -e "${SETTINGS_SOURCE}/includes/dockerapps/pretasks/${app}.yml" \
                                       -e "${SETTINGS_SOURCE}/includes/dockerapps/posttasks/${app}.yml" \
                                       -e "${SETTINGS_STORAGE}/vars/${app}.yml" \
                                       -e "${SETTINGS_STORAGE}/conf/${app}.yml" \
      | xargs -r grep -lE "$pattern" 2>/dev/null | grep -q .; then
    return 1
  fi
  return 0
}

# Supprime un dossier persistant seulement si sa propriété est établie.
function remove_app_dir() {
  local app="$1" segment="$2" path="${SETTINGS_STORAGE}/docker/${USER}/${2}"
  if dir_owned_by_app "$app" "$segment"; then
    sudo rm -rf "$path" >/dev/null 2>&1
  else
    keep_resource_message "$app" dossier "$path" "référencé par une autre application ou introuvable dans la configuration"
  fi
}

# Volumes : uniquement ceux du registre propre, et jamais un volume partagé.
function remove_app_volumes() {
  local app="$1"
  local own="${SETTINGS_STORAGE}/conf/${app}.volumes"
  local volume other
  [ -f "$own" ] || return 0
  while IFS= read -r volume; do
    [ -n "$volume" ] || continue
    for other in "${SETTINGS_STORAGE}"/conf/*.volumes; do
      [ -f "$other" ] || continue
      [ "$other" = "$own" ] && continue
      if grep -qxF "$volume" "$other"; then
        keep_resource_message "$app" volume "$volume" "présent dans le registre d'une autre application"
        continue 2
      fi
    done
    docker volume rm -f "$volume" >/dev/null 2>&1
  done <"$own"
}


function collect_app_containers() {
  local app="$1"
  local registry="${SETTINGS_STORAGE}/conf/${app}.containers"
  {
    docker ps -a --filter "label=ssdv2.app=${app}" --format '{{.Names}}' 2>/dev/null
    [ -f "$registry" ] && cat "$registry"
    printf '%s\n' "${app}" "db-${app}" "redis-${app}" "memcached-${app}"
  } | sed '/^[[:space:]]*$/d' | sort -u
}

# Demande si les données d'une application doivent être conservées.
# Sortie : 0 = conserver, 1 = supprimer, 2 = abandon (EOF / interruption).
function demander_conservation_donnees() {
  local app="$1"
  local rep=""
  while :; do
    [ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || printf 'SSDV2_PROMPT %s\n' '{"id": "app.keep_data", "label": "Conserver les données ?", "kind": "confirm", "secret": false}' >&2
    if ! read -rp "Conserver les données de ${app} ? (o/n) : " rep; then
      # EOF (Ctrl-D ou stdin épuisé) : on n'entame pas la suppression.
      return 2
    fi
    case "${rep,,}" in
      o) echo 0; return 0 ;;
      n) echo 1; return 0 ;;
    esac
  done
}

function suppression_appli() {
  APPSELECTED=$1
  local rc=0

  sousdomaine=$(get_from_account_yml sub.${APPSELECTED}.${APPSELECTED})

  DELETE=0
  if [[ $# -ge 2 ]]; then
    [ "$2" = "1" ] && DELETE=1
  else
    local _keep
    _keep=$(demander_conservation_donnees "${APPSELECTED}")
    case "$_keep" in
      0) DELETE=0 ;;
      1) DELETE=1 ;;
      *) echo "Suppression annulée."; return 1 ;;
    esac
  fi
  # silosffs est le Silo utilisé par sffs : le supprimer casserait sffs.
  if [ "$APPSELECTED" = "silosffs" ]; then
    local sffs_status
    sffs_status=$(sqlite3 "${SETTINGS_SOURCE}/ssddb" "select status from applications where name='sffs'" 2>/dev/null || true)
    if [ "${sffs_status:-}" = "2" ]; then
      echo "Supprimer d'abord l'application sffs, puis silosffs." >&2
      return 1
    fi
  fi
  EXTRA_SUBDOMAINS=()
  manage_account_yml sub.${APPSELECTED} " "

  OWN_CONTAINERS_CACHE=""
  registry="${SETTINGS_STORAGE}/conf/${APPSELECTED}.containers"
  volreg="${SETTINGS_STORAGE}/conf/${APPSELECTED}.volumes"

  # `docker rm -v` supprime les conteneurs ET leurs volumes anonymes (éphémères),
  # y compris lors d'un reinit. Les volumes nommés sont conservés et gérés via
  # le registre (supprimés uniquement si DELETE=1).
  local target_containers
  target_containers=$(collect_app_containers "${APPSELECTED}" | filter_owned_containers "${APPSELECTED}")
  log_write "Suppression de ${APPSELECTED} - conteneurs ciblés: $(printf '%s' "${target_containers}" | tr '\n' ' ')" >/dev/null 2>&1
  printf '%s\n' "${target_containers}" | xargs -r docker rm -f -v >/dev/null 2>&1

  if [ $DELETE -eq 1 ]; then
    log_write "Suppresion de ${APPSELECTED}, données supprimées" >/dev/null 2>&1
    sudo rm -rf ${SETTINGS_STORAGE}/docker/${USER}/$APPSELECTED >/dev/null 2>&1
    if [ -f "$volreg" ]; then
      remove_app_volumes "${APPSELECTED}"
    fi
  else
    log_write "Suppresion de ${APPSELECTED}, données conservées" >/dev/null 2>&1
  fi

  # Les branches legacy s'exécutent après ce nettoyage : on conserve la preuve
  # de propriété du registre propre pour la suite.
  OWN_CONTAINERS_CACHE=$(cat "$registry" 2>/dev/null || true)
  rm -f "$registry" "$volreg"

  rm ${SETTINGS_STORAGE}/conf/$APPSELECTED.yml >/dev/null 2>&1
  rm ${SETTINGS_STORAGE}/vars/$APPSELECTED.yml >/dev/null 2>&1

  # Fallback legacy (EVO-04) : nettoyages spécifiques (dossiers, clés vault,
  # sous-domaines). Les conteneurs sont désormais couverts par
  # collect_app_containers (label + registre + conventions). Ce bloc reste
  # nécessaire pour les installations antérieures au label ssdv2.app et sera
  # retiré progressivement.
  case $APPSELECTED in
  oauth)
    manage_account_yml oauth.client " "
    manage_account_yml oauth.secret " "
    manage_account_yml oauth.openssl " "
    manage_account_yml oauth.account " "
    ;;
  seafile)
    remove_app_containers "$APPSELECTED" memcached
    ;;
  varken)
    remove_app_containers "$APPSELECTED" influxdb telegraf grafana
    if [ $DELETE -eq 1 ]; then
      sudo rm -rf ${SETTINGS_STORAGE}/docker/${USER}/telegraf
      sudo rm -rf ${SETTINGS_STORAGE}/docker/${USER}/grafana
      sudo rm -rf ${SETTINGS_STORAGE}/docker/${USER}/influxdb
    fi
    ;;
  jitsi)
    remove_app_containers "$APPSELECTED" prosody jicofo jvb
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" ".jitsi-meet-cfg"
    fi
    ;;
  nextcloud)
    remove_app_containers "$APPSELECTED" collabora coturn office
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "coturn"
    fi
    EXTRA_SUBDOMAINS+=("collabora" "office")
    ;;
  rtorrentvpn)
    rm ${SETTINGS_STORAGE}/conf/rutorrent-vpn.yml
    ;;
  jackett)
    remove_app_containers "$APPSELECTED" flaresolverr
    ;;
  petio)
    remove_app_containers "$APPSELECTED" mongo
    ;;
  vinkunja)
    remove_app_containers "$APPSELECTED" vikunja-api
    ;;
  zurg)
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "zurg"
    fi
    ;;
  piped*|nginx|hyperpipe*)
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "piped"
    fi
    remove_app_containers "$APPSELECTED" nginx piped-frontend piped-backend postgres piped-proxy hyperpipe-backend hyperpipe-frontend
    manage_account_yml sub.piped " "
    ;;
  jellygrail)
    # Démontage systématique (un montage FUSE orphelin reste bloquant), données conservées
    # en suppression partielle.
    sudo fusermount -uz ${SETTINGS_STORAGE}/docker/${USER}/jellygrail/Video_Library 2>/dev/null || true
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "jellygrail"
    fi
    ;;
  polyfin)
    # Ancien emplacement des secrets, avant leur déplacement dans le dossier
    # applicatif. Les nouveaux secrets sont supprimés avec le dossier polyfin.
    if [ $DELETE -eq 1 ]; then
      sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/polyfin-secrets" >/dev/null 2>&1
    fi
    ;;
  espocrm*)
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "mysql"
      remove_app_dir "$APPSELECTED" "espocrm"
    fi
    remove_app_containers "$APPSELECTED" espocrm espocrm-websocket espocrm-daemon mysql
    manage_account_yml sub.espocrm " "
    ;;
  paperless)
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "mariadb"
      remove_app_dir "$APPSELECTED" "paperless"
      remove_app_dir "$APPSELECTED" "redis"
    fi
    remove_app_containers "$APPSELECTED" mariadb paperless broker
    manage_account_yml sub.paperless " "
    ;;
  immich)
    # Le dossier immich-app et le volume model-cache appartiennent à immich.
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "immich-app"
      docker volume rm model-cache >/dev/null 2>&1
    fi
    remove_app_containers "$APPSELECTED" immich_server database redis immich-machine-learning
    manage_account_yml sub.immich " "
    ;;
  silo)
    # Minuteur de sauvegarde de la base (les sauvegardes restent dans le dossier de Silo si les
    # données sont gardées).
    sudo systemctl disable --now silo-backup.timer >/dev/null 2>&1
    sudo rm -f /etc/systemd/system/silo-backup.service /etc/systemd/system/silo-backup.timer /usr/local/bin/silo-backup
    sudo systemctl daemon-reload >/dev/null 2>&1
    if [ $DELETE -eq 1 ]; then
      # Volumes nommés : le registre générique peut les avoir perdus après une
      # suppression partielle suivie d'une réinstallation. Nettoyage explicite.
      docker volume rm -f db-silo-data redis-silo-data meili-silo-data >/dev/null 2>&1 || true
      sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/silo-secrets" >/dev/null 2>&1
    fi
    ;;
  silosffs)
    # Même Silo patché pour sffs, avec ses propres données et son propre minuteur.
    sudo systemctl disable --now silosffs-backup.timer >/dev/null 2>&1
    sudo rm -f /etc/systemd/system/silosffs-backup.service /etc/systemd/system/silosffs-backup.timer /usr/local/bin/silosffs-backup
    sudo systemctl daemon-reload >/dev/null 2>&1
    if [ $DELETE -eq 1 ]; then
      # Volumes nommés : même correctif que pour silo après conservation des données.
      docker volume rm -f db-silosffs-data redis-silosffs-data meili-silosffs-data >/dev/null 2>&1 || true
      sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/silosffs-secrets" >/dev/null 2>&1
    fi
    ;;
  sffs)
    # Le conteneur est supprimé sans démontage propre : retirer le montage FUSE mort.
    # findmnt, pas mountpoint : un montage mort (« Transport endpoint is not connected ») échoue au stat.
    while findmnt -rn /mnt/sffs >/dev/null; do sudo umount -l /mnt/sffs || break; done
    sudo rmdir /mnt/sffs >/dev/null 2>&1 || true
    # Accès créés par sffs dans StreamFusion : rôle en lecture seule et clé API.
    # Ils sont retirés même en suppression partielle : sffs ne doit plus pouvoir lire la base.
    if docker inspect -f '{{.State.Running}}' stremio-postgres >/dev/null 2>&1; then
      docker exec -i stremio-postgres psql -U streamfusion -d streamfusion -q >/dev/null 2>&1 <<'SQL' || true
      SELECT format('DROP OWNED BY %I', 'sffs_reader')
        WHERE EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sffs_reader') \gexec
      DROP ROLE IF EXISTS sffs_reader;
      DELETE FROM api_keys WHERE name = 'sffs';
SQL
    fi
    # Clé d'API de sffs dans le Silo patché (silosffs), si la base est présente.
    if docker inspect -f '{{.State.Running}}' db-silosffs >/dev/null 2>&1; then
      docker exec -i db-silosffs psql -U silo -d silo -q -c "delete from api_keys where label = 'sffs'" >/dev/null 2>&1 || true
    fi
    # Les secrets de sffs contiennent la configuration StreamFusion liée à la clé supprimée
    # ci-dessus : ils sont toujours retirés, même en suppression partielle. Une réinstallation
    # les régénère. Le marqueur de bibliothèques est aussi retiré : une nouvelle base silosffs
    # doit pouvoir les recréer.
    # Le cache TMDB persistant (sffs-cache) est hors de ce dossier : il est conservé
    # en suppression partielle (DELETE=0) et retiré en suppression complète.
    sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/sffs-secrets" >/dev/null 2>&1
    rm -f "${SETTINGS_STORAGE}/docker/${USER}/sffs/config/silo-libraries-created" >/dev/null 2>&1
    if [ $DELETE -eq 1 ]; then
      sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/sffs-cache" >/dev/null 2>&1
    fi
    ;;
  streamfusion)
    # warp n'est pas un compagnon de streamfusion : il est déployé par sftorznab et
    # stremthru. Le supprimer ici coupe le proxy des autres applications.
    remove_app_containers "$APPSELECTED" streamfusion taskiq-worker taskiq-scheduler meilisearch stremio-redis stremio-postgres
    if [ $DELETE -eq 1 ]; then
        remove_app_dir "$APPSELECTED" "streamfusion-secrets"
        manage_account_yml sub.streamfusion " "
    fi
    ;;
  stremthru)
    remove_app_containers "$APPSELECTED" stremthru stremthru-postgres stremthru-redis
    if [ $DELETE -eq 1 ]; then
      remove_app_dir "$APPSELECTED" "stremthru-postgres"
      remove_app_dir "$APPSELECTED" "stremthru-redis"
    fi
    ;;
  mediaflowproxy)
    remove_app_containers "$APPSELECTED" redis-mediaflowproxy
    ;;
  sftorznab)
    remove_app_containers "$APPSELECTED" sftorznab-broker sftorznab-meili
    # Fallback legacy : le registre <app>.dns couvre le cas personnalisé.
    EXTRA_SUBDOMAINS+=("${sousdomaine}-meili")
    ;;
  pterodactyl)
    remove_app_containers "$APPSELECTED" wings
    # Fallback legacy : wings.<domaine> créé par le posttask.
    EXTRA_SUBDOMAINS+=("wings")
    ;;
  coolify)
    # Supprimer tous les conteneurs dont le nom contient 'coolify'
    docker ps -a --filter "name=coolify" --format "{{.ID}}" | xargs -r docker rm -f

    if [ "$DELETE" -eq 1 ]; then
      # Supprimer le dossier d'installation
      sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/${APPSELECTED}"

      # Supprimer tous les volumes Docker liés à 'coolify'
      docker volume ls --format "{{.Name}}" | grep -i 'coolify' | xargs -r docker volume rm -f

      # Retirer la clé SSH ajoutée par la posttask (bloc marqué uniquement)
      if sudo grep -q "BEGIN SSDV2 COOLIFY" ~/.ssh/authorized_keys 2>/dev/null; then
        sudo sed -i '/# BEGIN SSDV2 COOLIFY/,/# END SSDV2 COOLIFY/d' ~/.ssh/authorized_keys
      fi
    fi
    ;;

  # Ancienne interface (retirée du catalogue) : désinstallation seulement.
  ssd-backend|ssd-frontend|saison-frontend|webui)
    remove_app_containers "$APPSELECTED" ssd-backend ssd-frontend saison-frontend

    manage_account_yml sub.webui " "

    if [ $DELETE -eq 1 ]; then
      sudo rm -rf ${SETTINGS_STORAGE}/docker/${USER}/projet-ssd >/dev/null 2>&1
    fi
    ;;
  ssdv2proxy)
    # Passerelles VPN créées à l'exécution par ssdv2-vpn-controller : elles
    # portent le label ssdv2.vpn.owner (et non ssdv2.app), donc elles
    # n'apparaissent ni dans le registre automatique ni dans les conventions
    # de nom. Suppression ciblée par label.
    docker ps -aq --filter 'label=ssdv2.vpn.owner=ssdv2-proxy-manager' \
      | xargs -r docker rm -f >/dev/null 2>&1 || true
    # Mot de passe de l'interface (conf/ssdv2proxy.auth) : secret hors dossier
    # applicatif, retiré en suppression complète uniquement (conservé avec les
    # données, comme le login de l'application).
    if [ $DELETE -eq 1 ]; then
      rm -f "${SETTINGS_STORAGE}/conf/${APPSELECTED}.auth" >/dev/null 2>&1
    fi
    ;;
  vvveb)
    # Le réseau dédié (créé par la posttask mariadb) n'est pas tracké par le
    # registre conteneurs/volumes : suppression ciblée ici.
    docker network rm vvveb-net >/dev/null 2>&1
    # Secret hors dossier applicatif : suppression en mode complet uniquement.
    if [ $DELETE -eq 1 ]; then
      sudo rm -rf "${SETTINGS_STORAGE}/docker/${USER}/vvveb-secrets" >/dev/null 2>&1
    fi
    ;;
  esac

  # Réseaux dédiés : le réseau <app>-net des templates, plus les noms explicites.
  cleanup_app_network "${APPSELECTED}-net"
  case "$APPSELECTED" in
    bitwarden) cleanup_app_network bw-net ;;
    jitsi) cleanup_app_network meet.jitsi ;;
    mattermost) cleanup_app_network mattermost-net ;;
    sismicsreader) cleanup_app_network sismicsreader-net ;;
  esac

  if docker ps -a --format '{{.Names}}' | grep -qx "${APPSELECTED}"; then
    rc=1
  fi

  checking_errors ${rc}

  # Sous-domaines additionnels enregistrés à l'installation (<app>.dns),
  # en complément du fallback legacy codé dans le case ci-dessus.
  if [ -f "${SETTINGS_STORAGE}/conf/${APPSELECTED}.dns" ]; then
    local _sd
    while IFS= read -r _sd; do
      [ -n "$_sd" ] && EXTRA_SUBDOMAINS+=("$_sd")
    done < "${SETTINGS_STORAGE}/conf/${APPSELECTED}.dns"
    rm -f "${SETTINGS_STORAGE}/conf/${APPSELECTED}.dns"
  fi

  # DNS : sous-domaine principal + sous-domaines supplémentaires de l'app
  # (ex. nextcloud -> collabora/office, sftorznab -> meili). La liste est
  # transmise en JSON pour gérer plusieurs sous-domaines.
  local extra_json
  extra_json=$(json_array_from_lines "${EXTRA_SUBDOMAINS[@]+"${EXTRA_SUBDOMAINS[@]}"}")
  ansible-playbook \
    -e "{\"pgrole\": \"${APPSELECTED}\", \"extra_subdomains\": ${extra_json}}" \
    "${SETTINGS_SOURCE}/includes/config/playbooks/remove_cf_record.yml"

  echo""
  echo -e "${BLUE}### $APPSELECTED" $(gettext "a été supprimée") "###${NC}"
  echo ""

  req1="delete from applications where name='"
  req2="'"
  req=${req1}${APPSELECTED}${req2}
  sqlite3 ${SETTINGS_SOURCE}/ssddb <<EOF
$req
EOF
}

function pause() {
  # Non bloquant hors terminal interactif. La WebUI expose un PTY (stdin = TTY)
  # et positionne SSDV2_NON_INTERACTIVE=1 : sans ce garde-fou, le "press Enter"
  # de relance_container ferait attendre le job. Le menu CLI reste interactif.
  if [ "${SSDV2_NON_INTERACTIVE:-0}" = "1" ] || [ ! -t 0 ]; then
    return 0
  fi
  echo ""
  echo -e "${YELLOW}###  --> "$(gettext "APPUYER SUR ENTREE POUR CONTINUER")" <--  ###${NC}"
  read
  echo ""
}

select_seedbox_param() {
  if [ ! -f "${SETTINGS_SOURCE}/ssddb" ]; then
    # le fichier de base de données n'est pas là
    # on sort avant de faire une requête, sinon il va se créer
    # et les tests ne seront pas bons
    echo 0
    return 0
  fi
  request="select value from seedbox_params where param ='"${1}"'"
  RETURN=$(sqlite3 "${SETTINGS_SOURCE}/ssddb" "${request}")
  if [ $? != 0 ]; then
    echo 0
  else
    echo "${RETURN}"
  fi
}

function update_seedbox_param() {
  # Échappe les apostrophes : les emails et certains libellés peuvent en
  # contenir, et une valeur non échappée casserait la requête SQL.
  local param value
  param=$(printf '%s' "${1}" | sed "s/'/''/g")
  value=$(printf '%s' "${2}" | sed "s/'/''/g")
  # shellcheck disable=SC2027
  request="replace into seedbox_params (param,value) values ('"${param}"','"${value}"')"
  sqlite3 "${SETTINGS_SOURCE}/ssddb" "${request}"
}

# Normalise un nom de domaine saisi par l'utilisateur :
# - minuscules, espaces de début/fin retirés ;
# - schéma http(s) et chemin/port retirés ;
# - point final retiré.
function normalize_domain_name() {
  local value="${1:-}"
  value="${value,,}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  value="${value#http://}"
  value="${value#https://}"
  value="${value%%/*}"
  value="${value%%:*}"
  value="${value%.}"
  printf '%s' "${value}"
}

# Vérifie qu'un domaine est un FQDN exploitable (pas de schéma, pas d'espace,
# labels valides, TLD alphabétique ou punycode).
function validate_domain_name() {
  local LC_ALL=C
  local value="${1:-}" label tld
  local -a labels

  [ -n "${value}" ] || return 1
  [ "${#value}" -le 253 ] || return 1
  [[ "${value}" =~ ^[a-z0-9.-]+$ ]] || return 1
  [[ "${value}" == *.* ]] || return 1
  [[ "${value}" != *..* ]] || return 1

  IFS='.' read -r -a labels <<<"${value}"
  for label in "${labels[@]}"; do
    [ -n "${label}" ] || return 1
    [ "${#label}" -le 63 ] || return 1
    [[ "${label}" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || return 1
  done

  tld="${labels[${#labels[@]}-1]}"
  [[ "${tld}" =~ ^[a-z]{2,63}$ ]] || [[ "${tld}" =~ ^xn--[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || return 1
  return 0
}

# Vérifie un préfixe de sous-domaine (une ou plusieurs labels).
function validate_subdomain_prefix() {
  local value="${1:-}"
  [ -n "${value}" ] || return 1
  [[ "${value}" != *..* ]] || return 1
  validate_domain_name "${value}.example.com"
}

# Lit un sous-domaine dans SUBDOMAIN et redemande tant qu'il est invalide ;
# sans saisie, garde la valeur par défaut ($1).
function read_subdomain() {
  while read -r SUBDOMAIN; do
    SUBDOMAIN="${SUBDOMAIN,,}"
    [ -n "${SUBDOMAIN}" ] || break
    validate_subdomain_prefix "${SUBDOMAIN}" && return 0
    [ -z "${2:-}" ] || printf '%s\n' "$2" >&2
    echo >&2 -n "$(gettext "Sous-domaine invalide (lettres, chiffres et tirets), recommencez :") "
  done
  SUBDOMAIN="$1"
}

function manage_account_yml() {
  # usage
  # manage_account_yml key value
  # key séparées par des points (par exemple user.name ou sub.application.subdomain)
  # pour supprimer une clé, il faut que le value soit égale à un espace
  # ex : manage_account_yml sub.toto.toto toto => va créer la clé sub.toto.toto et lui mettre à la valeur toto
  # ex : manage_account_yml sub.toto.toto " " => va supprimer la clé sub.toto.toto et toutes les sous clés
  #
  # Un seul processus Python (account_yml.py) : verrou, lecture et écriture du
  # vault par tubes (le clair ne touche pas le disque), valeur passée par
  # l'environnement pour ne pas apparaître dans `ps`.
  local rc=0
  SSD_ACCOUNT_KEY="${1}" SSD_ACCOUNT_VALUE="${2}" SSD_ACCOUNT_FILE="${ANSIBLE_VARS}" \
    python3 "${SETTINGS_SOURCE}/includes/config/scripts/account_yml.py" || rc=$?
  # Invalide le cache de session pour forcer un rechargement cohérent.
  if [ ${rc} -eq 0 ]; then
    rm -f "${SETTINGS_STORAGE}/.account.cache.json"
  fi
  return ${rc}
}

# Cache de session des variables account.yml (déchiffré une seule fois par run
# au lieu d'un ansible-playbook par lecture). Fichier 0600, supprimé en sortie.
function account_cache_file() {
  echo "${SETTINGS_STORAGE}/.account.cache.json"
}

function account_cache_build() {
  local cache
  cache=$(account_cache_file)
  rm -f "${cache}"
  SSD_ACCOUNT_FILE="${ANSIBLE_VARS}" \
    python3 "${SETTINGS_SOURCE}/includes/config/scripts/account_yml.py" --dump \
    > "${cache}" 2>/dev/null
  chmod 600 "${cache}" 2>/dev/null
  [ -s "${cache}" ]
}

function account_cache_ensure() {
  local cache
  cache=$(account_cache_file)
  if [ ! -s "${cache}" ] || [ "${cache}" -ot "${ANSIBLE_VARS}" ]; then
    account_cache_build
  fi
  [ -s "${cache}" ]
}

function account_cache_get() {
  local cache
  cache=$(account_cache_file)
  ACCOUNT_CACHE_FILE="${cache}" SSD_KEY="$1" python3 -c '
import json, os
key = os.environ["SSD_KEY"]
try:
    with open(os.environ["ACCOUNT_CACHE_FILE"]) as fh:
        data = json.load(fh)
except Exception:
    print("")
    raise SystemExit(0)
for part in key.split("."):
    if isinstance(data, dict) and part in data:
        data = data[part]
    else:
        data = None
        break
if data is None:
    print("")
elif isinstance(data, str):
    print(data)
else:
    print(json.dumps(data))
' 2>/dev/null
}

function get_from_account_yml() {
  local tmpfile tempresult
  tmpfile=$(mktemp)

  if account_cache_ensure; then
    tempresult=$(account_cache_get "$1")
    rm -f "$tmpfile"
    if [ -z "$tempresult" ]; then
      tempresult=notfound
    fi
    echo "$tempresult"
    return 0
  fi

  # Repli : lecture via playbook (si le cache ne peut pas être construit)
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/get_var.yml" \
    -e "myvar=${1}" -e "tempfile=${tmpfile}" >/dev/null 2>&1

  if [ -s "$tmpfile" ]; then
    tempresult=$(cat "$tmpfile")
  else
    tempresult=""
  fi
  rm -f "$tmpfile"

  if [ -z "$tempresult" ]; then
    tempresult=notfound
  fi
  echo "$tempresult"
}

function log_write() {
  DATE=$(date +'%F %T')
  FILE=${SETTINGS_SOURCE}/logs/seedbox.log
  echo "${DATE} - ${1}" >>${FILE}
  echo "${1}"
}

function check_docker_group() {
  error=0
  if getent group docker >/dev/null 2>&1; then
    if id -nG "${USER}" | tr ' ' '\n' | grep -qx docker; then
      :
    else
      error=1
      sudo usermod -aG docker ${USER}
    fi
  else
    error=1
    sudo groupadd docker
    sudo usermod -aG docker ${USER}
  fi
  if [ "${error}" = 1 ]; then
    echo "IMPORTANT !"
    echo "==================================================="
    echo $(gettext "Votre utilisateur n'était pas dans le groupe docker")
    echo $(gettext "Il a été ajouté, mais vous devez vous déconnecter/reconnecter pour que la suite du process puisse fonctionner")
    echo "===================================================="
    exit 1
  fi
}

function stocke_public_ip() {
  echo $(gettext "Stockage des adresses ip publiques")
  IPV4=""
  for source in "https://ip4.mn83.fr" "https://ifconfig.me" "https://api.ipify.org"; do
    candidate=$(curl -s --max-time 10 -4 "$source" 2>/dev/null | tr -d '[:space:]')
    if [[ "$candidate" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
      IPV4="$candidate"
      break
    fi
  done
  if [ -z "$IPV4" ]; then
    echo $(gettext "Impossible de récupérer une adresse IPv4 valide, conservation de la valeur existante")
    return 0
  fi
  echo "IPV4 = ${IPV4}"
  manage_account_yml network.ipv4 ${IPV4}
}

function install_environnement() {
  clear
  echo ""
  source "${SETTINGS_SOURCE}/profile.sh"
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/roles/user_environment/tasks/main.yml"
  echo $(gettext "Pour bénéficer des changements, vous devez vous déconnecter/reconnecter")
}

function affiche_menu_db() {
  if [ -z "$OLDIFS" ]; then
    OLDIFS=${IFS}
  fi
  IFS=$'\n'
  echo -e "${CGREEN}${CEND}"
  start_menu="is null"
  precedent=""
  if [[ $# -eq 1 ]]; then
    if [ -z "$1" ]; then
      :
    else
      start_menu="=${1}"
      precedent="${1}"
    fi
  fi
  clear
  logo
  [ -n "${precedent}" ] || { legacy_oauth_warning; bitwarden_warning; }

  # chargement des menus
  request="select * from menu where parent_id ${start_menu} ORDER BY ordre"
  sqlite3 "${SETTINGS_SOURCE}/menu" "${request}" | while read -a db_select; do
    IFS='|'
    read -ra db_select2 <<<"${db_select[0]}"
    echo -e "${CGREEN}""   ${db_select2[3]})" "$(gettext "${db_select2[1]}")" "${CEND}"
    IFS=$'\n'
  done
  echo -e "  ${CGREEN}----------------------------------------------${CEND}"
  if [ "${precedent}" = "" ]; then
    :
  else
    echo -e "${CGREEN}"   $(gettext "  H) Retour au menu principal")"${CEND}"
    echo -e "${CGREEN}"   $(gettext "  B) Retour au menu précédent")"${CEND}"
  fi
  echo -e "${CGREEN}"   $(gettext "  Q) Quitter")"${CEND}"
  echo -e "  ${CGREEN}----------------------------------------------${CEND}"
  read -p "Votre choix : " PORT_CHOICE

  if [ "${PORT_CHOICE,,}" == "b" ]; then

    request2="select parent_id from menu where id ${start_menu}"
    newchoice=$(sqlite3 ${SETTINGS_SOURCE}/menu $request2)
    affiche_menu_db ${newchoice}
  elif [ "${PORT_CHOICE,,}" == "q" ]; then
    exit 0
  elif [ "${PORT_CHOICE,,}" == "h" ]; then
    # retour au début
    affiche_menu_db
  else
    # on va voir s'il y a une action à faire
    request_action="select action from menu where parent_id ${start_menu} and ordre = ${PORT_CHOICE}"
    action=$(sqlite3 ${SETTINGS_SOURCE}/menu "$request_action")
    if [ -z "$action" ]; then
      : # pas d'action à effectuer
    else
      # on va lancer la fonction qui a été chargée
      IFS=${OLDIFS}
      ${action}
    fi

    req_new_choice="select id from menu where parent_id ${start_menu} and ordre = ${PORT_CHOICE}"
    newchoice=$(sqlite3 ${SETTINGS_SOURCE}/menu "${req_new_choice}")
    request_cpt="select count(*) from menu where parent_id = ${newchoice}"
    cpt=$(sqlite3 ${SETTINGS_SOURCE}/menu "$request_cpt" 2>/dev/null)
    if [ "${cpt:-0}" -eq 0 ]; then
      # pas de sous menu, on va rester sur le même
      newchoice=${precedent}
    fi
    affiche_menu_db ${newchoice}

  fi
  IFS=${OLDIFS}
}

function log_statusbar() {
  tput sc                           #save the current cursor position
  tput cup $(($(tput lines) - 2)) 3 # go to last line
  tput ed
  tput cup $(($(tput lines) - 1)) 3 # go to last line
  echo -e $1
  tput rc # bring the cursor back to the last saved position
}

function choix_appli_sauvegarde() {
  line=$1
  sauve_one_appli ${line}
}

function sauve_symlinks() {
  clear
  logo
  echo -e "${CRED}----------------------------------------${CEND}"
  echo -e "${CCYAN}"$(gettext "Sauvegarde des Symlinks")"${CEND}"
  echo -e "${CRED}----------------------------------------${CEND}"
  local tempfile
  tempfile=$(mktemp)
  for _dir in /home/${USER}/Medias/*/; do
    [ -d "$_dir" ] && printf '%s\n' "$(basename "$_dir")"
  done | cat -n | sed 's/[ ]\+/ /g' | tr "\t" " " > "$tempfile"

  # nombre total de lignes dans le fichier temp
  total_lines=$(wc -l < "$tempfile")

  # Ajoutez 1 au nombre total de lignes pour obtenir le numéro suivant
  next_line_number=$((total_lines + 1))

  # Incrémentez le numéro de ligne avant d'ajouter "Medias" au fichier temporaire
  echo " $next_line_number Medias" >> "$tempfile"

  while read -r LIGNE
  do
    echo -e "${BLUE}  "$LIGNE"${CEND}"
  done < "$tempfile"

  echo -e "${CGREEN}---------------------------------------${CEND}"
  echo -e "${CGREEN}  "$(gettext "H) Retour au menu principal")"${CEND}"
  echo -e "${CGREEN}  "$(gettext "Q) Quitter")"${CEND}"
  echo -e "${CGREEN}---------------------------------------${CEND}"
  echo ""
  echo >&2 -n -e "${CGREEN}"$(gettext "Votre choix :") "${CEND}"
  read -r DOSSIER
  if [ "$DOSSIER" == h ] || [ "$DOSSIER" == H ]; then
    affiche_menu_db
  elif [ "$DOSSIER" == q ] || [ "$DOSSIER" == Q ]; then
    exit 1
  fi
  APPLI=$(grep -- "$DOSSIER" "$tempfile" | cut -d ' ' -f3)

  rm -f "$tempfile"
  sauve_one_appli $APPLI
}

function sauve_one_appli() {
  #############################
  # Parametres :
  # $1 = nom de l'appli
  # $2 ((optionnel) : nombre de backups à garder
  # si $2 = 0 => pas de suppression des vieux backups
  # si $2 non renseigné, on reste à 3 backups à garder
  ##############################

  # Variables
  APPLI=$1
  CDAY=$(date +%Y%m%d-%H%M)
  BACKUP_PARTITION=/home/${USER}/backup
  ARCHIVE=$APPLI-$CDAY.tar.gz
  BACKUP_FOLDER=$BACKUP_PARTITION/$APPLI/$ARCHIVE
  remote_backups=BACKUPS

  # Définition des variables de couleurs
  CSI="\033["
  CEND="${CSI}0m"
  CRED="${CSI}1;31m"
  CGREEN="${CSI}1;32m"
  CCYAN="${CSI}0;36m"

  sudo mkdir -p "${BACKUP_PARTITION}/${APPLI}"

  if [[ "$(basename "${APPLI}")" == "Medias" ]]; then
    SOURCE_DIR="/home/${USER}"
    FOLDER="du Dossier"
  elif [[ -d "/home/${USER}/Medias/${APPLI}" ]]; then
    SOURCE_DIR="/home/${USER}/Medias"
    FOLDER="du Dossier"
  else
    SOURCE_DIR="${SETTINGS_STORAGE}/docker/${USER}"
    FOLDER="de l'Application"
  fi

  REMOTE=$(get_from_account_yml rclone.remote)
  if [[ "${REMOTE}" == notfound ]]; then
    RCLONE=$(grep -B 1 "type" "/home/${USER}/.config/rclone/rclone.conf" | grep -oP '^\[\K[^]]+' | grep -v "zurg" | cat -n | tr "\t" " ")
    if [ -n "$RCLONE" ]; then
      echo ""
      echo -e "${CGREEN}"$(gettext "Remote Rclone disponible")"${CEND}"
      echo "$RCLONE" | while read -r line
      do
        echo -e "${BLUE}  $line ${CEND}"
      done
      echo >&2 -n -e "${CGREEN}"$(gettext "Votre choix : ")"${CEND}"
      read -r REPONSE

      # extraire la ligne correspondant à la réponse choisie
      REMOTE=$(grep -B 1 "type" "/home/${USER}/.config/rclone/rclone.conf" | grep -oP '^\[\K[^]]+' | grep -v "zurg" | sed -n "${REPONSE}p")
      manage_account_yml rclone.remote $REMOTE
      # Affichez la ligne choisie
      echo ""
      echo -e "${BLUE}>" $(gettext "Remote Drive :")"${CEND}" "${CGREEN} $REMOTE${CEND}"
    else
      echo ""
      echo -e "${BLUE}>" $(gettext "Remote Drive :")"${CEND}" "${CGREEN} Non Actif ${CEND}"
    fi
  else
    echo -e "${BLUE}>" $(gettext "Remote Drive :")"${CEND}" "${CGREEN} $REMOTE${CEND}"
  fi

  NB_MAX_BACKUP=3
  ALL_RETENTION=0
  if [[ $# -eq 2 ]]; then
    if [[ "$2" == 0 ]]; then
      ALL_RETENTION=1
    else
      NB_MAX_BACKUP=$2
    fi
  fi

  if [ $ALL_RETENTION -eq 0 ]; then
    echo -e "${CCYAN}>" $(gettext "Nombre de backups à garder") : "$NB_MAX_BACKUP" "${CEND}"
  else
    echo $(gettext "Pas de suppression des vieux backups")
  fi

  if [ "${SOURCE_DIR}" == "${SETTINGS_STORAGE}/docker/${USER}" ]; then
    # Stop APPLI
    echo -e "${CCYAN}>" $(gettext "Arrêt de") "${APPLI}${CEND}"
    docker stop ${APPLI} > /dev/null 2>&1
  fi
  sleep 5

  echo -e "${CCYAN}>" $(gettext "Création de l'archive")"${CEND}"
  mkdir -p $BACKUP_PARTITION/$APPLI
  sudo tar -I pigz -cf $BACKUP_PARTITION/$APPLI/$ARCHIVE -P $SOURCE_DIR/$APPLI
  sleep 2s
  echo -e "${CCYAN}>" $(gettext "Archive conservée dans le dossier /home/${USER}/backup")"${CEND}"

  if [ "${SOURCE_DIR}" == "${SETTINGS_STORAGE}/docker/${USER}" ]; then
  # Restart APPLI
  echo -e "${CCYAN}>" $(gettext "Lancement de") "${APPLI}${CEND}"
  docker start $APPLI > /dev/null 2>&1
  sleep 5
  fi

  if [[ "${REMOTE}" != notfound ]]; then
    echo -e "${CCYAN}>" $(gettext "Envoie Archive vers Google Drive")"${CEND}"
    # Envoie Archive vers Google Drive
    rclone copy "$BACKUP_FOLDER" "$REMOTE:/$remote_backups/$APPLI" --progress
  fi

  # Nombre de sauvegardes effectuées
  nbBackup=$(find $BACKUP_PARTITION -type f -name "$APPLI-*" | wc -l)
  if [ $ALL_RETENTION -eq 0 ]; then
    if [[ "$nbBackup" -gt "$NB_MAX_BACKUP" ]]; then

      # Archive la plus ancienne
      oldestBackupPath=$(find $BACKUP_PARTITION/$APPLI -type f -name "$APPLI-*" -printf '%T+ %p\n' | sort | head -n 1 | awk '{print $2}')
      oldestBackupFile=$(find $BACKUP_PARTITION/$APPLI -type f -name "$APPLI-*" -printf '%T+ %p\n' | sort | head -n 1 | awk '{split($0,a,/\//); print a[6]}')

      # Suppression du backup local
      sudo rm "$oldestBackupPath"

      if [[ "${REMOTE}" != notfound ]]; then
        # Suppression Archive Google Drive
        echo -e "${CCYAN}>" $(gettext "Suppression de l'archive la plus ancienne")"${CEND}"
        rclone delete "$REMOTE:/$remote_backups/$APPLI/$oldestBackupFile" --progress
      fi
    fi
  fi
  echo ""
  echo -e "${CRED}------------------------------------------${CEND}"
  echo -e "${CCYAN}"$(gettext "Sauvegarde $FOLDER $APPLI terminée")"${CEND}"
  echo -e "${CRED}------------------------------------------${CEND}"
  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r
}

function change_password() {
  echo "#############################################"
  echo $(gettext "Cette procédure va redémarrer traefik")
  echo $(gettext "Pendant cette opération, les interfaces web seront inaccessibles")
  echo >&2 -n -e "${BWHITE}"$(gettext "Saisissez le nouveau password :") "${CEND}"
  read -r NEWPASS
  manage_account_yml user.pass "${NEWPASS}"
  manage_account_yml user.htpwd "$(htpasswd -nb "${USER}" "${NEWPASS}")"
  docker rm -f traefik
  launch_service traefik
}

# Modifier le proxy StreamFusion sans rejouer les questions ni mettre à jour l'image.
function streamfusion_proxy() {
  local proxy_value py
  if [ "$#" -gt 1 ]; then
    echo 'Usage : streamfusion_proxy [URL|--disable]' >&2
    return 2
  fi
  case "${1-}" in
    --help|-h)
      echo 'Usage : streamfusion_proxy [URL|--disable] ; sans argument : saisie masquée.'
      return 0
      ;;
    --disable) proxy_value='' ;;
    '')
      if [ "$#" -eq 1 ]; then
        proxy_value=''
      else
        [ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || printf 'SSDV2_PROMPT %s\n' '{"id":"streamfusion.proxy_url","label":"Nouveau proxy (- pour désactiver)","kind":"secret","secret":true}' >&2
        printf 'PROXY_URL (- pour désactiver) : ' >&2
        IFS= read -rs proxy_value || return 1
        printf '\n' >&2
        if [ -z "$proxy_value" ]; then
          echo 'Aucune modification ; utilisez --disable pour désactiver le proxy.' >&2
          return 0
        fi
        [ "$proxy_value" != '-' ] || proxy_value=''
      fi
      ;;
    --*) echo 'Usage : streamfusion_proxy [URL|--disable]' >&2; return 2 ;;
    *) proxy_value="$1" ;;
  esac
  py="${SETTINGS_SOURCE}/venv/bin/python"
  [ -x "$py" ] || py=python3
  printf '%s' "$proxy_value" | SETTINGS_STORAGE="${SETTINGS_STORAGE}" "$py" "${SETTINGS_SOURCE}/includes/config/scripts/streamfusion_proxy.py"
}

# Identifiant d'appareil présenté à plex.tv, propre à chaque serveur.
function plex_client_id() {
  local id
  id=$( (cat /etc/machine-id 2>/dev/null || hostname) | sha256sum | cut -c1-16)
  echo "ssdv2-${id}"
}

# Code HTTP du contrôle d'un jeton Plex (000 si plex.tv est injoignable).
# Le jeton passe par l'entrée standard pour rester invisible dans `ps`.
function plex_token_status() {
  local code
  code=$(printf 'header = "X-Plex-Token: %s"\n' "$1" |
    curl -q -sS -K - -o /dev/null -w '%{http_code}' --max-time 15 \
      -H 'Accept: application/json' \
      -H 'X-Plex-Product: Plex Media Server' \
      -H "X-Plex-Client-Identifier: $(plex_client_id)" \
      'https://plex.tv/api/v2/user' 2>/dev/null) || code=000
  echo "${code:-000}"
}

# Garantit un jeton Plex utilisable, en ne demandant les identifiants que si
# nécessaire. Retourne 3 si une saisie est requise sans terminal.
# La WebUI fournit un terminal : ne pas tester SSDV2_NON_INTERACTIVE ici.
function plex_ensure_token() {
  local token status ident answer prefs
  token=$(get_from_account_yml plex.token)
  status=401
  case "${token}" in
  "" | notfound | None | none) ;;
  *) status=$(plex_token_status "${token}") ;;
  esac

  if [ "${status}" != "401" ] && [ "${status}" != "403" ]; then
    if [ "${status}" != "200" ]; then
      echo >&2 "$(gettext "Impossible de vérifier le jeton Plex, il est conservé.") (HTTP ${status})"
      return 0
    fi
    [ -t 0 ] || return 0
    ident=$(get_from_account_yml plex.ident)
    [ "${ident}" != "notfound" ] || ident=""
    ident=${ident//[\"\\]/}
    [ "${SSDV2_HIDE_MARKERS:-}" = 1 ] || printf >&2 'SSDV2_PROMPT {"id": "plex.keep_account", "label": "Conserver le compte Plex actuel %s ?", "kind": "confirm", "secret": false, "default": "o"}\n' "${ident}"
    echo >&2 "$(gettext "Conserver le compte Plex actuel ? (O/n) ") ${ident}"
    read -r answer
    case "${answer}" in
    n | N) ;;
    *) return 0 ;;
    esac
    prefs="${SETTINGS_STORAGE}/docker/${USER}/plex/config/Library/Application Support/Plex Media Server/Preferences.xml"
    if grep -q 'PlexOnlineToken="' "${prefs}" 2>/dev/null; then
      echo >&2 "$(gettext "Attention : ce serveur reste rattaché à son compte actuel. Changer de compte ne le déplace pas.")"
    fi
  fi

  if [ ! -t 0 ]; then
    echo >&2 "$(gettext "Connexion Plex requise : lancez launch_service plex dans un terminal.")"
    return 3
  fi
  "${SETTINGS_SOURCE}/includes/config/scripts/plex_token.sh"
}

# Faux pour une application retirée du catalogue mais encore installée.
function app_has_definition() {
  [ -f "${SETTINGS_SOURCE}/includes/dockerapps/vars/$1.yml" ] && return 0
  [ "${2:-}" != source ] && [ -f "${SETTINGS_STORAGE}/vars/$1.yml" ] && return 0
  echo "$(gettext "Cette application n'est plus au catalogue : elle ne peut pas être réinstallée, rien n'a été modifié.") ($1)" >&2
  return 1
}

function relance_container() {
  line=$1
  local rc=0
  # Contrôle avant toute destruction : sans connexion possible, rien n'est supprimé.
  local PLEX_TOKEN_CHECKED=0
  if [ "${line}" = "plex" ]; then
    plex_ensure_token || return $?
    PLEX_TOKEN_CHECKED=1
  fi
  app_has_definition "${line}" || { pause; return 1; }
  log_write "Relance du container ${line}" >/dev/null 2>&1
  echo -e "\e[32m"$(gettext "Les volumes ne seront pas supprimés")"\e[0m" 
  echo -e "\e[32m"$(gettext "L'image sera mise à jour si nécessaire")"\e[0m" 
  img=$(docker inspect --format '{{.Image}}' "$line" 2>/dev/null)
  docker rm -f ${line} > /dev/null 2>&1
  [ -n "$img" ] && docker rmi "$img" > /dev/null 2>&1
  echo ""
  launch_service ${line} || rc=$?
  pause
  return ${rc}
}

# Recrée les conteneurs d'une application à l'identique en mettant l'image à
# jour, SANS rejouer le playbook de configuration (équivalent « docker pull &&
# recreate »). Utilisable par le menu, ssdv2ctl et la WebUI.
function update_container() {
  local app="$1"
  local helper="${SETTINGS_SOURCE}/includes/config/scripts/recreate_app_container.py"
  if [ ! -f "$helper" ]; then
    echo "Helper introuvable : $helper" >&2
    return 1
  fi
  # Python du venv SSDV2 s'il est exploitable (SDK docker), sinon python3 ambiant
  # (ex. conteneur WebUI où le venv hôte n'est pas exécutable).
  local py="python3"
  if [ -x "${SETTINGS_SOURCE}/venv/bin/python" ]; then
    py="${SETTINGS_SOURCE}/venv/bin/python"
  fi
  local conteneurs
  conteneurs=$(collect_app_containers "$app")
  if [ -z "${conteneurs}" ]; then
    echo "Aucun conteneur pour ${app}" >&2
    return 1
  fi
  local rc=0 c found=0
  while IFS= read -r c; do
    [ -z "${c}" ] && continue
    # collect_app_containers renvoie aussi des noms de convention (db-<app>…) :
    # on ne traite que les conteneurs qui existent réellement.
    if ! docker inspect "$c" >/dev/null 2>&1; then
      continue
    fi
    found=1
    echo "Mise à jour du conteneur ${c} (image seule, sans playbook)..."
    "$py" "$helper" "$c" || rc=1
  done <<< "${conteneurs}"
  if [ "${found}" -eq 0 ]; then
    echo "Aucun conteneur existant pour ${app}" >&2
    return 1
  fi
  return ${rc}
}

# Repli protégé de ssd_auth_chain (generique.yml) : OAuth2 Proxy s'il est entièrement
# configuré (oauth2proxy_enabled exige ces quatre clés), sinon l'authentification basique.
function auth_fallback_chain() {
  if account_has oauth2proxy.client && account_has oauth2proxy.secret &&
    account_has oauth2proxy.account && account_has oauth2proxy.openssl; then
    echo "chain-oauth2-proxy@file"
  else
    echo "chain-basic-auth@file"
  fi
}

# Labels « routeur supplémentaire public » d'une application : ceux dont la définition fixe
# littéralement chain-no-auth@file (suivi de Plausible, MCP de Baserow, torznab, relais…). Ils
# ne doivent jamais recevoir l'authentification choisie pour le routeur principal, même quand
# l'application est en « aucune » et que leur chaîne est alors identique à la sienne.
function app_public_router_labels() {
  local app="$1" f
  for f in "${SETTINGS_STORAGE%/}/vars/${app}.yml" \
    "${SETTINGS_SOURCE}/includes/dockerapps/vars/${app}.yml" \
    "${SETTINGS_SOURCE}/includes/dockerapps/pretasks/${app}.yml"; do
    [ -f "${f}" ] && grep -F "chain-no-auth@file" "${f}"
  done | grep -oE "traefik\.http\.routers\.${app}-[a-z0-9]+-rtr\.middlewares" | sort -u
  return 0
}

# Applique le type d'authentification d'une application en ne modifiant QUE le
# label Traefik du router principal (aucun playbook de configuration).
function apply_auth_label() {
  local app="$1"
  local helper="${SETTINGS_SOURCE}/includes/config/scripts/recreate_app_container.py"
  if [ ! -f "$helper" ]; then
    echo "Helper introuvable : $helper" >&2
    return 1
  fi
  local auth chain
  auth=$(get_from_account_yml "sub.${app}.auth")
  if [ -z "${auth}" ] || [ "${auth}" = "notfound" ]; then
    echo "Authentification absente de account.yml pour ${app}" >&2
    return 1
  fi
  case "${auth}" in
    basique)      chain="chain-basic-auth@file" ;;
    # « oauth » n'a de chaîne que si l'ancien service existe encore ; sinon même repli
    # que ssd_auth_chain, au lieu d'une chaîne absente (application inaccessible).
    oauth)
      if legacy_oauth_in_use; then chain="chain-oauth@file"; else chain=$(auth_fallback_chain); fi
      ;;
    authelia)     chain="chain-authelia@file" ;;
    oauth2-proxy) chain="chain-oauth2-proxy@file" ;;
    aucune)       chain="chain-no-auth@file" ;;
    # Valeur inconnue : même repli protégé que ssd_auth_chain.
    *)            chain=$(auth_fallback_chain) ;;
  esac
  local conteneurs
  conteneurs=$(collect_app_containers "$app")
  if [ -z "${conteneurs}" ]; then
    echo "Aucun conteneur pour ${app}" >&2
    return 1
  fi
  local label="traefik.http.routers.${app}-rtr.middlewares"
  local py="python3"
  if [ -x "${SETTINGS_SOURCE}/venv/bin/python" ]; then
    py="${SETTINGS_SOURCE}/venv/bin/python"
  fi
  local rc=0 c current found=0
  while IFS= read -r c; do
    [ -z "${c}" ] && continue
    current=$(docker inspect --format "{{ index .Config.Labels \"${label}\" }}" "$c" 2>/dev/null)
    if [ -z "${current}" ]; then
      echo "${c} : pas de router « ${app}-rtr », ignoré (label inchangé)"
      continue
    fi
    found=1
    echo "${c} : « ${current} » → « ${chain} »"
    # Routes supplémentaires de l'application (extra_routes, ex. ubooquity-admin-rtr) :
    # même authentification que le router principal (hors routers -api-rtr et routes
    # volontairement publiques : chaîne différente de celle du principal, ou fixée à
    # chain-no-auth@file dans les fichiers de l'application, voir app_public_router_labels).
    local extra_args=() extra_label publics
    publics=$(app_public_router_labels "${app}")
    while IFS= read -r extra_label; do
      [ -z "${extra_label}" ] && continue
      [ "$(docker inspect --format "{{ index .Config.Labels \"${extra_label}\" }}" "$c" 2>/dev/null)" = "${current}" ] || continue
      extra_args+=(--label "${extra_label}=${chain}")
    done < <(docker inspect --format '{{ range $k, $v := .Config.Labels }}{{ $k }}{{ println }}{{ end }}' "$c" 2>/dev/null \
      | grep -E "^traefik\.http\.routers\.${app}-[a-z0-9]+-rtr\.middlewares$" \
      | grep -v -x "traefik.http.routers.${app}-api-rtr.middlewares" \
      | grep -v -x -F -f <(printf '%s\n' "${publics}"))
    "$py" "$helper" "$c" --no-pull --label "${label}=${chain}" ${extra_args[@]+"${extra_args[@]}"} || rc=1
  done <<< "${conteneurs}"
  if [ "${found}" -eq 0 ]; then
    echo "Authentification de ${app} non appliquée : réinstaller l'application." >&2
    return 1
  fi
  return ${rc}
}

function oauth2_repair_run() {
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/oauth2_repair.py" repair --apply
}

# Vrai tant qu'un router de l'application demande encore « oauth » (router au nom
# particulier, que apply_auth_label laisse en l'état).
function app_uses_legacy_chain() {
  collect_app_containers "$1" |
    xargs -r docker inspect --format '{{ range .Config.Labels }}{{ println . }}{{ end }}' 2>/dev/null |
    grep -q 'chain-oauth@file'
}

# L'activation d'OAuth2 Proxy retire le service « oauth » et son sous-domaine :
# les applications qui l'utilisaient encore ne pourraient plus ouvrir de session.
function migrate_oauth_apps_to_proxy() {
  local app echecs=() bascule=0
  while IFS= read -r app <&3; do
    [ -n "${app}" ] && [ "${app}" != traefik ] || continue
    [ "$(get_from_account_yml "sub.${app}.auth")" = oauth ] || continue
    echo "$(gettext "Bascule vers OAuth2 Proxy :") ${app}"
    manage_account_yml "sub.${app}.auth" oauth2-proxy
    # Compte laissé sur oauth2-proxy même en échec : une réinstallation suffit.
    if apply_auth_label "${app}" && ! app_uses_legacy_chain "${app}"; then
      bascule=1
    else
      echecs+=("${app}")
    fi
  done 3< <(sqlite3 "${SETTINGS_SOURCE}/ssddb" "select name from applications;" 2>/dev/null)
  # Crée les routes API des applications dont les labels viennent de changer.
  [ "${bascule}" = 0 ] || oauth2_repair_run || return 1
  [ "${#echecs[@]}" -eq 0 ] && return 0
  echo "$(gettext "À réinstaller pour retrouver la connexion :") ${echecs[*]}" >&2
  return 1
}

function install_plextraktsync() {
  echo -e "\e[32m"$(gettext "Préparation pour le premier lancement de configuration")"\e[0m" 
  echo -e "\e[32m"$(gettext "Assurez vous d'avoir les api Trakt avant de continuer") "https://trakt.tv/oauth/applications/new)""\e[0m" 
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/roles/plextraktsync/tasks/main.yml
  pause
  /usr/local/bin/plextraktsync
  echo $(gettext "L'outil est installé et se lancera automatiquement toutes les heures")
  pause
}

function install_block_public_tracker() {
  echo -e "\e[32m"$(gettext "Block_public_tracker va bloquer les trackers publics (piratebay, etc...) sur votre machine au niveau réseau")"\e[0m"
  echo -e "\e[32m"$(gettext "Ces trackers ne seront plus accessibles")"\e[0m"
  pause
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/playbooks/block_public_tracker.yml
  echo -e "\e[32m"$(gettext "Block_public_tracker a été installé avec succès")"\e[0m"
  pause
}

function relance_tous_services() {
  sqlite3 ${SETTINGS_SOURCE}/ssddb <<EOF >$SERVICESPERUSER
select name from applications;
EOF
  sed -i '/traefik/d' $SERVICESPERUSER
  install_services
}

# Met à jour le venv (paquets Python, rôles Ansible) quand les fichiers de
# versions ont changé, par exemple après un git pull. Voir
# includes/config/scripts/ensure_python_deps.sh.
function ensure_python_deps() {
  bash "${SETTINGS_SOURCE}/includes/config/scripts/ensure_python_deps.sh"
}

function apply_patches() {
  # Marqueur partagé, stocké côté stockage : il est visible ET inscriptible
  # aussi bien en CLI que depuis la WebUI (qui monte ${SETTINGS_STORAGE}).
  # L'ancien emplacement ~/.config/ssd/patches n'était pas partagé avec le
  # conteneur WebUI et provoquait des réapplications à répétition.
  local marker="${SETTINGS_STORAGE}/conf/.ssdv2-patches"
  local legacy_marker="${HOME}/.config/ssd/patches"
  mkdir -p "$(dirname "${marker}")" 2>/dev/null

  # Reprise de l'historique existant lors du premier passage.
  if [ ! -f "${marker}" ] && [ -f "${legacy_marker}" ]; then
    cp "${legacy_marker}" "${marker}" 2>/dev/null || true
  fi

  # Si le marqueur n'est pas exploitable, on n'exécute rien : mieux vaut ne pas
  # patcher que rejouer les patchs en boucle à chaque action.
  if ! touch "${marker}" 2>/dev/null; then
    echo "⚠ Marqueur de patchs non inscriptible (${marker}) : patchs ignorés." >&2
    return 0
  fi

  shopt -s nullglob
  local patch_path patch rc
  for patch_path in "${SETTINGS_SOURCE}"/patches/*; do
    patch=$(basename "$patch_path")
    # Si on a demandé un patch spécifique
    if [ -n "$FORCE_PATCH" ] && [ "$FORCE_PATCH" != "1" ] && [ "$patch" != "$FORCE_PATCH" ]; then
      continue
    fi

    if grep -qxF -- "${patch}" "${marker}"; then
      if [ "$FORCE_PATCH" = "1" ] || [ "$FORCE_PATCH" = "$patch" ]; then
        echo "⚠ Réinstallation forcée du patch : ${patch}"
        rc=0
        bash "${SETTINGS_SOURCE}/patches/${patch}" >> "${SETTINGS_STORAGE}/conf/${patch}.log" 2>&1 || rc=$?
        # 75 : patch différé, voir plus bas.
        if [ "${rc}" -ne 0 ] && [ "${rc}" -ne 75 ]; then
          echo "⚠ Échec du patch : ${patch} (voir ${SETTINGS_STORAGE}/conf/${patch}.log)" >&2
          shopt -u nullglob
          return 1
        fi
      else
        # patch déjà appliqué → on ne fait rien
        :
      fi
    else
      # première installation du patch
      echo "✔ Application du patch : ${patch}"
      rc=0
      bash "${SETTINGS_SOURCE}/patches/${patch}" || rc=$?
      # 75 : le patch ne peut pas s'appliquer maintenant. Ni marqueur, ni
      # blocage des suivants ; il sera rejoué à la prochaine action.
      [ "${rc}" -eq 75 ] && continue
      if [ "${rc}" -ne 0 ]; then
        echo "⚠ Échec du patch : ${patch} ; il sera retenté à la prochaine action." >&2
        shopt -u nullglob
        return 1
      fi
      echo "${patch}" >>"${marker}"
    fi
  done
  shopt -u nullglob
}

function install_gluetun {
  source ${SETTINGS_SOURCE}/includes/config/scripts/gluetun.sh
  launch_service gluetun
}

function get_architecture() {
  architecture=$(dpkg --print-architecture)
  manage_account_yml system.arch "${architecture}"
}

function liste_perso() {
  echo -e "${CRED}-----------------------------------------------------------${CEND}"
  echo -e "${CCYAN}"$(gettext "Liste des applis déjà personnalisées")"${CEND}"                     
  echo -e "${CCYAN}"$(gettext "Vous pouvez à tout moment décider de modifier les fichiers")"${CEND}"
  echo -e "${CCYAN}"$(gettext "Réinitialiser ensuite le container")"${CEND}"                             
  echo -e "${CRED}-----------------------------------------------------------${CEND}"
  echo ""

  folder_path="${SETTINGS_STORAGE}/vars"
  files=$(find "$folder_path" -maxdepth 1 -type f -printf '%f\n' 2>/dev/null | sort)
  echo -e "\e[32m"$(gettext "Applications Personnalisées : ")"\e[0m"
  if [ -n "$files" ]; then
    echo -e "\e[36m$files\e[0m"
    echo
  else
    echo -e "\e[36m"$(gettext "Aucune application personnalisée.")"\e[0m"
    echo
  fi
}

function applis_perso_create() {
  clear
  logo
  liste_perso
  # Liste des fichiers déjà personnalisés

  echo -e "${CRED}-----------------------------------------------------------${CEND}"
  echo -e "${CCYAN}"ATTENTION !!"${CEND}"                     
  echo -e "${CCYAN}"$(gettext "Cette fonction va copier/créer les fichiers yml choisis")"${CEND}"                     
  echo -e "${CCYAN}"$(gettext "Afin de pouvoir les personnaliser")"${CEND}"
  echo -e "${CCYAN}"$(gettext "Mais ne lancera pas les services associés")"${CEND}"                             
  echo -e "${CRED}-----------------------------------------------------------${CEND}"
  echo ""

  # Nouvelle appli
  echo >&2 -n -e "\e[36m"$(gettext "Configurer une nouvelle application ? (y/n) : ")"\e[0m"
  read choice
  if [[ "$choice" = "Y" ]] || [[ "$choice" = "y" ]]; then
    echo >&2 -n -e "\e[36m"$(gettext "Nouvelle Appli à personnaliser : ")"\e[0m"
    read NOUVELLE
    echo ""
      echo -e "\e[32m"$(gettext "Application non référencée dans la base existante,")"\e[0m \e[36m${NOUVELLE}.yml\e[0m \e[32m"$(gettext "a été créée ds le dossier") "${SETTINGS_STORAGE}vars.\e[0m" 
      echo -e "\e[32m"$(gettext "Une fois personnalisée, elle s'installera à partir du menu Application perso")"\e[0m" 
      create_file "${SETTINGS_STORAGE}/vars/${NOUVELLE}.yml"
      cp "${SETTINGS_SOURCE}/includes/dockerapps/vars/exemple.yml" "${SETTINGS_STORAGE}vars/${NOUVELLE}.yml"
  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r
  fi  
}

function copie_applis() {
  rm -Rf "${SERVICESPERUSER}" >/dev/null 2>&1
  touch $SERVICESPERUSER
  jq -r '.selected_lines[] | split(" - ")[0] | gsub("\""; "")' output.json | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' > "$SERVICESPERUSER"
  echo -e "\e[36m##" $(gettext "Copie des fichiers dans le dossier vars") "##\e[0m"  
  while IFS= read -r line; do
    if [ -e "${SETTINGS_SOURCE}/includes/dockerapps/vars/${line}.yml" ]; then
      cp "${SETTINGS_SOURCE}/includes/dockerapps/vars/${line}.yml" "${SETTINGS_STORAGE}vars/${line}.yml"
      echo -e "\e[32m"$(gettext "Copie effectuée pour")"\e[0m \e[36m$line\e[0m" 
    else
      cp "${SETTINGS_SOURCE}/includes/dockerapps/${line}.yml" "${SETTINGS_STORAGE}vars/${line}.yml"
      echo -e "\e[32m"$(gettext "Copie effectuée pour")"\e[0m \e[36m$line\e[0m"
    fi
  done < "$SERVICESPERUSER"
  rm output.json
  rm $SERVICESPERUSER
  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r
}

function reinit_container() {
  clear
  logo
  liste_perso
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" reinit_container
}

# Action du menu : sélection interactive d'une application puis mise à jour
# « image seule » (voir update_container).
function maj_container() {
  clear
  logo
  liste_perso
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" maj_container
}

function install_applis() {
  clear
  logo
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" install_applis
  rm output.json
}

function suppression_applis() {
  clear  
  logo
  liste_perso
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" suppression_application
  pause
}

function relance_applis() {
  clear
  logo
  liste_perso
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" relance_applis
}

function sauvegarde_applis() {
  clear
  logo
  liste_perso
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" sauvegarde_applis
}

function install_applis_perso() {
  clear
  logo
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" install_applis_perso
  pause
}

function create_applis_perso() {
  clear
  logo
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/generique_python.py" create_applis_perso
}

function translation() {
  for f in ${SETTINGS_SOURCE}/i18n/*.po; do
    [[ -e "$f" ]] || break # handle the case of no *.po files
    temp=$(basename $f)
    short="${temp:0:2}"
    mkdir -p "i18n/${short}/LC_MESSAGES"
    msgfmt -o "${SETTINGS_SOURCE}/i18n/${short}/LC_MESSAGES/ks.mo" "${SETTINGS_SOURCE}/i18n/${short}.po"
    echo "$(gettext "Generation") ${short} $(gettext "terminée")"
  done
  echo " == $(gettext "Génération des traductions terminées") =="
}

function decypharr() {
launch_service decypharr
}
