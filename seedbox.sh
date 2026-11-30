#!/bin/bash

# on change tout de suite le path pour la suite
export PATH="$HOME/.local/bin:$PATH"
export IFSORIGIN="${IFS}"

# Absolute path to this script.
CURRENT_SCRIPT=$(readlink -f "$0")
# Absolute path this script is in.
SETTINGS_SOURCE=$(dirname "$CURRENT_SCRIPT")
export SETTINGS_SOURCE
cd "${SETTINGS_SOURCE}" || exit 1
################################################
# TEST ROOT USER
# Tout premier contrôle, avant de charger quoi que ce soit (choix de la langue,
# premier_lancement, groupe docker, --migrate, actions automatiques) : un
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
source "${SETTINGS_SOURCE}/includes/functions.sh"
source "${SETTINGS_SOURCE}/includes/variables.sh"
source "${SETTINGS_SOURCE}/includes/menus.sh"

# Le cache de session des variables account.yml contient des secrets
# dechiffres : il est systematiquement supprime en sortie, et purge au demarrage
# (au cas ou un run precedent ait ete tue brutalement).
trap 'rm -f "${SETTINGS_STORAGE}/.account.cache.json"' EXIT
rm -f "${SETTINGS_STORAGE}/.account.cache.json" >/dev/null 2>&1

# récupération des parametres
# valeurs par défaut
DO_MIGRATE=0
INI_FILE=${SETTINGS_SOURCE}/autoinstall.ini
action=manuel
export mode_install=manuel
# lecture des parametres
OPTS=$(getopt -o vhns: --long \
  help,action:,ini-file:,force-root,migrate \
  -n 'parse-options' -- "$@")

if [ $? != 0 ]; then
  echo "Failed parsing options." >&2
  exit 1
fi

eval set -- "${OPTS}"

while true; do
  case "$1" in
  --action)
    export action=$2
    export mode_install=auto
    shift 2
    ;;

  --force-root)
    # Déjà pris en compte par le contrôle root en tête de script.
    shift
    ;;

  --ini-file)
    INI_FILE=$2
    shift 2
    ;;

  --migrate)
    DO_MIGRATE=1
    shift 1
    ;;

  --help)

    usage
    shift
    ;;

  --)
    shift
    break
    ;;
  *)
    echo "Internal error! $2"
    exit 1
    ;;
  esac
done

if [ "$DO_MIGRATE" == 1 ]; then
  migrate
  exit 0
fi

#
# Maintenant, on a toutes les infos
#
check_docker_group
if [ ! -f "${SETTINGS_SOURCE}/ssddb" ]; then
  premier_lancement
  # on ajoute le PATH qui va bien, au cas où il ne soit pas pris en compte par le ~/.profile
fi

# on contre le bug de debian et du venv qui ne trouve pas les paquets installés par galaxy

source "${SETTINGS_SOURCE}/venv/bin/activate"
temppath=$(ls ${SETTINGS_SOURCE}/venv/lib)
pythonpath=${SETTINGS_SOURCE}/venv/lib/${temppath}/site-packages
export PYTHONPATH=${pythonpath}

case "$action" in
install_gui)
  if [ ! -f "${INI_FILE}" ]; then
    echo "ERREUR, fichier d'autoinstall non trouvé !"
    exit 1
  fi
  # shellcheck disable=SC1090
  source <(grep '=' "${INI_FILE}")
  install_gui

  exit 0
  ;;
manuel)
  # pas d'action passée, on sort du case
  ;;
*)
  echo "Action $action inconnue"
  exit 1
  ;;
esac

# Si on est ici, c'est a priori qu'on n'a pas passé d'option
# ou en tout cas qu'on n'a pas redirigé vers une fonction
# spécifique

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

if [ $mode_install = "manuel" ]; then

  if [[ ${IS_INSTALLED} -eq 0 ]]; then
      mkdir -p "${SETTINGS_STORAGE}/conf"
      shopt -s nullglob
      for patch_path in "${SETTINGS_SOURCE}"/patches/*; do
        echo "$(basename "${patch_path}")" >>"${SETTINGS_STORAGE}/conf/.ssdv2-patches"
      done
      shopt -u nullglob
      if [[ ${IS_INSTALLED} -eq 0 ]]; then
        # Choix des dossiers et création de l'arborescence
        create_folders
        # on marque la seedbox comme installée
        update_seedbox_param "installed" 1
        # installation environnement
        install_environnement
        if [ -f "${SETTINGS_SOURCE}/includes/config/scripts/install_telemetry_timer.sh" ]; then
          sudo -n env SSDV2_OWNER="${SUDO_USER:-$(id -un)}" SETTINGS_SOURCE="${SETTINGS_SOURCE}" \
            bash "${SETTINGS_SOURCE}/includes/config/scripts/install_telemetry_timer.sh" >/dev/null 2>&1 || true
          # Une installation neuve déclenche aussi un relevé sans attendre systemd.
          env SETTINGS_SOURCE="${SETTINGS_SOURCE}" python3 "${SETTINGS_SOURCE}/includes/config/scripts/telemetry.py" sync >/dev/null 2>&1 &
        fi
        echo $(gettext "L'installation est maintenant terminée.")
        echo $(gettext "Pour le configurer ou modifier les applis, vous pouvez le relancer")
        echo "cd ${SETTINGS_SOURCE}"
        echo "./seedbox.sh"
        exit 0
      else
        affiche_menu_db
      fi
  fi

  log_statusbar "$(echo $(gettext "Check de la dernière version sur git"))"
  git_branch=$(git rev-parse --abbrev-ref HEAD)
  if [ ${git_branch} == 'master' ]; then
    cd "${SETTINGS_SOURCE}" || exit 1
    git fetch >>/dev/null 2>&1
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
fi
