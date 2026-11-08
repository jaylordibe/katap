# Reference

## Commands

`katap help` prints them all; the list lives at the top of
[`bin/katap`](../bin/katap). The `katap` command the installer puts in
`/usr/local/bin` runs them as the deploy user, who owns every project.

## Layout

```text
install.sh                     the one-line installer (served from main; installs a signed release)
release-signers                the SSH keys that sign releases (docs/releasing.md)
bin/katap                      the CLI (bash 5; runs on the server)
action.yml, action/            the deploy action applications use
edge/                          the shared Caddy: compose files, Caddyfile, modes/, edge.env (defaults)
templates/<type>.*             compose file, deploy settings, secret spec and site extras per type
host/                          provision.sh prepares a server; firewall.sh and systemd/ hold its firewall rule and timers
lib/                           smoke check, PostgreSQL entrypoint, app role and database
examples/                      github-workflow.yml: build, push and deploy, for application repositories
tests/                         static, unit and end-to-end tests
```

On the server:

| Path | Holds |
|---|---|
| `/srv/katap` | The tool, root's, at a release's commit |
| `/srv/katap.json` | Which projects the server runs ([The projects file](projects-file.md)) |
| `/srv/projects/<project>/` | Each component's compose file (`.yml`), deploy settings (`.conf`) and site extras (`.caddy`) |
| `/srv/secrets/<project>/` | Generated secrets (0700) |
| `/srv/state/<project>/` | What is serving, the history, and each `service`'s generated compose file (`generated/`) |
| `/srv/state/networks.json` | Each project's network and fixed addresses ([Networks](#networks)) |
| `/srv/state/edge/sites/` | The site blocks Katap generates, one file per project |
| `/srv/backups/<project>/` | Database dumps |
| `/srv/edge/` | This server's `edge.env`, and in Cloudflare mode the tunnel's token (`cloudflared/tunnel.env`, 0600) |
| `/etc/katap/katap.env` | Host settings: the backup remote, retention and time limits (each one is described in the file) |
| `/etc/katap/release` | The installed release (`tag=`, `commit=`) |
| `/etc/katap/release-signers` | The release-signing keys this server trusts ([Releasing Katap](releasing.md)) |

## The project contract

`katap check` enforces it, and every deploy, rollback and redeploy refuses a
project that breaks it:

