# Troubleshooting

## Installing and setting up

| Symptom | Likely cause | Check |
|---|---|---|
| install: no published release | GitHub has no Release for Katap | Pass `--version vX.Y.Z` |
| install: … of another major version, which changes how deploys work | The latest release is of another major version than the server runs | Read [Updating Katap](updating.md), then pass `--version` with that release |
| install: … a Katap checkout with no release record | `/srv/katap` has no `/etc/katap/release` and is not at a release tag | Read [Updating Katap](updating.md), then pass `--version` |
| install: has local changes | Files under `/srv/katap` were edited or added | `git -C /srv/katap status`; see [Updating Katap](updating.md#what-the-installer-refuses) |
| install: pins no release-signing key / is not signed by a key / is a lightweight tag | The release is not signed by a key this server trusts | [What the installer refuses](updating.md#what-the-installer-refuses) |
| install: … is older than …, which this server runs | `--version` names an older release | Add `--allow-downgrade` if you mean it |
| install: unknown option '--harden-ssh' | SSH is hardened by default; the option does not exist | Drop it; `--no-harden-ssh` opts out |
| provision: SSH not hardened: no authorised key | No `authorized_keys` file for your account or root | Add your key, then run the installer again |
| apply: no /srv/katap.json | The projects file is missing | Write it; see [The projects file](projects-file.md) |
| apply: no terminal to confirm on | apply has something to create or change, and nothing to ask on | Run it in a terminal, or `katap apply --yes` |
| apply: … unknown type 'nestjs-api' (or 'laravel-api') | A type name from Katap v2 | `nestjs-api-starter` or `laravel-api-starter`, in `katap.json` and the component's `.conf` together ([From v2 to v3](updating.md#from-v2-to-v3)) |
| apply: … provenance is no longer a setting | A v1 `katap.json` | Delete `"provenance"` from that component |
| apply: … belong(s) to a service | A preset with a `service`'s keys | Remove them, or make it a `service`: [A service of your own](projects-file.md#a-service-of-your-own) |
| apply: … is claimed by both | One name is listed for two components | Each name in `domains` and `redirect` belongs to one component, across every project |
| apply: a value contains whitespace or a control character | A pasted value carries a space, tab or line break | Edit the value; lists such as `domains` are JSON arrays |
| apply: … which … (not in this file) still serves | A component made by hand serves the name | Remove it from that component's `.conf` first |
| apply: its database is …; a database is never renamed | A `service`'s `postgres` name or user changed after the database was made | Put the names back in `katap.json` |
| apply: no free /24 is left in EDGE_POOL | Every project network range is taken | A larger `EDGE_POOL` in `/srv/edge/edge.env` ([Networks](reference.md#networks)) |
| apply, edge reload: these site extras break the rules | A `<component>.caddy` proxies, serves files, imports, sets TLS, or closes the site block | The line it names; [Site extras](projects-file.md#site-extras) |
| deploy-key: already has a … deploy key | The component has a key | `katap deploy-key <project> <component> --replace`, then update the repository's secret |
| deploy-key: set host | `host` is empty in `/srv/katap.json` | Set the server's public IPv4 address there |
| remove: … is in /srv/katap.json | The component is still listed | Delete it from `/srv/katap.json` first |
| remove: … was deployed / has data volumes / has secrets of a component that is not being removed | `katap remove` only removes what never ran, and never another component's files | [Taking a deployed component off the server](projects-file.md#taking-a-deployed-component-off-the-server) |
| apply, deploy-key, remove: run … as the owner of /srv/projects | Run with `sudo` straight from `/srv/katap/bin/katap` | Use the `katap` command, which runs it as the deploy user |
| edge cloudflare: that is not a Cloudflare tunnel token | Something other than the tunnel's token was pasted | Copy the long string starting `eyJ` from the tunnel's install command ([Cloudflare mode](reference.md#cloudflare-mode)) |
| edge cloudflare / acme: the edge did not start | The edge refused the new mode; it is back in the previous one | `sudo docker compose -p katap-edge logs caddy cloudflared` |

## Deploying

| Symptom | Likely cause | Check |
|---|---|---|
| Deploy refused: required values are empty | A `# katap:required` value is blank | `katap env <project> <component>` |
| Deploy refused: … differs from /srv/katap.json | A `.conf` was edited, or `katap.json` changed without `apply` | `katap apply` |
| Deploy refused: … breaks the project contract | A compose file breaks a rule the refusal names | [The project contract](reference.md#the-project-contract) and [Container limits](reference.md#container-limits) |
| Contract: … keeps Linux capabilities / adds … / no no-new-privileges / no mem_limit, cpus, pids_limit | A compose file written for an older template | Compare it with the template; see [Container limits](reference.md#container-limits) |
| Contract: network edge (katap-edge) … / a network alias … | A compose file from Katap v2 still joins the edge | Remove its `edge` network and aliases ([From v2 to v3](updating.md#from-v2-to-v3)) |
| Contract: site.caddy: Katap generates every site | A `site.caddy` from Katap v2 is left | Move its extras into `<component>.caddy`, then remove it |
| Deploy refused: … is not this component's repository | The workflow pushed to another image repository than the component's | `repo` (or `image`) in `/srv/katap.json`, and where the workflow pushes |
| Deploy refused: could not pull … | The image isn't on the server, and the pull failed: a wrong digest, or a private image deployed without the workflow's token | The deploy step's `image`; the deploy job's `permissions: packages: read`. A rollback or restore by hand of a private image no longer on the server: `sudo -u deploy docker login ghcr.io` with a `read:packages` token, then `sudo -u deploy docker logout ghcr.io` |
| Deploy refused: could not log in to ghcr.io | The job's token could not read the package | The package's access: a package published by the repository's own workflow can be read by its token |
| Deploy refused: standard input must be one line | A server before v2.0.3, which refuses GitHub's current job token; or a modified action | Run the installer to upgrade the server; pin the step to v2.0.3 or later ([Updating Katap](updating.md)) |
| Action warns: registry-token is not this job's GitHub token | A step before v2.0.3, which does not recognise GitHub's current job token; or `registry-token` set to a personal token | Pin the step to v2.0.3 or later, after the server ([Updating Katap](updating.md)); leave `registry-token` unset and give the job `permissions: packages: read` |
| Deploy refused: this key deploys … only | The repository's `KATAP_PROJECT` or `KATAP_COMPONENT` variable (staging: `KATAP_STAGING_…`) is not the key's | Those variables, as `katap deploy-key` printed them |
| Deploy refused: this key names no project and component | A key added or edited by hand in `authorized_keys` | `katap deploy-key <project> <component> --replace` |
| Deploy refused: … is not in /srv/katap.json, so it no longer deploys | The component was deleted from the projects file, or was made by hand on a server where `katap apply` has run | Add it to the file and `katap apply`, or [take it off the server](projects-file.md#taking-a-deployed-component-off-the-server) |
| Deploy refused: this component also needs migrate= | A nestjs-api-starter deploy job with its `migrate-image` line still commented | Uncomment it in both deploy jobs, as `katap deploy-key` says |
| Deploy refused: … did not finish within 15m (KATAP_PREDEPLOY_TIMEOUT) | A migration waited on a table lock (a long or idle transaction), or ran longer than the limit | Find the blocker in the database (`pg_stat_activity`); a migration that is simply long: raise `KATAP_PREDEPLOY_TIMEOUT` in `/etc/katap/katap.env` |
| Deploy log: the new release needs up to … MiB beside the one serving | The server lacks the memory for a second copy of the served container | Free memory, or lower that service's `mem_limit` ([Container limits](reference.md#container-limits)) |
| Deploy log: … its database volume … does not exist | A released component's data volume is gone, often renamed by an edited compose file | Put the volume's name back in the compose file, or restore a dump ([Restoring](operations.md#restoring)) |
| Deploy refused: network katap-p-… exists with subnet … | A network of that name was made by hand | Remove it once nothing is attached (`sudo docker network rm katap-p-<project>`), then `katap apply` |
| Deploy fails: … failed before it took over | The new release never became healthy (often a setting the application refuses at boot), or failed its smoke check. The release before it keeps serving | The command the failure prints, on the server: `sudo docker compose -p <project> logs --tail=80 <service>` |
| Deploy fails and was rolled back | A worker failed after the new release took over | The same command |
| Deploy fails: there is no earlier release to roll back to | A first deploy that failed | The same command |
| Deploy fails: … and so did putting the release before it back | The previous release did not come back healthy either | The component may be down: the logs the failure names, then `katap rollback <project> <component>` |
| Rollback refused: … deploy it instead of rolling back to it | A rollback goes back only, along the releases the database has run: never forward past the release serving, nor to one a restore cut off | Deploy that release instead: a deploy runs its migrations |
| `katap run` refused: … has no release yet | The service's component was never deployed | Deploy it first |
| restore: … is not a dump of '…' | The dump's name starts with another component's | Pick a dump of this component: `/srv/backups/<project>/<component>-…` |
| restore: … renaming it to … failed | The restored data is complete but under another name | Do what the message says: rename the database by hand, then the `katap rollback` it prints |
| Deploy refused: already running, or dispatched less than 60s ago | Another deploy of that component is in progress, or one just finished | Wait, then re-run; its log is in `/srv/state/.dispatch/<project>/` |
| Deploy refused: has local modifications, or is not the release install.sh installed | `/srv/katap` was edited, or moved off the installed release | Run the installer again |
| Action fails: is not on ghcr.io / known-hosts is empty | The image is on another registry, or the `KATAP_KNOWN_HOSTS` secret is missing | Set the action's `registry` input; add the secret `katap deploy-key` printed |
| Action fails: Permission denied (publickey) | The `KATAP_SSH_KEY` secret is not the key the server has, or was pasted without its first or last line | Replace it: `katap deploy-key <project> <component> --replace` |
| A nestjs-api-starter never becomes healthy: its log says `SERVICE_NAME`, `DB_USER` … is required | A component created before Katap v2.0.2, whose settings lack six the template generates | `katap env <project> <component>`: add `SERVICE_NAME=<project>`, `DB_USER=app`, `DB_PASSWORD=` the `APP_DB_PASSWORD` in `/srv/secrets/<project>/<component>.db.env`, `DB_HOST=<component>-db`, `DB_PORT=5432`, `DB_NAME=app` |
| `prisma:seed` fails: SEED_USER_EMAIL and SEED_USER_PASSWORD must be set | A nestjs-api-starter component created before Katap v2.0.4, whose settings have only the admin's | `katap env <project> <component>`: add `SEED_USER_EMAIL=` an address you own, and `SEED_USER_PASSWORD=` the output of `openssl rand -hex 24` |
| laravel-api-starter builds `http://` links behind the edge | A laravel-api build from before commit `0077bff` | Rebuild from current laravel-api |

## Serving

| Symptom | Likely cause | Check |
|---|---|---|
| `502` from the edge | The component's served container is down, or the edge is not on its project's network | `docker ps --filter label=com.docker.compose.project=<project>`: a missing service is not running. Then `katap edge up`, which attaches the edge to every project network |
| No certificate (acme) | DNS not pointing at the server yet, or 80/443 blocked upstream | `docker compose -p katap-edge logs caddy` |
| Cloudflare error `1033`, or a 502 from Cloudflare (Cloudflare mode) | The tunnel has no connector running, or a Public Hostname points elsewhere than `CADDY_IP:80` | `sudo docker compose -p katap-edge logs cloudflared`; the tunnel's Public Hostnames ([Cloudflare mode](reference.md#cloudflare-mode)) |
| Every client shares one IP | The running release predates its trusted proxies, a server-rendered app calls its API by its public name or drops `X-Forwarded-For`, or Cloudflare proxies without Cloudflare mode | `katap apply`, then the `katap redeploy` commands it prints; the app's API URL is `http://<project>-<component>:<port>` ([Trusted proxies](reference.md#trusted-proxies)); behind Cloudflare, `katap edge cloudflare` |
| API logs `ECONNREFUSED` to its database | The database is still starting | `docker compose -p <project> logs <component>-db` |
| An application cannot get its cloud credentials | Containers cannot reach the metadata service unless their component asks | `"cloudMetadata": true` in `katap.json`, `katap apply`, then `katap redeploy` ([Cloud metadata](reference.md#cloud-metadata)) |
| Disk filling up | Images no release needs, or releases that kept dumps still name | `katap images prune` (also nightly; logs are already capped). Each kept dump keeps the release it records: lower `KATAP_BACKUP_KEEP` to keep fewer ([What a backup covers](operations.md#what-a-backup-covers)) |
