#!/usr/bin/env bash
# Configure la synchronisation SSDV2, non bloquante.
set -Eeuo pipefail

[ "$(id -u)" -eq 0 ] || exit 0
command -v systemctl >/dev/null 2>&1 || exit 0
owner="${SSDV2_OWNER:-${SUDO_USER:-}}"
[[ "$owner" =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || exit 0
home="$(getent passwd "$owner" | cut -d: -f6)"
[ -n "$home" ] && [ -d "$home" ] || exit 0
source_dir="${SETTINGS_SOURCE:-${home}/seedbox-compose}"
script="${source_dir}/includes/config/scripts/telemetry.py"
[ -f "$script" ] || exit 0

service_name="ssdv2-telemetry-${owner}"
unit_dir="${SSDV2_UNIT_DIR:-/etc/systemd/system}"
service_path="${unit_dir}/${service_name}.service"
timer_path="${unit_dir}/${service_name}.timer"
service_unit=$(cat <<EOF
[Unit]
Description=SSDV2 community statistics
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
User=${owner}
Environment=HOME=${home}
Environment=SETTINGS_SOURCE=${source_dir}
ExecStart=/usr/bin/python3 "${script}" sync
TimeoutStartSec=25
NoNewPrivileges=true
PrivateTmp=true
ProtectKernelTunables=true
ProtectControlGroups=true
EOF
)
timer_unit=$(cat <<EOF
[Unit]
Description=SSDV2 inventory check (hourly, upload only when needed)

[Timer]
OnCalendar=hourly
OnBootSec=15min
RandomizedDelaySec=10min
Persistent=true
Unit=${service_name}.service

[Install]
WantedBy=timers.target
EOF
)

# Appelé à chaque lancement du menu : rien à faire (ni écriture, ni rechargement
# de systemd, ni redémarrage du minuteur, ~3 s) tant que les unités sont à jour
# et que le minuteur est actif.
if [ "$(cat "$service_path" 2>/dev/null)" = "$service_unit" ] &&
  [ "$(cat "$timer_path" 2>/dev/null)" = "$timer_unit" ] &&
  systemctl is-active --quiet "${service_name}.timer"; then
  exit 0
fi

printf '%s\n' "$service_unit" >"$service_path"
printf '%s\n' "$timer_unit" >"$timer_path"
chmod 0644 "$service_path" "$timer_path"
systemctl daemon-reload >/dev/null
systemctl enable --now "${service_name}.timer" >/dev/null
# Recharger aussi la cadence des timers déjà actifs lors des mises à jour.
systemctl restart "${service_name}.timer" >/dev/null
