# 11. Adopt pugbot into this repository

- **Status:** Accepted
- **Date:** 2026-12-25

Number 0010 is taken by the game server decision on the `plan/gameserver` branch.

## Context

The community organises its pugs with [bzknz/pugbot](https://github.com/bzknz/pugbot), a Discord bot
hosted by its author. They announced that they will stop maintaining it, and suggested replacing it.
The code dates from 2021–2023, is about 2,600 lines in one file, and had no container or automated
deploy. Its pug rules work and players know them. Its bugs are mostly around those rules: server
selection, error handling and Discord calls.

## Decision

- **Keep the code rather than rewrite it.** A rewrite would have to rediscover the same rules to fix
  problems that can be fixed one at a time.
- **Import it into `pugbot/` with its git history**, not as a separate fork. The same people maintain
  it, and it works closely with our TF2 servers.
- **Get it deployable first, unchanged.** The import only added packaging and documentation, and moved
  to Node 24. Bugs are listed in [known-issues.md](../known-issues.md#pugbot) and fixed separately.
- **Its own Compose project, image and workflow** on the website's host. The website's deploy runs
  `docker compose down -v`, which would end active pugs and delete the bot's data.
- **Deploys are started by hand**, as every restart loses the pugs in progress.
- **Images go to GHCR**, which needs no extra credentials in the workflow.

## Consequences

- The repository has a third stack: Node and TypeScript, next to .NET and Angular.
- We own the bugs and outdated packages.
- The bot uses some of a small host's memory, and is limited to 256 MB.
- If active pugs are saved to disk one day, deploys could become automatic.
