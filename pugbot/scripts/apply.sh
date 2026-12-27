#!/usr/bin/env bash
# Runs on the host; the deploy workflow pipes it over SSH after updating the files in
# $DEPLOY_DIR. Restarts the bot, and fails if it doesn't log in to Discord.
set -euo pipefail

cd "${DEPLOY_DIR:-$HOME/tf2sa-pugbot}"
# As cd.yml does. Set DOCKER=docker to rehearse this locally.
read -ra docker <<<"${DOCKER:-sudo docker}"

# Always a new container: an unchanged one would keep its log, with an old "Ready!" in it.
"${docker[@]}" compose up -d --no-build --force-recreate
for _ in $(seq 30); do
  # The bot prints this once Discord has accepted its token.
  if "${docker[@]}" compose logs --no-log-prefix pugbot 2>&1 | grep -x 'Ready!' >/dev/null; then
    echo "pugbot is logged in to Discord"
    exit 0
  fi
  sleep 1
done
echo "pugbot didn't log in to Discord within 30 seconds:" >&2
"${docker[@]}" compose logs --no-log-prefix --tail 30 pugbot >&2
exit 1
