# Migration : db-baserow quitte traefik_proxy pour baserow-net.
# Docker est simulé : les réseaux de chaque conteneur sont des fichiers.

setup() {
  ROOT="$BATS_TEST_DIRNAME/../.."
  PATCH="$ROOT/patches/20261216_baserow_db_reseau"
  export STATE="$BATS_TEST_TMPDIR/docker"
  export SSDV2_CONTAINER_MARKER="$BATS_TEST_TMPDIR/absent"
  mkdir -p "$STATE/bin" "$STATE/nets"
  echo traefik_proxy > "$STATE/nets/baserow"
  echo traefik_proxy > "$STATE/nets/db-baserow"
  echo "DATABASE_HOST=db-baserow" > "$STATE/env"
  cat > "$STATE/bin/docker" <<'STUB'
#!/bin/bash
echo "$*" >> "$STATE/calls"
case "$1" in
  info) exit 0 ;;
  restart) [ ! -e "$STATE/restart-fails" ] ;;
  inspect)
    if [ "$2" != "-f" ]; then [ -e "$STATE/nets/$2" ]; exit; fi
    case "$3" in
      *Env*) cat "$STATE/env" ;;
      *Running*) echo true ;;
      *) cat "$STATE/nets/$4" ;;
    esac ;;
  network)
    case "$2" in
      inspect) [ -e "$STATE/net-created" ] ;;
      create) touch "$STATE/net-created" ;;
      connect) echo "$3" >> "$STATE/nets/$4" ;;
      disconnect) sed -i "/^$3\$/d" "$STATE/nets/$4" ;;
    esac ;;
esac
STUB
  chmod +x "$STATE/bin/docker"
  PATH="$STATE/bin:$PATH"
}

@test "ancienne installation : la base passe sur baserow-net, Baserow garde traefik_proxy" {
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/nets/db-baserow")" = "baserow-net" ]
  [ "$(cat "$STATE/nets/baserow")" = $'traefik_proxy\nbaserow-net' ]
  grep -qx 'restart baserow' "$STATE/calls"
}

@test "deuxième passage : aucun changement, aucun redémarrage" {
  bash "$PATCH"
  : > "$STATE/calls"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  ! grep -qE '^(restart|network (create|connect|disconnect))' "$STATE/calls"
}

@test "réseau ajouté par l'utilisateur : conservé" {
  echo perso >> "$STATE/nets/db-baserow"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/nets/db-baserow")" = $'perso\nbaserow-net' ]
}

@test "Baserow sur une autre base : rien n'est touché" {
  echo "DATABASE_HOST=postgres.exemple.fr" > "$STATE/env"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/nets/db-baserow")" = "traefik_proxy" ]
}

@test "Baserow non installé : sans objet" {
  rm "$STATE/nets/baserow"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  ! grep -q '^network' "$STATE/calls"
}

@test "contexte conteneur (WebUI) : différé, Docker non appelé" {
  touch "$SSDV2_CONTAINER_MARKER"
  run bash "$PATCH"
  [ "$status" -eq 75 ]
  [ ! -e "$STATE/calls" ]
}

@test "redémarrage en échec : la base revient sur traefik_proxy, pas de marqueur" {
  touch "$STATE/restart-fails"
  run bash "$PATCH"
  [ "$status" -eq 1 ]
  grep -qx traefik_proxy "$STATE/nets/db-baserow"
}

@test "installation neuve : la pretask place la base sur baserow-net seulement" {
  local task="$ROOT/includes/dockerapps/pretasks/baserow.yml"
  run awk '/- name: Deploying db-/,/healthcheck:/' "$task"
  [[ "$output" == *"name: '{{ pgrole }}-net'"* ]]
  [[ "$output" != *"traefik_proxy"* ]]
  grep -q "combine({'networks': baserow_networks + \[baserow_net\]})" "$task"
}
