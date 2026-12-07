#!/bin/bash
##############################################################################
# Met à jour les dépendances Python et Ansible du venv SSDV2.
#
# Les versions sont définies dans :
#   includes/config/python-requirements.txt  (généré par update_python_requirements.py)
#   includes/config/ansible-requirements.yml
# Dès que l'un de ces fichiers change (git pull), la mise à jour est appliquée
# au prochain lancement du menu ou à la prochaine action WebUI/ssdv2ctl. Une
# empreinte, stockée dans le venv, évite de refaire le travail.
#
# Appelé par seedbox.sh, includes/config/scripts/generique.sh, autoinstall.sh
# et premier_lancement. Ne bloque jamais l'action en cours : en cas d'échec, un
# message est affiché et la mise à jour est retentée au lancement suivant.
#
# Code retour : 0 si à jour ou mis à jour, 1 si la mise à jour a échoué,
# 0 aussi quand le venv est inutilisable ici (ex. conteneur WebUI).
##############################################################################

SETTINGS_SOURCE="${SETTINGS_SOURCE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
VENV="${SSDV2_VENV:-${SETTINGS_SOURCE}/venv}"
PY="${VENV}/bin/python"
REQUIREMENTS="${SETTINGS_SOURCE}/includes/config/python-requirements.txt"
ROLES="${SETTINGS_SOURCE}/includes/config/ansible-requirements.yml"
STAMP="${VENV}/.ssdv2-deps.sha256"
LOG="${VENV}/.ssdv2-deps.log"

[ -f "${REQUIREMENTS}" ] || exit 0

# Jamais depuis un conteneur (WebUI) : il monte le venv de l'hôte en écriture,
# mais ce n'est pas à lui de le modifier.
[ -e "${SSDV2_CONTAINER_MARKER:-/.dockerenv}" ] && exit 0

# Venv absent ou inutilisable (dans le conteneur WebUI, venv/bin/python pointe
# vers un interpréteur de l'hôte) : rien à faire ici. L'empreinte étant dans le
# venv de l'hôte, le conteneur ne peut pas marquer la mise à jour comme faite.
"${PY}" -c 'import sys' >/dev/null 2>&1 || exit 0

# Debian 11 / Ubuntu 20.04 (Python < 3.10) : systèmes obsolètes, plus de mise à
# jour des dépendances. Le venv existant est laissé tel quel.
if ! "${PY}" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
  echo "⚠ Système obsolète (Python $("${PY}" -c 'import platform; print(platform.python_version())')) : Debian 11 et Ubuntu 20.04 ne sont plus pris en charge par SSDV2. Les dépendances ne sont plus mises à jour ; migrez vers Debian 12/13 ou Ubuntu 22.04/24.04." >&2
  exit 2
fi

# Avertissement sans objet (SSDV2 n'utilise pas DSA), émis par ansible-core à
# chaque commande avec cryptography récent : seul ce message est masqué.
for site in "${VENV}"/lib/python*/site-packages; do
  [ -d "${site}" ] &&
    echo 'import warnings; warnings.filterwarnings("ignore", message="DSA is deprecated")' >"${site}/ssdv2-warnings.pth"
done

wanted=$(cat "${REQUIREMENTS}" "${ROLES}" 2>/dev/null | sha256sum | cut -d' ' -f1)
up_to_date() {
  [ "$(cat "${STAMP}" 2>/dev/null)" = "${wanted}" ] && [ -z "${SSDV2_FORCE_DEPS:-}" ]
}
up_to_date && exit 0

# Un seul lancement à la fois (menu et WebUI simultanés) ; le second attend
# puis constate que le travail est fait.
exec 9>"${VENV}/.ssdv2-deps.lock"
if ! flock -w 900 9; then
  echo "⚠ Mise à jour des dépendances déjà en cours ailleurs ; nouvel essai au prochain lancement." >&2
  exit 1
fi
up_to_date && exit 0

echo "⟳ Mise à jour des dépendances de SSDV2 (Python, Ansible) : 1 à 2 minutes, ne pas interrompre… (journal : ${LOG})" >&2
{
  echo "=== $(date -Is) ==="
  "${PY}" -m pip install --disable-pip-version-check --upgrade pip wheel &&
    "${PY}" -m pip install --disable-pip-version-check --upgrade \
      --upgrade-strategy eager -r "${REQUIREMENTS}"
} >>"${LOG}" 2>&1
if [ $? -ne 0 ]; then
  echo "⚠ Mise à jour des dépendances Python incomplète (voir ${LOG}) ; nouvel essai au prochain lancement." >&2
  exit 1
fi

if [ -f "${ROLES}" ] && ! "${VENV}/bin/ansible-galaxy" role install --force -r "${ROLES}" >>"${LOG}" 2>&1; then
  echo "⚠ Installation des rôles Ansible incomplète (voir ${LOG}) ; nouvel essai au prochain lancement." >&2
  exit 1
fi

# Une copie de community.general / community.docker dans ~/.ansible/collections
# masque celle fournie avec ansible. Si elle est plus ancienne, on la déplace
# (sans la supprimer) pour que la version compatible soit utilisée.
"${PY}" - "${HOME}/.ansible/collections" >>"${LOG}" 2>&1 <<'EOF'
import json, shutil, sys, sysconfig, time
from pathlib import Path
from packaging.version import Version

user_root = Path(sys.argv[1]) / "ansible_collections"
bundled_root = Path(sysconfig.get_paths()["purelib"]) / "ansible_collections"
backup = Path(sys.argv[1]).parent / "collections-remplacees"

def version(path):
    try:
        return Version(json.loads((path / "MANIFEST.json").read_text())["collection_info"]["version"])
    except Exception:
        return None

for name in ("general", "docker"):
    user, bundled = user_root / "community" / name, bundled_root / "community" / name
    old, new = version(user), version(bundled)
    if old is not None and new is not None and old < new:
        backup.mkdir(parents=True, exist_ok=True)
        target = backup / f"community.{name}-{old}-{int(time.time())}"
        shutil.move(str(user), str(target))
        print(f"community.{name} {old} déplacée vers {target} (fournie : {new})")
EOF

printf '%s\n' "${wanted}" >"${STAMP}"
echo "✔ Dépendances de SSDV2 à jour ($("${VENV}/bin/ansible" --version 2>/dev/null | head -1))." >&2
exit 0
