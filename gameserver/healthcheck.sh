#!/bin/bash
# Fails until the entrypoint has claimed a port and the server answers on it.
set -a
# shellcheck source=/dev/null
. /tmp/tf2sa.env 2>/dev/null || exit 1
exec "$SERVER_DIR/healthcheck.sh"
