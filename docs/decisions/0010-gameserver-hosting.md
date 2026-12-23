# 10. Self-hosted TF2 game servers on the website's host

- **Status:** Proposed (implemented in `gameserver/`, one server on trial since 2026-12-22)
- **Date:** 2026-12-21

## Context

The SA community wants low-ping TF2 servers: 6v6 and highlander for matches, MGE for
practice, and pubs. The mix will change over time. The stats website already
runs on an EC2 host in Cape Town with limited storage
(see [deployment.md](../architecture/deployment.md)), and a second host would add cost.

## Decision

- **One image, many types.** A thin layer over `ghcr.io/melkortf/tf2-competitive`, which
  bundles TF2, SourceMod, the league configs and the plugins for all our types. A type is a
  directory of settings chosen at start by `SERVER_TYPE`. Separate images per type would each
  need building and testing for almost no gain: TF2 is 3.5 GB of the image, all the plugins
  and configs are 25 MB, and maps are downloaded when a server starts. Split it if two types
  ever need conflicting plugins, or one adds hundreds of MB.
- **Types are committed, servers are not.** The Compose file has one service per type, and
  admins scale it on the host (`--scale mge=2`), like pods. Each container claims a number, port
  and Steam token when it starts, using file locks that the kernel frees when it ends. A list of
  servers in the repo meant a commit, a secret and a firewall rule for each one.
- **Not Kubernetes.** k3s asks for 2 GB of memory, all this host has, and servers would still
  need their own public ports and tokens. Revisit with several hosts.
- **Servers check for free memory** before starting. Compose doesn't, and an extra server
  could starve a running match.
- **TF2 updates come only from the image.** Upstream's in-place update is disabled: when
  the image is a patch behind, it downloads about 12 GB into every container.
- **Only match types upload logs and demos**, so casual games can't reach the leaderboards.
  The entrypoint removes the API keys for the other types.
- **Same host as the website, separate everything else:** its own folder, Compose project,
  registry (GHCR), workflow and deploy directory. The website's `docker compose down -v` only
  affects its own project. The only data link is indirect: tf2sa ingests logs.tf uploads if
  the uploader is allowlisted ([ADR 0007](0007-curated-uploader-allowlist.md)).
- **Deploys are manual and only stage** an image, the Compose file and secrets, from `main` only
  (any branch during the proof of concept). Admins apply them, so neither a merge nor a deploy
  interrupts a match.

## Consequences

- Each extra server costs little disk, but its own CPU and memory while running.
- After a TF2 patch, servers can't take updated players until upstream releases an image and
  we bump the pin and deploy.
- All types share one base version, so a base update is tested against all of them.
- Game servers and the website compete for CPU, memory and disk. If memory runs out, the
  kernel kills a game server first, each is capped at 1.2 GB, and a deploy stops if disk is short.
  The memory check happens only at start. Nothing limits CPU:
  ingestion or a website deploy could cause lag in a match.
- The website's address becomes the game address, so an attack on a game server also takes
  the website down, and a compromised plugin would be on the host that holds the DuckDB file.
- If this gets too tight, the stack can move to its own host by changing the SSH secrets.
- SSH from GitHub-hosted runners means port 22 can't be limited to known addresses.
- Passwords and upload keys live in the `gameserver` GitHub Environment and are written to the
  host at deploy time. Steam tokens live only on the host, where every game server can read
  all of them. Nothing is baked into the image.
- A server's address can change if another one took its port in the meantime.
