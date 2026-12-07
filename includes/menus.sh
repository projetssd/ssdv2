# shellcheck shell=bash

menu_ajout_supp_applis() {
  clear
  manage_apps
}


menu_secu_system_oauth2() {
  clear
  echo ""
  get_architecture
  "${SETTINGS_SOURCE}/includes/config/scripts/oauth.sh"
}


menu_secu_system_oauth2_proxy() {
  clear
  echo ""
  get_architecture
  "${SETTINGS_SOURCE}/includes/config/scripts/oauth2-proxy.sh"
}


menu_secu_system_oauth2_status() {
  clear
  logo
  echo -e "${CCYAN}"$(gettext "DIAGNOSTIC OAUTH2 PROXY")"${CEND}"
  echo -e "${CRED}-------------------------------------${CEND}"
  echo ""
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/oauth2_repair.py" status
  echo ""
  read -r -p "$(gettext "Appuyer sur ENTRÉE pour continuer")" _
}


menu_secu_system_oauth2_repair() {
  clear
  logo
  echo -e "${CCYAN}"$(gettext "RÉPARATION OAUTH2 PROXY")"${CEND}"
  echo -e "${CRED}-------------------------------------${CEND}"
  echo ""
  echo "$(gettext "Cette opération met à jour oauth2-proxy et les règles Traefik.")"
  echo "$(gettext "Une brève interruption des applications protégées est possible.")"
  echo "$(gettext "Une sauvegarde est créée avant toute modification.")"
  echo ""
  read -r -p "$(gettext "Appliquer les correctifs OAuth2 ? (y/N) ")" answer
  case "${answer,,}" in
    y|yes|o|oui)
      echo ""
      python3 "${SETTINGS_SOURCE}/includes/config/scripts/oauth2_repair.py" repair --apply
      ;;
    *)
      echo "$(gettext "Annulé.")"
      ;;
  esac
  echo ""
  read -r -p "$(gettext "Appuyer sur ENTRÉE pour continuer")" _
}


menu_install_authelia() {
  clear
  logo
  echo -e "${CRED}-------------------------------------${CEND}"
  echo -e "${CCYAN}"$(gettext "INSTALLATION AUTHELIA")"${CEND}"
  echo -e "${CRED}-------------------------------------${CEND}"


  # Installation Authelia
  launch_service authelia


  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo -e "${CRED}"$(gettext "Réinitialiser manuellement les applis qui seront")"${CEND}"
  echo -e "${CRED}"$(gettext "Concernées par l'authentification Authelia") "${CEND}"
  echo -e "${CRED}"$(gettext "Choix 1 puis 3 dans le menu")                     "${CEND}"


  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo ""
  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo -e "${CCYAN}"    IMPORTANT:  $(gettext "Avant la 1ere connexion")"${CEND}"
  echo -e "${CCYAN}"        - $(gettext "Nettoyer l'historique de votre navigateur")"${CEND}"
  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo ""
  echo -e "\n $(gettext "Appuyer sur") ${CCYAN}[$(gettext "ENTREE")]${CEND} $(gettext "pour continuer")"
  read -r
}


menu_ajout_users_authelia() {
  clear
  logo
  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo -e "${CRED}"$(gettext "Ajout Utilisateurs Authelia")                     "${CEND}"
  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo ""
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/add_users_authelia.yml"
  docker restart authelia >/dev/null 2>&1
  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r
}


