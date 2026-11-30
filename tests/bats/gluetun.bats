#!/usr/bin/env bats
# includes/config/scripts/gluetun.sh : saisies du VPN (issue #120).

setup() {
  TESTDIR="$(mktemp -d)"
  export SETTINGS_SOURCE="$TESTDIR/source"
  mkdir -p "$SETTINGS_SOURCE/includes" "$TESTDIR/bin"
  # functions.sh factice : on enregistre seulement les appels à manage_account_yml
  cat > "$SETTINGS_SOURCE/includes/functions.sh" <<'EOF'
manage_account_yml() { printf '%s=%s\n' "$1" "$2" >> "$TESTDIR/calls"; }
EOF
  printf '#!/bin/sh\n' > "$TESTDIR/bin/clear"; chmod +x "$TESTDIR/bin/clear"
  export TESTDIR PATH="$TESTDIR/bin:$PATH"
  SCRIPT="$BATS_TEST_DIRNAME/../../includes/config/scripts/gluetun.sh"
}

teardown() {
  rm -rf "$TESTDIR"
}

@test "gluetun : la réponse y/n est enregistrée telle quelle (pas ' reponse')" {
  run bash "$SCRIPT" <<'EOF'
n
MonVPN
openvpn
bob
secret
fr
EOF
  [ "$status" -eq 0 ]
  grep -qx 'config=n' "$TESTDIR/calls"
  ! grep -q 'reponse' "$TESTDIR/calls"
}

@test "gluetun : le chemin du custom.conf openvpn garde sa casse" {
  run bash "$SCRIPT" <<'EOF'
y
openvpn
/Home/Toto/Mon VPN/Custom.conf
bob
secret
EOF
  [ "$status" -eq 0 ]
  grep -qx 'vpn.config=/Home/Toto/Mon VPN/Custom.conf' "$TESTDIR/calls"
}

@test "gluetun : mots de passe et clés privées sont lus sans écho" {
  # Chaque lecture de secret doit utiliser read -s (aucune lecture « nue »).
  for var in OPENVPN_PASSWORD WIREGUARD_PRIVATE_KEY WIREGUARD_PRESHARED_KEY; do
    run grep -E "^[[:space:]]*read .*\b${var}\b" "$SCRIPT"
    [ "$status" -eq 0 ]
    while IFS= read -r line; do
      [[ "$line" =~ read\ -[a-z]*s[a-z]*\  ]]
    done <<< "$output"
  done
}

@test "gluetun : les secrets saisis sont bien transmis à manage_account_yml" {
  run bash "$SCRIPT" <<'EOF'
n
mullvad
wireguard
CLEPRIVEE
10.0.0.2/32
fr
EOF
  [ "$status" -eq 0 ]
  grep -qx 'vpn.wireguard_prive=CLEPRIVEE' "$TESTDIR/calls"
  grep -qx 'vpn.country=fr' "$TESTDIR/calls"
}
