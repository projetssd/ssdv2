#!/usr/bin/env bats

# Parcours : listes d'applications, dossiers, réponses privées et reprise.

setup() {
  ROOT="$BATS_TEST_DIRNAME/../.."
  export HOME="$BATS_TEST_TMPDIR/home" SETTINGS_SOURCE="$BATS_TEST_TMPDIR/src" SETTINGS_STORAGE="$BATS_TEST_TMPDIR/storage"
  mkdir -p "$HOME/.config/ssd" "$SETTINGS_SOURCE"
  source "$ROOT/includes/stacks.sh"
  sqlite3 "$SETTINGS_SOURCE/ssddb" "create table applications(name primary key, status, subdomain, port)"
}

@test "parcours : chaque application existe au catalogue" {
  local stack server app
  for stack in streaming debrid torrent; do
    for server in plex jellyfin emby; do
      while read -r app; do
        [ -f "$ROOT/includes/dockerapps/vars/$app.yml" ] || { echo "$app"; return 1; }
      done < <(stack_apps "$stack" "$server" 1 1)
    done
  done
}

@test "parcours : relais, 4K et dossiers selon les choix" {
  [ "$(stack_apps streaming '' 0 0 | paste -sd ' ')" = "streamfusion etherremix ssdv2proxy" ]
  [ "$(stack_apps streaming '' 0 1 | head -1)" = ssdv2-relay ]
  [ "$(stack_apps torrent emby 0 0 | paste -sd ' ')" = "qbittorrent prowlarr radarr sonarr bazarr seerr emby" ]
  [[ "$(stack_apps debrid plex 1 0 | paste -sd ' ')" == *"radarr4k sonarr4k decypharrgate plex" ]]
  [ -z "$(stack_folders streaming 0)" ]
  [ "$(stack_folders debrid 1 | paste -sd ' ')" = "Films Series Films4K Series4K" ]
}

@test "parcours : une application installée est ignorée, sauf après un échec" {
  sqlite3 "$SETTINGS_SOURCE/ssddb" "insert into applications(name) values ('radarr')"
  stack_app_installed radarr
  ! stack_app_installed sonarr
  echo radarr >"$STACK_STATE"
  ! stack_app_installed radarr
}

@test "parcours : réponses écrites en 0600 pour Ansible" {
  RELAY=1 W_URL=https://w.example.dev W_TOKEN='t"o k' TMDB=cle ADMIN=admin ER_USER=bob ER_PASS='mot de passe long' PM_PASS=autremotdepasse
  stack_write_answers
  [ "$(stat -c %a "$STACK_ANSWERS")" = 600 ]
  [ "$(jq -r .streamfusion_ad_base_url "$STACK_ANSWERS")" = "$RELAY_INTERNAL_URL" ]
  [ "$(jq -r .ssdv2_relay_preset_token "$STACK_ANSWERS")" = 't"o k' ]
  [ "$(jq -r .etherremix_preset_password "$STACK_ANSWERS")" = 'mot de passe long' ]
  [ "$(stat -c %a "$SETTINGS_STORAGE/conf/ssdv2proxy.auth")" = 600 ]
}

@test "parcours : un conteneur arrêté ou qui redémarre en boucle est un échec" {
  export STACK_SETTLE=0
  t() { printf '%s' "$1"; }
  docker() {
    [ "$1" = logs ] && return 0
    case "$3" in
      '{{.RestartCount}}') cat "$BATS_TEST_TMPDIR/n" 2>/dev/null || echo 0 ;;
      *) echo "$STATE" ;;
    esac
  }
  STATE="running 0" stack_app_running seerr
  STATE="exited 0" run stack_app_running jellyfin
  [ "$status" -eq 1 ]
  STATE="restarting 4" run stack_app_running seerr
  [ "$status" -eq 1 ]
  [ "$(stack_container streamfusion)" = stream-fusion ]
}