menu_suppression_utilisateur_authelia() {
  clear
  logo
  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo -e "${CRED}"$(gettext "Suppression Utilisateurs Authelia")               "${CEND}"
  echo -e "${CRED}---------------------------------------------------------------${CEND}"
  echo ""
  local tempfile
  tempfile=$(mktemp)
  grep displayname "${SETTINGS_STORAGE}/docker/${USER}/authelia/users.yml" | cut -d: -f2 | tr -d '"' | cat -n | sed 's/[ ]\+/ /g' | tr " " " " | tr "\t" " " > "$tempfile"
  while read -r LIGNE
  do echo -e "${CCYAN}"$LIGNE"${CEND}"
  done < "$tempfile"
  echo ""
  echo >&2 -n -e "${CCYAN}"$(gettext "Choisir le numéro de l'utilisateur :") "${CEND}"
  read -r NUMERO_LIGNE
  UTILISATEUR=$(sed -n "${NUMERO_LIGNE}p" "$tempfile" | cut -d ' ' -f 4)
  sed -i "/##${UTILISATEUR}##/,/##${UTILISATEUR}##/d" "${SETTINGS_STORAGE}/docker/${USER}/authelia/users.yml"
  rm -f "$tempfile"
  echo ""
  echo -e "\e[32m"$(gettext "L'utilisateur ${UTILISATEUR} a été supprimé")"\e[0m"
  docker restart authelia >/dev/null 2>&1
  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r
}


menu_secu_system_ajout_adresse_oauth2() {
  clear
  logo
  echo ""
  echo >&2 -n -e "${BWHITE}"$(gettext "Compte(s) Gmail utilisé(s), séparés d'une virgule si plusieurs :")"${CEND}"
  read email
  manage_account_yml oauth.account "$email"
  if ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/oauth.yml"; then
    echo -e "${CGREEN}---------------------------------------------------------------${CEND}"
    echo -e "${CGREEN}     "$(gettext "MISE A JOUR EFFECTUEE AVEC SUCCES")"  ${CEND}"
    echo -e "${CGREEN}---------------------------------------------------------------${CEND}"
  else
    echo -e "${CRED}---------------------------------------------------------------${CEND}"
    echo -e "${CRED}     /!\ "$(gettext "ECHEC DE LA MISE A JOUR : le service oauth n'a pas été redéployé")" /!\  ${CEND}"
    echo -e "${CRED}---------------------------------------------------------------${CEND}"
  fi


  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r
}


menu_secu_systeme_iptables() {
  clear
  echo ""
  ${SETTINGS_SOURCE}/includes/config/scripts/iptables.sh
}


menu_secu_systeme_cloudflare() {
  ${SETTINGS_SOURCE}/includes/config/scripts/cloudflare.sh
}


menu_change_domaine() {
  clear
  echo ""
  ${SETTINGS_SOURCE}/includes/config/scripts/domain.sh
}


