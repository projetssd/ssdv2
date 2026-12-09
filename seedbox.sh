#!/bin/bash

# on change tout de suite le path pour la suite
export PATH="$HOME/.local/bin:$PATH"

# Absolute path to this script.
CURRENT_SCRIPT=$(readlink -f "$0")
# Absolute path this script is in.
SETTINGS_SOURCE=$(dirname "$CURRENT_SCRIPT")
export SETTINGS_SOURCE
cd "${SETTINGS_SOURCE}" || exit 1
# Les marqueurs SSDV2_PROMPT servent à la WebUI, qui ne passe pas par ce menu :
# ils sont masqués dans le terminal (SSDV2_VERBOSE=1 les affiche).
if [ "${SSDV2_NON_INTERACTIVE:-0}" != 1 ] && [ "${SSDV2_VERBOSE:-0}" != 1 ]; then
  export SSDV2_HIDE_MARKERS=1
fi
################################################
# TEST ROOT USER
# Tout premier contrôle, avant de charger quoi que ce soit (choix de la langue,
# installation, groupe docker) : un
# lancement en root sans --force-root ne doit rien toucher.
if [ "$(id -u)" -eq 0 ] && [[ " $* " != *" --force-root "* ]]; then
  echo "-----------------------"
  echo "[  Lancement en root  ]"
  echo "-----------------------"
  echo "$(gettext "Pour des raisons de sécurité, il n'est pas conseillé de lancer ce script en root")"
  echo "-----------------------"
  echo "$(gettext "Vous pouvez continuer en root en passant l'option --force-root en parametre")"
  exit 1
fi

# On garantit la commande ssdv2ctl dans ~/.local/bin
"${SETTINGS_SOURCE}/includes/config/scripts/ensure_ssdv2ctl_wrapper.sh" >/dev/null 2>&1 || true
export TEXTDOMAINDIR="${SETTINGS_SOURCE}/i18n"
export TEXTDOMAIN=ks

# Serveur pas encore installé : tout se passe dans le moteur d'installation,
# avant variables.sh qui poserait ses propres questions.
if [ ! -s "${SETTINGS_SOURCE}/ssddb" ] ||
  [ "$(sqlite3 "${SETTINGS_SOURCE}/ssddb" "select value from seedbox_params where param='installed'" 2>/dev/null)" = "0" ]; then
  exec bash "${SETTINGS_SOURCE}/includes/install_engine.sh"
fi
# Réparation à la demande d'une installation marquée terminée mais sans socle.
if [[ " $* " == *" --repair "* ]]; then
  mkdir -p "${HOME}/.config/ssd/install" && : >"${HOME}/.config/ssd/install/repair"
  sqlite3 "${SETTINGS_SOURCE}/ssddb" "update seedbox_params set value=0 where param='installed'" &&
    exec bash "${SETTINGS_SOURCE}/includes/install_engine.sh"
  exit 1
fi

source "${SETTINGS_SOURCE}/includes/functions.sh"
source "${SETTINGS_SOURCE}/includes/variables.sh"
source "${SETTINGS_SOURCE}/includes/menus.sh"

# Le cache de session des variables account.yml contient des secrets
# dechiffres : il est systematiquement supprime en sortie, et purge au demarrage
# (au cas ou un run precedent ait ete tue brutalement).
trap 'rm -f "${SETTINGS_STORAGE}/.account.cache.json"' EXIT
rm -f "${SETTINGS_STORAGE}/.account.cache.json" >/dev/null 2>&1

for argument in "$@"; do
  case "${argument}" in
  --force-root) ;; # Déjà pris en compte par le contrôle root en tête de script.
  *)
    echo "Usage : ./seedbox.sh [--repair] [--force-root]" >&2
    exit 1
    ;;
  esac
done

check_docker_group

# on contre le bug de debian et du venv qui ne trouve pas les paquets installés par galaxy

