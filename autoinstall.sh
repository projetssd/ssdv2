#!/usr/bin/env bash
# Installation sans question (agent). Réponses dans les variables SSD_DOMAIN,
# SSD_EMAIL, SSD_PASSWORD, SSD_CLOUDFLARE_LOGIN, SSD_CLOUDFLARE_API_KEY,
# SSD_USERNAME, SSD_OAUTH_CLIENT, SSD_OAUTH_SECRET, SSD_OAUTH_MAIL.
# Serveur neuf : même moteur que ./seedbox.sh. Serveur déjà installé : les
# valeurs fournies sont appliquées et Traefik est redéployé.
export PATH="$HOME/.local/bin:$PATH"
export TERM=dumb NO_COLOR=1 CLICOLOR=0 FORCE_COLOR=0 PY_COLORS=0
export ANSIBLE_FORCE_COLOR=false ANSIBLE_NOCOWS=1 PYTHONUNBUFFERED=1 DEBIAN_FRONTEND=noninteractive
export SSDV2_NONINTERACTIVE=1

SETTINGS_SOURCE=$(dirname "$(readlink -f "$0")")
export SETTINGS_SOURCE
cd "${SETTINGS_SOURCE}" || exit 1

fail() {
  echo "[autoinstall.sh] ERROR: $*" >&2
  exit 1
}

[ "$(id -u)" -ne 0 ] || fail "à lancer avec l'utilisateur de la seedbox, pas en root"
sudo -n true >/dev/null 2>&1 || fail "sudo sans mot de passe est requis pour l'agent"

installed=$(sqlite3 "${SETTINGS_SOURCE}/ssddb" "select value from seedbox_params where param='installed'" 2>/dev/null || true)
if [ "${installed}" != "1" ]; then
  exec bash "${SETTINGS_SOURCE}/includes/install_engine.sh"
fi

# shellcheck source=includes/functions.sh
source "${SETTINGS_SOURCE}/includes/functions.sh"
# shellcheck source=includes/variables.sh
source "${SETTINGS_SOURCE}/includes/variables.sh"
# shellcheck disable=SC1091
source "${SETTINGS_SOURCE}/venv/bin/activate"
trap 'rm -f "${SETTINGS_STORAGE}/.account.cache.json"' EXIT

apply() { # clé valeur
  [ -z "$2" ] || manage_account_yml "$1" "$2" || fail "écriture de $1"
}

apply user.name "${SSD_USERNAME:-}"
apply user.mail "${SSD_EMAIL:-}"
apply user.domain "${SSD_DOMAIN:-}"
apply user.pass "${SSD_PASSWORD:-}"
if [ -n "${SSD_PASSWORD:-}" ]; then
  apply user.htpwd "$(printf '%s\n' "${SSD_PASSWORD}" | htpasswd -ni "$(get_from_account_yml user.name)")"
fi
apply cloudflare.login "${SSD_CLOUDFLARE_LOGIN:-}"
apply cloudflare.api "${SSD_CLOUDFLARE_API_KEY:-}"
apply oauth.client "${SSD_OAUTH_CLIENT:-}"
apply oauth.secret "${SSD_OAUTH_SECRET:-}"
apply oauth.account "${SSD_OAUTH_MAIL:-}"
if [ -n "${SSD_OAUTH_CLIENT:-}" ] && [ "$(get_from_account_yml oauth.openssl)" = notfound ]; then
  apply oauth.openssl "$(openssl rand -hex 16)"
fi
apply sub.traefik.traefik traefik
apply sub.traefik.auth basique

deploy_traefik || fail "déploiement de Traefik"
echo "[autoinstall.sh] Installation SSDv2 terminée avec succès."
