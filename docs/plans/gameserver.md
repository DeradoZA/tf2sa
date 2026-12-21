# TF2 game servers

Status (2026-12-21): built and tested locally. Nothing is deployed yet.

**Goal:** run any number of TF2 servers of different types (6v6, highlander, MGE, pub and
later others) for the South African community, on the website's EC2 host.

- How it works and how to run it: [gameserver/README.md](../../gameserver/README.md)
- Why it's built this way: [ADR 0010](../decisions/0010-gameserver-hosting.md)

## Rollout

1. **One MGE server.** It's the lightest type to host: three maps, no demos, and it's useful
   with two players. It proves the image, the deploy workflow, tokens and the network.
2. **One 6v6 server.** Play a real match and check the logs.tf log, the demos.tf demo and
   SourceTV. Measure CPU during it.
3. **Highlander and pub**, once CPU, memory and disk figures show there's room, or on a
   larger instance.

Each step is one line in `servers.yml`, one entry in the secret, and a deploy of that server.

## Sizing the host

Update this as we measure. It covers the game servers only; add the website's own use, which
`gameserver/scripts/check-host.sh` reports.

| Item | Size | Basis |
|------|------|-------|
| Image, shared by all servers | 6.2 GB | measured |
| Room for a second image during an update | 6.2 GB | measured |
| Maps: MGE | 0.21 GB | measured |
| Maps: 6v6 / highlander / pub | 0.21 / 0.18 / 0.23 GB | measured |
| Container logs, per server | up to 0.1 GB | configured limit |
| Demos, per match | 0.07–0.13 GB | three 6v6 demos on demos.tf, 27–49 minutes |
| Memory, per idle server | 0.65 GB, with a brief 1.4 GB seen in the first minute | measured |
| Memory, MGE after five map changes with 12 bots | peaked at 0.76–0.84 GB, so each server is capped at 1.2 GB | measured, but not with real players |
| Memory and CPU with players | unknown | measure in steps 1 and 2 |

| Stage | Disk | Memory (idle) |
|-------|------|---------------|
| MGE only | 13 GB | 0.7 GB |
| One of each type | 14 GB, plus demos | 2.6 GB |
| One of each type, after 100 matches | about 24 GB | 2.6 GB |

**For the upgrade:** add 30 GB of disk for game servers on top of what the website uses. An
EBS volume can be grown later without downtime, but not shrunk. Demos are deleted
after 30 days once the cleanup below exists; until then they set the long-term need. Also:

- Choose an x86-64 instance type. TF2 servers don't run on ARM (Graviton: `t4g`, `c7g`).
- Changing the instance type stops the website for a few minutes. Its public address changes
  too, unless it's an Elastic IP.

## Demos and logs (build before step 2)

Decided 2026-12-21: no backup of our own. demos.tf and logs.tf are the archive. In a spot
check, demos from 2020 onwards were still available and those from 2016 and 2018 had been
deleted; logs from 2015 onwards were available.

The host still needs a cleanup: delete demos and server logs older than 30 days. That leaves
time to rescue a demo whose upload failed. MGE and pub record nothing, so step 1 doesn't need it.

## Before step 1

- Run the host check and open the ports (see the README's host setup).
- Create the `gameserver` GitHub Environment, limited to `main`, with its secrets, and a Steam
  token for the server. Creating environments needs the repo owner (DeradoZA).
- Make the GHCR package public after the first build on `main`.

## Not yet verified

- The workflow on GitHub, and the host's free disk, memory and Docker version.
- Joining with a TF2 client, including map downloads.
- CPU use with players.
- Uploads to logs.tf and demos.tf.
- The 6v6 and highlander map lists against the current ETF2L season.
