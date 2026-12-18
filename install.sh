#!/bin/bash
# Installation de SSDv2 sur un serveur vierge, en une commande :
#   curl -fsSL https://ssdv2.win/install | bash
# En root : crée l'utilisateur puis continue avec lui. Avec un utilisateur
# sudo : installe Git, clone le dépôt et lance l'installation.
#
# Tout est dans des fonctions et l'appel est en dernière ligne : un
# téléchargement tronqué n'exécute rien.

REPO="${SSDV2_REPO:-https://github.com/projetssd/ssdv2.git}"
BRANCH="${SSDV2_BRANCH:-master}"

fail() {
  printf '\033[1;31m%s\033[0m\n' "$*" >&2
  exit 1
}

# msg "texte français" "english text"
msg() {
  if [ "${A_LANG:-fr}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi
}

check_system() {
  [ -r /etc/os-release ] || fail "Système non reconnu / Unknown system"
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID}:${VERSION_ID}" in
  ubuntu:24.04 | ubuntu:26.04) ;;
  *) fail "Ubuntu 24.04 ou 26.04 requis / 24.04 or 26.04 required (${ID} ${VERSION_ID})" ;;
  esac
}

valid_username() { [[ "$1" =~ ^[a-z][a-z0-9_-]{2,31}$ ]] && [ "$1" != root ]; }

# Relance sur un serveur déjà installé : ne rien redemander ni modifier.
stop_if_installed() {
  local home db
  home=$(getent passwd "$1" | cut -d: -f6)
  db="${home}/seedbox-compose/ssddb"
  [ -n "${home}" ] && [ -s "${db}" ] && command -v sqlite3 >/dev/null 2>&1 || return 0
  [ "$(sqlite3 -readonly "${db}" "select value from seedbox_params where param='installed'" 2>/dev/null)" = 1 ] || return 0
  msg "SSDv2 est déjà installé. Connectez-vous avec « $1 » puis : cd ~/seedbox-compose && ./seedbox.sh" \
    "SSDv2 is already installed. Log in as '$1' then: cd ~/seedbox-compose && ./seedbox.sh"
  echo
  exit 0
}

valid_password() { [ "${#1}" -ge 12 ] && [[ "$1" != *'{{'* && "$1" != *'{%'* ]]; }

ask_account() {
  local choice second
  read -r -p "Langue / Language : 1. Français  2. English [1] : " choice || fail "Annulé"
  A_LANG=fr
  [ "${choice}" = 2 ] && A_LANG=en
  while ! valid_username "${NEW_USER:-}"; do
    read -r -p "$(msg "Nom de l'utilisateur à créer : " "Name of the user to create: ")" NEW_USER || fail "Annulé"
  done
  stop_if_installed "${NEW_USER}"
  while true; do
    read -r -s -p "$(msg "Mot de passe (12 caractères minimum, serveur et applications) : " "Password (12 characters minimum, server and applications): ")" NEW_PASSWORD || fail "Annulé"
    echo
    valid_password "${NEW_PASSWORD}" || continue
    read -r -s -p "$(msg "Confirmez : " "Confirm: ")" second || fail "Annulé"
    echo
    [ "${NEW_PASSWORD}" = "${second}" ] && return 0
  done
}

# N'affiche la sortie d'une commande que si elle échoue.
quietly() {
  local out
  out=$("$@" 2>&1) && return 0
  printf '%s\n' "${out}" >&2
  return 1
}

