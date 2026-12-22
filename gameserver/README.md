# TF2SA game servers

TF2 servers of any mix of types, in Docker on the same EC2 host as the website. They have
their own Compose project and deploys, so neither side's deploy restarts the other, but they
do share CPU, memory and disk ([ADR 0010](../docs/decisions/0010-gameserver-hosting.md)).

One image serves every type. [`servers.yml`](servers.yml) lists the servers we run, and
each picks a type from [`types/`](types/):

| Type | For | Uploads to logs.tf/demos.tf | Voting |
|------|-----|-----------------------------|--------|
| `6v6` | ETF2L/RGL 6v6 matches | yes | no |
| `highlander` | ETF2L/RGL 9v9 matches | yes | no |
| `mge` | 1v1/2v2 arenas, with ratings | no | no |
| `pub` | Casual play | no | map votes, `rtv`, `nominate` |

## Common changes

- **Add a server:** see [Add another server](#add-another-server).
- **Remove a server:** delete its line and run any deploy. Its volumes stay on the host
  until you remove them with `docker volume rm`.
- **Add a type:** create `types/<name>/` with `type.env` (start map, slots, SourceTV,
  uploads, `PLUGINS_ON`), `type.cfg` (cvars, run on every map load) and `mapcycle.txt`.
  The smoke test picks it up. This changes the image, so it needs a merge first.
- **Add a plugin:** put the `.smx` in `plugins/`. Types load it by listing it in
  `PLUGINS_ON`.

`port` in `servers.yml` is the game and RCON port. The server also uses +1 (client),
+3 (Steam) and +5 (SourceTV).

## Run locally

Needs Docker, and Python with PyYAML. The image is about 6.2 GB.

```sh
cd gameserver
docker build -t ghcr.io/deradoza/tf2sa-gameserver:local .
scripts/smoke-test.sh                               # boots and checks one of every type
scripts/render.py --dev                             # or run what's in servers.yml:
docker compose -f rendered/docker-compose.yml up -d
```

Connect with `connect <host>:<port>`. The local RCON password is `localtest`.

## Start, stop and restart

Servers go by their name in `servers.yml`, whatever their type. The examples use `mge-1`,
`mge-2`, `sixes-1`, `hl-1` and `pub-1`; only servers that have been deployed can be used.

**On the EC2 host**, after `ssh ubuntu@<host>`:

```sh
cd ~/tf2sa-gameserver
sudo docker compose ps -a                  # what's running and what's stopped
sudo docker compose stop hl-1              # stop Highlander
sudo docker compose start hl-1             # start it again
sudo docker compose restart pub-1          # restart the pub
sudo docker compose restart mge-1 mge-2    # restart every MGE server
sudo docker logs --tail 50 tf2sa-mge-1     # recent output
```

**Locally**, in `gameserver/`, the same commands need the file named and no `sudo`:

```sh
docker compose -f rendered/docker-compose.yml restart mge-1
```

- Always name the server. Without a name, the command applies to all of them.
- A stopped server stays stopped after a reboot, until you start it or a deploy includes it.
- `restart` doesn't pick up changed settings or passwords. Those need a deploy.
- Stopping or restarting disconnects everyone, so check for players first:

```sh
sudo docker exec tf2sa-mge-1 bash -c './rcon -H 127.0.0.1 -p "$PORT" -P "$RCON_PASSWORD" status' | grep players
```

## Add another server

Say `mge-1` is full and you want a second MGE server. It works the same for every type. Pick
a free port: 27015, 27025 and so on up to 27105. Add a line to `servers.yml`:

```yaml
  - { name: mge-2, type: mge, port: 27055, hostname: "TF2SA MGE #2" }
```

**Locally**, render and start it. `mge-1` keeps running:

```sh
scripts/render.py --dev
docker compose -f rendered/docker-compose.yml up -d --wait mge-2
```

**On EC2:**

1. Add `mge-2` to your copy of the `GAMESERVER_SECRETS` file, with its own Steam token, and
   save the whole file as the secret again. It uses the RCON, join and SourceTV passwords under
   `defaults`, unless its entry sets its own. GitHub never shows a saved
   secret, so keep that copy in a password manager.
2. Merge the `servers.yml` line to `main`. Every server listed needs its secrets, or deploys fail.
3. [Deploy](#deploy) with **servers** set to `mge-2`, and **version** set to the tag that's
   already running (`sudo docker compose images` shows it). You don't need to wait for a new
   build, and the other servers aren't touched.
4. Players join with `connect <host>:27055`.

### Keep a spare ready

Those steps are too slow when a server fills up mid-evening. Instead, do steps 1 and 2 ahead of
time, then deploy naming only the servers you want running, e.g. `mge-1`. `mge-2` is then set up
on the host but uses no memory or CPU. When you need it:

```sh
cd ~/tf2sa-gameserver
sudo docker compose up -d --wait mge-2     # about 15 seconds once its maps are downloaded
sudo docker compose stop mge-2             # when it's quiet again
```

Always name the server here too. A plain `up -d`, or a deploy with `all`, starts the spares.

### How far it scales

Up to ten servers fit the port range. Memory and CPU will run out first: each server uses about
0.65 GB idle and is capped at 1.2 GB. Starting one is a manual step, nothing scales on its own, and
players have to be told the new address. See the
[storage and memory budget](../docs/plans/gameserver.md#sizing-the-host) before adding more.

## During a match

Over RCON:

- **League config:** pick it for each match, e.g. `exec etf2l_6v6_5cp`,
  `exec etf2l_9v9_stopwatch`. We don't load one by default, because that would override
  your choice on every map change.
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
2. Check that the build passed. The smoke test boots every type, and fails if the image is
   still behind.
3. Merge, then deploy.

Upstream's own auto-update is off because it downloads about 12 GB into every container.

## Deploy

GitHub → Actions → **gameserver** → *Run workflow*. The button appears once the workflow is on
`main`; before that, use `gh workflow run gameserver.yml --ref <branch> -f version=sha-… -f servers=sixes-1`.

**During the proof of concept, any branch can publish and deploy.** Afterwards, limit both to
`main`: the steps are in the TODO at the top of `.github/workflows/gameserver.yml`.

- **version:** the `sha-…` tag from the build run's summary.
- **servers:** names from `servers.yml`, or `all`. Only these restart, so name the ones
  you mean when a match is on. The workflow doesn't check for players.

To roll back, deploy an older tag. The server list comes from the branch you run it on.

It reuses the website's `EC2_HOST` and `EC2_SSH_KEY` repository secrets. Add these two to the
`gameserver` GitHub Environment ([how](#5-github-environment-and-secrets)):

| Secret | Value |
|--------|-------|
| `EC2_KNOWN_HOSTS` | Output of `ssh-keyscan <host>`, checked against the host's real key |
| `GAMESERVER_SECRETS` | Filled-in [`secrets.example.yml`](secrets.example.yml) |

The GHCR package must be public, or the host logged in to `ghcr.io` with a read-only token.

## Host setup (once)

The game servers run on the website's EC2 instance (`t3.small`, af-south-1). These steps are
done once per host. Each new server only needs its ports and its secrets entry.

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

### 3. Open the server's ports

Each server uses UDP `port` to `port + 5`: game (+0), client (+1), Steam (+3) and SourceTV
(+5). Open them to everyone in the instance's security group, one rule per server, with the
server's name in the description:

```sh
# list the current rules first
aws ec2 describe-security-groups --profile tf2sa --region af-south-1 --group-ids <sg-id> \
  --query 'SecurityGroups[0].IpPermissions[].[IpProtocol,FromPort,ToPort,IpRanges[].CidrIp]' --output text

# sixes-1 on 27015
aws ec2 authorize-security-group-ingress --profile tf2sa --region af-south-1 --group-id <sg-id> \
  --ip-permissions 'IpProtocol=udp,FromPort=27015,ToPort=27020,IpRanges=[{CidrIp=0.0.0.0/0,Description="TF2 sixes-1"}]'
```

To close a server's ports, use `revoke-security-group-ingress` with the same `--ip-permissions`.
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

- **`GAMESERVER_SECRETS`:** copy [`secrets.example.yml`](secrets.example.yml) to a file outside
  the repo, readable only by you, and fill it in:

  | Key | Where to get it |
  |-----|-----------------|
  | `servers.<name>.token` | <https://steamcommunity.com/dev/managegameservers>, App ID `440`, memo = server name. One per server. The account needs a phone number, at least $5 spent, and no bans |
  | `defaults.rcon_password` | Make one up: `openssl rand -hex 16`. Keep it in a password manager |
  | `logs_tf_apikey` | <https://logs.tf/uploader>, signed in with Steam |
  | `demos_tf_apikey` | <https://demos.tf/upload>, signed in with Steam |
  | `defaults.password`, `defaults.stv_password` | Optional join and SourceTV passwords |

  Check it renders without printing anything secret, upload it, then delete your copy:

  ```sh
  umask 077; cp gameserver/secrets.example.yml ~/gameserver-secrets.yml   # then edit it
  python3 gameserver/scripts/render.py --secrets ~/gameserver-secrets.yml --out /tmp/render-check \
    && rm -rf /tmp/render-check
  gh secret set GAMESERVER_SECRETS -R DeradoZA/tf2sa --env gameserver < ~/gameserver-secrets.yml
  rm ~/gameserver-secrets.yml
  ```

  To change a value later, edit a copy and upload the whole file again.

Then [deploy](#deploy).

## Matches on tf2sa.co.za

The site ingests logs from uploaders in `LogsTF:Uploaders`
([ADR 0007](../docs/decisions/0007-curated-uploader-allowlist.md)). Add the account that
owns `logs_tf_apikey` there. Only 6v6 matches will appear: the site rejects logs that don't
have 10–16 players.