- **No `ports:` anywhere.** Docker-published ports bypass the firewall, so this is what keeps databases off the internet.
- **Every image pinned by digest.** Application images come from the deploy, as `${IMAGE_<COMPONENT>}`.
- **Every long-running service has a healthcheck**, which the rollout and the automatic rollback rely on.
- **One-shot services** sit in the `predeploy`, `cron` or `tools` profile and never restart.
- **Only the project's own networks and volumes.** No external or named network or volume, so never the edge's or another project's. Katap attaches the project network itself ([Networks](#networks)).
- **No names or addresses of its own:** no fixed address (`ipv4_address`, `ipv6_address`, `mac_address`), network alias, `container_name`, `links`, `volumes_from` or fixed `hostname:`.
- **No bind mount under `/srv`**, which holds every project's secrets, state and backups, except Katap's own `lib/`; none of a host system path or the Docker socket; no host devices.
- **Never privileged**, host networking, or the host's PID, IPC or user namespace; no unconfined security profile.
- **Capabilities dropped and limits set:** see [Container limits](#container-limits).
- **The site extras follow their rules** ([Site extras](projects-file.md#site-extras)), and no `site.caddy` is left.
- **Every service a `.conf` names exists**, and the `.conf` agrees with `/srv/katap.json` for every component it declares.

Project names starting `katap-` are refused: they are Katap's own.

## Container limits

Every service of every project:

- **drops every Linux capability** (`cap_drop: [ALL]`) and adds back only what its image needs, from `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID` and `NET_BIND_SERVICE`;
- sets `no-new-privileges:true` in `security_opt`;
- sets `mem_limit`, `cpus` and `pids_limit`.

`katap check` refuses a service without any of them. The templates set these
defaults; a project raises them in its own compose file
(`/srv/projects/<project>/<component>.yml`):

| Service | Memory | CPUs | Processes | Capabilities added |
|---|---|---|---|---|
| `spa` | 128m | 0.5 | 128 | `CHOWN`, `SETUID`, `SETGID` (nginx starts as root) |
| `node-ssr` | 512m | 1 | 256 | none |
| nestjs-api-starter's API and migrate | 512m | 1 | 256 | none |
| laravel-api-starter's API | 1g | 1 | 512 | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID` (nginx and php-fpm start as root) |
| laravel-api-starter's other services | 512m | 1 | 512 | the same |
| A `service`, and its migrate | 512m | 1 | 256 | none |
| PostgreSQL | 512m | 1 | 256 | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID` |
| Redis | 256m | 0.5 (a `service`'s: 1) | 128 (a `service`'s: 256) | `CHOWN`, `SETUID`, `SETGID` |

`memswap_limit` equals `mem_limit` in every template, so nothing swaps beyond its
limit. PostgreSQL starts as root to set up its data directory, then runs as
`postgres`. Redis starts through its image's entrypoint, which takes ownership of
its data, then runs as `redis`.

A deploy starts the new release beside the one serving, so the host needs the
served service's `mem_limit` free at that moment. The deploy checks
`MemAvailable` first, and refuses with the current release untouched when it is
short ([What a deploy does](operations.md#what-a-deploy-does)).

The edge is limited too. Caddy drops every capability but `NET_BIND_SERVICE` and
runs with a read-only root filesystem, 512m, 1 CPU and 256 processes. Cloudflare's
connector drops them all and runs read-only, with 256m, 0.5 CPU and 128 processes.

## Networks

| Network | Who is on it |
|---|---|
| `katap-edge` | The edge alone: Caddy at `CADDY_IP`, and in Cloudflare mode the tunnel's connector at `CLOUDFLARED_IP`. No project joins it |
| `katap-p-<project>` | One per project: Caddy, and each component's served container once it has passed its checks |
| `<project>_default` | Compose's own network for the project: every service, databases and Redis included |
| `katap-cloud` | Components with `"cloudMetadata": true` ([Cloud metadata](#cloud-metadata)) |

**A project's network** gets a /24 from `EDGE_POOL` (`10.254.0.0/16` by default,
which holds 255 projects), skipping any range that overlaps `EDGE_SUBNET` or
another network on the host. `katap apply` allocates it and records it in
`/srv/state/networks.json`; it never moves. In each /24:

| Addresses | Use |
|---|---|
| `.1` | The gateway |
| `.2` | Caddy |
| `.10` to `.127` | Fixed addresses: two for each server-side caller, one per release ([Trusted proxies](#trusted-proxies)) |
| `.128/25` | Addresses Docker hands out itself |

A served container joins it under the alias `<project>-<component>`: the name
Caddy proxies to, and the name the project's own server-side callers use. Nothing
of one project can resolve or reach another's: the networks are separate.
Databases and Redis stay on `<project>_default`, which Caddy never joins.

Never delete `networks.json`: running containers hold the addresses it records.
When the pool is full, apply refuses: give `EDGE_POOL` a larger range in
`/srv/edge/edge.env`.

## Publishing an image

Every application repository needs its own `Dockerfile`, and a workflow that
builds and pushes the image: see [Deploying](deploying.md). What the starter
APIs' images must do is in [Presets](presets.md).

Katap's checks only request one path. They don't prove that client-side routes
such as `/orders/42` fall back to `index.html`, so test that yourself.

### Publishing a SPA image

`spa` serves the built files on port 80, answers unknown paths with `index.html`,
and contains `wget`. Both `nginx:alpine` with a fallback rule and `caddy:alpine`
with a `try_files … /index.html` rule work. `/` must answer 200 itself, not
redirect, because the smoke check follows no redirects. Docker's guides for
[Angular](https://docs.docker.com/guides/angular/containerize/),
[React](https://docs.docker.com/guides/reactjs/containerize/) and
[Vue](https://docs.docker.com/guides/vuejs/containerize/) build with Node and
serve with nginx.

### Publishing a server-rendered image

`node-ssr` listens on `0.0.0.0:3000`, answers `/` with 200 without a redirect, and
contains `wget` (alpine-based Node images do). Katap's generated settings set
`PORT=3000` and `HOSTNAME=0.0.0.0`. Other runtime variables go in
`/srv/secrets/<project>/<component>.env`; see [Application settings](projects-file.md#application-settings).
Next.js's [`with-docker` example](https://github.com/vercel/next.js/tree/canary/examples/with-docker)
(`output: "standalone"`) and Docker's [Next.js guide](https://docs.docker.com/guides/nextjs/containerize/)
are good starting points. Calling the project's API from the server: see
[Trusted proxies](#trusted-proxies).

### Build-time and runtime settings

- **A static SPA** has no server process to read settings, so values such as the API's address are fixed when the image is built. Pass them as build arguments in the workflow that builds the image. A change means a new build.
- **An API** reads runtime settings from its `.env` file on the server. A change takes effect when the component restarts: see [Application settings](projects-file.md#application-settings).
- **A server-rendered app** has both. What reaches the browser is fixed at build time (Next.js inlines every `NEXT_PUBLIC_*` value into the bundle): pass it as a build argument, written in the workflow or as a repository variable. What only the server reads (the API's internal address, a session secret) is a runtime setting on the server, in `katap env`. A browser value is public by nature; a secret never goes in a build argument.

A generic example. The variable names are placeholders: use the names your
application's build actually reads.

```yaml
# the workflow's "Build and push" step
        with:
          context: .
          build-args: |
            PUBLIC_API_URL=https://api.example.com
```

```dockerfile
# Dockerfile (excerpt)
FROM <your build image> AS build
ARG PUBLIC_API_URL
ENV PUBLIC_API_URL=$PUBLIC_API_URL
RUN <your build command>        # reads PUBLIC_API_URL while building

FROM <your static file server image>
COPY --from=build <your build output> <the server's web root>
```

A build argument ends up in the image, so never pass a secret this way.

## DNS records

*Where: your DNS provider.* In [Cloudflare mode](#cloudflare-mode) the tunnel
makes each name's record instead.

- **One A record per name**, pointing at the server's IPv4 address. `katap apply` prints the list: every name in a component's `domains` and `redirect` in `katap.json`.
- **No AAAA records.** The edge listens on IPv4 only, so IPv6 visitors would fail.
- **`www`:** either its own A record, or a CNAME such as `www.example.com → example.com`. A CNAME only points DNS somewhere; it's not an HTTP redirect. Then either:
  - list both names in the component's `domains`; both answer the same pages;
  - or pick one as canonical: list it in `domains`, and the other in `redirect`, which answers with a 308 to the first domain ([The file](projects-file.md#the-file)). Point the deploy's `url` at the canonical name: the smoke check follows no redirects.

**Check:** `dig +short A example.com` prints `203.0.113.10` for a DNS-only record.
A Cloudflare-proxied record prints Cloudflare's addresses instead.

## TLS modes

`TLS_MODE` in `/srv/edge/edge.env`:

| Mode | Use | Needs |
|---|---|---|
| `acme` (default) | Let's Encrypt (or ZeroSSL), issued and renewed automatically | DNS pointing at the server; ports 80 and 443 reaching it from the internet |
| `cloudflare` | Behind Cloudflare Tunnel, with no inbound port at all | A tunnel made in Cloudflare's dashboard; see [Cloudflare mode](#cloudflare-mode) |
| `internal` | Local testing only | — |

Switch between `acme` and `cloudflare` with `katap edge acme` and
`katap edge cloudflare`, never by editing the file: each also renders the sites
and recomputes the settings that depend on the mode.

**With Cloudflare, choose one of these setups:**

| Cloudflare record | `TLS_MODE` | Status |
|---|---|---|
| DNS only (grey cloud) | `acme` | The default. Visitors reach Caddy directly |
| A tunnel's Public Hostname | `cloudflare` | Supported; see [Cloudflare mode](#cloudflare-mode) |
| A proxied (orange cloud) A record | any | **Not supported.** Applications would see Cloudflare's addresses as every client's, and the server would still accept connections that bypass Cloudflare |

**Checking HTTPS at the server, bypassing DNS and any proxy** (`acme` mode), from
your computer:

```bash
curl -sSI --resolve example.com:443:203.0.113.10 https://example.com/
```

A `200` status with no certificate error means the server's own certificate is valid.

## Cloudflare mode

In this mode Cloudflare's connector, `cloudflared`, runs beside Caddy on the
edge's private network. It dials out to Cloudflare and passes each request to
Caddy over plain HTTP; Cloudflare holds the certificates. So:

- the server publishes no port, and takes no inbound web connection at all; Caddy turns away every request that does not come from the tunnel's connector (`CLOUDFLARED_IP`), so nothing else on the host, a project's own container included, reaches a site with Cloudflare's headers;
- Caddy trusts one peer, the connector at `CLOUDFLARED_IP`, and takes the client's address from `CF-Connecting-IP` only from it;
- every request reaches an application with one `X-Forwarded-For`, that address ([Trusted proxies](#trusted-proxies)); the `CF-Connecting-IP` it receives is the same client address, as Caddy decided it.

**Why a tunnel.** There is no public inbound port to protect, no list of
Cloudflare's IP ranges to keep current, no API token per zone, and no client
certificate whose expiry takes the sites down. Authenticated Origin Pulls per zone,
with a CA of your own, is the documented alternative; Katap does not implement it.

1. *Cloudflare dashboard:* **Zero Trust → Networks → Tunnels → Create a tunnel →
   Cloudflared.** Name it, then copy the token from the install command it shows:
   the long string starting `eyJ`. Install nothing; Katap runs the connector.
2. *Server SSH session:*
   ```bash
   katap edge cloudflare
   ```
   Paste the token when it asks. Or put it in a file the deploy user can read and
   pass that: `katap edge cloudflare /path/to/token`, then delete the file. It:
   - checks that it is a tunnel token, and stores it in `/srv/edge/cloudflared/tunnel.env` (0600);
   - restarts the edge in Cloudflare mode, every site addressed `http://` and no port published, or puts the previous mode back if that fails;
   - then sets each component's Cloudflare setting to `true` (`TRUST_CLOUDFLARE_HEADERS`, or a `service`'s `cloudflareEnv`), and prints the names to add and the `katap redeploy` commands that apply the setting.
3. *Cloudflare dashboard:* in the tunnel, add a **Public Hostname** for each name
   it printed: **Service** `HTTP`, **URL** `10.254.0.2:80` (`CADDY_IP`).
   Cloudflare then makes the name's DNS record; delete an A record the name
   already has first.
4. *Server:* run the `katap redeploy` commands it printed.

The sites are unreachable from the switch in step 2 until each name's hostname
exists in step 3. While the edge is in this mode, `katap apply` prints the
hostnames to add instead of A records.

**Back to Let's Encrypt:** `katap edge acme`. It sets the Cloudflare settings to
`false` first, then switches the edge (ports 80 and 443, Cloudflare's headers
removed from every request), and prints the `katap redeploy` commands. Then point
each name back at the server with A records, and delete the tunnel.

**Checks.**

1. **Through Cloudflare** (*your computer*): `curl -sSI https://example.com/` returns a `200` status, with a `server: cloudflare` and a `cf-ray` header.
2. **The request reached the server** (*server*): it is in the edge's [access log](#access-log), with your own address as its client address. Cloudflare can answer from its cache without contacting the server, so request a path it does not cache.
3. **The connector is up** (*server*): `sudo docker compose -p katap-edge ps` lists `caddy` and `cloudflared` running; `sudo docker compose -p katap-edge logs cloudflared` shows its connections to Cloudflare.
4. **No direct path** (*your computer*): `nc -vz -w 5 203.0.113.10 443` fails: nothing on the server listens on 80 or 443 in this mode.

**Limits:**
- Whoever holds the tunnel token can run a connector for your tunnel and receive its traffic. Keep it as secret as a key. To change it, run `katap edge cloudflare` again with the new one.
- Port 22 still needs direct access for SSH and deploys: the tunnel carries only web traffic.

## Trusted proxies

Every request reaches an application from Caddy's address on its project's network
(`.2` of the project's /24), with exactly one `X-Forwarded-For`: the client's
address as Caddy decided it. That is the peer Caddy sees, or in Cloudflare mode the
`CF-Connecting-IP` the tunnel's connector passed; never a value a client sent.
Outside Cloudflare mode, Caddy also removes `CF-Connecting-IP`, `CF-IPCountry` and
`True-Client-IP` from every request.

An application believes `X-Forwarded-For` only from the addresses in its
`{trusted_proxies}` setting:
- Caddy's address on the project's network;
- both fixed addresses of each of the project's **server-side callers**, the components whose server calls the project's APIs. A `node-ssr` is one; a `service` is one with `"serverCaller": true`. Each has two (`.10` and `.11`, then `.12` and `.13`, and so on), one for each release while a deploy runs both.

| Setting | Holds |
|---|---|
| nestjs-api-starter's `TRUST_PROXY`, laravel-api-starter's `TRUSTED_PROXIES`, a `service`'s `trustedProxiesEnv` | `{trusted_proxies}`, comma-separated |
| nestjs-api-starter's `TRUST_CLOUDFLARE_HEADERS`, a `service`'s `cloudflareEnv` | `{cloudflare}`: `true` in Cloudflare mode, else `false` |

**Katap keeps them current.** Every `katap apply`, `katap edge cloudflare` and
`katap edge acme` recomputes them, and rewrites only those lines in each
component's settings. It prints what changed, and the `katap redeploy` command for
each component already serving: a running release reads its settings when it
starts.

**A server-rendered app calling its API** uses the API's alias on the project's
network, `http://<project>-<component>:<port>` (for `shop`/`api` on port 3000,
`http://shop-api:3000`), set as a runtime setting with `katap env`. It passes on
the `X-Forwarded-For` it received, unchanged, and in Cloudflare mode
`CF-Connecting-IP` and `CF-IPCountry` too. The API then sees each visitor's own
address in its rate limits and logs. A browser keeps calling the API's public
domain.

## Security headers

The edge adds to every response:

| Header | Value | When |
|---|---|---|
| `Strict-Transport-Security` | `max-age=31536000` | Always. No `includeSubDomains` and no `preload`: both commit the whole domain beyond this server, so add them per site deliberately |
| `X-Content-Type-Options` | `nosniff` | Always |
| `Referrer-Policy` | `strict-origin-when-cross-origin` | Only when the application sent none |
| `X-Frame-Options` | `SAMEORIGIN` | Only when the application sent none |
| `Permissions-Policy` | `camera=(), microphone=(), payment=(), usb=(), browsing-topics=()` | Only when the application sent none. Geolocation is left to the application |

It also removes `Server`. A site sets its own value with a deferred header in its
[site extras](projects-file.md#site-extras), which applies after the edge's:

```caddyfile
header >X-Frame-Options "DENY"
header >Strict-Transport-Security "max-age=31536000; includeSubDomains"
```

## Access log

The edge writes one JSON line per request to `/var/log/caddy/access.log`, in the
`caddy_logs` volume. It rolls at 50 MiB, keeps 10 files, and keeps none older than
14 days. The query string and the `Referer` header are dropped (password-reset and
verification links carry tokens in their query, and a `Referer` can repeat one),
and Caddy redacts `Cookie` and `Authorization`.

```bash
sudo docker compose -p katap-edge exec caddy tail -n 20 /var/log/caddy/access.log
```

## Cloud metadata

A cloud server's metadata service (`169.254.169.254` on AWS, Google Cloud, Azure,
DigitalOcean and Hetzner; `100.100.100.200` on Alibaba Cloud) hands out the
machine's credentials. An application tricked into fetching a URL would hand them
over too. So `host/firewall.sh` rejects every container's TCP traffic to those
addresses, on every port but 53, and to `fd00:ec2::254` over IPv6, in Docker's
`DOCKER-USER` chain. Port 53 stays open because some clouds (Google Cloud) serve
their DNS resolver at the same address.
`katap-firewall.service` runs it after Docker starts, and again whenever Docker
restarts.

One network is exempt: `katap-cloud` (`KATAP_CLOUD_SUBNET` in `edge.env`, default
`10.253.255.0/24`), whose containers cannot reach each other. A component joins it
only when `katap.json` says so:

```json
"api": { "type": "nestjs-api-starter", "repo": "you/shop-api", "domains": ["api.example.com"], "cloudMetadata": true }
```

Its served container and the workers in its `rollout=` then reach the metadata
service, with `katap-cloud` as their default route. Its one-shots (migrations,
scheduled jobs, `katap run`) do not. Give it to an application that uses the
cloud's own credentials, such as Application Default Credentials on Google Cloud.
It takes effect at the component's next deploy or `katap redeploy`. The host is not
a container, so its own tools (rclone, for backups) are unaffected.

**Check** (*server*): `sudo iptables -S DOCKER-USER` lists a `REJECT` rule for each
metadata address, after a `RETURN` rule for `KATAP_CLOUD_SUBNET`.

## Testing Katap

```bash
tests/run.sh          # shellcheck, the contract, secrets, apply, image pulls, ssh-dispatch, the action, deploy keys, install.sh, provisioning, smoke check, edge
E2E=1 tests/run.sh    # plus real deploys on local Docker: apply, deploy, roll back, back up, restore
```

Both run inside a pinned Linux container (`tests/runner.Dockerfile`), so a Mac's
bash 3.2 behaves exactly like the server.
