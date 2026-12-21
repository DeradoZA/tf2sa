#!/bin/bash
# Turns the one shared image into a server of type $SERVER_TYPE (a directory in types/),
# then hands over to upstream's entrypoint. Safe to re-run: containers restart in place.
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
# shared by all servers, hence download-then-rename.
tmp=""
trap 'kill "${wget_pid:-}" 2>/dev/null; rm -f "$tmp"; exit 143' TERM INT
# Leftovers of killed downloads. The age spares a download another server is running.
find "$tf/maps" -maxdepth 1 -name '.*.??????' -mmin +60 -delete
fetch_map() {
  local dest="$tf/maps/$1.bsp" args=()
  if [ -f "$dest" ]; then
    args=(--header "If-Modified-Since: $(LC_ALL=C date -u -r "$dest" '+%a, %d %b %Y %H:%M:%S GMT')")
  fi
  tmp="$(mktemp "$tf/maps/.$1.XXXXXX")"
  # In the background, so that a stop is handled at once.
  wget -q --timeout=20 --tries=2 "${args[@]}" -O "$tmp" "${DOWNLOAD_URL%/}/maps/$1.bsp" &
  wget_pid=$!
  if wait "$wget_pid" && [ -s "$tmp" ]; then
    chmod 644 "$tmp"
    mv -f "$tmp" "$dest"
    echo "[tf2sa] downloaded $1"
  else
    rm -f "$tmp"
    [ -f "$dest" ] || echo "[tf2sa] WARNING: could not download $1" >&2
  fi
}
mapfile -t maps < <({ echo "$start_map"; cat "$type_dir/mapcycle.txt"; } | grep -E '^[A-Za-z0-9_]+$' | awk '!seen[$0]++')
for map in "${maps[@]}"; do fetch_map "$map"; done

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

echo "[tf2sa] type=$SERVER_TYPE map=$start_map maxplayers=$MAXPLAYERS stv=$STV uploads=$UPLOADS"
exec "$SERVER_DIR/entrypoint.sh" +sv_pure 1 +map "$start_map" +maxplayers "$MAXPLAYERS" +tv_enable "$STV" "$@"
