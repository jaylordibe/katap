# The projects file and `katap apply`

`/srv/katap.json` says which projects and components the server runs. `katap apply`
creates what is missing and keeps the rest in line with it. Edit the file as root,
then apply:

```bash
sudo nano /srv/katap.json
katap apply
```

## The file

```json
{
  "host": "203.0.113.10",
  "projects": {
    "shop": {
      "api": { "type": "laravel-api-starter", "repo": "you/shop-api", "domains": ["api.example.com"] },
      "web": { "type": "spa", "repo": "you/shop-web", "domains": ["example.com"], "redirect": ["www.example.com"] }
    },
    "shop-staging": {
      "api": { "type": "laravel-api-starter", "repo": "you/shop-api", "domains": ["api.staging.example.com"], "environment": "staging" }
    }
  }
}
```

| Key | Required | Meaning |
|---|---|---|
| `host` | for DNS and deploy keys | The server's public IPv4 address. Printed in the DNS records, and in `katap deploy-key`'s secrets: the address applications deploy to |
| `projects.<project>` | | Lowercase letters, digits and hyphens, starting with a letter (30 at most), and not starting `katap-`. Each project gets its own network, and each component its own database and Redis |
| `.<component>` | | Lowercase letters and digits, no hyphen (20 at most) |
| `type` | yes | A preset, `spa`, `node-ssr`, `nestjs-api-starter` or `laravel-api-starter` ([Presets](presets.md)), or `service` ([A service of your own](#a-service-of-your-own)) |
| `repo` | yes | The GitHub repository that builds the image, `owner/name`. It names the image (below), and one repository deploys one component per environment. Which builds may deploy is decided by who holds the deploy key: see [Security model](security.md#known-limits) |
| `domains` | no | The names it is served on. None: internal only |
| `redirect` | no | Names that answer with a 308 redirect to the first of `domains`, such as a `www` name or an old domain. Needs `domains` |
| `environment` | no | `production` (default) or `staging`. Put a staging copy in its own project, as above |
| `image` | no | The image repository. Default `ghcr.io/<repo>`, lowercased |
| `cloudMetadata` | no | `true` lets it reach the cloud's metadata service, and with it the server's cloud credentials ([Cloud metadata](reference.md#cloud-metadata)). Default `false` |

A `service` has keys of its own; every other type refuses them.

Never put a secret in this file; secrets live in `/srv/secrets`. The file is owned
by root and only read by the deploy user, so no deploy changes it.

## What apply does

Before writing anything, apply checks the whole file:
- every name and key against the rules above;
- `type` against `templates/`;
- `repo` and `image` formats;
- that each name in `domains` and `redirect` belongs to one component across every project, including components made by hand;
- that no existing component changes type, no repository is listed twice for one environment, and no `service`'s database is renamed.

The first problem stops it, with nothing written. Then it lists what it will
create or change, and asks before writing anything. With no terminal to ask on,
it needs `katap apply --yes`. With nothing to create or change, it asks nothing.
Then, for each project:

- **A new component** is created as `katap add` would: its compose file, its `.conf` and its site extras. Then its secrets are generated as `katap secrets` would. An API's frontend URL and CORS origins come from the project's one frontend component with domains (a `spa`, a `node-ssr`, or a `service` with `"frontend": true`). With none or several, they stay for you to fill in.
- **An existing component** has only the keys this file owns rewritten in its `.conf`: `image`, `image_migrate`, `environment`, `domains`, `redirect` and `cloud_metadata`, and for a `service` every key of its own. Its type never changes.
- **The project's network** is allocated and created when it has none ([Networks](reference.md#networks)).
- **The settings Katap keeps current** are recomputed for every component of the project ([Trusted proxies](reference.md#trusted-proxies)).

Then it renders every site from the `.conf` files, reloads the edge (validated
first; nothing happens while the edge is down), and prints:
- the A records to add, or in Cloudflare mode the tunnel's hostnames;
- the values still empty (a deploy is refused while one is);
- anything to check by hand;
- components the file does not mention;
- what to do next: `katap env` and `katap deploy-key` for each component (see [Deploying](deploying.md));
- the kept-current settings that changed, and the `katap redeploy` command for each component already serving.

Running it again changes nothing.

## What stays yours

After the first apply, these are never rewritten:

| File | Edit it to |
|---|---|
| `/srv/projects/<project>/<component>.yml` | Raise its [limits](reference.md#container-limits), add a worker. Copied once from its template |
| `/srv/projects/<project>/<component>.conf`, keys other than those apply owns | Change `rollout=`, `smoke_path=` and so on, to match your compose file. A `service`'s `.conf` is apply's alone |
| `/srv/projects/<project>/<component>.caddy` | Add headers, protect staging: see [Site extras](#site-extras) |
| `/srv/secrets/<project>/<component>.env` | Fill in the values only you know. Generated once and never regenerated, except the lines Katap keeps current. Values derived from a domain (`APP_URL`, the frontend URL) are reported when the file no longer matches, never rewritten |

**A domain moves in one apply.** Take it from one component and give it to
another in the same edit: every site is generated from the `.conf` files apply has
just written. Apply refuses only a name that a component made by hand, and not in
the file, still serves.

**Nothing is ever removed.** A component you delete from the file is listed as
"not in katap.json" and keeps running, but **no longer deploys**: its deploy key
is refused (a rollback still works). Stopping it and removing its data is
deliberate work for you, not for apply: see
[Taking a deployed component off the server](#taking-a-deployed-component-off-the-server).

**A deploy follows the file.** `katap check`, which every deploy runs, refuses a
component whose `.conf` disagrees with `katap.json` until `katap apply` has run,
and refuses a project's deploys while the file has a problem in that project (or
does not parse at all); a problem in another project's part holds only that
project. A rollback never reads it: the way back does not depend on a file being
edited.

Apply runs as the deploy user, which the `katap` command does for you; run as
anyone who does not own `/srv/projects`, it refuses, so a project is never left
owned by root.

## Site extras

Every site is generated from `katap.json` into
`/srv/state/edge/sites/<project>.caddy`, one block per component with domains:

```caddyfile
api.example.com {
	import katap_site
	import /etc/caddy/projects/shop/api.caddy
	import katap_proxy shop-api:3000
}
```

`katap_site` sets TLS, the [security headers](reference.md#security-headers) and
the [access log](reference.md#access-log). `katap_proxy` proxies to the
component's alias and sets the client's address. In between, the component's
extras, `/srv/projects/<project>/<component>.caddy`, are imported as they are.
They are seeded from its type and never rewritten. Edit them, then publish with
`katap edge reload`:

```caddyfile
# Protect a staging site (hash the password with `caddy hash-password`).
basic_auth {
	staging <bcrypt hash>
}
header >X-Frame-Options "DENY"
```

Extras may add headers, matchers, `basic_auth`, `redir` and the like. Katap refuses
extras that proxy (`reverse_proxy`, `php_fastcgi`, `forward_auth`), serve files
(`file_server`, `root`), `import`, set `tls`, `bind`, use `acme_server` or
`invoke`, or close the site block with an unmatched `}`: the site, its TLS, the
client address and the upstream are Katap's. `katap edge reload`, `katap apply`
and `katap check` each name the line that breaks a rule, and publish nothing.

## A service of your own

Type `service` runs any HTTP image, described in `katap.json` alone:

```json
"api": {
  "type": "service", "repo": "you/orders-api", "domains": ["api.example.com"],
  "port": 8080,
  "health": { "path": "/healthz" },
  "smoke": { "path": "/ready", "body": "ok" },
  "migrate": ["./migrate", "up"],
  "postgres": { "name": "orders", "user": "orders_owner" },
  "redis": true,
  "trustedProxiesEnv": "TRUSTED_PROXIES"
}
```

| Key | Required | Meaning |
|---|---|---|
| `port` | yes | The port it listens on |
| `health` | yes | `{"path": "/…"}`: a `wget` of that path must succeed, so the image contains `wget`; the path is passed to it as a plain argument, with no shell. Or `{"command": ["…"]}`: a command run as given, with no shell |
| `smoke` | no | `{"path": "/…", "body": "…"}`: checked before the release takes over, a 200 whose body contains `body`, no redirect followed. Default: `health.path`, with any body |
| `migrate` | no | A command run in the release's own image before it serves, as the one-shot `<component>-migrate` |
| `postgres` | no | `true`, or `{"name": …, "user": …}`: its own PostgreSQL, with the database and role named so (default `app` and `app`). Apply never renames a database once made |
| `redis` | no | `true`: its own Redis |
| `trustedProxiesEnv` | no | A setting that receives `{trusted_proxies}` ([Trusted proxies](reference.md#trusted-proxies)) |
| `cloudflareEnv` | no | A setting that receives `{cloudflare}` |
| `serverCaller` | no | `true` when its server calls the project's APIs: it gets fixed addresses, which those APIs trust |
| `frontend` | no | `true` when it is the project's frontend: the project's APIs get its URL and origins |

Apply writes its `.conf` from these keys, and generates its compose file into
`/srv/state/<project>/generated/<component>.yml`: the service, its migrate
one-shot, its PostgreSQL and Redis, each with [limits](reference.md#container-limits).
Its settings get `DATABASE_URL` and `REDIS_URL` when it has those.

Apply refuses to add or remove the `postgres` or `redis` add-on of a service that
already has its settings: its secrets were made once, with or without them. Add it
as a new component instead. Only for a service that never deployed, you may remove
its settings files (`/srv/secrets/<project>/<component>.env`, `.db.env`,
`.redis.env`) and run apply again, which makes them anew.

Your own `/srv/projects/<project>/<component>.yml` is merged over the generated
file: add an environment value or a volume, raise a limit, add back a capability
its image needs, add a worker. Anything `katap.json` can say belongs there
instead.

## Removing a mistake

A component created by mistake (a typo in a project name, say) and never
deployed: remove it from `/srv/katap.json` first, then

```bash
katap remove <project> <component> --confirm <project>
```

Without a component, every component of the project goes, and then the project
and its network. It removes the compose file, the `.conf`, the site extras unless
you edited them, the generated files and settings, and the deploy key, and
reloads the edge. It refuses anything that has served a release, has containers
or holds data: removing those is deliberate work, by hand.

## Taking a deployed component off the server

For a component that ran, in this order:

1. Delete it from `/srv/katap.json`, then `katap apply`. From now on it no longer deploys.
2. `katap deploy-key <project> <component> --revoke`: its key stops working. Delete its secrets and variables from the repository.
3. If it has a database: `katap backup <project>`, and copy the newest dump in `/srv/backups/<project>/` somewhere safe.
4. Move its `<component>.yml`, `<component>.conf` and `<component>.caddy` out of `/srv/projects/<project>/`, and for a `service` its `/srv/state/<project>/generated/<component>.yml` too (keep them until step 7). Katap stops running its scheduled jobs and nightly dumps. Then `katap edge reload`: its site goes.
5. Stop and remove its containers: `sudo docker ps -a --filter label=com.docker.compose.project=<project>` lists them; its services are named `<component>` and `<component>-…`.
6. Once you are sure, delete what is left, by exact name (another component's name can start with this one's):
   - in `/srv/secrets/<project>/`: `<component>.env`, `<component>.db.env`, `<component>.redis.env` and the directory `<component>-db-tls/`;
   - its lines in `/srv/state/<project>/images.env`, so `katap images prune` can remove its images. Under the project's lock, as Katap itself writes it, so no deploy lands in between (for component `api`): `sudo -u deploy flock /srv/state/<project>/.lock sed -i -E '/^IMAGE_API(_MIGRATE)?=/d' /srv/state/<project>/images.env`;
   - its volumes, `<project>_<component>-db` and `<project>_<component>-redis` (`sudo docker volume ls --filter label=com.docker.compose.project=<project>` lists them).
7. Delete the files you moved in step 4.

## Application settings

`katap apply` writes each component's settings to `/srv/secrets/<project>/<component>.env`
(mode 0600, owned by `deploy`), from its type's `templates/<type>.env.spec`, or
for a `service` from its keys:

- **Generated** values are made once on the server: keys, database and Redis passwords, Passport keys and so on. Never change them on a running application: a new `APP_KEY` or database password breaks existing data and logins.
- **Derived** values come from `katap.json`: `APP_URL` from the first domain, and from the project's single frontend component with domains, the frontend URL (its first domain) and the CORS origins (all of them). List a site's canonical name first: an API builds its emailed links from the frontend URL.
- **Kept current** values, the [trusted proxies](reference.md#trusted-proxies) and the Cloudflare setting, are recomputed by every `katap apply`, `katap edge cloudflare` and `katap edge acme`. Never edit those lines: the next run puts them back.
- **Yours to supply** are left empty under a `# katap:required` marker, and a deploy is refused while any of them is empty. What each preset needs is in [Presets](presets.md).

A component's database and role are named in `<component>.db.env`: `APP_DB_NAME`
and `APP_DB_USER`, `app` and `app` for every preset. Its PostgreSQL makes them at
its first start, and backup and restore read them inside the container. Never
change them after the first deploy.

**Edit the file** (*server SSH session*): `katap env <project> <component>`. It
opens the file in an editor, then lists the required values still empty, by name
only.

**Katap only checks that marked values aren't empty.** It doesn't check that a
value is valid, that a mail provider accepts the credentials, or that a bucket
exists. It doesn't check settings without a `# katap:required` marker either. An
application that refuses a value at start fails the deploy's health check, and the
release before it keeps serving. Others, such as wrong mail credentials, only show
up when they're used.

**Object storage:** creating a bucket configures nothing by itself. The
application needs its storage settings and credentials that can reach the bucket.
Katap's off-server backups are configured separately again: see
[What a backup covers](operations.md#what-a-backup-covers).

### When a change takes effect

A running container keeps the settings it started with. One-shot services, such
as migrations, scheduled jobs and `katap run` commands, read the file each time
they start. Long-running services read it when they restart. To restart a
component on the release it serves, with no downtime (*server SSH session*):

```bash
katap redeploy shop api
```

It starts a new copy of the served container beside the old one, switches to it
once it passes its health and smoke checks, then recreates each worker in its
`rollout=` whose configuration changed. It takes no dump and runs no migrations. A
copy that fails its checks is discarded, and the old one keeps serving.

## Without the file

`katap add <project> <type> <component> [domain...]` and `katap secrets <project>
<component>` still create one component of a preset by hand. You then set `image=`
in its `.conf` yourself. A `service` needs `katap.json`. Apply leaves components
made by hand alone; it only refuses to give one of their names to another
component.

**Once `katap apply` has run on the server, or `/srv/katap.json` lists any
project, the file is the list of what deploys:** a component it does not list is
refused at deploy, even after its last project is removed. Add a component made
by hand to the file to keep deploying it; `katap apply` then adopts its `.conf`.
