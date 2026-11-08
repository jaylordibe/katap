# Updating Katap

**Upgrade the server first, then the applications.** On the server, run the
installer again:

```bash
curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/main/install.sh | sudo bash
```

It moves `/srv/katap` to the latest release, once it has verified the release's
signature ([Releasing Katap](releasing.md)), records it in `/etc/katap/release`,
and runs that release's `host/provision.sh`. When the latest release is a new
major version, it refuses and changes nothing: moving to another major version
always needs `--version vX.Y.Z`, after reading that release's notes. The same flag
pins any release; one older than the installed release also needs
`--allow-downgrade`.

Your projects, secrets, backups and data live under `/srv`, outside the tool, so a
release replaces only Katap itself:
- a change to a template affects only components created after it;
- a change to `edge/` takes effect at `katap edge up`, which the installer runs.

**The applications' pins can move on their own.** The request the deploy step
sends has kept one form since v2.0.3, and a v3 server accepts it unchanged: any
deploy step from v2.0.3 on works with any v2 server from v2.0.3, and with any v3
server, in either order. Dependabot's `github-actions` updates move each
repository's `jaylordibe/katap@<commit>` pin to new releases. The server checks a
request's form, not the step's release, and refuses anything else.

**v2.0.3 is the floor, on both sides.** In 2026 GitHub changed the form of the
job token the step hands the server for a private image's pull (`ghs_<app id>_<JWT>`,
about 520 characters). Releases before v2.0.3 recognise only the old form:
- an earlier **step** never sends the new token, so a private image the server
  does not already have fails to pull ("registry-token is not this job's GitHub
  token");
- an earlier **server** refuses the new token, and with it the deploy
  ("standard input must be one line").

Upgrade the server first, then move each pin to v2.0.3 or later.

## From v2 to v3

v3 changes how a server is laid out, and **you migrate each server by hand**, in
the order below. What changes:

- **Each project has its own network**, and `katap-edge` is the edge's alone ([Networks](reference.md#networks)). Compose files declare no edge network.
- **A deploy starts the new release beside the old one** and switches only once it passes its checks ([What a deploy does](operations.md#what-a-deploy-does)). `katap redeploy` restarts a component on its release.
- **Sites are generated from `katap.json`.** `site.caddy` is gone: extras go in `<component>.caddy`, redirects in `"redirect"` ([Site extras](projects-file.md#site-extras)).
- **Trusted proxies are kept current** by `katap apply`, and a server-rendered app calls its API by an internal name ([Trusted proxies](reference.md#trusted-proxies)).
- **Cloudflare mode is Cloudflare Tunnel.** Origin certificates and Authenticated Origin Pulls are gone ([Cloudflare mode](reference.md#cloudflare-mode)).
- **Every service drops every capability and has limits** ([Container limits](reference.md#container-limits)).
- **Containers cannot reach the cloud's metadata service** unless their component has `"cloudMetadata": true` ([Cloud metadata](reference.md#cloud-metadata)).
- **The preset types are renamed:** `nestjs-api` is `nestjs-api-starter`, `laravel-api` is `laravel-api-starter` ([Presets](presets.md)). A `service` type runs any image.
- **Releases are signed**, and SSH is hardened by default (`--no-harden-ssh` opts out; `--harden-ssh` is gone).

The deploy step needs no change. Until step 6 is done, deploys are refused, and
the sites keep serving from the v2 containers.

> [!WARNING]
> Never run `docker compose down -v` or `docker volume prune`: they delete data.
> Never remove a component's secrets so that `katap secrets` runs again: a
> regenerated secret breaks every login and every encrypted value. Rehearse on a
> copy of the server (a snapshot) first.

The examples use project `shop` with components `api` (nestjs-api) and `web`
(node-ssr). Repeat each step for every project and component.

### 0. Inventory

*Server.* Record what exists, to compare against in step 5:

```bash
sudo install -d -m 700 /root/katap-v2
sudo docker volume ls --format '{{.Name}} {{.Label "com.docker.compose.project"}} {{.Label "com.docker.compose.volume"}}' \
    | sort | sudo tee /root/katap-v2/volumes.txt
sudo docker network ls --format '{{.Name}} {{.Driver}}' | sort | sudo tee /root/katap-v2/networks.txt
sudo find /srv/secrets -type f -exec sha256sum {} + | sort -k2 | sudo tee /root/katap-v2/secrets.sha256 > /dev/null
```

Then each project's rendered volume names. *As the deploy user* (`sudo -iu
deploy`), define the `kcompose` function from
[Upgrading PostgreSQL, step 3](operations.md#3-stop-the-application), then:

```bash
for P in $(ls /srv/projects); do
    kcompose config --format json | jq -r '.volumes[]?.name' | sort > ~/volumes-"$P".before
done
```

### 1. Copy everything off the server

*Server.* Take fresh dumps and keep a copy of every file v3 changes:

```bash
katap backup --all
sudo cp -a /srv/secrets /srv/katap.json /srv/projects /srv/state /srv/edge /root/katap-v2/
```

Check that each component's newest dump can be read, as the deploy user, as in
[Off-server copies](operations.md#off-server-copies-with-rclone):
`docker exec -i shop-api-db-1 pg_restore --list < /srv/backups/shop/<dump> > /dev/null && echo readable`.

*Your computer.* Copy the lot, and the dumps, off the server; keep them encrypted
and private:

```bash
ssh admin@203.0.113.10 sudo tar -C /root -czf - katap-v2 > katap-v2.tgz
ssh admin@203.0.113.10 sudo tar -C /srv -czf - backups > katap-v2-backups.tgz
```

### 2. Prepare

- **Stop deploys,** as in [Upgrading PostgreSQL, step 1](operations.md#1-stop-deploys).
- **In Cloudflare mode,** create the tunnel in Cloudflare's dashboard now
  ([Cloudflare mode](reference.md#cloudflare-mode), step 1), and save its token in
  a file the deploy user can read, such as `/home/deploy/tunnel-token`.
- **Move each `site.caddy`'s extras** into `/srv/projects/<project>/<component>.caddy`:
  the lines inside each component's block, without the block's names, braces,
  `import katap_site` and `import katap_proxy` lines. They must follow the
  [rules](projects-file.md#site-extras). A block that only redirects becomes that
  component's `"redirect"` in step 4. So that those names keep answering from
  step 3 on, also write them now into the component's `.conf`, by hand:
  `redirect=www.example.com` (several names separated by spaces).
- **Stop scheduled work:** `sudo systemctl stop katap-cron.timer katap-backup.timer`.

### 3. Install v3

*Server.* Check that the release's signing key is in `install.sh` on `main` (the
`RELEASE_SIGNERS` line), then:

```bash
curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/main/install.sh | sudo bash -s -- --version v3.0.0
```

It pins the release-signing key in `/etc/katap/release-signers`, verifies the
release, and provisions the server. Know what provisioning now does:

- **The metadata rule is installed, not turned on.** On a server upgraded from v2 (it has `/srv/projects` but no `/srv/state/networks.json`), provisioning installs `katap-firewall.service` without enabling or starting it (not even at a reboot or a restart of Docker), so containers keep the cloud's metadata service until the end of step 6.
- **SSH password login goes off** when your account or root has an authorised key. Pass `--no-harden-ssh` to keep `sshd` as it is.
- **The timers start again:** stop them again with `sudo systemctl stop katap-cron.timer katap-backup.timer`.
- **The edge restarts with v3's configuration** (acme mode). Sites keep serving: the v2 containers still sit on `katap-edge` under their aliases. In Cloudflare mode, this last step fails for want of the tunnel's token, and the running edge is left as it was: step 6 starts it.

### 4. Migrate the files

*Server.* As root for `katap.json`, and as the deploy user for the rest
(`sudo -u deploy nano <file>`).

1. **`/srv/katap.json`:** change each `"type": "nestjs-api"` to
   `"nestjs-api-starter"`, and `"laravel-api"` to `"laravel-api-starter"`. Add
   `"cloudMetadata": true` to each component that uses the cloud's own
   credentials, and `"redirect"` for the redirect blocks of step 2.
2. **Each `.conf`** in `/srv/projects/<project>/`, together with step 1 (apply
   refuses a type that changes on one side only):
   `type=nestjs-api-starter` or `type=laravel-api-starter`, as in `katap.json`.
   The traits each type now states (`server_caller=true` on a node-ssr,
   `frontend=true` on a spa or node-ssr, `redis=` on an API) are written by
   `katap apply` in step 6.
3. **Each compose file**, `/srv/projects/<project>/<component>.yml`. Compare it with
   its new template:
   ```bash
   diff <(sed -e 's/__C__/api/g' -e 's/__CU__/API/g' /srv/katap/templates/nestjs-api-starter.yml) /srv/projects/shop/api.yml
   ```
   - remove the served service's `networks:` stanza (`default: {}`, and `edge:` with its `aliases:`), and the top-level `networks:` block that declares `edge` as `katap-edge`, `external: true`;
   - in every service, replace `cap_drop: [NET_RAW]` with `cap_drop: [ALL]`, and add the template's `cap_add:` where it has one;
   - give every service `cpus:` and `pids_limit:`, and `mem_limit:` with `memswap_limit:` where it has none (one-shots, PostgreSQL and Redis included), as the template does;
   - change the Redis `command:` to `['sh', '-c', 'exec docker-entrypoint.sh redis-server --requirepass "$$REDIS_PASSWORD" --appendonly yes']`.

   Keep your own changes, and keep every volume's name as it is.
4. **Each preset component with a database:** append its database's names, which
   v2 made as `app`:
   ```bash
   printf 'APP_DB_NAME=app\nAPP_DB_USER=app\n' | sudo -u deploy tee -a /srv/secrets/shop/api.db.env > /dev/null
   ```
5. **Remove each `site.caddy`:** `sudo -u deploy rm /srv/projects/shop/site.caddy`.
   This cannot empty a running v2 edge: `katap apply` and `katap edge reload`
   never reload an edge that still runs an older Caddyfile. They render the sites,
   and say the edge takes them at `katap edge up` or `katap edge cloudflare`.

### 5. Gate

*Server.* Continue only if both hold; otherwise stop, and put back the copies of
step 1.

- **The volumes are the same.** As the deploy user, with `kcompose` defined again:
  ```bash
  for P in $(ls /srv/projects); do
      kcompose config --format json | jq -r '.volumes[]?.name' | sort | diff ~/volumes-"$P".before - && echo "$P: same volumes"
  done
  ```
  Every project prints `same volumes`. A different name would start an empty
  database beside your data.
- **The secrets are the same,** but for the two lines of step 4:
  ```bash
  sudo diff -r /root/katap-v2/secrets /srv/secrets
  ```
  It shows only `> APP_DB_NAME=app` and `> APP_DB_USER=app`, once for each
  `<component>.db.env`.

### 6. Switch over

*Server.*

Do it at a quiet time, and run 1 to 3 back to back: from `katap apply` on, each
API's `TRUST_PROXY` (or `TRUSTED_PROXIES`) already names the new addresses, which
its running v2 release does not come from.

1. `katap apply`: it allocates each project's network, renders every site,
   recomputes the trusted proxies, and prints the `katap redeploy` commands (and in
   Cloudflare mode the hostnames to add). Then `katap check` passes for every
   project.
2. **The edge:** in acme mode, `katap edge up`. In Cloudflare mode, switching to
   the tunnel is an **outage** from `katap edge cloudflare` until each name's
   Public Hostname replaces its A record. Have the list of names from step 1 and
   the tunnel's page in the dashboard open first, then run
   `katap edge cloudflare /home/deploy/tunnel-token`, delete the file, and add
   every hostname at once ([Cloudflare mode](reference.md#cloudflare-mode), steps
   2 and 3).
3. **Each API first:** `katap redeploy shop api`. This first redeploy also
   recreates its PostgreSQL and Redis with their new, hardened definitions: a
   restart of up to about a minute, during which the API's connections to them
   drop. Then its new copy takes over on the project's network.
4. **Each server-rendered app:** set the runtime setting that holds its API's
   address to `http://<project>-<component>:<port>` (`http://shop-api:3000`) with
   `katap env shop web`, then `katap redeploy shop web`.
5. **Every other component:** `katap redeploy <project> <component>`.
6. **The metadata rule,** last, once every API that uses the cloud's credentials
   has been redeployed with `"cloudMetadata": true`:
   `sudo systemctl enable --now katap-firewall`.

Check: every site answers, and `katap-edge` holds only the edge's containers:

```bash
sudo docker network inspect katap-edge --format '{{range .Containers}}{{.Name}} {{end}}'
```

### 7. Finish

Remove nothing old until the new releases serve. Then:

- start the timers: `sudo systemctl start katap-cron.timer katap-backup.timer`;
- enable the deploy workflows again;
- `katap backup --all`, and check the dumps;
- in former Cloudflare mode: turn off Authenticated Origin Pulls and revoke the origin certificate in Cloudflare's dashboard, then `sudo rm -r /srv/edge/certs`;
- once you are confident, `sudo rm -r /root/katap-v2`.

### Going back to v2

Only before step 7. Once deploys resume, the copies of step 1 hold an older
`images.env` and history than the database's schema, and restoring them would
put those back.

v2's releases are not signed, so v3's installer refuses them: use v2's own.

1. Put back the copies of step 1:
   ```bash
   sudo apt-get install -y rsync
   for d in secrets projects state edge; do sudo rsync -a --delete /root/katap-v2/"$d"/ /srv/"$d"/; done
   sudo cp -a /root/katap-v2/katap.json /srv/katap.json
   ```
2. Install v2:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/v2.0.4/install.sh | sudo bash -s -- --version v2.0.4
   ```
3. Remove what v2 does not know: `sudo docker rm -f katap-edge-cloudflared-1` (if
   it exists), then `katap edge up`. Turn the metadata rule off:
   `sudo systemctl disable katap-firewall.service`, then delete its rules, which
   `sudo iptables -S DOCKER-USER` lists, with `sudo iptables -D DOCKER-USER <rule>`.
4. Deploy each component's serving release again, as v2 does it:
   `katap deploy shop api "$(sed -n 's/^IMAGE_API=//p' /srv/state/shop/images.env)"`,
   adding `migrate="$(sed -n 's/^IMAGE_API_MIGRATE=//p' /srv/state/shop/images.env)"`
   for a nestjs-api.
5. In former Cloudflare mode, point the names back at the server as proxied A
   records. Once nothing is attached, remove v3's networks:
   `sudo docker network rm katap-p-shop katap-cloud`.

## From v1 to v2

v2 changes how applications deploy. **A v1 deploy key keeps working on a v2
server until you replace it**, and v2 checks no attestations, so do every step:

1. **Server:** `curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/v2.0.4/install.sh | sudo bash -s -- --version v2.0.4`. It installs the `katap` command, no longer uses a GitHub token, and restarts the edge with v2's configuration. v2's releases are not signed, so v3's installer on `main` refuses them.
2. **Old credentials and tools on the server:**
   - delete `KATAP_GH_TOKEN` from `/etc/katap/katap.env`, and revoke that token on GitHub;
   - if you once ran `sudo -u deploy docker login ghcr.io`, run `sudo -u deploy docker logout ghcr.io` and revoke that token too. Deploys pull with each job's own token;
   - v1 installed the GitHub CLI to check attestations. Unless you use it yourself: `sudo apt-get remove -y gh && sudo rm /etc/apt/sources.list.d/github-cli.list /etc/apt/keyrings/githubcli-archive-keyring.gpg`.
3. **`/srv/katap.json`:** delete any `"provenance"`, and list every component this server deploys, including any made with `katap add` (v1.0.0 servers): once the file lists a project, a component it does not list no longer deploys. Then `katap apply`. It also removes v1's `source_repo` and `provenance` from each component's `.conf`.
4. **Each component's compose file** (`/srv/projects/<project>/<component>.yml`, copied once from v1's template): add `cap_drop: [NET_RAW]` to every service, as v2's templates have. A deploy warns about each service still without it.
5. **laravel-api components:** trust only the edge. Rebuild the application from laravel-api at or after commit `0077bff`, then set `TRUSTED_PROXIES` to the edge's address (`CADDY_IP` in `/srv/edge/edge.env`) with `katap env <project> <component>` before deploying that build. Those builds refuse v1's `0.0.0.0/0`; an older build needs `0.0.0.0/0`, because its Laravel reads the same variable in another format.
6. **Each component:** `katap deploy-key <project> <component> --replace`, and add the secrets and variables it prints to the repository, as repository secrets and variables.
7. **Each repository:**
   - delete `.github/workflows/deploy.yml`, and the old GitHub environments with their `KATAP_*` secrets;
   - keep `publish-image.yml` and its `PUBLISH_ENABLED` variable, and add Katap's deploy jobs to it, as [The workflow](deploying.md#2-the-workflow) says;
   - give its `publish` job the pushed digest as an output, if it has none. In a repository made from v1's `examples/publish-image.yml` or from laravel-api: `outputs:` then `image: ${{ steps.name.outputs.image }}@${{ steps.build.outputs.digest }}`. In one made from nestjs-api: copy the `outputs:` lines of the starter's current `publish-image.yml`.
8. **Check no v1 key is left.** List every deploy key with its fingerprint:
   ```bash
   sudo ssh-keygen -lf /home/deploy/.ssh/authorized_keys
   sudo grep -n ssh-dispatch /home/deploy/.ssh/authorized_keys | grep -E 'ssh-dispatch [a-z]+ [a-z0-9-]+ [a-z0-9]*,'
   ```
   There should be exactly one key per component and environment, each one `katap deploy-key` made in step 6. The second command prints any key bound to several components (`ssh-dispatch production shop api,web`), which only v1 made. Delete every line that is not one of step 6's keys.

Then move on to v3, as above.

A v1 project that was never deployed can be removed and created again instead:
delete it from `/srv/katap.json`, run `katap remove <project> --confirm <project>`,
then add it back and run `katap apply`.

### Going back to v1

Only if v2 does not work for you:

1. Move each application's workflow back to its v1 `deploy.yml` and `publish-image.yml` (removing the Katap deploy jobs), or set `"provenance": "none"` for those components in `/srv/katap.json`: v1 refuses images without an attestation.
2. Put a `KATAP_GH_TOKEN` back in `/etc/katap/katap.env`, as v1's README says.
3. `curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/v1.1.1/install.sh | sudo bash -s -- --version v1.1.1`, then `sudo -u deploy /srv/katap/bin/katap apply`.

v1's `katap apply` printed a `connect.sh` command from `main`; that script is no
longer on `main`. On a v1 server use the one from your release instead:
`https://raw.githubusercontent.com/jaylordibe/katap/v1.1.1/connect.sh`.

## What the installer refuses

Each refusal changes nothing:

| Refusal | Why | What to do |
|---|---|---|
| `has local changes` | Files under `/srv/katap` were edited or added. An upgrade would lose them, and the installer runs as root | `git -C /srv/katap status`; move your changes out of the tool (projects belong in `/srv/katap.json` and `/srv/projects`), then `git -C /srv/katap checkout -- .` and remove the added files |
| `pins no release-signing key yet` | The installer on `main` holds no signing key, so it can verify no release | Wait for a release whose key is published ([Releasing Katap](releasing.md)) |
| `is a lightweight tag` / `is not signed by a key in /etc/katap/release-signers` | The release is unsigned, or signed by a key this server does not trust: every release before v3, or one made by someone else | Install a signed release. A v1 or v2 release: use that release's own `install.sh` |
| `the tag published as … says it is …` / `does not name …` | The tag is not the one asked for, or not of that commit | Treat it as tampering; install nothing from it |
| `is older than …, which this server runs` | `--version` names an older release | Add `--allow-downgrade` if you mean it |
| `no published release` | GitHub has no Release for Katap yet | Use `--version` with a release tag |
| `GitHub refused the request (rate limit)` | Too many anonymous GitHub API calls from this address | Wait, or pass `--version vX.Y.Z` |
| `older than this installer supports` | v1.0.0 predates the installer | Install it by hand, as its own README says |

## Deploys check the release too

A deploy refuses to run when `/srv/katap` has local modifications, or is not at the
commit `/etc/katap/release` names. Running the installer again puts it right.
