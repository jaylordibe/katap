# Security model

## Who Katap guards against

| Actor | What it can do |
|---|---|
| **The administrator** | Everything: root on the server |
| **The deploy user, and whoever writes a project's compose files** | Everything too. The deploy user is in the `docker` group, which is root-equivalent, and a compose file runs what it says |
| **A deploy key** | Deploy its own component, by digest, from its own image repository, or roll it back; nothing else (below) |
| **An application's code**, in its containers | What each control below leaves it |

The project contract ([`katap check`](reference.md#the-project-contract)) is a
guardrail against mistakes by the people who write compose files: it keeps
databases off the internet, images pinned and limits set. It is not a boundary
between tenants who distrust each other: one who can edit a compose file, or run
`katap` as the deploy user, can do anything on the server. Run only projects whose
owners you trust with the server.

The threat the network, capability, metadata and header controls address is a
**compromised container**: an application with a flaw, or a dependency that turned
hostile.

## Controls

| Concern | How Katap handles it |
|---|---|
| **Exposure** | Only 22, 80 and 443 are open, and only Caddy publishes a port; in Cloudflare mode nothing listens on 80 or 443. Each project has its own network, which Caddy joins and no other project's container can; databases and Redis are on none of them ([Networks](reference.md#networks)). A compose file can declare no other network, fixed address, alias or container name |
| **The client's address** | Caddy sends each request with exactly one `X-Forwarded-For`, never a client's own value. An application believes it only from Caddy's address on its project's network and its project's server-side callers' fixed addresses, which only Katap assigns ([Trusted proxies](reference.md#trusted-proxies)) |
| **Containers** | Every service drops every Linux capability and adds back only a short list, with no new privileges, and has memory, CPU and process limits ([Container limits](reference.md#container-limits)). Never privileged, no host namespaces, devices, system paths, Docker socket, or bind mounts under `/srv` (`katap check`) |
| **Cloud credentials** | No container reaches the cloud's metadata service unless its component asks for it with `"cloudMetadata": true` ([Cloud metadata](reference.md#cloud-metadata)) |
| **Responses** | The edge adds HSTS and `nosniff` to every response, and a referrer policy, framing policy and permissions policy where the application set none ([Security headers](reference.md#security-headers)). Its access log drops query strings and redacts cookies and authorization headers |
| **Secrets** | Generated once on the server, mode 0600, never in git and never regenerated. The database superuser password is readable only by the database container; the application connects as a non-superuser role that owns its database. Secrets never go in `/srv/katap.json` |
| **Deploy keys** | One per component and environment, made by `katap deploy-key`: `restrict,command="katap ssh-dispatch <environment> <project> <component>"`. A key can deploy its own component, or roll it back to a release this server served before the one serving now, with validated arguments, one at a time, and nothing else. A component deleted from `/srv/katap.json` no longer deploys; `katap deploy-key … --revoke` withdraws its key. Each dispatch is logged with the key's binding and the client address |
| **What may deploy** | Only images from the component's own image repository, by digest. `/srv/katap.json` is root's and only read by the deploy user, so no deploy key can change it, and a deploy is refused while a component's `.conf` disagrees with it |
| **Registry credentials** | Katap stores none. A deploy pulls a private image with the GitHub Actions job's own token, sent on the SSH session's input (never in the request, which is logged), written to a 0600 file the worker reads once and removes, and used once, for `ghcr.io` only, in a Docker configuration deleted after the pull. The token expires when the job ends. Give the deploy job only `permissions: packages: read`: the server receives whatever that token may do |
| **Supply chain** | Images are built and scanned in the application's own CI and deployed by digest. Caddy, Cloudflare's connector, PostgreSQL, Redis and the smoke-check image are pinned by digest in Katap. A component with no release has no image: its placeholder (`registry.invalid/…`) cannot be pulled, and `katap run` refuses it. Docker's apt key is trusted only when the downloaded file holds exactly one key, with Docker's published fingerprint |
| **The tool** | `/srv/katap` is root's, at the commit of a signed release. A deploy refuses a tool with local modifications, or one not at the commit `/etc/katap/release` names |
| **SSH** | Once an administrator's key is authorised, provisioning turns off password and keyboard-interactive login and allows root by key only (`--no-harden-ssh` skips it). The firewall rate-limits new SSH connections |
| **Destructive operations** | Katap automates none. Nothing drops a volume, regenerates a key or runs a fresh migration. `restore` is human-only, needs `--confirm`, and dumps first. `apply` never removes anything; `remove` removes only components that never ran. The application's own forward migrations do run on every deploy, after a pre-deploy dump, and are never reversed automatically |

## The installer

It is fetched from `main` on GitHub, which keeps the one-line command the same
across every release, and does as little as it can on `main`'s authority. It runs
as root, finds the latest GitHub Release, and installs it only if its tag is
signed by a key the server has pinned ([Releasing Katap](releasing.md)). It checks
the tool out at exactly that tag's commit with git hooks off, then hands over to
that release's own `host/provision.sh`. It refuses a tool directory with local
changes, and an older release than the one installed.

`main` is trusted for two things: the installer script itself, and at a server's
first install, the keys it pins. After that, a release must be signed by a pinned
key, whatever `main` says. A fork changes the name in `install.sh` and in its
deploy step, signs its own releases, and protects its repository the same way:
- a ruleset that requires pull requests on `main`;
- a ruleset that blocks updating and deleting `v*` tags;
- immutable releases.

## Known limits

These are accepted as residual risk:

- **Anyone who can push to an application repository can deploy it.** Its deploy key is a repository secret, which every GitHub plan offers, and any workflow on any branch can read it. On GitHub Free private repositories, anyone who can push can already change `main`. The key still deploys only its own component. Binding deploys to `main` with GitHub's OIDC token is not built.
- **No build provenance is checked.** The server deploys any image of the component's own repository that the key holder sends, including an older build, migrations included.
- **Components of one project share its lock.** A deploy key can delay the other components of its own project, by at most one deploy at a time (its migrations are cut off after `KATAP_PREDEPLOY_TIMEOUT`, 15 minutes), a minute apart. It can never delay another project's. Keep staging in its own project.
- **Limits cap; they do not reserve.** The sum of every service's `mem_limit` can exceed the server's memory, so busy neighbours can still exhaust it. Size the server for the total ([Is one server enough?](operations.md#is-one-server-enough)).
- **Caddy joins every project's network.** A flaw in Caddy would reach every project's served containers. A container that reaches Caddy reaches only what any visitor reaches.
- **A project's server-side callers are trusted proxies of its APIs.** A compromised `node-ssr` can tell its own project's APIs any client address. It cannot tell another project's.
- **A component with `"cloudMetadata": true` holds the server's cloud credentials** when compromised, as the host itself always does. Keep the server's cloud identity to what that component needs.
- **A first install trusts `main`.** Whoever controls `main` controls the installer script and the keys a new server pins. A server already installed keeps the keys it pinned.
- **The tunnel token is a credential.** In Cloudflare mode, whoever holds it can run a connector for the tunnel and receive its traffic.
- **IPv4 only.** The edge publishes no IPv6 port; publish no AAAA record.
- **Deploy keys are printed once.** `katap deploy-key` prints a private key, so clear your terminal after saving it in GitHub.
- **laravel-api-starter's database link uses `sslmode=require`:** encrypted, but the certificate is not verified. The traffic never leaves the server.
- **Have a person review the deploy path** before trusting it with real data. Automated tests do not replace that review.
