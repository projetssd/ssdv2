#!/usr/bin/env bats
# Connexion Plex : aucun appel réel, curl et manage_account_yml sont simulés.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../../includes/config/scripts/plex_token.sh"
  mkdir -p "$BATS_TEST_TMPDIR/src/includes" "$BATS_TEST_TMPDIR/bin"
  export SETTINGS_SOURCE="$BATS_TEST_TMPDIR/src" OUT="$BATS_TEST_TMPDIR"
  cat > "$SETTINGS_SOURCE/includes/functions.sh" <<'STUB'
manage_account_yml() { printf '%s=%s\n' "$1" "$2" >> "$OUT/account"; }
gettext() { printf '%s' "$1"; }
plex_client_id() { echo ssdv2-test; }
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
  ! grep -F 'plex.sesame' "$OUT/account"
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

@test "plex_token: sans saisie, aucun appel à plex.tv" {
  run bash "$SCRIPT" < /dev/null
  [ "$status" -eq 3 ]
  [ ! -e "$OUT/args" ]
}

# Charge les fonctions réelles, avec compte, curl, docker et connexion simulés.
harness() {
  cat > "$OUT/harness.sh" <<STUB
source <(sed -n '/^function plex_client_id()/,/^# Recrée les conteneurs/p' "$BATS_TEST_DIRNAME/../../includes/functions.sh")
get_from_account_yml() { [ "\$1" = plex.token ] && echo "\${TOKEN:-tok}" || echo moi; }
gettext() { printf '%s' "\$1"; }
curl() { echo "\$*" >> "$OUT/args"; cat >/dev/null; printf '%s' "\${HTTP:-200}"; }
docker() { echo "docker \$1" >> "$OUT/calls"; }
launch_service() { echo launch >> "$OUT/calls"; return "\${LAUNCH_RC:-0}"; }
log_write() { :; }
pause() { :; }
STUB
}

@test "plex_ensure_token: sans terminal, jeton valide réutilisé et absent de ps" {
  harness
  run bash -c ". '$OUT/harness.sh'; plex_ensure_token" < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *SSDV2_PROMPT* ]]
  ! grep -F tok "$OUT/args"
}

@test "plex_ensure_token: plex.tv indisponible, jeton conservé" {
  harness
  for code in 000 429 503; do
    HTTP=$code run bash -c ". '$OUT/harness.sh'; plex_ensure_token" < /dev/null
    [ "$status" -eq 0 ]
  done
}

@test "plex: jeton refusé ou absent sans terminal, rien n'est détruit" {
  harness
  HTTP=401 run bash -c ". '$OUT/harness.sh'; relance_container plex" < /dev/null
  [ "$status" -eq 3 ]
  TOKEN=notfound run bash -c ". '$OUT/harness.sh'; relance_container plex" < /dev/null
  [ "$status" -eq 3 ]
  [ ! -e "$OUT/calls" ]
}

@test "relance_container: application retirée du catalogue, rien n'est détruit" {
  harness
  run bash -c ". '$OUT/harness.sh'; relance_container retiree" < /dev/null
  [ "$status" -eq 1 ]
  [ ! -e "$OUT/calls" ]
}

@test "relance_container: l'échec de launch_service est propagé" {
  harness
  mkdir -p "$SETTINGS_SOURCE/includes/dockerapps/vars"
  : > "$SETTINGS_SOURCE/includes/dockerapps/vars/autre.yml"
  LAUNCH_RC=7 run bash -c ". '$OUT/harness.sh'; relance_container autre" < /dev/null
  [ "$status" -eq 7 ]
}

@test "plex_ensure_token: en terminal, Entrée conserve le compte et n relance la connexion" {
  harness
  mkdir -p "$SETTINGS_SOURCE/includes/config/scripts"
  printf '#!/bin/sh\necho login >> "%s/calls"\n' "$OUT" > "$SETTINGS_SOURCE/includes/config/scripts/plex_token.sh"
  chmod +x "$SETTINGS_SOURCE/includes/config/scripts/plex_token.sh"
  export SETTINGS_STORAGE="$OUT"
  printf '\n' | timeout 20 script -qec "bash -c \". '$OUT/harness.sh'; plex_ensure_token\"" /dev/null
  [ ! -e "$OUT/calls" ]
  printf 'n\n' | timeout 20 script -qec "bash -c \". '$OUT/harness.sh'; plex_ensure_token\"" /dev/null
  grep -Fx login "$OUT/calls"
}

@test "ssdv2ctl: plex sans connexion possible, aucune suppression" {
  run python3 - "$BATS_TEST_DIRNAME/../.." <<'PY'
import importlib.machinery, importlib.util, pathlib, sys, types

source = pathlib.Path(sys.argv[1])
loader = importlib.machinery.SourceFileLoader("ctl", str(source / "ssdv2ctl"))
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("ctl", loader))
loader.exec_module(module)
calls = []

def fake(src, storage, function, *args, **kwargs):
    calls.append(function)
    return types.SimpleNamespace(returncode=3)

module.run_bash_function = fake
module.run_ssdv2_mutation = lambda *a, **k: calls.append("mutation")
module.require_app = lambda *a, **k: None
module.read_account_value = lambda *a, **k: "x"
module.app_requires_subdomain = lambda *a, **k: False

for command, installed in (("reinstall", True), ("recreate", True), ("install", False)):
    module.is_installed = lambda *a, **k: installed
    args = [source, source, "plex"] + ([None, None] if command == "install" else [])
    try:
        getattr(module, f"command_app_{command}")(*args)
    except module.CtlError as exc:
        assert "Plex" in exc.message
    else:
        raise AssertionError(command)

assert calls == ["plex_ensure_token"] * 3, calls
PY
  [ "$status" -eq 0 ]
}

@test "patch plex_sesame : supprime le mot de passe seulement s'il existe" {
  cat > "$SETTINGS_SOURCE/includes/functions.sh" <<'STUB'
account_cache_ensure() { [ -z "${UNREADABLE:-}" ]; }
account_cache_get() { printf '%s' "${SESAME:-}"; }
manage_account_yml() { printf '%s=[%s]\n' "$1" "$2" >> "$OUT/account"; }
STUB
  touch "$OUT/all.yml"
  echo "ANSIBLE_VARS=$OUT/all.yml" > "$SETTINGS_SOURCE/includes/variables.sh"
  patch="$BATS_TEST_DIRNAME/../../patches/20261204_plex_sesame"
  run bash "$patch"
  [ "$status" -eq 0 ]
  [ ! -e "$OUT/account" ]
  UNREADABLE=1 run bash "$patch"
  [ "$status" -eq 1 ]
  SESAME=secret run bash "$patch"
  [ "$status" -eq 0 ]
  grep -Fx 'plex.sesame=[ ]' "$OUT/account"
  [[ "$output" != *secret* ]]
}
