#!/usr/bin/env bats
# Connexion Plex : aucun appel réel, curl et manage_account_yml sont simulés.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../../includes/config/scripts/plex_token.sh"
  mkdir -p "$BATS_TEST_TMPDIR/src/includes" "$BATS_TEST_TMPDIR/bin"
  export SETTINGS_SOURCE="$BATS_TEST_TMPDIR/src" OUT="$BATS_TEST_TMPDIR"
  cat > "$SETTINGS_SOURCE/includes/functions.sh" <<'STUB'
manage_account_yml() { printf '%s=%s\n' "$1" "$2" >> "$OUT/account"; }
gettext() { printf '%s' "$1"; }
STUB
  : > "$SETTINGS_SOURCE/includes/variables.sh"
  cat > "$BATS_TEST_TMPDIR/bin/curl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" > "$OUT/args"
cat > "$OUT/form"
printf '%s' "$REPLY_JSON"
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "plex_token: succès, mot de passe spécial conservé et absent de la ligne de commande" {
  export REPLY_JSON='{"authToken":"tok123"}'
  run bash "$SCRIPT" <<< $'moi@example.com\n  a b\\c*&  \n'
  [ "$status" -eq 0 ]
  grep -Fx 'plex.sesame=  a b\c*&  ' "$OUT/account"
  grep -Fx 'plex.token=tok123' "$OUT/account"
  grep -F 'password=++a+b%5Cc%2A%26++' "$OUT/form"
  ! grep -F 'password' "$OUT/args"
  ! grep -F 'verificationCode' "$OUT/form"
}

@test "plex_token: le code de double authentification est transmis à part" {
  export REPLY_JSON='{"authToken":"tok123"}'
  run bash "$SCRIPT" <<< $'moi\nsecret\n123456'
  [ "$status" -eq 0 ]
  grep -F 'password=secret&verificationCode=123456' "$OUT/form"
}

@test "plex_token: refus, rien n'est enregistré" {
  export REPLY_JSON='{"errors":[{"message":"Invalid email"}]}'
  run bash "$SCRIPT" <<< $'moi\nfaux\n'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid email"* ]]
  [ ! -e "$OUT/account" ]
}
