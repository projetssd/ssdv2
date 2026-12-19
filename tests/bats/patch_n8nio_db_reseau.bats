# Migration : db-n8nio quitte traefik_proxy pour n8nio-net.
# Docker est simulé : les réseaux de chaque conteneur sont des fichiers.

setup() {
  ROOT="$BATS_TEST_DIRNAME/../.."
  PATCH="$ROOT/patches/20261219_n8nio_db_reseau"
  export STATE="$BATS_TEST_TMPDIR/docker"
  export SSDV2_CONTAINER_MARKER="$BATS_TEST_TMPDIR/absent"
  mkdir -p "$STATE/bin" "$STATE/nets"
  echo traefik_proxy > "$STATE/nets/n8nio"
  echo traefik_proxy > "$STATE/nets/db-n8nio"
  echo "DB_POSTGRESDB_HOST=db-n8nio" > "$STATE/env"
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

@test "ancienne installation : la base passe sur n8nio-net, n8nio garde traefik_proxy" {
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/nets/db-n8nio")" = "n8nio-net" ]
  [ "$(cat "$STATE/nets/n8nio")" = $'traefik_proxy\nn8nio-net' ]
  grep -qx 'restart n8nio' "$STATE/calls"
}

@test "deuxième passage : aucun changement, aucun redémarrage" {
  bash "$PATCH"
  : > "$STATE/calls"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  ! grep -qE '^(restart|network (create|connect|disconnect))' "$STATE/calls"
}

@test "réseau ajouté par l'utilisateur : conservé" {
  echo perso >> "$STATE/nets/db-n8nio"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/nets/db-n8nio")" = $'perso\nn8nio-net' ]
}

@test "n8nio sur une autre base : rien n'est touché" {
  echo "DB_POSTGRESDB_HOST=postgres.exemple.fr" > "$STATE/env"
  run bash "$PATCH"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/nets/db-n8nio")" = "traefik_proxy" ]
}

@test "n8nio non installé : sans objet" {
  rm "$STATE/nets/n8nio"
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
  grep -qx traefik_proxy "$STATE/nets/db-n8nio"
}

@test "installation neuve : base sur n8nio-net seulement, n8n sur traefik_proxy et n8nio-net" {
  local root="$ROOT/includes/dockerapps"
  run awk '/- name: .Deploying db-/,/state: started/' "$root/pretasks/n8nio.yml"
  [[ "$output" == *"name: '{{ pgrole }}-net'"* ]]
  [[ "$output" != *"traefik_proxy"* ]]
  grep -q 'name: n8nio-net' "$root/vars/n8nio.yml"
  grep -q 'name: traefik_proxy' "$root/vars/n8nio.yml"
}
