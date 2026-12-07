#!/usr/bin/env bats
# Montages, échec d'installation, GPU et patch d'Ether-Remix.

setup() {
  REPO="$BATS_TEST_DIRNAME/../.."
  APPS="$REPO/includes/dockerapps"
  TESTDIR="$(mktemp -d)"
  export HOME="$TESTDIR/home" SETTINGS_SOURCE="$TESTDIR/source" SETTINGS_STORAGE="$TESTDIR/storage"
  mkdir -p "$HOME" "$TESTDIR/bin" "$SETTINGS_SOURCE/venv/bin"
  export PATH="$TESTDIR/bin:$PATH" LOG="$TESTDIR/ansible.log"
  # Faux docker : MOUNTS = sources montées (vide = conteneur absent), CENV = env, ADDRESS = IP.
  cat > "$TESTDIR/bin/docker" <<'EOT'
#!/bin/bash
[ "$1" = info ] && exit 0
case "$*" in
  *Config.Env*) printf '%s\n' "${CENV:-}" ;;
  *Mounts*) [ -n "${MOUNTS:-}" ] || exit 1; printf '%s\n' $MOUNTS ;;
  *) printf '%s' "${ADDRESS:-}" ;;
esac
EOT
  # Faux python3 : OWNER = code de retour de la vérification du propriétaire.
  printf '#!/bin/bash\nexit "${OWNER:-0}"\n' > "$TESTDIR/bin/python3"
  printf '#!/bin/bash\necho "$*" >> "$LOG"\n' > "$SETTINGS_SOURCE/venv/bin/ansible-playbook"
  chmod +x "$TESTDIR"/bin/* "$SETTINGS_SOURCE/venv/bin/ansible-playbook"
  PATCH="$REPO/patches/20261203_etherremix_montages"
}

teardown() {
  rm -rf "$TESTDIR"
}

@test "etherremix : jamais tout le dossier personnel" {
  ! grep -qF "lookup('env','HOME') }}:{{" "$APPS/vars/etherremix.yml"
  grep -qF '/Medias:ro"' "$APPS/vars/etherremix.yml"
  grep -qF '/mnt:/mnt:ro,rslave' "$APPS/vars/etherremix.yml"
}

@test "etherremix : échec obligatoire et GPU commun avec Silo" {
  grep -qx 'posttask_obligatoire: true' "$APPS/vars/etherremix.yml"
  grep -q 'posttask_obligatoire | default(false)' "$APPS/vars/generique.yml"
  grep -q 'templates/generique/gpu.yml' "$APPS/pretasks/etherremix.yml"
  grep -q 'templates/generique/gpu.yml' "$APPS/templates/generique/silo_stack.yml"
}

@test "ajouts des pretasks : jamais via specific_docker_info" {
  ! grep -qE '^ +specific_docker_info:' "$APPS/templates/generique/gpu.yml" "$APPS/pretasks/etherremix.yml"
  grep -q 'combine(ssdv2_docker_extra, recursive=True)' "$APPS/vars/generique.yml"
}

@test "patch : conteneur absent, rien à faire" {
  MOUNTS='' run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ ! -f "$LOG" ]
}

@test "etherremix : Traefik déclaré comme proxy de confiance" {
  grep -q 'ETHER_TRUSTED_PROXIES' "$APPS/pretasks/etherremix.yml"
}

@test "patch : proxy de confiance absent, recréation" {
  MOUNTS="$HOME/Medias /mnt" ADDRESS=172.0.0.2 run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ -f "$LOG" ]
}

@test "patch : déjà à jour, pas de recréation" {
  MOUNTS="$HOME/Medias /mnt" CENV=ETHER_TRUSTED_PROXIES=172.18.0.0/16 ADDRESS=172.0.0.2 run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ ! -f "$LOG" ]
}

@test "patch : conteneur arrêté ou sans propriétaire, réinstallation demandée" {
  MOUNTS="$HOME" ADDRESS='' run bash "$PATCH"
  [ "$status" -eq 0 ]
  [[ "$output" == *réinstaller* ]]
  MOUNTS="$HOME" ADDRESS=172.0.0.2 OWNER=1 run bash "$PATCH"
  [ "$status" -eq 0 ]
  [[ "$output" == *réinstaller* ]]
  [ ! -f "$LOG" ]
}

@test "patch : propriétaire présent, recréation avec le fichier personnalisé" {
  mkdir -p "$SETTINGS_STORAGE/vars"
  touch "$SETTINGS_STORAGE/vars/etherremix.yml"
  MOUNTS="$HOME /mnt" ADDRESS=172.0.0.2 run bash "$PATCH"
  [ "$status" -eq 0 ]
  grep -qF -- "--extra-vars @$SETTINGS_STORAGE/vars/etherremix.yml" "$LOG"
  grep -qF '"dns_required": false' "$LOG"
}

@test "etherremix : le code de première configuration précède la création du compte" {
  local task="$BATS_TEST_DIRNAME/../../includes/dockerapps/posttasks/etherremix.yml"
  local code owner
  code=$(grep -n '/setup/code"' "$task" | cut -d: -f1)
  owner=$(grep -n '/setup/local"' "$task" | cut -d: -f1)
  [ "$code" -lt "$owner" ]
  grep -q 'Cookie: "{{ etherremix_setup_session.cookies_string' "$task"
}
