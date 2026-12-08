#!/bin/bash
# Changement de nom de domaine, sans réinstallation des applications.
#
# Les conteneurs qui contiennent l'ancien domaine sont recréés à l'identique
# (mêmes images, volumes, réseaux, réglages) avec le nouveau domaine, par
# includes/config/scripts/domain_migrate.py. Aucune question d'installation
# n'est posée. Voir docs/change-domain.md.
source "${SETTINGS_SOURCE}/profile.sh"

clear
logo

echo -e "${CRED}----------------------------------------------${CEND}"
echo -e "${CCYAN}$(gettext "Changement du nom de Domaine")${CEND}"
echo -e "${CRED}----------------------------------------------${CEND}"
echo ""

SCRIPTS_DIR="${SETTINGS_SOURCE}/includes/config/scripts"
STORAGE="${SETTINGS_STORAGE%/}"
JOURNAL="${STORAGE}/conf/domain-change.json"
BACKUP_DIR="${STORAGE}/conf/domain-change-backup"
ACCOUNT_BACKUP="${STORAGE}/conf/domain-change-account.bak"
RULES_DIR="${STORAGE}/docker/traefik/rules"
SCAN_DIR="${STORAGE}/docker"

# Dossier privé pour les fichiers de paramètres temporaires (supprimé en
# sortie, même en cas d'interruption).
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ssdv2-domain-XXXXXX") || exit 1
chmod 700 "${WORK_DIR}"
trap 'rm -rf "${WORK_DIR}"' EXIT

press_enter() {
  echo -e "\n$(gettext "Appuyer sur")${CCYAN} [$(gettext "ENTREE")]${CEND} $(gettext "pour continuer")"
  read -r
}

