#!/bin/bash
# Turns the one shared image into a server of type $SERVER_TYPE (a directory in types/),
# then hands over to upstream's entrypoint. Safe to re-run: containers restart in place.
#
# Compose can start any number of identical containers, so what must differ between servers
# (number, port, Steam token) is claimed here. A claim is a lock on a file in /state, held
# through an open file descriptor that TF2 inherits. The kernel drops it when the last
# process in the container ends, so a crash or reboot leaves nothing to clean up.
set -euo pipefail

type_dir="/opt/tf2sa/types/${SERVER_TYPE:-}"
if [ ! -f "$type_dir/type.env" ]; then
  echo "[tf2sa] SERVER_TYPE is '${SERVER_TYPE:-}'; it must be one of: $(cd /opt/tf2sa/types && echo */ | tr -d /)" >&2
  exit 1
fi
# shellcheck source=/dev/null
. /opt/tf2sa/types/match-plugins.env
# shellcheck source=/dev/null
. "$type_dir/type.env"
start_map="${MAP:-$START_MAP}"
tf="$SERVER_DIR/tf"
state=/state
rm -f /tmp/tf2sa.env # the last run's claims; healthcheck.sh and rcon.sh read it

# Docker restarts a refused server for ever. One that has never run stays refused, or it could
# later take the memory and token of a match server that crashed. One that did run may retry.
# /tmp lasts as long as the container, so removing the container clears this.
refuse() {
  echo "[tf2sa] REFUSED: $1" >&2
  [ -e /tmp/tf2sa.ran ] || [ -e /tmp/tf2sa.refused ] || echo "$1" > /tmp/tf2sa.refused
  exit 1
}
if [ -e /tmp/tf2sa.refused ]; then
  refuse "$(cat /tmp/tf2sa.refused). It won't be retried: remove this container, then scale up again"
fi

cp "$type_dir/type.cfg" "$tf/cfg/tf2sa_type.cfg"
cp "$type_dir/mapcycle.txt" "$tf/cfg/tf2sa_mapcycle.txt"

# A typo in PLUGINS_ON must not go unnoticed, so a missing plugin is fatal.
plugins="$tf/addons/sourcemod/plugins"
for p in $PLUGINS_ON; do
  if [ -f "$plugins/disabled/$p.smx" ]; then mv -f "$plugins/disabled/$p.smx" "$plugins/"; fi
  [ -f "$plugins/$p.smx" ] || { echo "[tf2sa] plugin '$p' not in image" >&2; exit 1; }
done

# Types that don't upload never see the keys, whatever the environment says.
if [ "$UPLOADS" != 1 ]; then export LOGS_TF_APIKEY="" DEMOS_TF_APIKEY=""; fi

# srcds can't start on a missing map and mapchooser hides missing maps, so fetch the
# whole cycle up front, and again if the mirror has a newer copy. The maps volume is
# shared by all servers, hence download-then-rename. A server that ran before, or
# checked a map in the last day, uses the maps it has, so a slow mirror can't hold up one that
# crashed mid-match.
tmp=""
trap 'kill "${bg_pid:-}" 2>/dev/null; rm -f "$tmp"; exit 143' TERM INT
# Leftovers of killed downloads. The age spares a download another server is running.
find "$tf/maps" -maxdepth 1 -name '.*.??????' -mmin +60 -delete
fetch_map() {
  local dest="$tf/maps/$1.bsp" checked="$tf/maps/.checked-$1" args=()
  if [ -f "$dest" ]; then
    if [ -e /tmp/tf2sa.ran ] || [ -n "$(find "$checked" -mtime -1 2>/dev/null)" ]; then return 0; fi
    args=(--header "If-Modified-Since: $(LC_ALL=C date -u -r "$dest" '+%a, %d %b %Y %H:%M:%S GMT')")
  fi
  tmp="$(mktemp "$tf/maps/.$1.XXXXXX")"
  # In the background, so that a stop is handled at once.
  wget -q --timeout=20 --tries=2 "${args[@]}" -O "$tmp" "${DOWNLOAD_URL%/}/maps/$1.bsp" &
  bg_pid=$!
  if wait "$bg_pid" && [ -s "$tmp" ]; then
    chmod 644 "$tmp"
    mv -f "$tmp" "$dest"
    echo "[tf2sa] downloaded $1"
  else
    rm -f "$tmp"
    [ -f "$dest" ] || echo "[tf2sa] WARNING: could not download $1" >&2
  fi
  if [ -f "$dest" ]; then touch "$checked"; fi
}
mapfile -t maps < <({ echo "$start_map"; cat "$type_dir/mapcycle.txt"; } | grep -E '^[A-Za-z0-9_]+$' | awk '!seen[$0]++')
for map in "${maps[@]}"; do fetch_map "$map"; done

# TF2 runs cfg/<map>.cfg after server.cfg, so KOTH maps can replace the type's league config.
if [ -n "${KOTH_CFG:-}" ]; then
  [ -f "$tf/cfg/$KOTH_CFG.cfg" ] || { echo "[tf2sa] config '$KOTH_CFG' not in image" >&2; exit 1; }
  for bsp in "$tf"/maps/koth_*.bsp; do
    printf 'exec %s\necho "[tf2sa] KOTH config loaded"\n' "$KOTH_CFG" > "$tf/cfg/$(basename "$bsp" .bsp).cfg"
  done
