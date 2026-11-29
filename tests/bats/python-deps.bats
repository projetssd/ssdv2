#!/usr/bin/env bats
# Mise à jour des dépendances du venv (includes/config/scripts/ensure_python_deps.sh).
# Un faux venv journalise les appels à pip et ansible-galaxy : aucun réseau.

SCRIPT="$BATS_TEST_DIRNAME/../../includes/config/scripts/ensure_python_deps.sh"

setup() {
  TESTDIR="$(mktemp -d)"
  export SETTINGS_SOURCE="$TESTDIR/source"
  export HOME="$TESTDIR/home"
  export CALLS="$TESTDIR/calls"
  unset SSDV2_VENV SSDV2_FORCE_DEPS
  export SSDV2_CONTAINER_MARKER="$TESTDIR/no-dockerenv"
  mkdir -p "$SETTINGS_SOURCE/includes/config" "$SETTINGS_SOURCE/venv/bin" "$HOME"
  echo "ansible==14.6.0" > "$SETTINGS_SOURCE/includes/config/python-requirements.txt"
  printf 'roles:\n  - name: kwoodson.yedit\n' > "$SETTINGS_SOURCE/includes/config/ansible-requirements.yml"

  cat > "$SETTINGS_SOURCE/venv/bin/python" <<'EOF'
#!/bin/bash
[ -f "$CALLS.broken" ] && exit 1
case "$1" in
  -c) exit 0 ;;
  -) cat >/dev/null; echo "python-stdin" >> "$CALLS"; exit 0 ;;
esac
echo "python $*" >> "$CALLS"
[ ! -f "$CALLS.pipfail" ]
EOF
  cat > "$SETTINGS_SOURCE/venv/bin/ansible-galaxy" <<'EOF'
#!/bin/bash
echo "ansible-galaxy $*" >> "$CALLS"
EOF
  cat > "$SETTINGS_SOURCE/venv/bin/ansible" <<'EOF'
#!/bin/bash
echo "ansible [core 2.21.6]"
EOF
  chmod +x "$SETTINGS_SOURCE"/venv/bin/*
}

teardown() {
  rm -rf "$TESTDIR"
}

@test "dépendances : première exécution installe et enregistre l'empreinte" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q -- "-m pip install .*--upgrade-strategy eager -r $SETTINGS_SOURCE/includes/config/python-requirements.txt" "$CALLS"
  grep -q "ansible-galaxy role install --force -r $SETTINGS_SOURCE/includes/config/ansible-requirements.yml" "$CALLS"
  grep -q "python-stdin" "$CALLS"
  [ -s "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
}

@test "dépendances : rien à faire quand les fichiers n'ont pas changé" {
  bash "$SCRIPT"
  rm -f "$CALLS"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$CALLS" ]
}

@test "dépendances : un fichier de versions modifié (git pull) relance la mise à jour" {
  bash "$SCRIPT"
  rm -f "$CALLS"
  echo "ansible==15.0.0 ; python_version >= \"3.13\"" >> "$SETTINGS_SOURCE/includes/config/python-requirements.txt"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q -- "-m pip install" "$CALLS"
  rm -f "$CALLS"
  printf '  - name: geerlingguy.docker\n' >> "$SETTINGS_SOURCE/includes/config/ansible-requirements.yml"
  run bash "$SCRIPT"
  grep -q "ansible-galaxy role install" "$CALLS"
}

@test "dépendances : venv inutilisable (conteneur WebUI) ignoré sans empreinte" {
  touch "$CALLS.broken"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$CALLS" ]
  [ ! -e "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
}

@test "dépendances : un échec de pip est signalé puis retenté au lancement suivant" {
  touch "$CALLS.pipfail"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"nouvel essai au prochain lancement"* ]]
  [ ! -e "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
  rm -f "$CALLS.pipfail"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -s "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
}

@test "dépendances : la fonction ensure_python_deps de functions.sh appelle le script" {
  export SETTINGS_STORAGE="$TESTDIR/storage"
  mkdir -p "$SETTINGS_STORAGE"
  mkdir -p "$SETTINGS_SOURCE/includes/config/scripts"
  cp "$SCRIPT" "$SETTINGS_SOURCE/includes/config/scripts/ensure_python_deps.sh"
  source "$BATS_TEST_DIRNAME/../../includes/functions.sh"
  run ensure_python_deps
  [ "$status" -eq 0 ]
  [ -s "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
}

@test "dépendances : copie ancienne de community.docker masquant la version fournie déplacée" {
  # Vrai interpréteur pour la partie Python : on remplace le faux python par un
  # wrapper qui délègue l'entrée standard au python3 du système.
  site="$TESTDIR/site"
  mkdir -p "$site/ansible_collections/community/docker" "$HOME/.ansible/collections/ansible_collections/community/docker"
  echo '{"collection_info": {"version": "5.4.0"}}' > "$site/ansible_collections/community/docker/MANIFEST.json"
  echo '{"collection_info": {"version": "4.8.1"}}' > "$HOME/.ansible/collections/ansible_collections/community/docker/MANIFEST.json"
  cat > "$SETTINGS_SOURCE/venv/bin/python" <<EOF
#!/bin/bash
case "\$1" in
  -c) exit 0 ;;
  -) shift; exec python3 -c "import sysconfig; sysconfig.get_paths = lambda: {'purelib': '$site'}; import sys; sys.argv = ['-'] + sys.argv[1:]; exec(sys.stdin.read())" "\$@" ;;
esac
exit 0
EOF
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.ansible/collections/ansible_collections/community/docker" ]
  ls "$HOME/.ansible/collections-remplacees" | grep -q "community.docker-4.8.1-"
}

@test "dépendances : rien n'est fait depuis un conteneur (/.dockerenv)" {
  touch "$TESTDIR/dockerenv"
  SSDV2_CONTAINER_MARKER="$TESTDIR/dockerenv" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$CALLS" ]
  [ ! -e "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
}

@test "dépendances : un second lancement simultané attend puis ne refait rien" {
  # Le premier lancement garde le verrou pendant que « pip » travaille.
  printf '%s\n' '#!/bin/bash' \
    'case "$1" in -c) exit 0 ;; -) cat >/dev/null; exit 0 ;; esac' \
    'echo pip >> "$CALLS"; sleep 1' > "$SETTINGS_SOURCE/venv/bin/python"
  bash "$SCRIPT" 2>/dev/null &
  sleep 0.3
  run bash "$SCRIPT"
  wait
  [ "$status" -eq 0 ]
  # Une seule exécution complète : pip/wheel puis -r requirements.
  [ "$(grep -c pip "$CALLS")" -eq 2 ]
}

@test "dépendances : Debian 11 / Ubuntu 20.04 (Python < 3.10) signalés obsolètes, rien n'est installé" {
  printf '%s\n' '#!/bin/bash' \
    'case "$2" in *version_info*) exit 1 ;; *platform*) echo 3.9.2; exit 0 ;; esac' \
    '[ "$1" = "-c" ] && exit 0' \
    'echo "python $*" >> "$CALLS"' > "$SETTINGS_SOURCE/venv/bin/python"
  run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Système obsolète (Python 3.9.2)"* ]]
  [ ! -e "$CALLS" ]
  [ ! -e "$SETTINGS_SOURCE/venv/.ssdv2-deps.sha256" ]
}