# Question oui/non. $1 = question, $2 = réponse par défaut (o ou n).
ask_yes_no() {
  local reply default="${2:-n}"
  echo >&2 -n -e "${BWHITE}$1 (o/n) [${default}] : ${CEND}"
  read -r reply
  reply="${reply:-${default}}"
  case "${reply,,}" in
    o|oui|y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

if [ -f /.dockerenv ]; then
  echo -e "${CRED}$(gettext "Le changement de domaine doit être lancé depuis le terminal du serveur, pas depuis l'interface Web.")${CEND}"
  press_enter
  exit 1
fi
if [ ! -t 0 ]; then
  echo -e "${CRED}$(gettext "Le changement de domaine doit être lancé depuis un terminal interactif.")${CEND}"
  exit 1
fi

# ---------------------------------------------------------------------------
# Appels aux scripts Python (paramètres dans un fichier JSON 0600 : les
# identifiants n'apparaissent jamais en ligne de commande)
# ---------------------------------------------------------------------------

# $1 = JSON ; affiche le chemin du fichier créé
write_config() {
  local file
  file=$(mktemp "${WORK_DIR}/config-XXXXXX") || return 1
  chmod 600 "${file}"
  printf '%s' "$1" >"${file}"
  printf '%s' "${file}"
}

# $1 = commande (plan, apply, rollback, finish, scan) ; JSON sur stdout
migrate() {
  local config rc
  config=$(write_config "$(jq -n \
    --arg old "${OLD_DOMAIN}" --arg new "${NEW_DOMAIN}" \
    --arg journal "${JOURNAL}" --arg rules "${RULES_DIR}" \
    --arg scan "${SCAN_DIR}" --arg backup "${BACKUP_DIR}" \
    --argjson set_env "${SET_ENV_JSON}" \
    '{old: $old, new: $new, journal: $journal, rules_dir: $rules, scan_dir: $scan, backup_dir: $backup, set_env: $set_env}')") || return 1
  python3 "${SCRIPTS_DIR}/domain_migrate.py" "$1" --config "${config}"
  rc=$?
  rm -f "${config}"
  return ${rc}
}

# $1 = mode (preflight, create, cleanup), $2 = domaine, $3.. = noms DNS
cloudflare_call() {
  local mode="$1" domain="$2" config rc
  shift 2
  config=$(write_config "$(jq -n \
    --arg login "${CF_LOGIN}" --arg api "${CF_API}" \
    --arg domain "${domain}" --arg old "${OLD_DOMAIN}" --arg ip "${IPV4}" \
    --arg new_domain "${NEW_DOMAIN}" \
    --argjson names "$(json_array_from_lines "$@")" \
    '{login: $login, api: $api, domain: $domain, old_domain: $old, ip: $ip, new_domain: $new_domain, names: $names}')") || return 1
  python3 "${SCRIPTS_DIR}/cloudflare_domain.py" "${mode}" --config "${config}"
  rc=$?
  rm -f "${config}"
  return ${rc}
}

account_value() {
  local value
  value=$(get_from_account_yml "$1")
  [ "${value}" = "notfound" ] && value=""
  printf '%s' "${value}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

# ---------------------------------------------------------------------------
# Bilan, finalisation, annulation
# ---------------------------------------------------------------------------

rollback_all() {
  local result
  echo ""
  echo -e " ${BWHITE}* $(gettext "Remise en place des anciens conteneurs")${NC}"
  if ! result=$(migrate rollback); then
    echo -e "${CRED}$(gettext "L'annulation a rencontré une erreur. Relancez le changement de domaine pour réessayer.")${CEND}"
    return 1
  fi
  printf '%s\n' "${result}" | jq -r '.errors[]? | "  - " + .name + " : " + .error'
  if [ -f "${ACCOUNT_BACKUP}" ]; then
    cp -p "${ACCOUNT_BACKUP}" "${ANSIBLE_VARS}" && rm -f "${ACCOUNT_BACKUP}"
  fi
  update_seedbox_param "domain" "${OLD_DOMAIN}"
  echo -e "${CCYAN}$(gettext "Annulation terminée : l'ancien domaine est de nouveau utilisé.")${CEND}"
}

finish_all() {
  local result
  if ! result=$(migrate finish); then
    echo -e "${CRED}$(gettext "Impossible de supprimer les anciens conteneurs. Relancez le changement de domaine pour réessayer.")${CEND}"
    return 1
  fi
  printf '%s\n' "${result}" | jq -r '.errors[]? | "  - " + .name + " : " + .error'
  rm -f "${ACCOUNT_BACKUP}"
  echo -e "${GREEN}$(gettext "Anciens conteneurs supprimés.")${CEND}"
}

show_report() {
  local result="$1" failed pending files

  echo ""
  echo -e "${CRED}------------------------------------------------${CEND}"
  echo -e "${BLUE}$(gettext "Conteneurs mis à jour :") $(printf '%s' "${result}" | jq '.done | length')${CEND}"
  printf '%s\n' "${result}" | jq -r '.warnings[]? | "  ! " + .name + " : " + .warning'

  failed=$(printf '%s' "${result}" | jq '.failed | length')
  pending=$(printf '%s' "${result}" | jq '.pending | length')
  if [ "${failed}" -gt 0 ]; then
    echo -e "${CRED}$(gettext "Conteneurs en échec (remis dans leur état d'origine, avec l'ancien domaine) :")${CEND}"
    printf '%s\n' "${result}" | jq -r '.failed[] | "  - " + .name + " : " + .error'
  fi
  if [ "${pending}" -gt 0 ]; then
    echo -e "${YELLOW}$(gettext "Conteneurs non traités :")${CEND} $(printf '%s' "${result}" | jq -r '.pending | join(", ")')"
  fi
  echo -e "${CRED}------------------------------------------------${CEND}"

  files=$(migrate scan | jq -r '.files[]?' 2>/dev/null)
  if [ -n "${files}" ]; then
    echo ""
    echo -e "${YELLOW}$(gettext "Fichiers de réglages qui contiennent encore l'ancien domaine (à vérifier dans les applications concernées) :")${CEND}"
    printf '%s\n' "${files}" | sed 's/^/  - /'
  fi

  echo ""
  if [ "$(account_value oauth_type)" = "oauth2-proxy" ]; then
    echo -e "${CCYAN}$(gettext "Action requise : mettre à jour l'URI de redirection Google OAuth2 :")${CEND}"
    echo "  https://oauth2-proxy.${NEW_DOMAIN}/oauth2/callback"
  elif legacy_oauth_in_use; then
    echo -e "${CCYAN}$(gettext "Action requise : mettre à jour l'URI de redirection Google OAuth2 :")${CEND}"
    echo "  https://oauth.${NEW_DOMAIN}/_oauth"
  fi
  if [ "$(account_value sub.traefik.auth)" = "authelia" ]; then
    echo -e "${CCYAN}$(gettext "Action requise : vérifier la configuration Authelia (domaine, cookies, URL de redirection).")${CEND}"
  fi
  echo -e "${CCYAN}$(gettext "Les certificats HTTPS du nouveau domaine sont demandés automatiquement par Traefik ; cela peut prendre quelques minutes.")${CEND}"
}

cleanup_old_dns() {
  local result="$1" output
  local -a old_names=()
  mapfile -t old_names < <(printf '%s' "${result}" | jq -r --arg new "${NEW_DOMAIN}" --arg old "${OLD_DOMAIN}" \
    '.hosts[]? | if . == $new then $old else (rtrimstr("." + $new) + "." + $old) end')
  [ ${#old_names[@]} -gt 0 ] || return 0
  echo ""
  if ! ask_yes_no "$(gettext "Supprimer les anciens enregistrements DNS Cloudflare de") ${OLD_DOMAIN} ?" n; then
    return 0
  fi
  if output=$(cloudflare_call cleanup "${OLD_DOMAIN}" "${old_names[@]}"); then
    printf '%s\n' "${output}" | jq -r '.deleted[]? | "  - supprimé : " + .'
    printf '%s\n' "${output}" | jq -r '.failed[]? | "  - échec : " + .name + " (" + .error + ")"'
  else
    echo -e "${YELLOW}$(gettext "Nettoyage DNS impossible ; les anciens enregistrements restent en place.")${CEND}"
  fi
}

# Fin de migration : bilan puis choix de l'utilisateur.
conclude() {
  local result="$1" failed pending
  show_report "${result}"
  failed=$(printf '%s' "${result}" | jq '.failed | length')
  pending=$(printf '%s' "${result}" | jq '.pending | length')

  echo ""
  if [ "${failed}" -gt 0 ] || [ "${pending}" -gt 0 ]; then
    if ask_yes_no "$(gettext "Des conteneurs n'ont pas pu être mis à jour. Annuler toute la migration et revenir à l'ancien domaine ?")" n; then
      rollback_all
      return
    fi
    echo -e "${YELLOW}$(gettext "Les applications en échec pourront être réinstallées depuis le menu : elles utiliseront le nouveau domaine.")${CEND}"
  fi

  echo -e "${CCYAN}$(gettext "Vérifiez vos applications avec le nouveau domaine avant de valider.")${CEND}"
  echo -e "${CCYAN}$(gettext "Les anciens conteneurs sont conservés (arrêtés) tant que vous ne validez pas.")${CEND}"
  if ask_yes_no "$(gettext "Tout fonctionne : supprimer définitivement les anciens conteneurs ?")" n; then
    finish_all
    if [ "${CF_ENABLED}" = "1" ]; then
      cleanup_old_dns "${result}"
    fi
  else
    echo -e "${CCYAN}$(gettext "Relancez « Changement de Domaine » plus tard pour valider ou annuler la migration.")${CEND}"
  fi
}

# ---------------------------------------------------------------------------
# État actuel
# ---------------------------------------------------------------------------

OLD_DOMAIN=$(account_value user.domain)
NEW_DOMAIN=""
CF_LOGIN=$(account_value cloudflare.login)
CF_API=$(account_value cloudflare.api)
CF_ENABLED=0
if [ -n "${CF_LOGIN}" ] && [ -n "${CF_API}" ]; then
  CF_ENABLED=1
fi
SET_ENV_JSON='{}'
IPV4=$(account_value network.ipv4)

# Migration déjà en cours : reprendre, valider ou annuler.
if [ -f "${JOURNAL}" ]; then
  OLD_DOMAIN=$(jq -r '.old' "${JOURNAL}")
  NEW_DOMAIN=$(jq -r '.new' "${JOURNAL}")
  echo -e "${YELLOW}$(gettext "Un changement de domaine est en cours :") ${OLD_DOMAIN} -> ${NEW_DOMAIN}${CEND}"
  echo ""
  echo "  1) $(gettext "Continuer / valider la migration")"
  echo "  2) $(gettext "Tout annuler et revenir à l'ancien domaine")"
  echo "  3) $(gettext "Quitter sans rien changer")"
  echo >&2 -n -e "${BWHITE}$(gettext "Votre choix") [1] : ${CEND}"
  read -r choice
  case "${choice:-1}" in
    1)
      if RESULT=$(migrate apply); then
        conclude "${RESULT}"
      else
        echo -e "${CRED}$(gettext "La migration a rencontré une erreur.")${CEND}"
      fi
      ;;
    2) rollback_all ;;
    *) ;;
  esac
  press_enter
  exit 0
fi

# ---------------------------------------------------------------------------
# 1. Nouveau domaine
# ---------------------------------------------------------------------------

if [ -z "${OLD_DOMAIN}" ]; then
  echo -e "${CRED}$(gettext "Aucun domaine actuel n'est enregistré : rien à changer.")${CEND}"
  press_enter
  exit 1
fi

echo -e " ${BWHITE}$(gettext "Domaine actuel :") ${OLD_DOMAIN}${NC}"
while :; do
  echo >&2 -n -e "${BWHITE}$(gettext "Nouveau domaine :") ${CEND}"
  read -r raw_domain || exit 1
  NEW_DOMAIN=$(normalize_domain_name "${raw_domain}")
  if ! validate_domain_name "${NEW_DOMAIN}"; then
    echo -e "  ${CRED}$(gettext "Domaine invalide. Exemple attendu : exemple.fr (sans https:// ni /).")${CEND}"
    continue
  fi
  if [ "${NEW_DOMAIN}" = "${OLD_DOMAIN}" ]; then
    echo -e "  ${YELLOW}$(gettext "C'est déjà le domaine actuel. Aucun changement.")${CEND}"
    press_enter
    exit 0
  fi
  break
done

# ---------------------------------------------------------------------------
# 2. Simulation (aucune modification)
# ---------------------------------------------------------------------------

echo ""
echo -e " ${BWHITE}* $(gettext "Analyse des conteneurs (aucune modification)...")${NC}"
if ! PLAN=$(migrate plan); then
  echo -e "${CRED}$(gettext "Analyse impossible (Docker est-il accessible ?).")${CEND}"
  press_enter
  exit 1
fi
mapfile -t HOSTS < <(printf '%s' "${PLAN}" | jq -r '.hosts[]')

# ---------------------------------------------------------------------------
# 3. DNS
# ---------------------------------------------------------------------------

stocke_public_ip >/dev/null
IPV4=$(account_value network.ipv4)
if ! [[ "${IPV4}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  echo -e "${CRED}$(gettext "Impossible de déterminer l'adresse IPv4 publique du serveur.")${CEND}"
  press_enter
  exit 1
fi

if [ "${CF_ENABLED}" = "1" ]; then
  echo -e " ${BWHITE}* $(gettext "Vérification de l'accès Cloudflare au nouveau domaine...")${NC}"
  OLD_CF_LOGIN="${CF_LOGIN}"
  OLD_CF_API="${CF_API}"
  until cloudflare_call preflight "${NEW_DOMAIN}" >/dev/null; do
    echo -e "  ${YELLOW}$(gettext "Ces identifiants Cloudflare ne donnent pas accès à") ${NEW_DOMAIN}.${CEND}"
    if ! ask_yes_no "$(gettext "Saisir d'autres identifiants Cloudflare ?")" o; then
      echo -e "${CCYAN}$(gettext "Changement annulé.")${CEND}"
      press_enter
      exit 1
    fi
    echo >&2 -n -e "${BWHITE}$(gettext "Email Cloudflare :") ${CEND}"
    read -r CF_LOGIN
    echo >&2 -n -e "${BWHITE}$(gettext "Clé API Cloudflare :") ${CEND}"
    read -rs CF_API
    echo ""
  done
  echo -e "  ${GREEN}$(gettext "Accès Cloudflare vérifié.")${CEND}"
  if [ "${CF_LOGIN}" != "${OLD_CF_LOGIN}" ] || [ "${CF_API}" != "${OLD_CF_API}" ]; then
    # Traefik utilise ces identifiants pour obtenir ses certificats.
    SET_ENV_JSON=$(jq -n --arg l "${CF_LOGIN}" --arg a "${CF_API}" '{CF_API_EMAIL: $l, CF_API_KEY: $a}')
    PLAN=$(migrate plan) || exit 1
  fi
else
  if ! command -v dig >/dev/null 2>&1; then
    echo -e "${CRED}$(gettext "La commande dig est nécessaire (paquet dnsutils).")${CEND}"
    press_enter
    exit 1
  fi
  echo -e " ${BWHITE}* $(gettext "Vérification des adresses du nouveau domaine...")${NC}"
  MISSING=()
  for host in "${HOSTS[@]}"; do
    if ! dig +short A "${host}" @1.1.1.1 2>/dev/null | grep -qxF "${IPV4}"; then
      MISSING+=("${host}")
    fi
  done
  if [ ${#MISSING[@]} -gt 0 ]; then
    echo -e "${CRED}$(gettext "Ces adresses ne pointent pas encore vers votre serveur") (${IPV4}) :${CEND}"
    printf '  - %s\n' "${MISSING[@]}"
    echo -e "${CCYAN}$(gettext "Créez-les chez votre fournisseur de domaine (enregistrements A, ou un joker *), attendez qu'elles fonctionnent, puis relancez.")${CEND}"
    press_enter
    exit 1
  fi
  echo -e "  ${GREEN}$(gettext "Toutes les adresses pointent vers le serveur.")${CEND}"
fi

# ---------------------------------------------------------------------------
# 4. Résumé et confirmation
# ---------------------------------------------------------------------------

COUNT=$(printf '%s' "${PLAN}" | jq '.containers | length')
echo ""
echo -e "${BLUE}$(gettext "Ancien domaine :") ${OLD_DOMAIN}${CEND}"
echo -e "${BLUE}$(gettext "Nouveau domaine :") ${NEW_DOMAIN}${CEND}"
echo -e "${BLUE}$(gettext "Conteneurs qui seront recréés à l'identique avec le nouveau domaine :") ${COUNT}${CEND}"
printf '%s\n' "${PLAN}" | jq -r '.containers[] | "  - " + .name + (if .reason != "domaine" then " (" + .reason + ")" else "" end)'
RULES=$(printf '%s' "${PLAN}" | jq -r '.rule_files[]?')
if [ -n "${RULES}" ]; then
  echo -e "${BLUE}$(gettext "Fichiers de règles Traefik mis à jour :")${CEND}"
  printf '%s\n' "${RULES}" | sed 's/^/  - /'
fi
echo ""
echo -e "${CCYAN}$(gettext "Les données ne sont pas modifiées. Chaque application est indisponible quelques secondes.")${CEND}"
if ! ask_yes_no "$(gettext "Lancer le changement de domaine ?")" n; then
  echo -e "${CCYAN}$(gettext "Changement annulé.")${CEND}"
  press_enter
  exit 0
fi

# ---------------------------------------------------------------------------
# 5. Application
# ---------------------------------------------------------------------------

if [ "${CF_ENABLED}" = "1" ] && [ ${#HOSTS[@]} -gt 0 ]; then
  echo ""
  echo -e " ${BWHITE}* $(gettext "Création des adresses du nouveau domaine chez Cloudflare")${NC}"
  if OUTPUT=$(cloudflare_call create "${NEW_DOMAIN}" "${HOSTS[@]}"); then
    printf '%s\n' "${OUTPUT}" | jq -r '(.created[]? | "  - créé : " + .), (.updated[]? | "  - corrigé : " + .)'
    printf '%s\n' "${OUTPUT}" | jq -r '(.conflicts[]?, .failed[]?) | "  ! " + .name + " : " + .error'
  else
    echo -e "${YELLOW}$(gettext "Création DNS impossible.")${CEND}"
    if ! ask_yes_no "$(gettext "Continuer quand même ?")" n; then
      press_enter
      exit 1
    fi
  fi
fi

echo ""
echo -e " ${BWHITE}* $(gettext "Enregistrement du nouveau domaine")${NC}"
mkdir -p "${STORAGE}/conf"
if ! cp -p "${ANSIBLE_VARS}" "${ACCOUNT_BACKUP}" || ! chmod 600 "${ACCOUNT_BACKUP}"; then
  echo -e "${CRED}$(gettext "Impossible de sauvegarder la configuration SSDV2.")${CEND}"
  press_enter
  exit 1
fi
if ! manage_account_yml user.domain "${NEW_DOMAIN}"; then
  echo -e "${CRED}$(gettext "Impossible d'enregistrer le nouveau domaine.")${CEND}"
  rm -f "${ACCOUNT_BACKUP}"
  press_enter
  exit 1
fi
update_seedbox_param "domain" "${NEW_DOMAIN}"
if [ "${SET_ENV_JSON}" != "{}" ]; then
  manage_account_yml cloudflare.login "${CF_LOGIN}"
  manage_account_yml cloudflare.api "${CF_API}"
  update_seedbox_param "cf_login" "${CF_LOGIN}"
fi

echo -e " ${BWHITE}* $(gettext "Recréation des conteneurs")${NC}"
log_write "Changement de domaine : ${OLD_DOMAIN} -> ${NEW_DOMAIN}" >/dev/null 2>&1
if ! RESULT=$(migrate apply); then
  echo -e "${CRED}$(gettext "La migration a été interrompue. Relancez « Changement de Domaine » pour la reprendre ou l'annuler.")${CEND}"
  press_enter
  exit 1
fi

conclude "${RESULT}"
press_enter