fi

# Start on the first map we have. With none, fail and let Docker retry: a stock map would
# look healthy, but MGE for one doesn't run on it.
start_map=""
for map in "${maps[@]}"; do
  if [ -f "$tf/maps/$map.bsp" ]; then start_map="$map"; break; fi
done
if [ -z "$start_map" ]; then
  echo "[tf2sa] none of this type's maps could be downloaded" >&2
  exit 1
fi

claim() { # claim NAME: true if no other server holds it
  local fd
  exec {fd}>"$state/locks/$1"
  flock -n "$fd" || { exec {fd}>&-; return 1; }
}
port_free() { # we share the host's network, so something else may hold a port. Try to bind it.
  perl -MSocket -e 'for (0, 1, 3, 5) {
    my $s;
    socket($s, PF_INET, SOCK_DGRAM, 0) && bind($s, sockaddr_in($ARGV[0] + $_, INADDR_ANY)) || exit 1
  }' "$1"
}

# One server starts at a time, and holds this lock until TF2 has loaded, so the next one sees
# the memory that is really left. Compose itself starts servers on a full host.
mkdir -p "$state/locks" "$state/servers"
exec {boot}>"$state/locks/boot"
flock "$boot" & # in the background, so that a stop is handled at once
bg_pid=$!
wait "$bg_pid"
free_mb="$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)" # the host's, not ours
min_mb="${MIN_FREE_MB:-1000}"
[ "$free_mb" -ge "$min_mb" ] || refuse "the host has $free_mb MB of memory free and a server needs $min_mb MB"

# The AWS firewall rule opens UDP 27015-27060, which is enough for 5 servers. To allow more,
# widen that rule first, then raise this. The smoke test sets MAX_SERVERS, as it needs spare ports.
max_servers="${MAX_SERVERS:-5}"
ports="$(seq 27015 10 $((27005 + max_servers * 10)))"

number=""
for n in $(seq "$max_servers"); do
  if claim "number-$SERVER_TYPE-$n"; then number="$n"; break; fi
done
[ -n "$number" ] || refuse "$max_servers $SERVER_TYPE servers are running already"
data="$state/servers/$SERVER_TYPE-$number"
mkdir -p "$data/logs" "$data/demos" "$data/sqlite"

# Prefer the port this number had last time, so addresses rarely change. Then one that no
# other server remembers, then any.
port=""
last="$(cat "$data/port" 2>/dev/null || true)"
taken="$(cat "$state"/servers/*/port 2>/dev/null || true)"
unused="$(grep -vxF -e "${taken:-none}" <<<"$ports" || true)"
for p in $last $unused $ports; do
  grep -qxF -- "$p" <<<"$ports" || continue
  if port_free "$p" && claim "port-$p"; then port="$p"; break; fi
done
[ -n "$port" ] || refuse "all $max_servers ports are in use"
echo "$port" > "$data/port"

# Steam allows one running server per token. The lock is named after the token itself, so
# reordering the file is safe and a token listed twice still runs one server.
token="" line=0 token_note="no Steam token"
if [ "${ALLOW_NO_TOKEN:-}" != 1 ]; then
  while IFS= read -r t || [ -n "$t" ]; do
    line=$((line + 1))
    t="${t%%#*}"
    t="${t//[[:space:]]/}"
    [ -n "$t" ] || continue
    [[ "$t" =~ ^[A-Za-z0-9]+$ ]] || { echo "[tf2sa] WARNING: tokens.txt line $line is not a token" >&2; continue; }
    if claim "token-$(sha256sum <<<"$t" | cut -c1-32)"; then token="$t"; break; fi
  done < /tokens/tokens.txt || refuse "can't read tokens.txt"
  [ -n "$token" ] || refuse "no free Steam token. Add one per running server to tokens.txt on the host"
  token_note="token from line $line"
fi

ln -sfn "$data/logs" "$tf/logs"
ln -sfn "$data/demos" "$tf/demos"
ln -sfn "$data/sqlite" "$tf/addons/sourcemod/data/sqlite"

export PORT="$port" CLIENT_PORT=$((port + 1)) STEAM_PORT=$((port + 3)) STV_PORT=$((port + 5))
export SERVER_TOKEN="$token" SERVER_HOSTNAME="TF2SA $LABEL #$number"
export STV_NAME="TF2SA TV" STV_TITLE="$SERVER_HOSTNAME SourceTV"
echo "PORT=$port" > /tmp/tf2sa.env
touch /tmp/tf2sa.ran

# Lets the next server start once this one answers, or after 3 minutes if it never does.
deadline=$((SECONDS + 180))
(
  while [ "$SECONDS" -lt "$deadline" ]; do
    if timeout 5 /opt/tf2sa/healthcheck.sh >/dev/null 2>&1; then break; fi
    sleep 2
  done
) &
exec {boot}>&-

echo "[tf2sa] claimed: $SERVER_HOSTNAME on port $port ($token_note, $free_mb MB was free)"
echo "[tf2sa] type=$SERVER_TYPE map=$start_map maxplayers=$MAXPLAYERS stv=$STV uploads=$UPLOADS"
exec "$SERVER_DIR/entrypoint.sh" +sv_pure 1 +map "$start_map" +maxplayers "$MAXPLAYERS" +tv_enable "$STV" "$@"
