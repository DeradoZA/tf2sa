# Pugbot

> How the Discord pug bot in [`pugbot/`](../../pugbot/) works, and where to find things in its code.
> To run or deploy it, see [pugbot/README.md](../../pugbot/README.md). Known bugs are in
> [known-issues.md](../known-issues.md#pugbot).

## In short

- One Node 24 process in TypeScript, using discord.js. It has no web server or database.
- It shares nothing with the stats website except the host. There is no code or data link.
- It uses TF2 servers that already run. It never starts or stops one.
- **Pugs in progress exist only in memory. Any restart loses them.**

```mermaid
flowchart LR
    players["Players in Discord"]
    subgraph host["AWS EC2 host"]
        bot["pugbot container"]
        files[["volumes: channels, games"]]
        tf2["TF2 servers"]
    end
    players <-->|"slash commands, buttons, DMs"| bot
    bot -->|"channel modes, finished pugs"| files
    bot -->|"UDP query: is it empty?"| tf2
    bot -->|"RCON: changelevel, kickall"| tf2
    players -->|"steam://connect link"| tf2
```

## Life of a pug

Each Discord channel has one game mode and at most one pug at a time.

```mermaid
stateDiagram-v2
    [*] --> ADD_REMOVE: /start or first /add
    ADD_REMOVE --> [*]: /stop
    ADD_REMOVE --> READY_CHECK: full, someone isn't ready
    ADD_REMOVE --> MAP_VOTE: full, all ready
    ADD_REMOVE --> FINDING_SERVER: full, all ready, mode has one map
    READY_CHECK --> ADD_REMOVE: 60 s pass, or someone leaves
    READY_CHECK --> MAP_VOTE: all ready
    READY_CHECK --> FINDING_SERVER: all ready, and one map or all voted early
    MAP_VOTE --> FINDING_SERVER: all voted, or 60 s pass
    FINDING_SERVER --> SETTING_MAP: empty server found
    FINDING_SERVER --> [*]: none after 60 tries
    SETTING_MAP --> PLAYERS_CONNECT: map command sent
    PLAYERS_CONNECT --> [*]: links sent, pug saved
```

Rules that aren't obvious:

- **Ready** means `readyUntil` is later than the moment the pug filled up (`readyCheckAt`). `/add`
  makes you ready for 5 minutes, so only people who added earlier than that are asked again.
- When the ready check times out, only the players who aren't ready are removed.
- Someone can add to pugs in several channels. When one has everyone ready, its players are removed
  from the others.
- Votes can be cast while the pug is filling. A tie, or no votes at all, is decided at random.
- **Empty server** means the first address in `TF2_SERVERS` that reports 0 players. SourceTV doesn't
  count. Nothing is reserved, and the bot doesn't know which game mode a server is set up for.
- The bot's part ends when the links are sent. It doesn't make teams or follow the match.

Timings are constants at the top of `core.ts`. Player counts are in `getGameModeNumPlayers`.

## Code map

Nearly everything is in `src/core.ts`, in this order:

| Part | Look for |
|------|----------|
| Constants, types and states | `GameState`, `GameMode`, `Game`, `Player` |
| State store (Redux) | `reducer`, `store`, `updateGame` |
| Sending messages, with retries | `sendMsg`, `sendDM` |
| Saved files | `saveChannelGameMode`, `loadChannels` |
| Pug rules | `addPlayer`, `removePlayer`, `readyPlayer`, `mapVote`, `handleAllReady`, `handleVoteComplete` |
| Finding a server and finishing | `handleFindServer` |
| Talking to TF2 servers | `getServerDetails`, `findAvailableServer`, `setMapOnServer`, `vacate` |
| Discord commands and buttons | `run` |
| Tests | `test` |

Other files: `src/register.ts` defines the slash commands and sends them to Discord. `src/index.ts`
starts the bot, `src/test.ts` starts the tests and `data/maps.json` holds the map pools.

Patterns to know before changing it:

- **Rule functions don't talk to Discord for their result.** `addPlayer`, `readyPlayer` and
  `mapVote` change the state and return `{ msgs, status }`. The handlers in `run` send the messages,
  then use `status` to start the next step (`handle…` functions).
- **State holds plain data only.** Timers and Discord messages live in `timeoutMap` and `msgMap`, and
  the state stores their IDs. Clear both when leaving a state.
- **`await` hands over control.** The state may have changed afterwards, so read it again with
  `getGame`.
- **Uncaught promise rejections stop the process**, and with it every pug. Catch errors on every
  Discord call.

## Saved data

| Path in the container | Content | Kept in |
|------|---------|---------|
| `data/channels/<channelId>.json` | The channel's game mode, loaded at start | volume `channels` |
| `data/games/<timestamp>.json` | The full pug: players' Discord IDs, votes, map, server, times. Written at the end, never read | volume `games` |
| `data/maps.json` | Map pools | image |

Discord IDs aren't linked to Steam IDs anywhere, so pugs can't yet be matched to logs.tf logs.

## Common changes

| Task | Where |
|------|-------|
| Change a map pool | `data/maps.json`. Check that the TF2 servers can download the map |
| Change a timeout | Constants at the top of `core.ts` |
| Add a command | `Commands` enum, `register.ts`, a case in `run`. Register again after deploying |
| Add a game mode | `GameMode`, `getGameModeNumPlayers`, `maps.json`, the choices in `register.ts` |
| Change how servers are chosen | `findAvailableServer` |

## Tests

`npm test` plays several pugs through the rule functions with shortened timers and
`TEST_MODE=true`, which skips Discord and TF2 servers. The image build runs it too, so a failure
blocks CI. Not covered: the Discord handlers, server queries, RCON and `register.ts`.

## When to update this document

- The states, rules or saved files change.
- `core.ts` is split up, or functions named here move.
- The bot starts to depend on the website, or the other way round.
