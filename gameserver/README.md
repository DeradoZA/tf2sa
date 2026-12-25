# TF2SA game servers

TF2 servers of any mix of types, in Docker on the same EC2 host as the website. They have
their own Compose project and deploys, so neither side's deploy restarts the other, but they
do share CPU, memory and disk ([ADR 0010](../docs/decisions/0010-gameserver-hosting.md)).

One image serves every type, and [`docker-compose.yml`](docker-compose.yml) has one service per
type in [`types/`](types/). Admins scale each type on the host, with no commit or deploy. Each
server claims its own number, port and Steam token when it starts.

| Type | For | Uploads to logs.tf/demos.tf | Voting |
|------|-----|-----------------------------|--------|
| `6v6` | ETF2L/RGL 6v6 matches | yes | no |
| `highlander` | ETF2L/RGL 9v9 matches | yes | no |
| `mge` | 1v1/2v2 arenas, with ratings | no | no |
| `pub` | Casual play | no | map votes, `rtv`, `nominate` |

## Run servers

On the EC2 host, after `ssh ubuntu@<host>`:

```sh
cd ~/tf2sa-gameserver
sudo docker compose ps -a                                              # what's running
sudo docker compose up -d --wait --no-recreate --scale mge=1 mge       # one MGE server
sudo docker compose up -d --wait --no-recreate --scale mge=2 mge       # two; the first carries on
sudo docker compose up -d --no-recreate --scale mge=0 mge              # none
sudo docker compose logs mge | grep claimed                            # names and ports
```

`--scale` is the total you want, not how many to add. To switch type, scale one to 0 and then the
other to 1. Players join with `connect <host>:<port>`.

- **Always pass `--scale` with the full number.** `up -d mge` alone means one server, and stops
  the others.
- **Always pass `--no-recreate`**, unless you want to apply a new version. Without it, servers on
  an older version or older settings restart.
- **Scaling down removes the container with the highest number**, even if it has players and a
  lower one is stopped or broken. Look at `ps -a` and who is playing first:

```sh
sudo docker compose exec mge rcon status              # container mge-1
sudo docker compose exec --index 2 mge rcon status    # container mge-2
```

- To stop one particular server, stop and remove its container, then use the new total from then
  on. Its logs, demos and ratings stay:
  `sudo docker stop tf2sa-gameserver-mge-1 && sudo docker rm tf2sa-gameserver-mge-1`.
- The container's number can differ from the number in the server's name, when several start at
  once. `logs mge | grep claimed` shows which is which.
- A stopped server stays stopped after a reboot. Running ones come back.
- `sudo docker compose restart mge` restarts every MGE server on the version it already had.

### If a server doesn't start

`up` fails, and the servers already running carry on. The reason is in the log:

```sh
sudo docker compose logs mge | grep REFUSED
```

