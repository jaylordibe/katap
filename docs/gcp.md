# Running on Google Cloud

Katap needs nothing specific to Google Cloud. This page covers where a Compute
Engine VM differs from a plain VPS. Follow the [Quick start](../README.md#quick-start)
for everything else. Google's own documentation is authoritative for the console and
`gcloud` steps; it's linked rather than repeated here.

## The VM

- **Image:** Ubuntu 24.04 LTS or Debian 12, x86-64, unless you publish multi-architecture images.
- **External address:** reserve a **static** external IPv4 address. An ephemeral one can change when the VM stops. The address is in `/srv/katap.json`, your DNS records and every repository's `KATAP_HOST` and `KATAP_KNOWN_HOSTS`.

## Firewall rules

Google Cloud's VPC firewall rules apply before traffic reaches the VM. They're
separate from the `ufw` firewall Katap turns on inside it, and Katap never changes
them. Both have to allow a port.

| Port | Needed by | Source |
|---|---|---|
| 22/tcp | You, and GitHub Actions for every deploy | Your address, plus GitHub-hosted runners (a wide, changing set of addresses) |
| 80/tcp, 443/tcp | Visitors and Let's Encrypt | Anywhere |
| 443/udp | HTTP/3 (optional) | Anywhere |

The `default` network comes with a rule that allows SSH from `0.0.0.0/0`. Ports 80
and 443 need a rule of their own. See
[VPC firewall rules](https://docs.cloud.google.com/firewall/docs/firewalls).

## IAP and the deploy Action

The deploy Action connects with plain SSH to `KATAP_HOST` on port 22. It doesn't
open an [IAP TCP forwarding](https://docs.cloud.google.com/iap/docs/using-tcp-forwarding)
tunnel, and it has no port or proxy setting.

If you restrict port 22 to IAP's range (`35.235.240.0/20`), you can still administer
the VM through `gcloud compute ssh --tunnel-through-iap`, but **deploys from
GitHub-hosted runners will fail**. Deploying through IAP would need changes to the
Action or your own workflow. Katap doesn't provide or test that.

## SSH access

Keep two kinds of keys apart:

- **Your administrator key**: a metadata SSH key, or OS Login. Use it to install Katap and run `katap`.
- **Katap's deploy keys**: local to the VM, in `~deploy/.ssh/authorized_keys`, each restricted to one component.

Never put your administrator private key, or any key added through metadata or OS
Login, into a GitHub secret. See [The SSH keys involved](../README.md#the-ssh-keys-involved).

### Metadata SSH keys

With OS Login off, the guest environment creates the local account named in a
metadata key and installs that key for it. To use such an account with Katap:

- Check that it has sudo: `ssh <user>@<address> sudo true`.
- Don't add a metadata key for the username `deploy`. Google notes that keys written directly to `authorized_keys` may be overwritten by the guest agent for accounts it manages, and Katap's deploy keys live in `deploy`'s `authorized_keys`.

### OS Login

OS Login and Katap can coexist. Google documents that a local account can keep
using its own `authorized_keys` file while OS Login is on, as long as its username
and UID differ from the OS Login accounts. The `deploy` user is such a local
account, so deploys keep working. With OS Login on, metadata SSH keys are ignored.
See [About OS Login](https://docs.cloud.google.com/compute/docs/oslogin).

One part of Katap behaves differently under OS Login: **SSH hardening**, which
provisioning applies by default, only once an `authorized_keys` *file* exists for
the sudo user or for root. OS Login supplies keys without such a file, so with an
OS Login account provisioning leaves `sshd` as it is and says so, unless root has
one. Hardening also turns off keyboard-interactive login, which two-step
verification prompts may rely on (**unverified**: test it before relying on it).
With OS Login, pass `--no-harden-ssh` to the installer and use OS Login's own
controls instead.

**Permissions for the human administrator.** These are IAM roles granted to *your*
Google account, not to the VM (see
[Set up OS Login](https://docs.cloud.google.com/compute/docs/oslogin/set-up-oslogin)):
- `roles/compute.osAdminLogin`, on the project or the instance: login with sudo, which installing Katap and running `katap` need. `roles/compute.osLogin` alone gives login without sudo.
- `roles/iam.serviceAccountUser`, granted **on the VM's attached service account**, when the VM has one. Google requires it for every user who connects to such a VM.
- `roles/iap.tunnelResourceAccessor`, only if you connect through IAP.

**These grants are separate from the VM service account's own permissions**
(below). `roles/iam.serviceAccountUser` lets *you* act as that service account. It
gives the service account nothing, and the service account's roles give you no
login.

## Service accounts and scopes

Katap calls no Google Cloud API, so the VM needs no service account permissions for
Katap itself.

**Containers cannot use the VM's service account** unless their component asks:
Katap blocks every container's access to the metadata server
([Cloud metadata](reference.md#cloud-metadata)). An application that uses
Application Default Credentials, such as an API reaching Cloud Storage with the
VM's service account, needs `"cloudMetadata": true` in `katap.json`. It then holds
whatever that service account may do, so give the service account only what that
application needs.

On Compute Engine, a VM's **access scopes** only set a ceiling. The attached service
account's **IAM roles** grant the actual permissions, and both must allow an
action (see
[Service accounts](https://docs.cloud.google.com/compute/docs/access/service-accounts)).
So choosing "Allow full access to all Cloud APIs":

- grants no IAM permission;
- gives the server no GitHub access, which it doesn't need: each deploy brings its own token for a private image;
- gives GitHub Actions no access to the VM: deploys use the deploy keys from `katap deploy-key`.

## Backups to Cloud Storage

A Cloud Storage bucket receives Katap's dumps only after you connect it to rclone,
as [What a backup covers](operations.md#what-a-backup-covers) describes:

1. Install rclone.
2. Make a **dedicated service account for the backups**, rather than using the VM's own: the VM's service account serves every process on the host and any component with `"cloudMetadata": true`. Grant it, on the backup bucket only, `roles/storage.objectCreator` (create objects, never delete or overwrite them) and `roles/storage.objectViewer` (rclone reads and lists the destination before copying; **unverified** with these two roles alone, so check with step 6 of [Off-server copies](operations.md#off-server-copies-with-rclone)). Create a key for it, and keep the key file where only `deploy` can read it.
3. Give the bucket a **retention policy or Object Versioning**, so no credential can destroy the copies before their time.
4. Configure a remote for the `deploy` user with that key file (`service_account_file`). See [rclone's Google Cloud Storage docs](https://rclone.org/googlecloudstorage/).
5. Wrap it in a `crypt` remote.
6. Set `KATAP_RCLONE_REMOTE`.

Creating the bucket alone connects nothing.
