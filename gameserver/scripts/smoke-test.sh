#!/usr/bin/env bash
# Boots one server of every type, and a second MGE, from the local image (tag "local") and
# checks each came up as its type, and that a server refuses to start when it should. Used by CI. The first run downloads about 800 MB of maps, which stay in
# the tf2sa-smoke_maps volume for the next run. KEEP=1 leaves the servers running.
set -euo pipefail
cd "$(dirname "$0")/.."

out="$(mktemp -d)"
mkdir "$out/tokens" && touch "$out/tokens/tokens.txt"
cp docker-compose.yml "$out/"
printf 'VERSION=local\nTOKENS_DIR=%s\n' "$out/tokens" > "$out/.env"
printf 'RCON_PASSWORD=localtest\nMAX_SERVERS=10\nALLOW_NO_TOKEN=1\n' > "$out/shared.env"
# Separate project, so its volumes never mix with servers you run locally.
dc() { docker compose -p tf2sa-smoke --project-directory "$out" "$@"; }

types="$(cd types && for d in */; do echo "${d%/}"; done)"
if [ "$types" != "$(dc --profile '*' config --services | sort)" ]; then
  echo "FAIL  docker-compose.yml needs exactly one service per directory in types/"; exit 1
fi
scale=()
for t in $types; do scale+=(--scale "$t=1"); done
scale+=(--scale mge=2)

# shellcheck disable=SC2329 # used by the trap
cleanup() {
  if [ "${KEEP:-}" != 1 ]; then
    dc --profile '*' down --timeout 15 >/dev/null 2>&1 || true
    docker volume rm tf2sa-smoke_state >/dev/null || true
  fi
  rm -rf "$out"
}
trap cleanup EXIT

# shellcheck disable=SC2086 # one word per type
if ! dc up -d --wait --wait-timeout 900 "${scale[@]}" $types >"$out/up.log" 2>&1; then
  tail -20 "$out/up.log"
  dc ps -a
  dc --profile '*' logs --tail 60
  exit 1
fi