| Reason | What to do |
|--------|------------|
| Not enough memory free | The host is full: Compose would start servers anyway, so ours check for 1000 MB free first. Stop another server, or use a bigger host |
| No free Steam token | [Add a token](#steam-tokens) |
| Ports or numbers in use | 5 servers is the limit: `max_servers` in `entrypoint.sh`, and the firewall rule |

**Then remove the refused container** and scale up again. It won't start by itself, even once
there's room, and `up` alone doesn't replace it:

```sh
sudo docker compose ps -a                            # the one that says Restarting
sudo docker rm -f tf2sa-gameserver-mge-2
```

A server that was already running and crashed goes through the same check. If it's refused, it
does keep retrying, about once a minute, and comes back when there's room.

The memory check happens only at start and doesn't cover CPU, so look at
`sudo docker stats --no-stream` before adding a server during a match. To start one with a
different limit: `sudo MIN_FREE_MB=900 docker compose up …`. It applies to the containers that
command creates, for as long as they exist.

### What each server claims

- **Number:** the lowest free one for its type. It sets the name ("TF2SA MGE #2") and the folder
  with its logs, demos and MGE ratings. Each number has its own ratings.
- **Port:** the one that number had last time, if it's free, so addresses rarely change. Otherwise
  another from 27015, 27025 … 27055. It's the game and RCON port, and the server also uses +1
  (client), +3 (Steam) and +5 (SourceTV).
- **Steam token:** the first free line in `tokens.txt`.

A claim is a file lock that the kernel drops when the server ends, so there's nothing to clean up
after a crash or reboot.

### Steam tokens

Steam allows one running server per token, so you need as many as you want to run at once. The
host keeps them in `~/tf2sa-tokens/tokens.txt`, one per line. Deploys never change that file, and
servers read it when they start.

1. Create one at <https://steamcommunity.com/dev/managegameservers>, App ID `440`. The account
   needs a phone number, at least $5 spent, and no bans.
2. Add it as a new line: `nano ~/tf2sa-tokens/tokens.txt`. `#` starts a comment.

A healthy server hasn't necessarily been accepted by Steam. To check, `rcon status` should show
`steamid : [G:…`. `[A:…` means it runs without a token's account. Resetting the Steam account's
password replaces all its tokens.

## Change what servers run

These change the image or the Compose file, so they need a commit and a [deploy](#deploy).

- **Add a type:** create `types/<name>/` with `type.env` (name, start map, slots, SourceTV,
  uploads, `PLUGINS_ON`), `type.cfg` (cvars, run on every map load) and `mapcycle.txt`, and add a
  service to `docker-compose.yml`. The smoke test picks it up.
- **Add a plugin:** put the `.smx` in `plugins/`. Types load it by listing it in `PLUGINS_ON`.

## Run locally

Needs Docker. The image is about 6.2 GB.

```sh
cd gameserver
docker build -t ghcr.io/deradoza/tf2sa-gameserver:local .
scripts/smoke-test.sh                  # boots and checks every type

# or run servers yourself, without Steam tokens
mkdir -p /tmp/tokens
printf 'VERSION=local\nTOKENS_DIR=/tmp/tokens\n' > .env
printf 'RCON_PASSWORD=localtest\nALLOW_NO_TOKEN=1\n' > shared.env
docker compose up -d --wait --no-recreate --scale mge=2 mge
```

## During a match

With `sudo docker compose exec 6v6 rcon <command>` on the host, or `rcon` in the game console:

- **League config:** 6v6 and highlander load the ETF2L config for the map on every map change:
  the KOTH one on `koth_*` maps, otherwise 5CP for 6v6 and stopwatch for highlander. For another,
  e.g. `exec etf2l_golden_cap` or `exec etf2l_9v9_5cp`, run it after the map has loaded. It lasts
  until the next map change.
- **Map:** `changelevel cp_process_f12`. Maps come from the
  [serveme.tf](https://fastdl.serveme.tf/) mirror, for the server and for players.

**Disk:** demos and server logs from match types are never deleted automatically. Check with
`sudo docker system df -v`. MGE and pub keep almost nothing.

## When TF2 is patched

Servers don't update themselves. A server that's a patch behind can't take updated players
and restarts at each map change, so do this promptly:

1. Every day at 06:00 SAST, weekends included, Dependabot checks for a new
   [upstream release](https://github.com/melkortf/tf2-servers/releases) and opens a PR. If
   you can't wait, run it from GitHub → Insights → Dependency graph → Dependabot, or update
   the tag and digest in `Dockerfile` yourself.
2. The build boots and checks every type, and fails if the image is still behind. If it passes
   and the PR only moves the base image to another 4.x version, the workflow merges it and
   publishes the new image from `main`. Anything else waits for a person.
3. [Deploy](#deploy) the new version, listed in the build run on `main`, and apply it to the
   running servers. That part is never automatic.

If `main` requires a review, the merge step fails and a person has to merge.

Upstream's own auto-update is off because it downloads about 12 GB into every container.

## Deploy

GitHub → Actions → **gameserver** → *Run workflow*. The button appears once the workflow is on
`main`; before that, use `gh workflow run gameserver.yml --ref <branch> -f version=sha-…`.

A deploy only prepares the host: it pulls the image and updates the Compose file and
passwords. **It never starts, stops or restarts a server.** It does remove containers that are
already stopped, because they'd keep old 6 GB images on the disk. Their data stays.

To apply it, scale to the number already running, without `--no-recreate`. This disconnects
everyone on that type:

```sh
sudo docker compose up -d --wait --scale mge=2 mge
```

**During the proof of concept, any branch can publish and deploy.** Afterwards, limit both to
`main`: the steps are in the TODO at the top of `.github/workflows/gameserver.yml`.

**version** is the `sha-…` tag from the build run's summary. To roll back, deploy an older tag and
apply it. Tags built before servers claimed their own ports are refused. The Compose file comes
from the branch you run it on.

It reuses the website's `EC2_HOST` and `EC2_SSH_KEY` repository secrets. Add these two to the
`gameserver` GitHub Environment ([how](#5-github-environment-and-secrets)):

| Secret | Value |
|--------|-------|
| `EC2_KNOWN_HOSTS` | Output of `ssh-keyscan <host>`, checked against the host's real key |
| `GAMESERVER_SECRETS` | Filled-in [`shared.env.example`](shared.env.example) |

The GHCR package must be public, or the host logged in to `ghcr.io` with a read-only token.

## Host setup (once)

The game servers run on the website's EC2 instance (`t3.small`, af-south-1). These steps are
done once per host, not per server.

### 1. Sign in to the AWS CLI

Use [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
and `aws login`. It signs you in through the browser and saves short-lived credentials, so no
access keys are created or stored. Sessions expire after a few hours. Then run it again.

```sh
aws login --remote --profile tf2sa --region af-south-1
```

It prints a link. Open it in any browser (PC or phone), sign in, approve, and paste the code it
shows back into the terminal. Check with `aws sts get-caller-identity --profile tf2sa`. Run
`aws logout --profile tf2sa` when you're done.

`aws login` needs a terminal you can type into. A shell that can't take input, such as
Claude Code's `!`, fails with `EOF when reading a line`. Run it in your own terminal, or ask
Claude to run it in the background and pass it the code.

### 2. Check the host

Run the read-only check, `ssh ubuntu@<host> 'bash -s' < scripts/check-host.sh`:

- **Disk:** 16 GB free on top of the website's needs. See the
  [storage budget](../docs/plans/gameserver.md#sizing-the-host). A deploy refuses to pull a new
  image with less than 8 GB free.
- **Memory:** 1 GB available beyond what the website uses. An idle server takes about 650 MB.
  Use with players hasn't been measured.
- **Docker:** Compose v2, and any engine except 29.4.2, on which servers fail with "Couldn't
  allocate any server IP port" ([moby#52506](https://github.com/moby/moby/issues/52506)).

There's no SSH key on most laptops. To get in without one, push a 60-second key with
EC2 Instance Connect, then SSH with that key. Check the host key against the
instance's console output the first time:

```sh
ssh-keygen -t ed25519 -N '' -f /tmp/ec2key
aws ec2-instance-connect send-ssh-public-key --profile tf2sa --region af-south-1 \
  --instance-id <instance-id> --instance-os-user ubuntu --ssh-public-key file:///tmp/ec2key.pub
ssh -i /tmp/ec2key ubuntu@tf2sa.co.za 'bash -s' < scripts/check-host.sh
```

### 3. Open the ports

One rule covers 5 servers. For more, widen it to `27010 + 10 × servers`, then raise `max_servers`
in `entrypoint.sh`. Nothing listens on the ports of servers that aren't running.

```sh
# list the current rules first
aws ec2 describe-security-groups --profile tf2sa --region af-south-1 --group-ids <sg-id> \
  --query 'SecurityGroups[0].IpPermissions[].[IpProtocol,FromPort,ToPort,IpRanges[].CidrIp]' --output text

aws ec2 authorize-security-group-ingress --profile tf2sa --region af-south-1 --group-id <sg-id> \
  --ip-permissions 'IpProtocol=udp,FromPort=27015,ToPort=27060,IpRanges=[{CidrIp=0.0.0.0/0,Description="TF2 game servers"}]'
```

To close them, use `revoke-security-group-ingress` with the same `--ip-permissions`.
Leave TCP closed: RCON is TCP on the game port. Open it only to an admin's own address, and
only while it's needed. If `ufw` is active on the host, allow the same ports there.

### 4. Lock down the metadata service

If the instance has an IAM role, keep it minimal and require IMDSv2. The game servers use host
networking, so a compromised plugin could reach the metadata service.

### 5. GitHub Environment and secrets

The repository owner creates the `gameserver` environment (Settings → Environments) and limits
it to `main`, plus the branch you deploy from during the proof of concept. Collaborators can't
see this page. Check it with
`gh api repos/DeradoZA/tf2sa/environments/gameserver/deployment-branch-policies --jq '.branch_policies[].name'`.

Anyone with push access can then add the secrets. GitHub never shows a secret's value again,
and `gh secret list -R DeradoZA/tf2sa --env gameserver` shows only names and dates.

- **`EC2_KNOWN_HOSTS`:** the host's key line, e.g. from `ssh-keyscan -t ed25519 tf2sa.co.za`.
  Check its fingerprint (`ssh-keygen -lf`) against the instance's console output before
  saving it:

  ```sh
  printf '%s\n' 'tf2sa.co.za,<ip> ssh-ed25519 AAAA…' | gh secret set EC2_KNOWN_HOSTS -R DeradoZA/tf2sa --env gameserver
  ```

- **`GAMESERVER_SECRETS`:** copy [`shared.env.example`](shared.env.example) to a file outside the
  repo, readable only by you, and fill it in. Make up the RCON password with
  `openssl rand -hex 16` and keep it in a password manager. Check it (this prints no values),
  upload it, then delete your copy:

  ```sh
  umask 077; cp gameserver/shared.env.example ~/gameserver-shared.env   # then edit it
  gameserver/scripts/check-secrets.sh ~/gameserver-shared.env
  gh secret set GAMESERVER_SECRETS -R DeradoZA/tf2sa --env gameserver < ~/gameserver-shared.env
  rm ~/gameserver-shared.env
  ```

  To change a value later, upload the whole file again and deploy.

Then [deploy](#deploy), [add a Steam token](#steam-tokens) and [start a server](#run-servers).

## Matches on tf2sa.co.za

The site ingests logs from uploaders in `LogsTF:Uploaders`
([ADR 0007](../docs/decisions/0007-curated-uploader-allowlist.md)). Add the account that
owns `logs_tf_apikey` there. Only 6v6 matches will appear: the site rejects logs that don't
have 10–16 players.
