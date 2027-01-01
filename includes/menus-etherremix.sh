# shellcheck shell=bash
# Accès direct Ether-Remix (port 9443, sans Cloudflare) : activation et retour
# arrière en une entrée de menu. Détails : docs/etherremix-direct.md.

etherremix_direct_account() {
  local value
  value=$(get_from_account_yml "$1")
  [ "${value}" = notfound ] && value="${2:-}"
  printf '%s' "${value}"
}

# Ajoute ou retire l'adresse publiée par Ether-Remix aux applications Plex.
# Il écrit lui-même config.json : l'arrêter avant, seulement s'il faut modifier.
etherremix_direct_publish() {
  local action="$1" url="$2" rc=0
  local script="${SETTINGS_SOURCE}/includes/config/scripts/etherremix_custom_url.py"
  local config="${SETTINGS_STORAGE}/docker/${USER}/etherremix/config/config.json"
  python3 "${script}" --check "${action}" "${url}" "${config}" || rc=$?
  [ "${rc}" -eq 3 ] && return 0
  [ "${rc}" -eq 0 ] || return "${rc}"
  docker stop etherremix >/dev/null || return 1
  python3 "${script}" "${action}" "${url}" "${config}" || rc=$?
  docker start etherremix >/dev/null || return 1
  return "${rc}"
}

etherremix_direct_apply() {
  # $1 : true ou false
  manage_account_yml etherremix.direct_https "$1" || return 1
  deploy_traefik || return 1
  if docker inspect crowdsec >/dev/null 2>&1; then
    ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/crowdsec_whitelist.yml" ||
      echo -e "${CRED}Exception CrowdSec non mise à jour : voir le message ci-dessus.${CEND}"
  fi
}

etherremix_direct_dns() {
  ansible-playbook "${SETTINGS_SOURCE}/includes/config/playbooks/etherremix_direct_dns.yml" \
    -e "etherremix_direct_dns_state=$1"
}

# Le port doit servir Ether-Remix et refuser la console, avant toute ouverture.
etherremix_direct_verify() {
  local host="$1" path code=""
  local -a codes=()
  for path in identity ether/; do
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
      code=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' \
        --resolve "${host}:9443:127.0.0.1" "https://${host}:9443/${path}")
      [ "${path}" = identity ] && [ "${code}" != 200 ] && sleep 5 && continue
      break
    done
    codes+=("${code}")
  done
  [ "${codes[*]}" = "200 404" ]
}

etherremix_direct_enable() {
  local host="$1"
  if ! etherremix_direct_apply true; then
    echo -e "${CRED}Échec : retour à la situation précédente.${CEND}"
    manage_account_yml etherremix.direct_https false
    deploy_traefik
    return 1
  fi
  if ! etherremix_direct_verify "${host}"; then
    echo -e "${CRED}Le port 9443 ne répond pas comme attendu : retour à la situation précédente.${CEND}"
    etherremix_direct_apply false
    return 1
  fi
  etherremix_direct_dns present ||
    echo -e "${CRED}Enregistrement DNS non créé : voir le message ci-dessus.${CEND}"
  etherremix_direct_publish add "https://${host}:9443" ||
    echo -e "${CRED}Ajoute https://${host}:9443 dans Ether-Remix : Applications, URL de serveur personnalisées.${CEND}"
  echo ""
  echo -e "${CGREEN}Accès direct activé : https://${host}:9443${CEND}"
  echo -e "${BWHITE}Il reste une étape : ouvrir le port TCP 9443 (source 0.0.0.0/0) dans le pare-feu de ton hébergeur.${CEND}"
  echo -e "${BWHITE}Puis relance Plex sur ta TV.${CEND}"
}

etherremix_direct_disable() {
  local host="$1"
  etherremix_direct_publish remove "https://${host}:9443" ||
    echo -e "${CRED}Retire https://${host}:9443 dans Ether-Remix : Applications, URL de serveur personnalisées.${CEND}"
  etherremix_direct_apply false || return 1
  etherremix_direct_dns absent ||
    echo -e "${CRED}Enregistrement DNS non supprimé : voir le message ci-dessus.${CEND}"
  echo ""
  echo -e "${CGREEN}Accès direct désactivé.${CEND}"
  echo -e "${BWHITE}Supprime la règle du port 9443 dans le pare-feu de ton hébergeur.${CEND}"
}

menu_etherremix_direct() {
  local domain host active
  clear
  logo
  echo -e "${CCYAN}ACCÈS DIRECT ETHER-REMIX (TV qui ne lit pas via Cloudflare)${CEND}"
  echo ""
  if ! docker inspect etherremix >/dev/null 2>&1; then
    echo -e "${CRED}Installe d'abord Ether-Remix.${CEND}"
    pause
    return 0
  fi
  domain=$(etherremix_direct_account user.domain)
  host="$(etherremix_direct_account etherremix.direct_subdomain direct).${domain}"
  active=$(etherremix_direct_account etherremix.direct_https false)

  if [ "${active,,}" = true ]; then
    echo -e "État : ${CGREEN}activé${CEND} (https://${host}:9443)"
    echo "La désactivation coupe toutes les applications un instant."
    if plexcve_confirm etherremix.direct_disable "Désactiver l'accès direct ?" n; then
      etherremix_direct_disable "${host}"
    fi
  else
    echo "État : désactivé"
    echo "Adresse créée : https://${host}:9443, réservée à Ether-Remix (console refusée)."
    echo "L'enregistrement DNS ${host} sera créé ou remplacé, sans le proxy Cloudflare :"
    echo "l'adresse IP du serveur devient visible par ce nom."
    echo "Toutes les applications sont coupées un instant, et la lecture Ether-Remix est interrompue."
    if plexcve_confirm etherremix.direct_enable "Activer l'accès direct ?" n; then
      etherremix_direct_enable "${host}"
    fi
  fi
  pause
}