check_type() (
  type="$1" c="tf2sa-smoke-$1-1" failed=0
  # shellcheck source=/dev/null
  . types/match-plugins.env
  # shellcheck source=/dev/null
  . "types/$type/type.env"
  ok() { if "${@:2}"; then echo "ok    $type: $1"; else echo "FAIL  $type: $1"; failed=1; fi; }
  # shellcheck disable=SC2329 # used through ok
  has() { grep -qE -- "$1" <<<"$2"; }
  # shellcheck disable=SC2329
  hasnt() { ! has "$@"; }
  # Tries again, as a healthy server can miss one query while they all share a small CI runner.
  rcon() {
    local answer
    for _ in 1 2 3 4; do
      if answer="$(docker exec "$c" rcon "$@")"; then echo "$answer"; return; fi
      echo "note  $type: no answer to rcon $*" >&2
      sleep 3
    done
    return 1
  }

  # The server logs a line each time a map and its configs have loaded. Wait for that, as RCON
  # connections made during a load can hang, and healthy only means that it answered once.
  # shellcheck disable=SC2329 # used through ok
  loaded() { # loaded LINE TIMES
    for _ in $(seq 60); do
      if [ "$(docker logs "$c" 2>&1 | grep -cF "[tf2sa] $1")" -ge "$2" ]; then return; fi
      sleep 1
    done
    return 1
  }
  # rglqol sees sv_pure change at boot and reloads the map about 15 seconds later.
  loads=1
  if [[ " $PLUGINS_ON " == *" rglqol "* ]]; then loads=2; fi
  ok "first map loaded" loaded "configs loaded" "$loads"

  # A server that can't answer fails here, rather than passing the "hasnt" checks below.
  if ! status="$(rcon status)" || ! list="$(rcon 'sm plugins list')"; then
    echo "FAIL  $type: no RCON answer"; docker logs --tail 40 "$c"; exit 1
  fi
  ok "starts on $START_MAP" has "map +: $START_MAP " "$status"
  ok "$MAXPLAYERS slots, SourceTV $STV" has "\($((MAXPLAYERS + STV)) max\)" "$status"
  ok "own name" has "^hostname: TF2SA $LABEL #[0-9]" "$status"
  ok "own map cycle" has '= "tf2sa_mapcycle.txt"' "$(rcon mapcyclefile)"
  # Every cvar the type sets must hold on the running server.
  while read -r cvar value; do
    value="${value#\"}"
    ok "$cvar" grep -qF "\"$cvar\" = \"${value%\"}\"" <<<"$(rcon "$cvar")"
  done < <(sed '/^exec tf2sa_match/{r cfg/tf2sa_match.cfg
d}' "types/$type/type.cfg" | grep -E '^[a-z_]+ ' | grep -v '^exec ')
  if [ -n "${KOTH_CFG:-}" ]; then
    # The league config must be in force on the first map, and the KOTH one after a map change.
    league() { # league CONFIG
      while read -r cvar value; do
        ok "$1: $cvar $value" has "\"$cvar\" = \"$value\"" "$(rcon "$cvar")"
      done < <(docker exec "$c" grep -hE '^mp_(winlimit|windifference|timelimit|maxrounds) ' "tf/cfg/$1.cfg" | tr -d '\r')
      whitelist="$(rcon mp_tournament_whitelist)"
      ok "$1: league whitelist" has '= "cfg/etf2l_whitelist_' "$whitelist"
      ok "$1: no random crits" has '= "0"' "$(rcon tf_weapon_criticals)"
    }
    league "$(sed -n 's/^exec \(etf2l_[a-z0-9_]*\)$/\1/p' "types/$type/type.cfg")"
    koth="$(grep -m1 '^koth_' "types/$type/mapcycle.txt")"
    docker exec "$c" rcon "changelevel $koth" >/dev/null 2>&1 || true # once: it drops the connection
    ok "$koth and its config loaded" loaded "KOTH config loaded" 1
    ok "changes to $koth" has "map +: $koth " "$(rcon status)"
    league "$KOTH_CFG"
  fi
  ok "plugins listed" has "Listing [0-9]+ plugins" "$list"
  ok "no failed plugins" hasnt "<(Failed|Error|Bad Load)>" "$list"

  plugins="$(docker exec "$c" ls tf/addons/sourcemod/plugins)"
  for p in $PLUGINS_ON; do ok "$p enabled" has "^$p\.smx$" "$plugins"; done
  for p in mge $MATCH_PLUGINS; do
    [[ " $PLUGINS_ON " == *" $p "* ]] || ok "$p disabled" hasnt "^$p\.smx$" "$plugins"
  done

  maps="$(docker exec "$c" ls tf/maps)"
  while read -r m; do ok "has $m" has "^$m\.bsp$" "$maps"; done < "types/$type/mapcycle.txt"

  # A client whose server dropped the connection used to spin on a full CPU core for ever.
  # shellcheck disable=SC2016 # expanded in the container
  ok "no stuck rcon client" [ -z "$(docker exec "$c" bash -c 'for d in /proc/[0-9]*; do
    [ "$(cat "$d/comm" 2>/dev/null)" = rcon ] && awk "\$14 + \$15 > 100" "$d/stat"; done')" ]
  ok "no restarts" [ "$(docker inspect -f '{{.RestartCount}}' "$c")" = 0 ]
  exit "$failed"
)

# An image a TF2 patch behind can't take players and restarts on every map change.
rc=0
tf2="$(docker exec tf2sa-smoke-6v6-1 sed -n 's/^ServerVersion=\([0-9]*\).*/\1/p' tf/steam.inf)"
answer="$(curl -fsS --retry 4 --retry-all-errors --max-time 15 "https://api.steampowered.com/ISteamApps/UpToDateCheck/v1/?appid=440&version=$tf2" || true)"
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

check() { if "${@:2}"; then echo "ok    $1"; else echo "FAIL  $1"; rc=1; fi; }
claims="$(dc --profile '*' logs --no-log-prefix | grep -oE 'claimed: .* on port [0-9]+' | sort -u)"
echo "$claims"
servers=$(($(wc -w <<<"$types") + 1))
check "$servers servers, all with their own name" [ "$(grep -oE 'claimed: .* on' <<<"$claims" | sort -u | wc -l)" = "$servers" ]
check "$servers servers, all with their own port" [ "$(grep -oE '[0-9]+$' <<<"$claims" | sort -u | wc -l)" = "$servers" ]

# A refused server must fail "up", say why, and leave the others running.
running() { docker ps -q --no-trunc --filter label=com.docker.compose.project=tf2sa-smoke --filter health=healthy | sort; }
before="$(running)"
refuses() { # refuses WHAT PATTERN: a third MGE server
  check "$1: up fails" eval '! dc up -d --wait --wait-timeout 60 --no-recreate --scale mge=3 mge >/dev/null 2>&1'
  check "$1: says why" grep -qE "REFUSED: $2" <<<"$(docker logs tf2sa-smoke-mge-3 2>&1)"
  dc up -d --no-recreate --scale mge=2 mge >/dev/null 2>&1
  check "$1: others untouched" [ "$(running)" = "$before" ]
}
MIN_FREE_MB=99999999 refuses "host low on memory" "the host has"
printf 'RCON_PASSWORD=localtest\nMAX_SERVERS=10\n' > "$out/shared.env"
refuses "no Steam token left" "no free Steam token"
exit "$rc"
