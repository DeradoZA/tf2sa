#!/bin/bash
# rcon COMMAND...: runs a server command in this container's server.
#   sudo docker compose exec mge rcon status             (server 1)
#   sudo docker compose exec --index 2 mge rcon status   (server 2)
# shellcheck source=/dev/null
. /tmp/tf2sa.env || { echo "the server hasn't started yet" >&2; exit 1; }
# The client spins on a full CPU core forever if the server drops the connection, so limit it.
exec timeout -k 1 10 "$SERVER_DIR/rcon" -H 127.0.0.1 -p "$PORT" -P "$RCON_PASSWORD" "$*"
