#!/usr/bin/env bash
# Runs on the game server host; the deploy workflow pipes it over SSH after uploading the
# rendered files to $DEPLOY_DIR.new.
#
#   deploy.sh IMAGE_TAG all|SERVER...
#
# Only the named servers are created or restarted. The rest keep running untouched.
set -euo pipefail

DEPLOY_DIR="${DEPLOY_DIR:-$HOME/tf2sa-gameserver}"
IMAGE=ghcr.io/deradoza/tf2sa-gameserver
version="$1"
shift
servers=("$@")
[ "${servers[*]}" != all ] || servers=()

# As cd.yml does. Set DOCKER=docker to rehearse this locally.
read -ra docker <<<"${DOCKER:-sudo docker}"
dc() { "${docker[@]}" compose -f "$1/docker-compose.yml" "${@:2}"; }

known="$(dc "$DEPLOY_DIR.new" config --services)"
for s in "${servers[@]}"; do
  grep -qx -- "$s" <<<"$known" || { echo "no server '$s' in servers.yml" >&2; exit 1; }
done

# Drops our unused images. Docker refuses to remove any that a server still uses.
prune() {
  "${docker[@]}" image ls --format '{{.Repository}}:{{.Tag}}' "$IMAGE" | grep -vxF "$IMAGE:$version" |
    xargs -r -n1 "${docker[@]}" rmi >/dev/null 2>&1 || true
}

if ! "${docker[@]}" image inspect "$IMAGE:$version" >/dev/null 2>&1; then
  prune # leftovers of a failed deploy
  # An image takes 6.2 GB. The website's database is on this disk, so never run it close.
  free_gb="$(df -BG --output=avail "$("${docker[@]}" info -f '{{.DockerRootDir}}')" | tail -1 | tr -dc 0-9)"
  if [ "$free_gb" -lt 8 ]; then
    echo "only ${free_gb} GB free, need 8 GB to pull a new image" >&2
    exit 1
  fi
  "${docker[@]}" pull -q "$IMAGE:$version"
fi

rm -rf "$DEPLOY_DIR"
mv "$DEPLOY_DIR.new" "$DEPLOY_DIR"

# --remove-orphans removes servers deleted from servers.yml. Their volumes stay.
# Server logs hold player IPs and this output can be public, so don't print them.
if ! dc "$DEPLOY_DIR" up -d --wait --wait-timeout 900 --remove-orphans "${servers[@]}"; then
  dc "$DEPLOY_DIR" ps -a
  echo "not healthy; on the host, run: sudo docker logs tf2sa-<server>" >&2
  exit 1
fi
dc "$DEPLOY_DIR" ps

prune
