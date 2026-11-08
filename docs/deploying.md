# Deploying from GitHub Actions

Your repository packages and builds the application; Katap deploys the image. The
repository holds no deployment files: no compose file, no Caddy configuration, no
settings. Those live with Katap on the server.

| | Where |
|---|---|
| The `Dockerfile` | Your repository |
| Build, scan, push | Your repository's workflow, with GitHub's standard actions |
| Deploy | One `jaylordibe/katap` step at the end of that workflow |

## 1. Package the application

The repository needs a `Dockerfile`. What the image must do depends on the
component's type:

| Type | Its image |
|---|---|
| `spa` (Angular, React, Vue) | [Publishing a SPA image](reference.md#publishing-a-spa-image) |
| `node-ssr` (Next.js and the like) | [Publishing a server-rendered image](reference.md#publishing-a-server-rendered-image) |
| `nestjs-api-starter`, `laravel-api-starter` | Built from its starter repository: [Presets](presets.md) |
| `service` | Any HTTP image: [A service of your own](projects-file.md#a-service-of-your-own) |

## 2. The workflow

The repository's workflow builds and pushes the image, then deploys it with one
pinned `jaylordibe/katap` step. Use whichever fits:

- **A repository made from nestjs-api or laravel-api** already builds, scans and
  pushes: add the deploy jobs as [The starters' workflow](presets.md#the-starters-workflow) says.
- **Any other repository** copies
  [`examples/github-workflow.yml`](../examples/github-workflow.yml) to
  `.github/workflows/`, unchanged. It is GitHub's standard workflow from
  [Publishing Docker images](https://docs.github.com/en/actions/tutorials/publish-packages/publish-docker-images),
  plus the deploy jobs:
  - checkout, Buildx, log in to GHCR with the job's own token;
  - `docker/build-push-action`, tagged with the commit;
  - a vulnerability scan that stops the release on a fixable HIGH or CRITICAL finding.
- **Any repository that already builds and pushes its image** keeps its build
  job, makes it output the pushed digest (`docker/build-push-action` gives it as
  `steps.<id>.outputs.digest`; output `image: ghcr.io/<owner>/<repo>@<digest>`),
  and adds the example's `deploy` and `deploy-staging` jobs with `needs:` and
  `needs.<job>` set to that job's name.

The image goes to `ghcr.io/<owner>/<repository>`, lowercased: that is the image
Katap expects for a component's `repo`, unless `image` in `/srv/katap.json`
says otherwise.

Nothing in the example names your server or project: those come from the
repository's secrets and variables, so the file is copied unchanged. A push to
`main` deploys production; a push to `staging` deploys staging, each only once its
variables are set. Until then the workflow builds and pushes, and deploys nothing.

A workflow written for one repository may name its project and component in the
step instead (`project: shop`, `component: api`) and drop the variables and the
`vars.KATAP_PROJECT != ''` condition: the three secrets are then all the
repository holds. Either way, the key decides what may deploy.

## 3. The deploy key, secrets and variables

*On the server:*

```bash
katap deploy-key shop api
```

It makes a key that can deploy and roll back `shop/api`, and nothing else, and
prints what to add in the repository, under **Settings → Secrets and variables →
Actions**:

| Kind | Name | Value |
|---|---|---|
| Secret | `KATAP_SSH_KEY` | The private key, every line |
| Secret | `KATAP_HOST` | The server's address |
| Secret | `KATAP_KNOWN_HOSTS` | The server's host key, so the workflow never trusts an unknown host |
| Variable | `KATAP_PROJECT` | `shop` |
| Variable | `KATAP_COMPONENT` | `api` |
| Variable | `KATAP_URL` | Optional: a public URL checked after each deploy |

Run it as shown, through the `katap` command: the key is authorised for the
`deploy` user. The private key is shown once; the server keeps only its public
half.

A **staging** component's are named `KATAP_STAGING_…` (`KATAP_STAGING_SSH_KEY`,
`KATAP_STAGING_PROJECT`, and so on), so one repository can hold both
environments, on one server or two.

Adding secrets and variables needs admin access to the repository. A repository
owned by another GitHub account, such as a startup's shared account, has that
account add them.

## 4. The deploy step

Each deploy job in [`examples/github-workflow.yml`](../examples/github-workflow.yml)
holds one `jaylordibe/katap` step. Its inputs are the repository's secrets and
variables of step 3, and the image the `publish` job pushed, by digest.

- **Pinned by commit,** never by a tag: the step receives the deploy key, and a tag can be moved. With Dependabot's `github-actions` updates on (a `.github/dependabot.yml`), the pin moves to each new Katap release. Any pin from v2.0.3 on works with a v2 or v3 server: see [Updating Katap](updating.md).
- **Private images need nothing extra.** The step hands the server its job's own GitHub token, on the SSH connection's input, for the one pull. It is never stored, and it expires with the job. Each deploy job holds only `permissions: packages: read`: the server receives what the token may do.
- **The deploy keeps running on the server** if the workflow is cancelled or the connection drops. Its log is in `/srv/state/.dispatch/<project>/`.

## First deploy

In this order:

1. **The API first.** A frontend that calls it from the server (`node-ssr`) may
   fail its health check while the API is missing.
2. **Its first accounts**, once, on the server, as its preset says:
   [nestjs-api-starter](presets.md#nestjs-api-starter) or
   [laravel-api-starter](presets.md#laravel-api-starter).
3. **Then the frontend.**

**A deploy that fails** says why it stopped. A refusal (an empty setting, a key
for another component, an image it could not pull) names the cause and changes
nothing. A new release that never becomes healthy, or fails its smoke check, never
takes over: the release before it keeps serving, untouched. One that fails after
taking over, in a worker, is rolled back. The failure prints the command that
shows why, to run on the server:

```bash
sudo docker compose -p shop logs --tail=80 api
```

The most common first-deploy cause is a setting the application refuses at boot:
the log names it. Fix it with `katap env shop api`, then re-run the workflow.
Each refusal and failure is in [Troubleshooting](troubleshooting.md).

## Replacing a deploy key

A key leaked, or someone who had it left:

```bash
katap deploy-key shop api --replace
```

The old key stops working at once. Put the new `KATAP_SSH_KEY` (staging:
`KATAP_STAGING_SSH_KEY`) in the repository's secrets.

**The server's address changed:** update `host` in `/srv/katap.json`, then
update `KATAP_HOST` and `KATAP_KNOWN_HOSTS` (staging: `KATAP_STAGING_HOST` and
`KATAP_STAGING_KNOWN_HOSTS`) in each repository.

**The server was rebuilt** (new host key, no keys authorised): install Katap,
then run `katap deploy-key` for every component and update all three secrets.

## What the repository's secrets concede

Repository secrets work on every GitHub plan, private repositories included. Any
workflow in the repository can read them, from any branch, so anyone who can push
to the repository could deploy from a branch. On GitHub Free private
repositories, anyone who can push can already change `main`, so this costs little
in practice; the key still deploys only its own component. See
[Security model](security.md).
