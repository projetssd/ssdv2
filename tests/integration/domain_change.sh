#!/bin/bash
# Test d'intégration du changement de domaine avec un vrai Docker.
#
# Crée uniquement des conteneurs/volumes/réseaux préfixés « ssdv2test- »
# portant un faux domaine (.invalid) : les autres conteneurs du serveur ne
# sont pas sélectionnés et ne sont pas touchés. Tout est supprimé à la fin.
# Non lancé par la CI.
#
# Usage : tests/integration/domain_change.sh [image]   (défaut : alpine:3.20)
# Les variables sont utilisées dans les expressions évaluées par check().
# shellcheck disable=SC2034,SC2046
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="${ROOT}/includes/config/scripts/domain_migrate.py"
IMAGE="${1:-alpine:3.20}"
P="ssdv2test"
OLD="ancien-ssdv2test.invalid"
NEW="nouveau-ssdv2test.invalid"
WORK=$(mktemp -d)
PASS=0
FAIL=0

cleanup() {
  docker rm -f $(docker ps -aq --filter "name=^${P}-") >/dev/null 2>&1
  docker network rm "${P}-net1" "${P}-net2" >/dev/null 2>&1
  docker volume rm "${P}-named" >/dev/null 2>&1
  rm -rf "${WORK}"
}
trap cleanup EXIT

check() {
  if eval "$2"; then
    PASS=$((PASS + 1)); echo "  ok   $1"
  else
    FAIL=$((FAIL + 1)); echo "  ÉCHEC $1"
  fi
}

config() {
  jq -n --arg old "$OLD" --arg new "$NEW" --arg j "${WORK}/journal.json" \
    --arg r "${WORK}/rules" --arg b "${WORK}/backup" \
    '{old: $old, new: $new, journal: $j, rules_dir: $r, scan_dir: "", backup_dir: $b}' >"${WORK}/config.json"
}

run() { SSDV2_DOMAIN_START_GRACE=3 python3 "${SCRIPT}" "$1" --config "${WORK}/config.json"; }

create_fixtures() {
  cleanup
  WORK=$(mktemp -d)
  mkdir -p "${WORK}/rules"
  echo "rule = \"Host(\`auth.${OLD}\`)\"" >"${WORK}/rules/test.toml"
  config
  docker network create "${P}-net1" >/dev/null
  docker network create --subnet 172.31.250.0/24 "${P}-net2" >/dev/null
  docker volume create "${P}-named" >/dev/null
  echo "data" | docker run --rm -i -v "${P}-named:/named" "$IMAGE" sh -c 'cat > /named/f' >/dev/null

  # Application exposée, volume anonyme + volume nommé, deux réseaux, IP fixe
  docker create --name "${P}-app" --network "${P}-net1" --restart unless-stopped \
    --label "traefik.http.routers.app.rule=Host(\`app.${OLD}\`)" \
    --label "com.docker.compose.project.working_dir=/srv/${OLD}" \
    -e "URL=https://app.${OLD}" -e "AUTRE=https://app.mon${OLD}" \
    -v /anon -v "${P}-named:/named" --hostname perso \
    "$IMAGE" sh -c 'echo anon > /anon/f 2>/dev/null; sleep 3600' >/dev/null
  docker network connect --ip 172.31.250.10 --alias alias-app "${P}-net2" "${P}-app"
  docker start "${P}-app" >/dev/null
  sleep 1
  docker exec "${P}-app" sh -c 'echo anon > /anon/f'

  # Passerelle « VPN » + appli qui partage son réseau
  docker run -d --name "${P}-vpn" --network "${P}-net1" \
    --label "traefik.http.routers.q.rule=Host(\`q.${OLD}\`)" "$IMAGE" sleep 3600 >/dev/null
  docker run -d --name "${P}-behind" --network "container:${P}-vpn" "$IMAGE" sleep 3600 >/dev/null

  # Conteneur arrêté et conteneur sans rapport
  docker create --name "${P}-stopped" --label "x=https://s.${OLD}" "$IMAGE" true >/dev/null
  docker run -d --name "${P}-other" --label "x=https://autre.example" "$IMAGE" sleep 3600 >/dev/null

  # Conteneur qui échouera au démarrage après recréation
  docker run -d --name "${P}-fragile" -e "D=${OLD}" "$IMAGE" \
    sh -c "case \"\$D\" in ${NEW}) exit 1;; esac; sleep 3600" >/dev/null
}

label() { docker inspect -f "{{index .Config.Labels \"$2\"}}" "$1"; }

echo "== Simulation"
create_fixtures
PLAN=$(run plan)
check "plan sélectionne les bons conteneurs" \
  '[ "$(printf "%s" "$PLAN" | jq -r "[.containers[].name] | sort | join(\",\")")" = "${P}-app,${P}-behind,${P}-fragile,${P}-stopped,${P}-vpn" ]'
check "plan ne crée pas de journal" '[ ! -f "${WORK}/journal.json" ]'
check "plan ne modifie pas les règles" 'grep -q "auth.${OLD}" "${WORK}/rules/test.toml"'