menu_change_sous_domaine() {
  ansible-playbook ${SETTINGS_SOURCE}/includes/dockerapps/templates/ansible/ansible.yml
  SERVICESPERUSER="$SERVICESUSER${USER}"
  #SEEDUSER=$(cat ${TMPNAME})
  rm ${TMPNAME}
  rm ${SETTINGS_STORAGE}/conf/* >/dev/null 2>&1
  subdomain


  grep "plex" $SERVICESPERUSER >/dev/null 2>&1
  if [ $? -eq 0 ]; then
    ansible-playbook ${SETTINGS_SOURCE}/includes/dockerapps/vars/plex.yml
    sed -i "/plex/d" $SERVICESPERUSER >/dev/null 2>&1
  fi


  install_services
  echo $(gettext "Changement effectué")
  echo ""
  echo -e "\n $(gettext "Appuyer sur") ${CCYAN}[$(gettext "ENTREE")]${CEND} $(gettext "pour continuer")"
  read -r
}


menu_gestion_rtorrent_cleaner() {
  clear
  echo ""
  install-rtorrent-cleaner
  docker run -it --rm -v /home/${USER}/local/rutorrent:/home/${USER}/local/rutorrent -v /run/php:/run/php magicalex/rtorrent-cleaner
  pause
}


menu_gestion_ufw() {
  clear
  install_ufw
}


menu_gestion_backup() {
  clear
  echo -e " ${BLUE}*" $(gettext "Configuration du Backup")"${NC}"
  echo ""
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/roles/backup/tasks/main.yml
  echo -e "\n"$(gettext "Appuyer sur")"${CCYAN} ["$(gettext "ENTREE")"]${CEND}" $(gettext "pour continuer")
  read -r


}


menu_gestoutils_autoscan() {
  clear
  echo ""
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/roles/autoscan/tasks/main.yml
  pause
}


menu_gestoutils_kometa() {
  clear
  echo""
  ansible-playbook ${SETTINGS_SOURCE}/includes/config/roles/kometa/tasks/main.yml
  pause
}

menu_manage_apps_auth() {

clear

logo

echo -e "${BLUE}### GESTION DE L'AUTHENTIFICATION DES APPLICATIONS ###${NC}"

echo ""

# Vérifier que le script Python existe
if [ ! -f "${SETTINGS_SOURCE}/includes/config/scripts/manage_auth.py" ]; then
    echo -e "${CRED}❌ Script manage_auth.py introuvable${CEND}"
    echo -e "${CCYAN}Chemin attendu: ${SETTINGS_SOURCE}/includes/config/scripts/manage_auth.py${CEND}"
    echo ""
    echo -e "${BWHITE}ENTER pour continuer${CEND}"
    read -r
    return 1
fi

# Vérifier que le venv Python existe
if [ ! -f "${SETTINGS_SOURCE}/venv/bin/activate" ]; then
    echo -e "${CRED}❌ Environnement Python virtuel introuvable${CEND}"
    echo ""
    echo -e "${BWHITE}ENTER pour continuer${CEND}"
    read -r
    return 1
fi

# Activer le venv et lancer le script Python
source "${SETTINGS_SOURCE}/venv/bin/activate"

python3 "${SETTINGS_SOURCE}/includes/config/scripts/manage_auth.py"

deactivate

echo ""

echo -e "${BWHITE}ENTER pour continuer${CEND}"

read -r

}


function ajout_app_seedbox() {
  echo ""
  choose_services
  install_services
  echo -e "\e[32m"$(gettext "Installations terminées")"\e[0m" 
  pause
}


function menu_suppression_application() {
  line=$1
  # Sans second argument : demande si les données doivent être conservées.
  suppression_appli "${line}"
  pause
  affiche_menu_db
}


function menu_reinit_container() {
  line=$1
  log_write "Reinit du container ${line}" >/dev/null 2>&1
  echo -e "\e[32m"$(gettext "Les volumes ne seront pas supprimés")"\e[0m"


  # suppression_appli retire déjà les volumes anonymes de l'app (FIX-07) ;
  # plus de nettoyage global des volumes non utilisés de la machine.
  suppression_appli "${line}" 0
  rm -f "${SETTINGS_STORAGE}/conf/${line}.yml"
  rm -f "${SETTINGS_STORAGE}/vars/${line}.yml"
  echo ""
  echo ${line} >>$SERVICESPERUSER
  if [[ "${line}" = zurg ]]; then
    launch_service ${line}
    ansible-playbook "${SETTINGS_SOURCE}/includes/config/roles/rclone/tasks/main.yml"
  else
    launch_service ${line}
  fi
  checking_errors $?
  echo ""
  echo -e "${BLUE}### ${line}" $(gettext "a été Réinitialisé") "###${NC}"
  echo ""
  echo ""
  echo -e "\n $(gettext "Appuyer sur") ${CCYAN}[$(gettext "ENTREE")]${CEND} $(gettext "pour continuer")"
  read -r
}


function menu_maj_container() {
  line=$1
  log_write "Mise à jour du container ${line}" >/dev/null 2>&1
  echo -e "\e[32m"$(gettext "Mise à jour de l'image (sans réinstallation)")"\e[0m"
  echo -e "\e[32m"$(gettext "Les volumes ne seront pas supprimés")"\e[0m"
  echo ""
  update_container "${line}"
  checking_errors $?
  echo ""
  echo -e "${BLUE}### ${line}" $(gettext "a été mis à jour") "###${NC}"
  echo ""
  echo -e "\n $(gettext "Appuyer sur") ${CCYAN}[$(gettext "ENTREE")]${CEND} $(gettext "pour continuer")"
  read -r
}


function menu_diagnostic_nettoyage() {
  clear
  logo
  echo -e "${BLUE}### DIAGNOSTIC / NETTOYAGE ###${NC}"
  echo ""

  local db="${SETTINGS_SOURCE}/ssddb"
  local conf="${SETTINGS_STORAGE}/conf"
  local apps
  mapfile -t apps < <(sqlite3 "$db" "select name from applications;" 2>/dev/null)

  echo "-- Registres conteneurs manquants --"
  local missing=0
  local a
  for a in "${apps[@]}"; do
    # traefik n'a pas de registre applicatif (géré à part)
    [ "$a" = "traefik" ] && continue
    if [ ! -s "${conf}/${a}.containers" ]; then
      echo "   ${a}"
      missing=$((missing + 1))
    fi
  done
  [ "$missing" -eq 0 ] && echo "   aucun"

  echo ""
  echo "-- Conteneurs orphelins (label ssdv2.app sans application en base) --"
  local name label
  local orphans=()
  while read -r name label; do
    [ -z "$name" ] && continue
    printf '%s\n' "${apps[@]}" | grep -qx "$label" || orphans+=("$name")
  done < <(docker ps -a --filter label=ssdv2.app --format '{{.Names}} {{.Label "ssdv2.app"}}' 2>/dev/null)
  if [ ${#orphans[@]} -eq 0 ]; then
    echo "   aucun"
  else
    printf '   %s\n' "${orphans[@]}"
  fi

  echo ""
  echo "-- Volumes anonymes orphelins --"
  local nvol
  nvol=$(docker volume ls -qf dangling=true | wc -l)
  echo "   ${nvol}"

  echo ""
  local resp
  if [ "$missing" -gt 0 ]; then
    read -rp "Régénérer les registres manquants ? (y/n) : " resp
    [[ "$resp" == "y" ]] && bash "${SETTINGS_SOURCE}/patches/20260916_backfill_registries"
  fi
  if [ ${#orphans[@]} -gt 0 ]; then
    read -rp "Supprimer les conteneurs orphelins listés ? (y/n) : " resp
    [[ "$resp" == "y" ]] && docker rm -f -v "${orphans[@]}"
  fi
  if [ "$nvol" -gt 0 ]; then
    read -rp "Supprimer les volumes anonymes orphelins ? (y/n) : " resp
    if [[ "$resp" == "y" ]]; then
      docker volume ls -qf dangling=true | xargs -r docker volume rm -f
    fi
  fi

  pause
}

# BEGIN decypharrgate
# Menu de gestion de la cache gate decypharr (Sonarr v5).
if [ -f "${SETTINGS_SOURCE}/includes/menus-decypharrgate.sh" ]; then
  # shellcheck source=menus-decypharrgate.sh
  source "${SETTINGS_SOURCE}/includes/menus-decypharrgate.sh"
fi
# END decypharrgate

# BEGIN phpcve
# Menu d'audit et de remediation des CVE PHP2Shell.
if [ -f "${SETTINGS_SOURCE}/includes/menus-phpcve.sh" ]; then
  # shellcheck source=menus-phpcve.sh
  source "${SETTINGS_SOURCE}/includes/menus-phpcve.sh"
fi
# END phpcve

# BEGIN plexcve
# Menu d'audit et de remediation Plex2Shell.
if [ -f "${SETTINGS_SOURCE}/includes/menus-plexcve.sh" ]; then
  # shellcheck source=menus-plexcve.sh
  source "${SETTINGS_SOURCE}/includes/menus-plexcve.sh"
fi
# END plexcve


menu_installer_parcours() {
  clear
  bash "${SETTINGS_SOURCE}/includes/stacks.sh"
  echo ""
  read -r -p "$(gettext "Appuyer sur ENTRÉE pour continuer")" _
}
