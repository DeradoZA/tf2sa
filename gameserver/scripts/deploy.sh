#!/usr/bin/env bash
# Runs on the game server host; the deploy workflow pipes it over SSH after uploading
# docker-compose.yml, .env and shared.env to $DEPLOY_DIR.new.
#
#   deploy.sh IMAGE_TAG
#
# It only stages: pulls the image and puts the files in place. It never starts, stops or
# restarts a server. Admins do that with docker compose (README.md).
set -euo pipefail

DEPLOY_DIR="${DEPLOY_DIR:-$HOME/tf2sa-gameserver}"
TOKENS_DIR="${TOKENS_DIR:-$HOME/tf2sa-tokens}"
PROJECT="${PROJECT:-tf2sa-gameserver}"
IMAGE=ghcr.io/deradoza/tf2sa-gameserver
version="$1"

# As cd.yml does. Set DOCKER=docker to rehearse this locally.
read -ra docker <<<"${DOCKER:-sudo docker}"

# Drops our unused images. Docker refuses to remove any that a running server still uses.
# Stopped servers would pin theirs (6 GB per TF2 version), so remove those containers first:
# their logs, demos and ratings are in volumes, and "up" creates them again.
prune() {
  for status in exited created dead; do
    "${docker[@]}" ps -aq --filter "label=com.docker.compose.project=$PROJECT" --filter "status=$status"
  done | xargs -r "${docker[@]}" rm >/dev/null
  "${docker[@]}" image ls --format '{{.Repository}}:{{.Tag}}' "$IMAGE" | grep -vxF "$IMAGE:$version" |
    xargs -r -n1 "${docker[@]}" rmi >/dev/null 2>&1 || true
}

prune
if ! "${docker[@]}" image inspect "$IMAGE:$version" >/dev/null 2>&1; then
  # An image takes 6.2 GB. The website's database is on this disk, so never run it close.
  free_gb="$(df -BG --output=avail "$("${docker[@]}" info -f '{{.DockerRootDir}}')" | tail -1 | tr -dc 0-9)"
  if [ "$free_gb" -lt 8 ]; then
    echo "only ${free_gb} GB free, need 8 GB to pull a new image" >&2
    exit 1
  fi
  "${docker[@]}" pull -q "$IMAGE:$version"
fi
# Older images take their port from the environment, so two servers would clash.
if [[ "$("${docker[@]}" image inspect -f '{{.Config.Healthcheck.Test}}' "$IMAGE:$version")" != */opt/tf2sa/healthcheck.sh* ]]; then
  echo "$version was built before servers claimed their own ports; deploy a newer version" >&2
  exit 1
fi

# The servers read this file as uid 1000, with no special privileges.
if [ ! -e "$TOKENS_DIR/tokens.txt" ]; then
  (umask 077; mkdir -p "$TOKENS_DIR"; echo "# One Steam game server token per line (README.md)" > "$TOKENS_DIR/tokens.txt")
fi
[ "$(stat -c %u "$TOKENS_DIR/tokens.txt")" = 1000 ] || echo "WARNING: tokens.txt must belong to uid 1000" >&2

# File by file, so the directory stays valid for an admin who is in it. Then drop the env files
# of the old layout, which hold passwords.
(umask 077; mkdir -p "$DEPLOY_DIR")
for f in docker-compose.yml shared.env .env; do mv -f "$DEPLOY_DIR.new/$f" "$DEPLOY_DIR/$f"; done
rmdir "$DEPLOY_DIR.new"
find "$DEPLOY_DIR" -maxdepth 1 -type f -name '*.env' ! -name shared.env ! -name .env -delete

echo "staged $version. Nothing was started or restarted. Containers now:"
"${docker[@]}" ps --filter "label=com.docker.compose.project=$PROJECT" --format '{{.Names}}  {{.Image}}  {{.Status}}'
