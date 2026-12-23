#!/usr/bin/env bash
# Read-only: reports whether the shared host has room for game servers. Changes nothing.
#   ssh ubuntu@<host> 'bash -s' < check-host.sh
set -uo pipefail

docker=(docker)
docker info >/dev/null 2>&1 || {
  docker=(sudo docker)
}

echo "== CPU and memory (an idle game server uses about 650 MB)"
echo "$(uname -m), $(nproc) vCPU"
uptime
free -m
echo "== Docker (needs Compose v2)"
"${docker[@]}" version --format 'engine {{.Server.Version}}'
"${docker[@]}" compose version
echo "== Disk (16 GB free covers the first server and its updates)"
df -h / "$("${docker[@]}" info -f '{{.DockerRootDir}}')"
"${docker[@]}" system df
echo "== Website containers"
"${docker[@]}" stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}'
echo "== Anything already on the game ports (only our own servers)"
ss -Hlntu | grep -E ':27(01[5-9]|0[2-9][0-9]|[1-4][0-9][0-9]|50[0-9]|510)\b'
echo "== Firewall on the host (inactive is fine: the security group filters)"
sudo ufw status 2>/dev/null || echo "ufw not installed"
