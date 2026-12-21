# 10. Self-hosted TF2 game servers on the website's host

- **Status:** Proposed (implemented in `gameserver/`, not yet deployed)
- **Date:** 2026-12-21

## Context

The SA community wants low-ping TF2 servers: 6v6 and highlander for matches, MGE for
practice, and pubs. The mix will change over time. The stats website already
runs on an EC2 host in Cape Town with limited storage
(see [deployment.md](../architecture/deployment.md)), and a second host would add cost.

## Decision

- **One image, many types.** A thin layer over `ghcr.io/melkortf/tf2-competitive`, which
  bundles TF2, SourceMod, the league configs and the plugins for all our types. A type is a
  directory of settings chosen at start by `SERVER_TYPE`. Separate images per type would
  each need building and testing, for little difference in content.
- **Servers are data.** `gameserver/servers.yml` lists them. A script renders the Compose
  file and settings from it, so adding a server doesn't touch the image, workflow or firewall.
- **TF2 updates come only from the image.** Upstream's in-place update is disabled: when
  the image is a patch behind, it downloads about 12 GB into every container.
- **Only match types upload logs and demos**, so casual games can't reach the leaderboards.
  The entrypoint removes the API keys for the other types.
- **Same host as the website, separate everything else:** its own folder, Compose project,
  registry (GHCR), workflow and deploy directory. The website's `docker compose down -v` only
  affects its own project. The only data link is indirect: tf2sa ingests logs.tf uploads if
  the uploader is allowlisted ([ADR 0007](0007-curated-uploader-allowlist.md)).
- **Deploys are manual, from `main` only (any branch during the proof of concept), and per server,** with an explicit image tag, so neither a merge nor
  a change to one server interrupts a match on another.

## Consequences

- Each extra server costs little disk, but its own CPU and memory while running.
- After a TF2 patch, servers can't take updated players until upstream releases an image and
  we bump the pin and deploy.
- All types share one base version, so a base update is tested against all of them.
- Game servers and the website compete for CPU, memory and disk. If memory runs out, the
  kernel kills a game server first, each is capped at 1.2 GB, and a deploy stops if disk is short. Nothing limits CPU:
  ingestion or a website deploy could cause lag in a match.
- The website's address becomes the game address, so an attack on a game server also takes
  the website down, and a compromised plugin would be on the host that holds the DuckDB file.
- If this gets too tight, the stack can move to its own host by changing the SSH secrets.
- SSH from GitHub-hosted runners means port 22 can't be limited to known addresses.
- Secrets live in the `gameserver` GitHub Environment and are written to the host at deploy
  time. Nothing is baked into the image.