echo "== Application"
APP_IMAGE=$(docker inspect -f '{{.Image}}' "${P}-app")
VPN_OLD=$(docker inspect -f '{{.Id}}' "${P}-vpn")
RESULT=$(run apply)
check "apply réussit sauf le conteneur fragile" \
  '[ "$(printf "%s" "$RESULT" | jq -r "[.failed[].name] | join(\",\")")" = "${P}-fragile" ]'
check "label remplacé" '[ "$(label ${P}-app traefik.http.routers.app.rule)" = "Host(\`app.${NEW}\`)" ]'
check "label compose intact" '[ "$(label ${P}-app com.docker.compose.project.working_dir)" = "/srv/${OLD}" ]'
check "env remplacé sans toucher mon<domaine>" \
  'docker inspect -f "{{json .Config.Env}}" ${P}-app | grep -q "URL=https://app.${NEW}" && docker inspect -f "{{json .Config.Env}}" ${P}-app | grep -q "AUTRE=https://app.mon${OLD}"'
check "même image" '[ "$(docker inspect -f "{{.Image}}" ${P}-app)" = "$APP_IMAGE" ]'
check "hostname personnalisé conservé" '[ "$(docker inspect -f "{{.Config.Hostname}}" ${P}-app)" = "perso" ]'
check "politique de redémarrage conservée" '[ "$(docker inspect -f "{{.HostConfig.RestartPolicy.Name}}" ${P}-app)" = "unless-stopped" ]'
check "volume anonyme conservé (données)" '[ "$(docker exec ${P}-app cat /anon/f)" = "anon" ]'
check "volume nommé conservé" '[ "$(docker exec ${P}-app cat /named/f)" = "data" ]'
check "deuxième réseau, IP fixe et alias" \
  '[ "$(docker inspect -f "{{(index .NetworkSettings.Networks \"${P}-net2\").IPAddress}}" ${P}-app)" = "172.31.250.10" ] && docker inspect -f "{{json (index .NetworkSettings.Networks \"${P}-net2\").Aliases}}" ${P}-app | grep -q alias-app'
check "réseau partagé vers la nouvelle passerelle" \
  '[ "$(docker inspect -f "{{.HostConfig.NetworkMode}}" ${P}-behind)" = "container:$(docker inspect -f "{{.Id}}" ${P}-vpn)" ] && [ "$(docker inspect -f "{{.Id}}" ${P}-vpn)" != "$VPN_OLD" ]'
check "conteneur dépendant démarré" '[ "$(docker inspect -f "{{.State.Status}}" ${P}-behind)" = "running" ]'
check "conteneur arrêté resté arrêté" '[ "$(docker inspect -f "{{.State.Status}}" ${P}-stopped)" != "running" ]'
check "conteneur fragile remis à l'identique" \
  'docker inspect -f "{{json .Config.Env}}" ${P}-fragile | grep -q "D=${OLD}" && [ "$(docker inspect -f "{{.State.Status}}" ${P}-fragile)" = "running" ]'
check "conteneur sans rapport intact" '! docker ps -a --format "{{.Names}}" | grep -q "^${P}-other__ssdv2_old$"'
check "anciens conteneurs mis de côté et arrêtés" \
  '[ "$(docker inspect -f "{{.State.Status}} {{.HostConfig.RestartPolicy.Name}}" ${P}-app__ssdv2_old)" = "exited no" ]'
check "règles Traefik réécrites" 'grep -q "auth.${NEW}" "${WORK}/rules/test.toml"'

echo "== Annulation"
run rollback >/dev/null
check "ancien label revenu" '[ "$(label ${P}-app traefik.http.routers.app.rule)" = "Host(\`app.${OLD}\`)" ]'
check "ancien conteneur redémarré" '[ "$(docker inspect -f "{{.State.Status}}" ${P}-app)" = "running" ]'
check "politique de redémarrage restaurée" '[ "$(docker inspect -f "{{.HostConfig.RestartPolicy.Name}}" ${P}-app)" = "unless-stopped" ]'
check "réseau partagé vers l'ancienne passerelle" '[ "$(docker inspect -f "{{.Id}}" ${P}-vpn)" = "$VPN_OLD" ] && [ "$(docker inspect -f "{{.State.Status}}" ${P}-behind)" = "running" ]'
check "règles Traefik restaurées" 'grep -q "auth.${OLD}" "${WORK}/rules/test.toml"'
check "aucun conteneur mis de côté restant" '! docker ps -a --format "{{.Names}}" | grep -q "^${P}-.*__ssdv2_old$"'
check "journal supprimé" '[ ! -f "${WORK}/journal.json" ]'

echo "== Application puis validation"
RESULT=$(run apply)
run finish >/dev/null
check "anciens conteneurs supprimés" '! docker ps -a --format "{{.Names}}" | grep -q "^${P}-.*__ssdv2_old$"'
check "nouveaux conteneurs en place" '[ "$(label ${P}-app traefik.http.routers.app.rule)" = "Host(\`app.${NEW}\`)" ]'
check "données toujours là" '[ "$(docker exec ${P}-app cat /anon/f)" = "anon" ]'

echo ""
echo "Résultat : ${PASS} ok, ${FAIL} échec(s)"
[ "${FAIL}" -eq 0 ]
