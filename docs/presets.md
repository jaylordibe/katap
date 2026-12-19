# Presets

A component's `type` is a preset or `service`. A preset is a template in
`templates/`: its compose file, deploy settings (`.conf`), settings spec and site
extras. `katap apply` copies them once into `/srv/projects/<project>/` and
`/srv/secrets/<project>/`, where they are yours ([What stays yours](projects-file.md#what-stays-yours)).
In `katap.json` a preset takes only the common keys; the keys of
[a service of your own](projects-file.md#a-service-of-your-own) are refused.

| Preset | For |
|---|---|
| [`spa`](#spa) | A single-page app (Angular, React, Vue) served as static files |
| [`node-ssr`](#node-ssr) | A server-rendered app (Next.js, Nuxt, SvelteKit, Remix) on its own Node server |
| [`nestjs-api-starter`](#nestjs-api-starter) | An API made from [jaylordibe/nestjs-api](https://github.com/jaylordibe/nestjs-api-starter) |
| [`laravel-api-starter`](#laravel-api-starter) | An API made from [jaylordibe/laravel-api](https://github.com/jaylordibe/laravel-api-starter) |

Any other image is a [`service`](projects-file.md#a-service-of-your-own). Each
service's limits and capabilities are in [Container limits](reference.md#container-limits).

## spa

- **Its image:** [Publishing a SPA image](reference.md#publishing-a-spa-image).
- **Services:** `<component>`, the static file server, on port 80.
- **Checks:** its healthcheck fetches `/` with `wget`; the smoke check wants `/` to answer 200.
- **Settings:** none. A static site reads no runtime settings; values such as the API's address are [build-time settings](reference.md#build-time-and-runtime-settings).
- **A frontend:** the project's APIs get its URL and origins.

## node-ssr

- **Its image:** [Publishing a server-rendered image](reference.md#publishing-a-server-rendered-image).
- **Services:** `<component>`, the Node server, on port 3000.
- **Checks:** its healthcheck fetches `/` with `wget`; the smoke check wants `/` to answer 200.
- **Settings:** `NODE_ENV=production`, `PORT=3000` and `HOSTNAME=0.0.0.0` are generated. Add the runtime variables your server reads with `katap env`; values built into the browser bundle are [build-time settings](reference.md#build-time-and-runtime-settings).
- **A frontend**, and **a server-side caller**: it has two fixed addresses on the project's network, which the project's APIs trust. It calls an API at `http://<project>-<component>:<port>`, forwarding `X-Forwarded-For`: see [Trusted proxies](reference.md#trusted-proxies).

## nestjs-api-starter

For a repository made from [nestjs-api-starter](https://github.com/jaylordibe/nestjs-api-starter).
An arbitrary NestJS image does not meet its contract, which is that repository's
[deployment contract](https://github.com/jaylordibe/nestjs-api-starter/blob/main/docs/deployment/README.md).

- **Its images:** two from one `Dockerfile` and one commit: the runtime (the last stage), and the `migrate` target, pushed as `<image>-migrate`. The migrate image's command is the whole schema step: `prisma deploy`, then the RBAC sync. The API refuses to start while the RBAC catalog and the database disagree.
- **Checks:** the healthcheck asks `/api/health/liveness`; the smoke check wants `/api/health/readiness` to answer `"status":"ok"`.

| Service | Runs |
|---|---|
| `<component>` | `node dist/main.js` on port 3000, with the queue worker in the same process (`QUEUE_WORKER_ENABLED=true`) |
| `<component>-migrate` | Before each release serves (`predeploy`), from the migrate image; also `katap run` for `yarn prisma:seed` |
| `<component>-db` | PostgreSQL |
| `<component>-redis` | BullMQ queues and rate limits, with `appendonly` |

While a deploy runs both releases, both run the queue worker, until the old one
stops. To split the worker out, follow the deployment contract: add a service
running `node dist/worker.js` with `QUEUE_WORKER_ENABLED=true` to the compose
file, set it to `false` on `<component>`, and add the service to `rollout=`.

**Settings.** Generated: the database, Redis and JWT secrets, `SERVICE_NAME` (the
project's name) and the seed passwords. Derived: `API_BASE_URL` from its first
domain, `WEB_BASE_URL` and `CORS_ORIGIN` from the project's frontend. Kept current:
`TRUST_PROXY` and `TRUST_CLOUDFLARE_HEADERS` ([Trusted proxies](reference.md#trusted-proxies)).
Yours to supply:

| Required | Accepted values |
|---|---|
| `EMAIL_PROVIDER`, `EMAIL_FROM`, `SMS_PROVIDER`, `STORAGE_PROVIDER` | The deployment contract's "Environment contract", with each provider's credentials |
| `TURNSTILE_WEB_SECRET`, `TURNSTILE_MOBILE_SECRET` | Cloudflare Turnstile's secret keys, for the web and the mobile widget |
| `SEED_ADMIN_EMAIL`, `SEED_USER_EMAIL` | Addresses you own, for the first accounts |
| `WEB_BASE_URL`, `CORS_ORIGIN` | Only when the project has no single frontend |

In production the application refuses `stub` for `EMAIL_PROVIDER` and
`SMS_PROVIDER` (a stub writes one-time codes to the log), so fill them with a real
provider and its credentials before the first deploy.

**First accounts**, once, after its first deploy (for a component named `api`):

```bash
katap run shop api-migrate yarn prisma:seed
```

It creates the admin from `SEED_ADMIN_*` and an ordinary account from
`SEED_USER_*`. Running it again leaves both as they are.

## laravel-api-starter

For a repository made from [laravel-api-starter](https://github.com/jaylordibe/laravel-api-starter).
An arbitrary Laravel image does not meet its contract, which is that repository's
[DEPLOYMENT.md](https://github.com/jaylordibe/laravel-api-starter/blob/main/DEPLOYMENT.md).

- **Its image:** one, built with its own `Dockerfile`; `APP_RUNTIME_MODE` chooses what each service runs. Build from commit `0077bff` or later: its nginx takes the client's address only from the addresses in `TRUSTED_PROXIES`, and refuses a `/0` network at start.
- **Checks:** the healthcheck is the image's own; the smoke check wants `/api/health/ready` to answer `"status":"ready"`.

| Service | Runs |
|---|---|
| `<component>` | The API (nginx and php-fpm) on port 80 |
| `<component>-worker` | Horizon, started once the new API serves |
| `<component>-migrate`, then `<component>-permissions` | Before each release serves (`predeploy`): the migrations, then the permissions seeder |
| `<component>-scheduler` | `schedule:run`, once a minute (`cron`) |
| `<component>-artisan` | `katap run <project> <component>-artisan <artisan args>` (`tools`) |
| `<component>-db` | PostgreSQL, with TLS (`DB_SSLMODE=require`) |
| `<component>-redis` | Cache, queue, locks and rate limits, with `appendonly` |

**Settings.** Generated: `APP_KEY`, the Passport keys, the database and Redis
passwords. Derived: `APP_URL` and `APP_DOMAIN` from its first domain,
`APP_FRONTEND_URL` and `CORS_ALLOWED_ORIGINS` from the project's frontend. Kept
current: `TRUSTED_PROXIES` ([Trusted proxies](reference.md#trusted-proxies)).
Yours to supply: `MAIL_MAILER` and `MAIL_FROM_ADDRESS`, and `APP_FRONTEND_URL` and
`CORS_ALLOWED_ORIGINS` when the project has no single frontend. Accepted values,
and the settings for mail and object storage, are in DEPLOYMENT.md's "Environment
contract" and "Object storage contract".

**First accounts:** create the Passport personal access client, which sign-in
needs, once, after its first deploy (for a component named `api`):

```bash
katap run shop api-artisan passport:client --personal --name='API Personal Access Client' --provider=users --no-interaction
```

Never run `db:seed` or `UserSeeder` in production: it creates test users with a
published password.

## The starters' workflow

A repository made from either starter already builds, scans and pushes its image
in `.github/workflows/publish-image.yml`. To deploy it:

1. Paste the `deploy` and `deploy-staging` jobs from
   [`examples/github-workflow.yml`](../examples/github-workflow.yml) at the end of
   that file, as they are. A nestjs-api uncomments their `migrate-image` line.
2. Set the repository variable `PUBLISH_ENABLED` to `true`.
3. Its `publish` job outputs the pushed digests the jobs read. A copy made before
   it did takes those `outputs:` lines from the starter's current
   `publish-image.yml`.

The secrets and variables are the same as for any repository:
[The deploy key, secrets and variables](deploying.md#3-the-deploy-key-secrets-and-variables).
