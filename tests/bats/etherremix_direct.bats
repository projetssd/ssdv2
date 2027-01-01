#!/usr/bin/env bats

# Menu « Ether-Remix sans Cloudflare » : ordre des actions et retour arrière.
# Tout est simulé : aucune commande réelle n'est lancée.

setup() {
  export SETTINGS_SOURCE="$BATS_TEST_DIRNAME/../.."
  export SETTINGS_STORAGE="$BATS_TEST_TMPDIR/seedbox"
  CALLS="$BATS_TEST_TMPDIR/calls"
  : >"$CALLS"
  # shellcheck source=/dev/null
  source "$SETTINGS_SOURCE/includes/menus-etherremix.sh"
  manage_account_yml() { echo "account $*" >>"$CALLS"; }
  deploy_traefik() { echo traefik >>"$CALLS"; [ ! -e "$BATS_TEST_TMPDIR/fail" ] || { rm "$BATS_TEST_TMPDIR/fail"; return 1; }; }
  ansible-playbook() { echo "ansible ${1##*/} ${3:-}" >>"$CALLS"; }
  docker() { echo "docker $*" >>"$CALLS"; }
  python3() { echo "url ${*:2}" >>"$CALLS"; }
  curl() { case "$*" in *identity) printf 200 ;; *) printf 404 ;; esac; }
}

calls() { grep -v '^docker inspect' "$CALLS" | sed "s|$SETTINGS_STORAGE[^ ]*|CONFIG|"; }

@test "activation : Traefik, CrowdSec, DNS puis adresse dans Ether-Remix" {
  run etherremix_direct_enable direct.example.test
  [ "$status" -eq 0 ]
  diff <(calls) - <<'OUT'
account etherremix.direct_https true
traefik
ansible crowdsec_whitelist.yml 
ansible etherremix_direct_dns.yml etherremix_direct_dns_state=present
url --check add https://direct.example.test:9443 CONFIG
docker stop etherremix
url add https://direct.example.test:9443 CONFIG
docker start etherremix
OUT
}

@test "échec de Traefik : option remise à false et Traefik redéployé, rien d'autre" {
  touch "$BATS_TEST_TMPDIR/fail"
  run etherremix_direct_enable direct.example.test
  [ "$status" -eq 1 ]
  diff <(calls) - <<'OUT'
account etherremix.direct_https true
traefik
account etherremix.direct_https false
traefik
OUT
}

@test "console accessible : ni DNS ni adresse publiée" {
  curl() { printf 200; }
  run etherremix_direct_enable direct.example.test
  [ "$status" -eq 1 ]
  ! grep -qE 'dns|^url' "$CALLS"
  grep -q '^account etherremix.direct_https false$' "$CALLS"
}

@test "désactivation : adresse retirée, Traefik recréé, DNS supprimé" {
  run etherremix_direct_disable direct.example.test
  [ "$status" -eq 0 ]
  grep -q '^url remove ' "$CALLS"
  grep -q '^account etherremix.direct_https false$' "$CALLS"
  grep -q 'etherremix_direct_dns_state=absent' "$CALLS"
}
