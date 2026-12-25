#!/bin/bash
# Fails until the entrypoint has claimed a port and the server answers on it.
set -a
# shellcheck source=/dev/null
. /tmp/tf2sa.env 2>/dev/null || exit 1
# Docker's own timeout would leave a stuck rcon client behind, using a full CPU core.
exec timeout -k 1 4 "$SERVER_DIR/healthcheck.sh"
