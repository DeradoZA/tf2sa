# TF2SA pugbot

A Discord bot that organises TF2 pick-up games (pugs). Players add up in a channel, ready up and
vote for a map. The bot then finds an empty TF2 server, sets the map and sends everyone a link.

It was written by [bzknz](https://github.com/bzknz/pugbot) (ISC licence) and imported in December
2026, when they stopped maintaining it ([ADR 0011](../docs/decisions/0011-adopt-pugbot.md)).

- How it works, and where things are in the code: [docs/architecture/pugbot.md](../docs/architecture/pugbot.md)
- Known bugs: [docs/known-issues.md](../docs/known-issues.md#pugbot)

## Commands

| Command | Who | What it does |
|---------|-----|--------------|
| `/setup mode` | Manage Channels | Sets the channel's game mode. Needed once per channel |
| `/add` | everyone | Joins the pug, starting one if needed |
| `/remove` | everyone | Leaves it. Not possible once the map vote starts |
| `/ready [minutes]` | everyone | Stays ready for 0–30 minutes, 5 by default |
| `/vote` | everyone | Votes for a map, also before the pug is full |
| `/status`, `/maps`, `/flip` | everyone | Shows who's in, lists the maps, flips a coin |
| `/start` | everyone | Starts an empty pug |
| `/kick user` | Manage Roles | Removes a player from the pug |
| `/stop` | Manage Roles | Cancels a pug that is still filling up |
| `/vacate` | Manage Roles | Kicks everyone from a TF2 server you pick |

Modes: `SIXES` (12 players), `HIGHLANDER` (18), `PROLANDER` (14), `FOURS` (8), `BBALL` (4),
`ULTIDUO` (4), and `TEST` (1), which runs the whole flow with a single player.

## Settings

Environment variables, listed in [`pugbot.env.example`](pugbot.env.example). All are required.

| Variable | Notes |
|----------|-------|
| `DISCORD_BOT_TOKEN` | Only one running bot may use it, or both answer every command |
| `DISCORD_CLIENT_ID`, `DISCORD_GUILD_ID` | Only used to register commands |
| `TF2_SERVERS` | `host:port,host:port`, tried in order. The bot connects to these addresses, and players get them too |
| `RCON_PASSWORD` | The same for every server |

Don't set `TEST_MODE=true` on a real bot: it stops all pug messages and server commands.

**Use `tf2sa.co.za` for servers on our own host.** Players reach it publicly. Inside the container,
`docker-compose.yml` points the name at the host, because RCON is closed to the internet. An IP
would fail for RCON, and TF2 servers don't answer queries on `localhost`.

**Maps** are in [`data/maps.json`](data/maps.json), per mode, up to 25 each (Discord's button
limit). They're part of the image, so changing them needs a commit and a deploy. The TF2 server must
have the map or be able to download it. Ours use the [serveme.tf](https://fastdl.serveme.tf/)
mirror.

**What a TF2 server must do itself:** the bot only changes the map. The server has to load the right
league config for each map and mode, and answer queries and RCON on its game port.

## Run locally

With Docker, from this folder. Use your own test application and Discord server, not the live token.

```sh
cp pugbot.env.example pugbot.env                      # and fill it in
docker compose build                                  # also runs the tests
docker compose run --rm pugbot node dist/register.js  # once, and after changing commands
docker compose up -d
docker compose logs -f                                # "Ready!" means it's logged in
```

Then `/setup mode:TEST` in a channel, and `/add` runs a whole pug on your own.

Without Docker, with Node 24 (`nvm use`), save the settings as `.env` instead:

```sh
npm ci
mkdir -p data/channels data/games   # the tests fail without these
npm test
npm run register
npm start
```

## Deploy

1. A push to `main` that changes `pugbot/` builds and tests an image. Its `sha-…` tag is in the
   run's summary.
2. GitHub → Actions → **pugbot** → *Run workflow* on `main`, with that tag.

It updates `~/tf2sa-pugbot` on the host and fails if the bot doesn't log in to Discord.
**It restarts the bot, which ends every pug in progress**, so check that nobody is adding up. To
roll back, deploy an older tag. If you added or changed a command, register them again:

```sh
cd ~/tf2sa-pugbot && sudo docker compose run --rm pugbot node dist/register.js
```

Old images stay on the host. Remove one with
`sudo docker image rm ghcr.io/deradoza/tf2sa-pugbot:<old tag>`, but keep the last for a rollback.

### First-time setup

1. **Discord application:** take over the existing one from its owner, or create one at
   <https://discord.com/developers/applications>. Invite it with the scopes `bot` and
   `applications.commands`, and permission to view channels, send messages and embed links.
2. **Secret:** fill in a copy of `pugbot.env.example` outside the repo, then save it in the
   `gameserver` GitHub Environment, which must allow deploys from `main`. Its `EC2_KNOWN_HOSTS`
   secret, and the repository's `EC2_HOST` and `EC2_SSH_KEY`, are used too.
   ```sh
   gh secret set PUGBOT_SECRETS -R DeradoZA/tf2sa --env gameserver < ~/pugbot.env && rm ~/pugbot.env
   ```
3. **Image:** after the first build on `main`, make the GHCR package `tf2sa-pugbot` public, or the
   host can't pull it.
4. **Stop the old bot** if it uses the same token.
5. **Deploy, register the commands** (above), then run `/setup` in each pug channel.
6. **Try it** with `/setup mode:TEST` in a private channel. It changes the map on a real server, so
   make sure nobody is playing.

## When something goes wrong

On the host, in `~/tf2sa-pugbot`:

| Problem | What to do |
|---------|------------|
| Bot is offline | `sudo docker compose ps` and `sudo docker compose logs --tail 50`. `TokenInvalid` means the token was reset: update `PUGBOT_SECRETS` and deploy |
| Commands don't appear in Discord | Register them (above) and check `DISCORD_GUILD_ID` |
| "This channel has not been set up" | Run `/setup` in that channel |
| "Could not find an available server" | Every server is down or has players. `/vacate` shows what the bot sees for each one |
| Map didn't change | The bot can't tell. Check the server's log: the map may be missing, or the RCON password wrong |
| Pug is stuck | `/stop` if it's still filling, `/kick` during the ready check. Otherwise wait: the vote ends after 1 minute and the server search after 2 to 8, depending on whether the servers answer (longer with several that don't). As a last resort, `sudo docker compose restart` ends every pug |
| RCON password changed | Update `PUGBOT_SECRETS` too, then deploy |

The volumes hold channel modes and finished pugs, including players' Discord IDs. Finished pugs are
never deleted. `docker compose down` keeps the volumes, `down -v` deletes them.
