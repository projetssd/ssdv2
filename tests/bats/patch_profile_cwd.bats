#!/usr/bin/env bats

# Migration de ~/.profile : le shell de connexion garde son répertoire (#151).
# Installation neuve, existante, déjà corrigée, WebUI (différée), échec.

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export USER=tester
  export SETTINGS_SOURCE="$HOME/seedbox-compose"
  export SETTINGS_STORAGE="$HOME/seedbox"
  export SSDV2_CONTAINER_MARKER="$BATS_TEST_TMPDIR/no-dockerenv"
  PATCH="$BATS_TEST_DIRNAME/../../patches/20261214_profile_cwd"
  mkdir -p "$SETTINGS_SOURCE" "$SETTINGS_STORAGE/conf"
  cat >"$SETTINGS_SOURCE/profile.sh" <<'SH'
export SSDV2_LOADED=1
SH
  OLD="cd $SETTINGS_SOURCE && source profile.sh && cd /home/tester"
  NEW="if [ -n \"\${BASH_VERSION:-}\${ZSH_VERSION:-}\" ] && [ -r $SETTINGS_SOURCE/profile.sh ]; then . $SETTINGS_SOURCE/profile.sh; fi"
  PROFILE="$HOME/.profile"
}

legacy_profile() {
  printf '%s\n' '# perso avant' 'export MON_ALIAS=1' \
    "alias seedbox='cd $SETTINGS_SOURCE && ./seedbox.sh'" "$OLD" clear logo \
    'export MON_APRES=2' >"$PROFILE"
}

@test "installation existante : l'ancienne ligne est remplacée à sa place" {
  legacy_profile
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  expected=$(printf '%s\n' '# perso avant' 'export MON_ALIAS=1' \
    "alias seedbox='cd $SETTINGS_SOURCE && ./seedbox.sh'" "$NEW" clear logo 'export MON_APRES=2')
  [ "$(cat "$PROFILE")" = "$expected" ]
}

@test "bash -lc conserve réellement le répertoire courant" {
  legacy_profile
  run env -i HOME="$HOME" USER=tester PATH="$PATH" bash -lc 'cd /tmp && bash -lc "echo CWD=\$PWD"'
  [[ "$output" == *"CWD=$HOME"* ]]   # avant : le répertoire est perdu
  bash "$PATCH"
  # Le profil de l'utilisateur ne doit pas dépendre de ~/.config/ssd/env ici.
  run env -i HOME="$HOME" USER=tester PATH="$PATH" bash -c 'cd /tmp && bash -lc "echo CWD=\$PWD"'
  [[ "$output" == *"CWD=/tmp"* ]]
  run env -i HOME="$HOME" USER=tester PATH="$PATH" bash -lc 'echo "LOADED=${SSDV2_LOADED:-0} CWD=$PWD"'
  [[ "$output" == *"LOADED=1"* ]]
}

@test "profil déjà corrigé : fichier strictement identique, idempotent" {
  legacy_profile
  bash "$PATCH"
  cp -p "$PROFILE" "$BATS_TEST_TMPDIR/ref"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  cmp "$PROFILE" "$BATS_TEST_TMPDIR/ref"
  [ "$(grep -cxF -- "$NEW" "$PROFILE")" -eq 1 ]
}

@test "installation neuve (ligne du rôle déjà présente) : rien ne change" {
  printf '%s\n' "$NEW" clear logo >"$PROFILE"
  cp -p "$PROFILE" "$BATS_TEST_TMPDIR/ref"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  cmp "$PROFILE" "$BATS_TEST_TMPDIR/ref"
}

@test "ancienne et nouvelle lignes présentes (nouvelle d'abord) : pas de doublon" {
  printf '%s\n' perso "$NEW" "$OLD" clear >"$PROFILE"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' perso "$NEW" clear)" = "$(cat "$PROFILE")" ]
}

@test "ancienne et nouvelle lignes présentes (ancienne d'abord) : pas de doublon" {
  printf '%s\n' perso "$OLD" "$NEW" clear >"$PROFILE"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' perso "$NEW" clear)" = "$(cat "$PROFILE")" ]
  cp -p "$PROFILE" "$BATS_TEST_TMPDIR/ref"
  run bash "$PATCH"
  cmp "$PROFILE" "$BATS_TEST_TMPDIR/ref"
}

