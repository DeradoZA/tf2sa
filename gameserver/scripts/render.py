#!/usr/bin/env python3
"""Render servers.yml + secrets into rendered/: docker-compose.yml and one env file per server.

  render.py --version sha-abc1234 --secrets secrets.yml   what the deploy workflow runs
  render.py --dev                                         local image, no secrets needed
  render.py --dev --all-types                             one server per type, for the smoke test
"""
import argparse
import json
import os
import re
import shutil
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
IMAGE = "ghcr.io/deradoza/tf2sa-gameserver"
DOWNLOAD_URL = "https://fastdl.serveme.tf/"
# Ten servers. The AWS security group opens 27015-27114 to match.
PORTS = range(27015, 27106, 10)
DEV_RCON = "localtest"
TF = "/home/tf2/server/tf"


class ConfigError(Exception):
    pass


def types():
    return sorted(p.parent.name for p in (ROOT / "types").glob("*/type.env"))


def check_keys(what, entry, allowed):
    if not isinstance(entry, dict):
        raise ConfigError(f"{what}: expected key: value pairs")
    if unknown := set(entry) - set(allowed):
        raise ConfigError(f"{what}: unknown key(s) {', '.join(sorted(map(str, unknown)))}")


def check_servers(servers):
    if not isinstance(servers, list) or not servers:
        raise ConfigError("servers.yml: no servers defined")
    names, ports = set(), set()
    for s in servers:
        what = f"server {s.get('name') if isinstance(s, dict) else s!r}"
        check_keys(what, s, ("name", "type", "port", "hostname", "map"))
        name, port = s.get("name"), s.get("port")
        if not re.fullmatch(r"[a-z][a-z0-9-]*", str(name)) or name == "all":
            raise ConfigError(f"{what}: name must be lowercase letters, digits and -, and not 'all'")
        if s.get("type") not in types():
            raise ConfigError(f"{what}: type must be one of {', '.join(types())}")
        if port not in PORTS:
            raise ConfigError(f"{what}: port must be one of {', '.join(map(str, PORTS))}")
        if not re.fullmatch(r"[^\"'$\\\n;]+", str(s.get("hostname", ""))):
            raise ConfigError(f"{what}: hostname is required, without quotes, $, \\ or ;")
        if "map" in s and not re.fullmatch(r"[A-Za-z0-9_]+", str(s["map"])):
            raise ConfigError(f"{what}: invalid map")
        if name in names or port in ports:
            raise ConfigError(f"{what}: name and port must be unique")
        names.add(name)
        ports.add(port)


def secret(entry, key, what, min_length=0):
    """These end up unquoted on srcds and rcon command lines, so the charset is strict."""
    value = entry.get(key) or ""
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9._-]*", value):
        raise ConfigError(f"{what}: {key} must be a quoted string of letters, digits and . _ -")
    if len(value) < min_length:
        raise ConfigError(f"{what}: {key} is required (at least {min_length} characters)")
    return value


SHARED_KEYS = ("rcon_password", "password", "stv_password")


def server_env(s, secrets, dev):
    what = f"secrets for {s['name']}"
    defaults = secrets.get("defaults") or {}
    if isinstance(defaults, dict) and "token" in defaults:
        raise ConfigError("secrets defaults: token can't be shared; Steam allows one running server per token")
    check_keys("secrets defaults", defaults, SHARED_KEYS)
    entry = (secrets.get("servers") or {}).get(s["name"]) or {}
    check_keys(what, entry, (*SHARED_KEYS, "token"))
    own = {**defaults, **entry}  # the server's own values win
    env = {
        "SERVER_TYPE": s["type"],
        "SERVER_HOSTNAME": s["hostname"],
        "STV_NAME": "TF2SA TV",
        "STV_TITLE": f"{s['hostname']} SourceTV",
        "PORT": s["port"],
        "CLIENT_PORT": s["port"] + 1,
        "STEAM_PORT": s["port"] + 3,
        "STV_PORT": s["port"] + 5,
        "DOWNLOAD_URL": DOWNLOAD_URL,
        "LOGS_TF_APIKEY": secret(secrets, "logs_tf_apikey", "secrets"),
        "DEMOS_TF_APIKEY": secret(secrets, "demos_tf_apikey", "secrets"),
        "RCON_PASSWORD": DEV_RCON if dev else secret(own, "rcon_password", what, 12),
        "SERVER_TOKEN": secret(own, "token", what, 0 if dev else 1),
        "SERVER_PASSWORD": secret(own, "password", what),
        "STV_PASSWORD": secret(own, "stv_password", what),
    }
    if "map" in s:
        env["MAP"] = s["map"]
    return env