# Exécute en root : directement si on l'est, sinon via sudo.
as_root() {
  if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# Prépare l'utilisateur (en root, ou via sudo), sans jamais installer SSDv2 sous root.
prepare_user() {
  local home answers keys
  ask_account
  if id "${NEW_USER}" >/dev/null 2>&1; then
    msg "Utilisateur existant : son mot de passe n'est pas modifié." "Existing user: password left unchanged."
    echo
  else
    as_root useradd -m -s /bin/bash "${NEW_USER}" || fail "useradd"
    printf '%s:%s\n' "${NEW_USER}" "${NEW_PASSWORD}" | as_root chpasswd || fail "chpasswd"
  fi
  as_root usermod -aG sudo "${NEW_USER}" || fail "usermod"
  home=$(getent passwd "${NEW_USER}" | cut -d: -f6)

  # Clés SSH de l'utilisateur qui lance le script (root ou compte sudo).
  keys="$(getent passwd "$(id -un)" | cut -d: -f6)/.ssh/authorized_keys"
  if [ -s "${keys}" ] && ! as_root test -e "${home}/.ssh/authorized_keys"; then
    as_root install -d -m 700 -o "${NEW_USER}" -g "${NEW_USER}" "${home}/.ssh"
    as_root install -m 600 -o "${NEW_USER}" -g "${NEW_USER}" "${keys}" "${home}/.ssh/authorized_keys"
  fi

  echo "${NEW_USER} ALL=(ALL) NOPASSWD:ALL" | as_root tee "/etc/sudoers.d/${NEW_USER}" >/dev/null
  as_root chmod 440 "/etc/sudoers.d/${NEW_USER}"
  as_root visudo -cf "/etc/sudoers.d/${NEW_USER}" >/dev/null || {
    as_root rm -f "/etc/sudoers.d/${NEW_USER}"
    fail "sudoers"
  }

  TARGET_USER="${NEW_USER}"
  # Déjà installé : ne pas laisser un mot de passe en attente sur le disque.
  as_root test -s "${home}/seedbox-compose/ssddb" && return 0
  # Le moteur ne redemandera ni la langue ni le mot de passe.
  answers="${home}/.config/ssd/install/answers.env"
  as_root install -d -m 755 -o "${NEW_USER}" -g "${NEW_USER}" "${home}/.config" "${home}/.config/ssd"
  as_root install -d -m 700 -o "${NEW_USER}" -g "${NEW_USER}" "${home}/.config/ssd/install"
  as_root install -m 600 -o "${NEW_USER}" -g "${NEW_USER}" /dev/null "${answers}"
  printf 'A_LANG=%q\nA_PASSWORD=%q\n' "${A_LANG}" "${NEW_PASSWORD}" | as_root tee "${answers}" >/dev/null
}

# Avec un compte sudo : propose d'installer sous un utilisateur dédié plutôt que
# sous le compte courant. NEW_USER prérempli, ou mode non interactif : pas de question.
choose_user() {
  local current
  current=$(id -un)
  if [ -z "${NEW_USER:-}" ] && [ "${SSDV2_NONINTERACTIVE:-0}" != 1 ]; then
    read -r -p "Installer SSDv2 sous « ${current} » ? Entrée pour confirmer, ou nom d'un utilisateur à créer / Press Enter to use '${current}', or type a user name to create : " NEW_USER || fail "Annulé"
  fi
  if [ -n "${NEW_USER:-}" ] && [ "${NEW_USER}" != "${current}" ]; then
    prepare_user
  else
    TARGET_USER="${current}"
  fi
}

# « sudo -v » seul redemande le mot de passe malgré NOPASSWD avec sudo-rs
# (Ubuntu 26.04) : on teste d'abord sans mot de passe.
require_sudo() {
  sudo -n true 2>/dev/null || sudo -v || fail "sudo requis / sudo required"
}

main() {
  local target_home
  check_system
  # Avec « curl | bash », l'entrée standard est le script : on lit le terminal.
  if [ "${SSDV2_NONINTERACTIVE:-0}" != 1 ] && [ ! -t 0 ]; then
    { : </dev/tty; } 2>/dev/null || fail "Terminal requis / A terminal is required"
    exec </dev/tty
  fi

  if [ "$(id -u)" -eq 0 ]; then
    quietly apt-get update && quietly apt-get install -y git sudo curl || fail "apt-get"
    prepare_user
  else
    require_sudo
    quietly sudo apt-get update && quietly sudo apt-get install -y git curl || fail "apt-get"
    choose_user
  fi

  target_home=$(getent passwd "${TARGET_USER}" | cut -d: -f6)
  if [ ! -d "${target_home}/seedbox-compose/.git" ]; then
    sudo -u "${TARGET_USER}" -H git clone --quiet --branch "${BRANCH}" "${REPO}" "${target_home}/seedbox-compose" ||
      fail "git clone"
  fi
  if [ "$(id -un)" = "${TARGET_USER}" ]; then
    exec "${target_home}/seedbox-compose/seedbox.sh"
  fi
  exec sudo --preserve-env=SSDV2_NONINTERACTIVE -u "${TARGET_USER}" -H "${target_home}/seedbox-compose/seedbox.sh"
}

main "$@"
