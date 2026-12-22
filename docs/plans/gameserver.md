# TF2 game servers

Status (2026-12-22): built and tested locally; host, ports and secrets ready for `sixes-1`. Not deployed yet.

**Goal:** run any number of TF2 servers of different types (6v6, highlander, MGE, pub and
later others) for the South African community, on the website's EC2 host.

- How it works and how to run it: [gameserver/README.md](../../gameserver/README.md)
- Why it's built this way: [ADR 0010](../decisions/0010-gameserver-hosting.md)

## Rollout

1. **One 6v6 server.** It proves the image, the deploy workflow, tokens and the network. Play a
   real match, check the logs.tf log, the demos.tf demo and SourceTV, and measure CPU during it.
2. **MGE, highlander and pub**, once CPU, memory and disk figures show there's room, or on a
   larger instance. The current 2 GB of memory only fits one server.

Each step is one line in `servers.yml`, one entry (its Steam token) in the secret, and a deploy of that server.

### Steam tokens: to do before step 2

The pilot uses the one token we already have. Before adding a server:

- [ ] Create one token per new server on <https://steamcommunity.com/dev/managegameservers>
      (App ID 440, memo = server name). Steam allows one running server per token; a second
      server on the same token knocks the first off. One account can hold up to 1,000 tokens.
- [ ] Check the pilot's token is still live. Tokens that no server logs in with for a long
      time expire.
- [ ] Add to the runbook: resetting the Steam account's password regenerates all its tokens,
      so `GAMESERVER_SECRETS` must be updated and every server redeployed.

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
| Memory, 6v6 after five map changes with 12 bots, recording | peaked at 0.76–0.80 GB | measured, but not with real players |
| Memory and CPU with players | unknown | measure in step 1 |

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
- [ ] Deploy `sixes-1` and join with `connect tf2sa.co.za:27015`.
- [ ] After the proof of concept, allow publishing and deploys from `main` only.

The repo stays on DeradoZA's personal account for the trial, so only the owner can see its
settings. Moving it to an organization would give admins to more people, but would change the
image name `ghcr.io/deradoza/…`.

## Not yet verified

- A deploy to the host. (The build and publish steps work on GitHub.)
- Joining with a TF2 client, including map downloads.
- CPU use with players.
- Uploads to logs.tf and demos.tf.
- The 6v6 and highlander map lists against the current ETF2L season.
