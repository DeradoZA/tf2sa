# Containerized TF2 competitive game servers (ETF2L 6v6, modern logs/stats)

## Context
The tf2sa repo today holds only the stats website: a .NET backend that ingests the logs.tf API into DuckDB, plus an Angular frontend. It runs in Docker Compose on one EC2 host. There's no game server capability, and no plans for one, in the repo.

**Goal:** deployable, versioned containers that run TF2 dedicated servers to the ETF2L 6v6 standard, with modern logs and stats plugins.

**Constraints:**
- The game servers are fully independent of the website, with a separate host, separate deploys and no runtime dependency.
- Code and config live in a new `gameserver/` folder in this repo.
- The website deployment stays as it is.

The only link to the site is indirect. Servers upload matches to logs.tf, and if their uploader Steam ID is added to `LogsTF:Uploaders` in `dotnet/TF2SA.Web/appsettings.json`, tf2sa picks them up. That's a config line, not a dependency.

## Approach
Build a **thin image on top of `melkortf/tf2-competitive`**.

**Why that base image:**
- It's the de-facto maintained competitive srcds image, rebuilt when TF2 updates.
- It already bundles MetaMod, SourceMod and the ETF2L/RGL/UGC configs.
- It bundles the competitive plugin set: `logstf`, `supstats2`, `medicstats`, `recordstv`, `demostf`, `tf2-comp-fixes`, `improved-match-timer`, `pause`, `etf2l whitelist` and `mapdownloader`.

**What our layer adds:**
- Our `server.cfg` overrides, motd, map cycle and pool.
- Any extra plugins.
- A pinned version.

During implementation I'll check the exact env var names and bundled plugins against the image's README and pin a specific tag/digest. I'll use `latest` only behind a deliberate bump.

### Files (new, all under `gameserver/`)
- **`Dockerfile`**
  - `FROM ghcr.io/melkortf/tf2-competitive:<pinned>`.
  - `COPY cfg/ → tf/cfg/`, `COPY addons/ → tf/addons/sourcemod/plugins/` for optional extras.
  - OCI labels (source and revision).
- **`cfg/tf2sa_server.cfg`:** our defaults, exec'd from server.cfg via the image's hook. It covers:
  - Tickrate and rate settings (`sv_minrate`/`maxrate`, `sv_mincmdrate 66`, etc.).
  - `mp_tournament 1` and `tv_enable 1`.
  - `logstf_title`/`logstf_midgameupload`.
  - A default `exec etf2l_6v6_5cp`.
- **`cfg/mapcycle.txt` and `motd.txt`:** the current ETF2L 6v6 map pool (cp_process_f12, cp_gullywash_f9, cp_sunshine, cp_granary_pro, koth_product_final, cp_metalworks, cp_snakewater_final1, koth_bagel… exact pool confirmed at implementation). `mapdownloader` fetches anything missing from the maps CDN.
- **`docker-compose.yml`:**
  - One service per server instance (`tf2-1`, `tf2-2`, …) from the same image `ghcr.io/deradoza/tf2sa-gameserver:${GAMESERVER_VERSION}`.
  - `network_mode: host`, which is standard for srcds (UDP performance, correct public IP). Each instance gets its own ports via env: `PORT` 27015/27025…, `STV_PORT` 27020/27030…, `CLIENT_PORT`.
  - `env_file: [.env, tf2-N.env]` for shared settings plus per-server ones.
  - `restart: unless-stopped`.
  - A named volume per instance for `tf/logs` and `tf/demos`, so demos survive restarts.
- **`.env.example` / `tf2-1.env.example`:** document every setting.
  - **Shared:** `LOGS_TF_APIKEY`, `DEMOS_TF_APIKEY`, `SERVER_HOSTNAME` prefix, `STV_NAME`.
  - **Per server:** `SERVER_TOKEN` (Steam GSLT, one per server), `SERVER_PASSWORD`, `RCON_PASSWORD`, `STV_PASSWORD`, ports.