@test "plusieurs anciennes lignes : une seule nouvelle, à la place de la première" {
  printf '%s\n' perso "$OLD" milieu "$OLD" clear >"$PROFILE"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' perso "$NEW" milieu clear)" = "$(cat "$PROFILE")" ]
}

@test "personnalisations, droits, inode et absence de retour final conservés" {
  printf '%s\n%s' "$OLD" 'export SANS_NEWLINE=1' >"$PROFILE"
  chmod 600 "$PROFILE"
  inode=$(stat -c %i "$PROFILE")
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$PROFILE")" = 600 ]
  [ "$(stat -c %i "$PROFILE")" = "$inode" ]
  [ "$(tail -c 21 "$PROFILE")" = 'export SANS_NEWLINE=1' ]
  [ -n "$(tail -c1 "$PROFILE")" ]
}

@test "lien symbolique : la cible est modifiée, le lien conservé" {
  legacy_profile
  mv "$PROFILE" "$HOME/dotfiles-profile"
  ln -s "$HOME/dotfiles-profile" "$PROFILE"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ -L "$PROFILE" ]
  grep -qxF -- "$NEW" "$HOME/dotfiles-profile"
}

@test "autre utilisateur ou autre cd personnalisé : non touché" {
  printf '%s\n' "cd /home/autre && source profile.sh && cd /home/autre" 'cd /srv && ls' >"$PROFILE"
  cp -p "$PROFILE" "$BATS_TEST_TMPDIR/ref"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  cmp "$PROFILE" "$BATS_TEST_TMPDIR/ref"
}

@test "pas de ~/.profile sur l'hôte : rien à migrer" {
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ ! -e "$PROFILE" ]
}

@test "WebUI (conteneur) : différé 75, profil jamais touché" {
  legacy_profile
  cp -p "$PROFILE" "$BATS_TEST_TMPDIR/ref"
  touch "$SSDV2_CONTAINER_MARKER"
  run bash "$PATCH"
  [ "$status" -eq 75 ]
  cmp "$PROFILE" "$BATS_TEST_TMPDIR/ref"
}

@test "WebUI sans ~/.profile visible : toujours différé, jamais « appliqué »" {
  touch "$SSDV2_CONTAINER_MARKER"
  run bash "$PATCH"
  [ "$status" -eq 75 ]
}

@test "fichier non modifiable : échec et profil intact" {
  legacy_profile
  chmod 444 "$PROFILE"
  [ -w "$PROFILE" ] && skip "exécuté en root"
  run bash "$PATCH"
  [ "$status" -eq 1 ]
}

@test "apply_patches : 75 sans marqueur, hôte ensuite marqué, échec sans marqueur" {
  source "$BATS_TEST_DIRNAME/../../includes/functions.sh"
  mkdir -p "$SETTINGS_SOURCE/patches"
  cp "$PATCH" "$SETTINGS_SOURCE/patches/20261214_profile_cwd"
  marker="$SETTINGS_STORAGE/conf/.ssdv2-patches"
  legacy_profile
  # WebUI : différé
  touch "$SSDV2_CONTAINER_MARKER"
  run apply_patches
  [ "$status" -eq 0 ]
  if grep -qx 20261214_profile_cwd "$marker"; then false; fi
  grep -qF 'source profile.sh && cd' "$PROFILE"
  # Hôte en échec
  rm "$SSDV2_CONTAINER_MARKER"
  chmod 444 "$PROFILE"
  if [ ! -w "$PROFILE" ]; then
    run apply_patches
    [ "$status" -ne 0 ]
    ! grep -qx 20261214_profile_cwd "$marker"
    chmod 644 "$PROFILE"
  fi
  # Hôte : appliqué puis marqué
  run apply_patches
  [ "$status" -eq 0 ]
  grep -qx 20261214_profile_cwd "$marker"
  if grep -qF 'source profile.sh && cd' "$PROFILE"; then false; fi
}

@test "cohérence avec le rôle user_environment (PR #152) : même ligne" {
  legacy_profile
  bash "$PATCH"
  role="$BATS_TEST_DIRNAME/../../includes/config/roles/user_environment/tasks/main.yml"
  fragment='if [ -n "${BASH_VERSION:-}${ZSH_VERSION:-}" ] && [ -r {{ profile_script }} ]; then . {{ profile_script }}; fi'
  grep -qF -- "$fragment" "$role"
  expected="${fragment//\{\{ profile_script \}\}/$SETTINGS_SOURCE/profile.sh}"
  grep -qxF -- "$expected" "$PROFILE"
}