def compose(servers, version):
    services, volumes = {}, {"maps": {}}
    for s in servers:
        name = s["name"]
        mounts = {
            "maps": "maps",  # shared, so each map is downloaded once
            f"{name}-logs": "logs",
            f"{name}-demos": "demos",
            f"{name}-data": "addons/sourcemod/data/sqlite",
        }
        volumes.update({v: {} for v in mounts})
        services[name] = {
            "image": f"{IMAGE}:{version}",
            "container_name": f"tf2sa-{name}",
            "network_mode": "host",  # usual for srcds: UDP performance, correct public IP
            "restart": "unless-stopped",
            "stop_grace_period": "30s",
            # The website shares this host: if memory runs out, the kernel kills a game server first.
            "oom_score_adj": 800,
            "mem_limit": "1200m",
            "env_file": [f"{name}.env"],
            "volumes": [f"{v}:{TF}/{path}" for v, path in mounts.items()],
            # The first boot downloads the whole map cycle.
            "healthcheck": {"start_period": "10m"},
            "logging": {"driver": "json-file", "options": {"max-size": "20m", "max-file": "5"}},
        }
    return {"name": "tf2sa-gameserver", "services": services, "volumes": volumes}


def render(servers, secrets, version, out, dev=False):
    check_servers(servers)
    check_keys("secrets", secrets, ("logs_tf_apikey", "demos_tf_apikey", "defaults", "servers"))
    if not re.fullmatch(r"[A-Za-z0-9._-]+", version):
        raise ConfigError("invalid version")
    # Build everything before touching the output, so an error leaves nothing half-written.
    files = {f"{s['name']}.env": server_env(s, secrets, dev) for s in servers}
    text = {n: "".join(f"{k}='{v}'\n" for k, v in env.items()) for n, env in files.items()}
    # JSON is valid YAML, and compose reads it as is.
    text["docker-compose.yml"] = json.dumps(compose(servers, version), indent=2) + "\n"
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(mode=0o700)
    for name, content in text.items():
        with open(os.open(out / name, os.O_WRONLY | os.O_CREAT, 0o600), "w") as f:
            f.write(content)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", default="local", help="image tag")
    parser.add_argument("--secrets", type=Path, help="filled-in copy of secrets.example.yml")
    parser.add_argument("--dev", action="store_true", help=f"no secrets; RCON password is '{DEV_RCON}'")
    parser.add_argument("--all-types", action="store_true", help="ignore servers.yml; one server per type")
    parser.add_argument("--out", type=Path, default=ROOT / "rendered", help="output directory; replaced if it exists")
    args = parser.parse_args()
    if args.dev == bool(args.secrets):
        parser.error("pass either --dev or --secrets FILE")
    if args.all_types and not args.dev:
        parser.error("--all-types needs --dev")
    try:
        if args.all_types:
            servers = [
                {"name": f"test-{t}", "type": t, "port": port, "hostname": f"test {t}"}
                for t, port in zip(types(), PORTS, strict=False)
            ]
        else:
            servers = (yaml.safe_load((ROOT / "servers.yml").read_text()) or {}).get("servers")
        secrets = {} if args.dev else yaml.safe_load(args.secrets.read_text())
        render(servers, secrets, args.version, args.out, args.dev)
    except (ConfigError, yaml.YAMLError) as e:
        # A YAML error quotes the offending line, which may hold a secret.
        sys.exit(f"error: {e}" if isinstance(e, ConfigError) else "error: servers.yml or the secrets file is not valid YAML")
    print(f"rendered {len(servers)} server(s): {', '.join(s['name'] for s in servers)}")


if __name__ == "__main__":
    main()