source "${SETTINGS_SOURCE}/venv/bin/activate"
temppath=$(ls ${SETTINGS_SOURCE}/venv/lib)
pythonpath=${SETTINGS_SOURCE}/venv/lib/${temppath}/site-packages
export PYTHONPATH=${pythonpath}

IS_INSTALLED=$(select_seedbox_param "installed")

# Initialise le timer également pour les installations existantes.
# Jamais de question ni d'échec bloquant pour l'utilisateur.
if [ "${IS_INSTALLED:-0}" = "1" ] && [ -f "${SETTINGS_SOURCE}/includes/config/scripts/install_telemetry_timer.sh" ]; then
  sudo -n env SSDV2_OWNER="${SUDO_USER:-$(id -un)}" SETTINGS_SOURCE="${SETTINGS_SOURCE}" \
    bash "${SETTINGS_SOURCE}/includes/config/scripts/install_telemetry_timer.sh" >/dev/null 2>&1 || true
  # Premier inventaire après une mise à jour, sans attendre le timer quotidien.
  # La commande respecte la désactivation et la temporisation locale d'une heure.
  python3 "${SETTINGS_SOURCE}/includes/config/scripts/telemetry.py" sync >/dev/null 2>&1 &
fi

# Installation antérieure interrompue puis marquée terminée : on le signale,
# sans rien modifier de soi-même.
# Un seul appel à docker : en échec (docker arrêté), on ne dit rien.
if traefik_ids=$(docker ps -aq --filter 'name=^traefik$' 2>/dev/null) && [ -z "${traefik_ids}" ]; then
  echo "$(gettext "Traefik est absent de ce serveur. Pour reprendre l'installation : ./seedbox.sh --repair")"
  pause
fi

log_statusbar "$(echo $(gettext "Check de la dernière version sur git"))"
git_branch=$(git rev-parse --abbrev-ref HEAD)
if [ ${git_branch} == 'master' ]; then
  cd "${SETTINGS_SOURCE}" || exit 1
  # Borné : un GitHub injoignable ne doit pas bloquer l'ouverture du menu.
  timeout 8 git fetch >>/dev/null 2>&1
  current_hash=$(git rev-parse HEAD)
  distant_hash=$(git rev-parse 'master@{upstream}')
  if [ ${current_hash} != ${distant_hash} ]; then
    clear
    echo "==============================================="
    echo $(gettext "= Il existe une mise à jour")
    echo $(gettext "= Pour le faire, sortez du script, puis tapez")
    echo "= git pull"
    echo "==============================================="
    pause
  fi
else
  clear
  echo "==============================================="
  echo $(gettext "= Attention, vous n'êtes pas sur la branche master !")
  echo $(gettext "= Pour repasser sur master, sortez du script, puis tapez ")
  echo "= git checkout master"
  echo "==============================================="
  pause
fi
#####################################################
# On finit de setter les variables
source ${SETTINGS_SOURCE}/venv/bin/activate
emplacement_stockage=$(get_from_account_yml settings.storage)
if [ "${emplacement_stockage}" == notfound ]; then
  manage_account_yml settings.storage "${SETTINGS_STORAGE}"
fi

emplacement_source=$(get_from_account_yml settings.source)
if [ "${emplacement_source}" == notfound ]; then
  manage_account_yml settings.source "${SETTINGS_SOURCE}"
fi
# Verif compatibilité v2/0 => V2.1
# On regarde que settings.storage existe
log_statusbar "$(echo $(gettext "Verification de l'emplacement du stockage"))"
emplacement_stockage=$(get_from_account_yml settings.storage)
if [ "${emplacement_stockage}" == notfound ]; then
  manage_account_yml settings.storage "/opt/seedbox"
fi
# On ressource l'environnement
source "${SETTINGS_SOURCE}/profile.sh"
export TEXTDOMAIN=ks
export TEXTDOMAINDIR="${SETTINGS_SOURCE}/i18n"
# Dépendances d'abord : les patchs s'exécutent avec les versions à jour.
ensure_python_deps || true
apply_patches

affiche_menu_db