- **`scripts/bootstrap-host.sh`:**
  - Install Docker CE and the compose plugin on fresh Ubuntu.
  - Create `~/tf2sa-gameserver/`.
  - Open UFW for UDP game ports, TCP RCON and the STV port per instance.
- **`README.md`:** the operator runbook. Covers:
  - Adding a server, switching config (`rcon exec etf2l_6v6_koth`) and changing maps.
  - Updating when TF2 patches: bump the pin, rebuild, deploy between matches.
  - AWS setup.
- **`.github/workflows/gameserver.yml`:**
  - **`build`** (on push to main touching `gameserver/**`, plus PR builds without push):
    - Build the image and push it to GHCR as `sha-<short>` and `latest` (`packages: write`, `GITHUB_TOKEN`).
    - Smoke-test that the container starts and srcds reaches "VAC secure mode is activated".
  - **`deploy`:** `workflow_dispatch` only, with a `version` input defaulting to the latest sha.
    - Deploys are manual on purpose, so a merge never restarts a server mid-match. Rollback is the same action with an older tag.
    - Runs in the `gameserver` GitHub Environment, with secrets `GAMESERVER_HOST`, `GAMESERVER_SSH_KEY`, the API keys, and GSLTs and passwords per server.
    - Steps:
      1. scp `docker-compose.yml` to the host.
      2. Write `.env` and `tf2-N.env` from secrets (`chmod 600`), including `GAMESERVER_VERSION`.
      3. Run `docker compose pull && up -d --remove-orphans && image prune -f`.
      4. Verify that `docker compose ps` is healthy.
- **`docs/decisions/00xx-gameserver-hosting.md`:** an ADR for the base image choice, the independence from the site and the manual-deploy policy, following the existing ADR format in `docs/decisions/`. Also link it from `docs/README.md` and `AGENTS.md` if they index areas.

### AWS (manual, documented in README)
- **Instance:** a separate EC2 instance in **af-south-1 (Cape Town)** for SA ping, compute-optimized `c7i.large` (2 vCPU covers 1–2 6v6 servers at 66 tick), Ubuntu 24.04, 40 GB+ gp3. The image is about 10 GB with TF2.
- **Networking:**
  - An Elastic IP.
  - A security group allowing UDP 27015-27035 plus TCP 27015/27025 (RCON) from the internet, and SSH limited to the operator IP and GitHub Actions.
- **Cost:** can be stopped between match nights to save money. Compose `restart: unless-stopped` brings the servers back on boot.

## Verification
1. **Local build:** `docker compose -f gameserver/docker-compose.yml build`, then start `tf2-1` with a dev `.env`. A GSLT is optional for a LAN test.
2. **Connect:** in TF2 console, `connect <host>:27015`. Check:
   - `sm plugins list` shows logstf, supstats2, medicstats, demostf, recordstv and comp-fixes loaded.
   - `rcon exec etf2l_6v6_5cp` applies (check `mp_timelimit`, `mp_winlimit` and the whitelist).
3. **Short match:** `mp_tournament` ready-up, play briefly, end the match. Confirm:
   - A log appears on logs.tf with supstats detail (heals, airshots, medic stats).
   - The demo uploads to demos.tf.
   - SourceTV is reachable on 27020.
4. **CI:** the PR build passes. After merge, GHCR shows `tf2sa-gameserver:sha-*`. A `workflow_dispatch` deploy brings the servers up on the EC2 host, and redeploying an older tag works as a rollback.
5. **Optional:** add the server's logs.tf uploader ID to `LogsTF:Uploaders` so matches appear on tf2sa.co.za.

## Open items to confirm during implementation
- Exact env var names and bundled plugins in the current `melkortf/tf2-competitive` image.
- The current ETF2L 6v6 map pool for the season.
- How many servers to run initially (the plan assumes 2).
