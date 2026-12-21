#!/usr/bin/env bash
# Boots one server of every type from the local image (tag "local") and checks each came
# up as its type. Used by CI. The first run downloads about 800 MB of maps, which stay in
# the tf2sa-smoke_maps volume for the next run. KEEP=1 leaves the servers running.
set -euo pipefail
cd "$(dirname "$0")/.."

out="$(mktemp -d)"
./scripts/render.py --dev --all-types --out "$out/rendered"
# Separate project, so its volumes never mix with servers you run locally.
dc() { docker compose -p tf2sa-smoke -f "$out/rendered/docker-compose.yml" "$@"; }
# shellcheck disable=SC2329 # used by the trap
cleanup() {
  if [ "${KEEP:-}" != 1 ]; then
    dc down --timeout 15 >/dev/null 2>&1 || true
    docker volume ls -q | grep '^tf2sa-smoke_test-' | xargs -r docker volume rm >/dev/null || true
  fi
  rm -rf "$out"
}
trap cleanup EXIT

if ! dc up -d --wait --wait-timeout 900 >"$out/up.log" 2>&1; then
  tail -20 "$out/up.log"
  dc ps -a
  dc logs --tail 60
  exit 1
fi

check_type() (
  type="$1" c="tf2sa-test-$1" failed=0
  # shellcheck source=/dev/null
  . types/match-plugins.env
  # shellcheck source=/dev/null
  . "types/$type/type.env"
  ok() { if "${@:2}"; then echo "ok    $type: $1"; else echo "FAIL  $type: $1"; failed=1; fi; }
  # shellcheck disable=SC2329 # used through ok
  has() { grep -qE -- "$1" <<<"$2"; }
  # shellcheck disable=SC2329
  hasnt() { ! has "$@"; }
  # shellcheck disable=SC2016 # expands inside the container
  rcon() { docker exec "$c" bash -c './rcon -H 127.0.0.1 -p "$PORT" -P "$RCON_PASSWORD" "$1"' _ "$1"; }

  # A server that can't answer fails here, rather than passing the "hasnt" checks below.
  if ! status="$(rcon status)" || ! list="$(rcon 'sm plugins list')"; then
    echo "FAIL  $type: no RCON answer"; exit 1
  fi
  ok "starts on $START_MAP" has "map +: $START_MAP " "$status"
  ok "$MAXPLAYERS slots, SourceTV $STV" has "\($((MAXPLAYERS + STV)) max\)" "$status"
  ok "own map cycle" has '= "tf2sa_mapcycle.txt"' "$(rcon mapcyclefile)"
  # Every cvar the type sets must hold on the running server.
  while read -r cvar value; do
    value="${value#\"}"
    ok "$cvar" grep -qF "\"$cvar\" = \"${value%\"}\"" <<<"$(rcon "$cvar")"
  done < <(sed '/^exec tf2sa_match/{r cfg/tf2sa_match.cfg
d}' "types/$type/type.cfg" | grep -E '^[a-z_]+ ')
  ok "plugins listed" has "Listing [0-9]+ plugins" "$list"
  ok "no failed plugins" hasnt "<(Failed|Error|Bad Load)>" "$list"

  plugins="$(docker exec "$c" ls tf/addons/sourcemod/plugins)"
  for p in $PLUGINS_ON; do ok "$p enabled" has "^$p\.smx$" "$plugins"; done
  for p in mge $MATCH_PLUGINS; do
    [[ " $PLUGINS_ON " == *" $p "* ]] || ok "$p disabled" hasnt "^$p\.smx$" "$plugins"
  done

  maps="$(docker exec "$c" ls tf/maps)"
  while read -r m; do ok "has $m" has "^$m\.bsp$" "$maps"; done < "types/$type/mapcycle.txt"

  ok "no restarts" [ "$(docker inspect -f '{{.RestartCount}}' "$c")" = 0 ]
  exit "$failed"
)

# An image a TF2 patch behind can't take players and restarts on every map change.
rc=0
tf2="$(docker exec tf2sa-test-6v6 sed -n 's/^ServerVersion=\([0-9]*\).*/\1/p' tf/steam.inf)"
answer="$(curl -fsS "https://api.steampowered.com/ISteamApps/UpToDateCheck/v1/?appid=440&version=$tf2" || true)"
if [[ "$answer" == *'"up_to_date":true'* ]]; then
  echo "ok    TF2 $tf2 is current"
else
  echo "FAIL  TF2 $tf2 is out of date (or Steam didn't answer)"; rc=1
fi

pids=()
for dir in types/*/; do
  t="$(basename "$dir")"
  check_type "$t" >"$out/$t.log" 2>&1 & pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
for dir in types/*/; do cat "$out/$(basename "$dir").log"; done
exit "$rc"
