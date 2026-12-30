# TF2 game servers

Status (2026-12-25): scaling by type runs on EC2. All four types have started there one at a
time, with their Steam token accepted, and a player has joined. 6v6 is left running. A full match
hasn't been played yet.

**Goal:** run any number of TF2 servers of different types (6v6, highlander, MGE, pub and
later others) for the South African community, on the website's EC2 host.

- How it works and how to run it: [gameserver/README.md](../../gameserver/README.md)
- Why it's built this way: [ADR 0010](../decisions/0010-gameserver-hosting.md)

## Rollout

1. **One 6v6 server.** It proves the image, the deploy workflow, tokens and the network. Play a
   real match, check the logs.tf log, the demos.tf demo and SourceTV, and measure CPU during it.
2. **MGE, highlander and pub**, once CPU, memory and disk figures show there's room, or on a
   larger instance. The current 2 GB of memory only fits one server.

## Move to scaling by type

Done on 2026-12-25. `sixes-1`, the server from the old design, is gone. Its volumes,
`tf2sa-gameserver_sixes-1-*`, stay until removed by hand.

- [x] Firewall rule for UDP 27015–27060, enough for 5 servers
- [x] `GAMESERVER_SECRETS` in the new format, and five Steam tokens on the host
- [x] Each type started in turn. The host had about 1230 MB available before each one.
- [x] `rcon status` from Docker's health check looped after losing its connection during startup,
      using a full CPU core. Fixed with time limits, and confirmed on EC2.
- [x] 6v6 and highlander started without a league config. They now load ETF2L's for the map.
- [ ] Change the RCON password
- [ ] Remove the old 27015–27020 firewall rule, which the new one covers
- [ ] TODO: restart outdated servers by themselves once they've been empty for 5 minutes, and
      deploy `main` automatically. Only restart servers that are already running, never start
      others. Go back to the previous version if the new one isn't healthy, and give admins a
      way to pause it before a match. Until then, both steps are done by hand.
- [ ] Reboot the host at a quiet time. It has updates waiting for one.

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
| Memory, one 6v6 server on EC2 with one player | 0.74 GB, peak 0.92 GB | measured |
| Memory, per idle server | 0.65 GB, with a brief 1.4 GB seen in the first minute | measured |
| Memory, MGE after five map changes with 12 bots | peaked at 0.76–0.84 GB, so each server is capped at 1.2 GB | measured, but not with real players |
| Memory, 6v6 after five map changes with 12 bots, recording | peaked at 0.76–0.80 GB | measured, but not with real players |
| Memory on EC2 just after starting: MGE / highlander / pub / 6v6 | 0.57 / 0.67 / 0.69 / 0.64 GB | measured 2026-12-25 |
| CPU on EC2, 6v6 with nobody or one player | 6–12% of a core, at a steady 66 frames a second | measured 2026-12-25 |
| CPU steal on the t3.small | 1.5% on average, with bursts of up to 26% over 5 seconds | measured 2026-12-25 |
| Memory and CPU in a full match | unknown | measure in step 1 |

| Stage | Disk | Memory (idle) |
|-------|------|---------------|
| One 6v6 server | 13 GB, plus demos | 0.7 GB |
| One of each type | 14 GB, plus demos | 2.6 GB |
| One of each type, after 100 matches | about 24 GB | 2.6 GB |

On 2026-12-21 the host's disk grew from 25 to 40 GB, leaving 28 GB free, and it got 2 GB of swap.

**For more servers:** allow 30 GB of disk for game servers on top of what the website uses. An
EBS volume can be grown later without downtime, but not shrunk. Demos are deleted
after 30 days once the cleanup below exists; until then they set the long-term need. Also:

- Choose an x86-64 instance type. TF2 servers don't run on ARM (Graviton: `t4g`, `c7g`).
- Changing the instance type stops the website for a few minutes. Its public address changes
  too, unless it's an Elastic IP.

## Demos and logs (cleanup still to build)

Decided 2026-12-21: no backup of our own. demos.tf and logs.tf are the archive. In a spot
check, demos from 2020 onwards were still available and those from 2016 and 2018 had been
deleted; logs from 2015 onwards were available.

The host still needs a cleanup: delete demos and server logs older than 30 days. That leaves
time to rescue a demo whose upload failed. The trial
can start without it: the free disk holds well over 50 matches. Build it before regular matches.

## Before step 1

Done on 2026-12-22, following the README's [host setup](../../gameserver/README.md#host-setup-once):

- [x] Host check passed (2026-12-21). Disk grown to 40 GB, 2 GB of swap, old images pruned.
  Snapshot `tf2sa-before-gameserver-trial` taken first.
- [x] UDP 27015–27020 open to everyone on the website's security group, for `sixes-1`
  (rule described "TF2 sixes-1 game, client, Steam and SourceTV"). TCP stays closed, so RCON
  isn't reachable from the internet.
- [x] `gameserver` GitHub Environment created by DeradoZA, limited to `main` and
  `plan/gameserver`, with no required reviewers.
- [x] `EC2_KNOWN_HOSTS` and `GAMESERVER_SECRETS` saved in the environment. The secrets use
  `defaults` for the passwords, plus one Steam token for `sixes-1`. `EC2_HOST` and
  `EC2_SSH_KEY` are the website's repository secrets.
- [x] GHCR package `tf2sa-gameserver` is public.
- [x] Deploy `sixes-1` and join it.
- [ ] After the proof of concept, allow publishing and deploys from `main` only.

The repo stays on DeradoZA's personal account for the trial, so only the owner can see its
settings. Moving it to an organization would give admins to more people, but would change the
image name `ghcr.io/deradoza/…`.

## Not yet verified

- Map downloads by a joining player.
- Any server with real players in numbers: CPU, memory and stutter during CPU steal.
- Dependabot auto-merge, until the first TF2 patch after merging.
- Uploads to logs.tf and demos.tf.
- The 6v6 and highlander map lists against the current ETF2L season.
