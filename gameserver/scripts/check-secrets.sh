#!/usr/bin/env bash
# Checks a filled-in copy of shared.env.example. Never prints a value.
#   check-secrets.sh FILE
set -euo pipefail

bad() { echo "error: $1" >&2; exit 1; }
n=0 rcon="" seen=" "
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n + 1))
  [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
  key="${line%%=*}"
  case "$key" in
    RCON_PASSWORD | SERVER_PASSWORD | STV_PASSWORD | LOGS_TF_APIKEY | DEMOS_TF_APIKEY) ;;
    *) bad "line $n: not one of the settings in shared.env.example" ;;
  esac
  [[ "$seen" != *" $key "* ]] || bad "line $n: $key is set twice"
  seen+="$key "
  # Values end up unquoted on srcds and rcon command lines, so the charset is strict.
  [[ "$line" =~ ^[A-Z_]+=[A-Za-z0-9._-]*$ ]] || bad "line $n: $key may hold only letters, digits and . _ -"
  if [ "$key" = RCON_PASSWORD ]; then rcon="${line#*=}"; fi
done < "$1"
[ "${#rcon}" -ge 12 ] || bad "RCON_PASSWORD is required (at least 12 characters)"
echo "secrets look fine"
