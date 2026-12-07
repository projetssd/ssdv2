#!/usr/bin/env bats

# Bascule de l'image de la WebUI : hôte, WebUI elle-même, serveur non concerné.

setup() {
  export SETTINGS_SOURCE="$BATS_TEST_TMPDIR/source"
  export SETTINGS_STORAGE="$BATS_TEST_TMPDIR/storage"
  export CALLS="$BATS_TEST_TMPDIR/calls"
  mkdir -p "$SETTINGS_SOURCE/venv/bin" "$SETTINGS_STORAGE/vars" "$BATS_TEST_TMPDIR/bin"
  : >"$CALLS"
  PATCH="$BATS_TEST_DIRNAME/../../patches/20261207_ssdv2webui_image"
  export IMAGE="ghcr.io/kesurof/ssdv2-webui:latest"
  export SSDV2_CONTAINER_MARKER="$BATS_TEST_TMPDIR/dockerenv"
  cat >"$BATS_TEST_TMPDIR/bin/docker" <<'STUB'
#!/bin/bash
case "$*" in
  info) exit 0 ;;
  *"{{.Config.Image}}"*) [ -n "$IMAGE" ] || exit 1; echo "$IMAGE" ;;
  *"{{.Id}}"*) echo "abc123def456" ;;
  *"{{.State.Running}}"*) exit 1 ;;
  *) echo "docker $*" >>"$CALLS" ;;
esac
STUB
  cat >"$SETTINGS_SOURCE/venv/bin/python3" <<'STUB'
#!/bin/bash
[ "$1" = "-c" ] || echo "python $*" >>"$CALLS"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/docker" "$SETTINGS_SOURCE/venv/bin/python3"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "hôte : recrée la WebUI sur la nouvelle image et corrige les vars" {
  echo "image: 'ghcr.io/kesurof/ssdv2-webui:latest'" >"$SETTINGS_STORAGE/vars/ssdv2webui.yml"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  grep -q "ssdv2webui --image ghcr.io/projetssd/ssdv2-webui:latest" "$CALLS"
  grep -q "ghcr.io/projetssd/ssdv2-webui" "$SETTINGS_STORAGE/vars/ssdv2webui.yml"
}

@test "image personnalisée ou WebUI absente : rien n'est recréé" {
  IMAGE="exemple/ma-webui:1" run bash "$PATCH"
  [ "$status" -eq 0 ]
  IMAGE="" run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "depuis la WebUI : conteneur d'aide et code différé, sans recréation" {
  touch "$SSDV2_CONTAINER_MARKER"
  SSDV2_OWN_HOSTNAME=abc123 run bash "$PATCH"
  [ "$status" -eq 75 ]
  grep -q "docker run -d --name ssdv2webui-image-switch" "$CALLS"
  ! grep -q "^python" "$CALLS"
}

@test "apply_patches : un patch différé n'est ni marqué ni bloquant" {
  mkdir -p "$SETTINGS_SOURCE/patches"
  echo 'exit 75' >"$SETTINGS_SOURCE/patches/1_differe"
  echo 'true' >"$SETTINGS_SOURCE/patches/2_suivant"
  source <(awk '/^function apply_patches\(\)/,/^}/' "$BATS_TEST_DIRNAME/../../includes/functions.sh")
  run apply_patches
  [ "$status" -eq 0 ]
  ! grep -qx 1_differe "$SETTINGS_STORAGE/conf/.ssdv2-patches"
  grep -qx 2_suivant "$SETTINGS_STORAGE/conf/.ssdv2-patches"
}
