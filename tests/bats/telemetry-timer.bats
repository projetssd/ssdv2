#!/usr/bin/env bats

# install_telemetry_timer.sh est lancé à chaque ouverture du menu : il ne doit
# toucher ni aux unités ni à systemd quand rien n'a changé (~3 s gagnées).

setup() {
  ROOT="$BATS_TEST_DIRNAME/../.."
  BIN="$BATS_TEST_TMPDIR/bin"; UNITS="$BATS_TEST_TMPDIR/units"; CALLS="$BATS_TEST_TMPDIR/calls"
  HOMEDIR="$BATS_TEST_TMPDIR/home/seed"
  mkdir -p "$BIN" "$UNITS" "$HOMEDIR/seedbox-compose/includes/config/scripts"
  : >"$HOMEDIR/seedbox-compose/includes/config/scripts/telemetry.py"
  : >"$CALLS"
  printf '#!/bin/sh\necho 0\n' >"$BIN/id"
  printf '#!/bin/sh\necho "seed:x:1000:1000::%s:/bin/bash"\n' "$HOMEDIR" >"$BIN/getent"
  # is-active : actif seulement si le fichier témoin existe
  cat >"$BIN/systemctl" <<SH
#!/bin/sh
echo "\$*" >>"$CALLS"
case "\$1" in
  is-active) [ -f "$BATS_TEST_TMPDIR/actif" ] ;;
  enable) touch "$BATS_TEST_TMPDIR/actif" ;;
esac
SH
  chmod +x "$BIN"/*
  export PATH="$BIN:$PATH" SSDV2_UNIT_DIR="$UNITS" SSDV2_OWNER=seed SETTINGS_SOURCE="$HOMEDIR/seedbox-compose"
}

appels() { grep -cE "^(daemon-reload|enable|restart)" "$CALLS" || true; }

@test "première exécution : unités écrites, systemd rechargé, minuteur activé" {
  run bash "$ROOT/includes/config/scripts/install_telemetry_timer.sh"
  [ "$status" -eq 0 ]
  [ -f "$UNITS/ssdv2-telemetry-seed.service" ] && [ -f "$UNITS/ssdv2-telemetry-seed.timer" ]
  grep -q "^daemon-reload" "$CALLS" && grep -q "^enable --now ssdv2-telemetry-seed.timer" "$CALLS"
}

@test "relance sans changement : ni rechargement ni redémarrage" {
  bash "$ROOT/includes/config/scripts/install_telemetry_timer.sh"
  : >"$CALLS"
  run bash "$ROOT/includes/config/scripts/install_telemetry_timer.sh"
  [ "$status" -eq 0 ]
  [ "$(appels)" -eq 0 ]
}

@test "unité modifiée ou minuteur arrêté : tout est réappliqué" {
  bash "$ROOT/includes/config/scripts/install_telemetry_timer.sh"
  echo "# modifié" >>"$UNITS/ssdv2-telemetry-seed.timer"
  : >"$CALLS"
  bash "$ROOT/includes/config/scripts/install_telemetry_timer.sh"
  grep -q "^restart ssdv2-telemetry-seed.timer" "$CALLS"
  ! grep -q "modifié" "$UNITS/ssdv2-telemetry-seed.timer"
  rm "$BATS_TEST_TMPDIR/actif"; : >"$CALLS"
  bash "$ROOT/includes/config/scripts/install_telemetry_timer.sh"
  grep -q "^enable --now" "$CALLS"
}
