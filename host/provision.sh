#!/usr/bin/env bash
#
# Prepares an Ubuntu/Debian host to run Katap. Idempotent: safe to run again, and
# it never touches project data, secrets or running containers. install.sh runs it
# after checking out a release; run it by hand only from a checkout at /srv/katap.
#
#   sudo /srv/katap/host/provision.sh [--no-harden-ssh]
#
# Katap must already be at /srv/katap (the systemd units, the `katap` command and
# every deploy key's forced command name that path).
#
# SSH is hardened by default (password and keyboard-interactive login off, root by
# key only) once an authorised key exists for root or the user running sudo, so it
# cannot lock you out; without one it is left as it is, and said so.
#
#   --no-harden-ssh    leave sshd's settings as they are.
#
# Environment: KATAP_DEPLOY_USER (deploy), KATAP_SWAP_SIZE (2G; 0 skips).
set -euo pipefail

KATAP_ROOT=/srv/katap
DEPLOY_USER="${KATAP_DEPLOY_USER:-deploy}"
SWAP_SIZE="${KATAP_SWAP_SIZE:-2G}"

log() { echo "provision: $*"; }
die() { echo "provision: $*" >&2; exit 1; }

# Docker's apt signing key, by fingerprint (https://docs.docker.com/engine/install/).
DOCKER_KEY_FINGERPRINT=9DC858229FC7DD38854AE2D88D81803C0EBFCD88

# Whether <key file> holds exactly one key, and that key is Docker's: a file with
# Docker's key and another beside it would have apt trust both.
docker_key_is_dockers() {
    local primaries
    primaries="$(gpg --show-keys --with-colons "$1" 2>/dev/null | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; want = 0 }')" || return 1
    [ "$primaries" = "$DOCKER_KEY_FINGERPRINT" ]
}

# Whether <admin> or root has an authorised key, the proof that key login works
# before passwords are turned off. A deploy key is not one: it is the deploy user's,
# bound to a forced command.
admin_key_exists() {
    local admin="$1" home
    home="$(getent passwd "$admin" | cut -d: -f6)"
    [ -s "$home/.ssh/authorized_keys" ] || [ -s /root/.ssh/authorized_keys ]
}

# Writes this host's edge settings from the tool's defaults, so a later release
# that changes a default never moves this host's edge: its addresses are recorded
# in what already runs. A value already there is never changed; a setting a newer
# release added is appended with its default.
pin_edge_settings() {
    local defaults="$1" dest="$2" line
    if [ ! -f "$dest" ]; then
        {
            echo "# This host's edge settings; they override $defaults key by key."
            echo "# Written by host/provision.sh from the defaults of the Katap release it ran."
            echo "# Change a value here, then run: katap edge up"
        } > "$dest"
    fi
    while IFS= read -r line; do
        grep -qE "^${line%%=*}=" "$dest" || printf '%s\n' "$line" >> "$dest"
    done < <(grep -E '^[A-Z_]+=' "$defaults")
}

# Writes /srv/katap.json once: the projects `katap apply` creates. Root-owned and
# read by the deploy user, so nothing it runs can change what this host deploys.
write_projects_file() {
    local file="$1"
    [ ! -e "$file" ] || return 0
    printf '%s\n' '{' '  "host": "",' '  "projects": {}' '}' > "$file"
    chown root:root "$file"
    chmod 0644 "$file"
}

# The `katap` command an administrator types: it runs the tool as the deploy user,
# who owns every project, so nobody types `sudo -u deploy /srv/katap/bin/katap`.
write_katap_command() {
    local file="$1"
    cat > "$file.tmp" <<EOF
#!/bin/sh
# Runs Katap as the user that owns its projects. Written by host/provision.sh.
if [ "\$(id -un)" = '$DEPLOY_USER' ]; then
    exec $KATAP_ROOT/bin/katap "\$@"
fi
exec sudo -u '$DEPLOY_USER' -H -- $KATAP_ROOT/bin/katap "\$@"
EOF
    chown root:root "$file.tmp"
    chmod 0755 "$file.tmp"
    mv "$file.tmp" "$file"
}

main() {
[ "$(id -u)" -eq 0 ] || die "run as root (sudo)."
[ -x "$KATAP_ROOT/bin/katap" ] || die "install Katap at $KATAP_ROOT first (see install.sh)."

harden_ssh=true
while [ "$#" -gt 0 ]; do
    case "$1" in
        --no-harden-ssh) harden_ssh=false; shift ;;
        *) die "unknown option '$1'." ;;
    esac
done

# shellcheck disable=SC1091
. /etc/os-release
case "${ID:-}" in
    ubuntu|debian) ;;
    *) die "supported on Ubuntu and Debian only (this is '${ID:-unknown}')." ;;
esac

# --- Packages -------------------------------------------------------------------

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q ca-certificates curl gnupg jq openssl util-linux git ufw unattended-upgrades nano

if ! command -v docker >/dev/null; then
    log "installing Docker Engine from Docker's repository."
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${ID}/gpg" -o /etc/apt/keyrings/docker.asc.new
    docker_key_is_dockers /etc/apt/keyrings/docker.asc.new \
        || { rm -f /etc/apt/keyrings/docker.asc.new; die "the key downloaded from download.docker.com is not Docker's ($DOCKER_KEY_FINGERPRINT); nothing was installed."; }
    mv /etc/apt/keyrings/docker.asc.new /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${ID} ${VERSION_CODENAME} stable" \
        > /etc/apt/sources.list.d/docker.list
    apt-get update -q
    apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

# Security updates install themselves. Docker's own packages update too; a
# dockerd upgrade restarts containers, which `restart: unless-stopped` brings back.
dpkg-reconfigure -f noninteractive unattended-upgrades

# --- Docker daemon: bounded logs ------------------------------------------------
# Every katap service sets its own json-file limits; this is the default for anything
# else. An existing daemon.json is never rewritten.
if [ ! -f /etc/docker/daemon.json ]; then
    log "writing /etc/docker/daemon.json (log rotation, live-restore)."
    cat > /etc/docker/daemon.json <<'JSON'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "live-restore": true
}
JSON
    systemctl restart docker
elif ! jq -e '."log-opts"."max-size"' /etc/docker/daemon.json >/dev/null; then
    log "WARNING: /etc/docker/daemon.json sets no log-opts max-size; container logs can fill the disk."
fi
systemctl enable --now docker

# The base Laravel image's entrypoint relies on this (it is the kernel default).
sysctl -q -w fs.protected_hardlinks=1
echo 'fs.protected_hardlinks = 1' > /etc/sysctl.d/60-katap.conf

# --- Swap -----------------------------------------------------------------------
# A small VPS without swap meets a memory spike with the OOM killer, which may pick
# a database.
if [ "$SWAP_SIZE" != 0 ] && [ -z "$(swapon --show --noheadings)" ]; then
    log "creating a $SWAP_SIZE swap file."
    fallocate -l "$SWAP_SIZE" /swapfile
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
    swapon /swapfile
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# --- Firewall -------------------------------------------------------------------
# Defence in depth only: ports Docker publishes bypass ufw, which is why Katap's
# contract allows the edge alone to publish any. SSH is rate-limited (six new
# connections in 30 seconds per address); key login is what keeps it shut.
ufw delete allow OpenSSH >/dev/null 2>&1 || true
ufw limit OpenSSH >/dev/null
ufw allow 80/tcp >/dev/null
ufw allow 443/tcp >/dev/null
ufw allow 443/udp >/dev/null
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw --force enable >/dev/null

# --- Deploy user and host layout ------------------------------------------------
if ! id "$DEPLOY_USER" >/dev/null 2>&1; then
    log "creating user '$DEPLOY_USER'."
    useradd --create-home --shell /bin/bash "$DEPLOY_USER"
fi
# Membership of the docker group is root-equivalent on this host. Deploy keys are
# limited by their forced command; anyone with the user's password or another key
# is not.
usermod -aG docker "$DEPLOY_USER"
deploy_home="$(getent passwd "$DEPLOY_USER" | cut -d: -f6)"
install -d -o "$DEPLOY_USER" -g "$DEPLOY_USER" -m 0700 "$deploy_home/.ssh"

# Everything about this host's projects lives under /srv, outside the tool, so a
# release of Katap replaces the tool and nothing else.
install -d -o "$DEPLOY_USER" -g "$DEPLOY_USER" -m 0755 /srv/state /srv/edge /srv/projects
install -d -o "$DEPLOY_USER" -g "$DEPLOY_USER" -m 0700 /srv/secrets /srv/backups
# The tool is root's and only readable by the deploy user: install.sh runs git in
# it as root, which must never pick up hooks or config another user wrote, and the
# deploy keys' forced command runs it.
chown -R root:root "$KATAP_ROOT"
# Readable whatever root's umask was when install.sh cloned it.
chmod -R u+rwX,go+rX,go-w "$KATAP_ROOT"
write_projects_file /srv/katap.json
pin_edge_settings "$KATAP_ROOT/edge/edge.env" /srv/edge/edge.env
chown "$DEPLOY_USER:$DEPLOY_USER" /srv/edge/edge.env
write_katap_command /usr/local/bin/katap

# Host settings, read by bin/katap itself. Never overwritten.
install -d -m 0755 /etc/katap
if [ ! -f /etc/katap/katap.env ]; then
    cat > /etc/katap/katap.env <<'ENV'
# Katap host settings. Read as data by bin/katap, its only reader; one KEY=value
# per line, the last line for a key wins. Every setting is optional.
#
# An rclone remote for off-host copies of every database dump.
# KATAP_RCLONE_REMOTE=b2:my-bucket/katap
#
# Dumps kept per component and kind (default 14).
# KATAP_BACKUP_KEEP=14
#
# Earlier releases kept per component for rollback, besides the newest (default 5).
# KATAP_RELEASES_KEPT=5
#
# How long each of a deploy's one-shot services (migrations) may run before it is
# stopped (default 15m), and each off-host copy of a dump (default 1h).
# Durations: 90s, 15m, 1h.
# KATAP_PREDEPLOY_TIMEOUT=15m
# KATAP_RCLONE_TIMEOUT=1h
#
# Seconds a deploy key waits after its last dispatch before it may
# dispatch again (default 60).
# KATAP_DISPATCH_COOLDOWN=60
ENV
fi
chown "root:$DEPLOY_USER" /etc/katap/katap.env
chmod 0640 /etc/katap/katap.env

# --- SSH hardening (by default) ---------------------------------------------------
admin="${SUDO_USER:-root}"
if [ "$harden_ssh" = false ]; then
    log "SSH: left as it is (--no-harden-ssh)."
elif ! admin_key_exists "$admin"; then
    log "WARNING: SSH not hardened: no authorised key for '$admin' or root, so key login is not proven to work. Add one, then run this again."
else
    cat > /etc/ssh/sshd_config.d/10-katap.conf <<'SSHD'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
SSHD
    sshd -t || { rm -f /etc/ssh/sshd_config.d/10-katap.conf; die "sshd rejected the hardening; nothing was changed."; }
    systemctl reload ssh 2>/dev/null || systemctl reload sshd
    log "SSH: passwords off, root by key only."
fi

# --- Timers ---------------------------------------------------------------------
# Named, never globbed: a file that is not part of the release never becomes a unit.
units=(katap-cron.service katap-cron.timer katap-backup.service katap-backup.timer katap-firewall.service)
install -m 0644 "${units[@]/#/$KATAP_ROOT/host/systemd/}" /etc/systemd/system/
sed -i "s/^User=.*/User=$DEPLOY_USER/" /etc/systemd/system/katap-cron.service /etc/systemd/system/katap-backup.service
systemctl daemon-reload
systemctl enable --now katap-cron.timer katap-backup.timer
# The metadata server, out of every container's reach from every start of Docker
# on (host/firewall.sh). On a host upgraded from Katap v2 its applications still
# reach it the old way until they are redeployed with "cloudMetadata": true, so
# the block starts there when docs/updating.md says, not now.
if [ -n "$(ls -A /srv/projects 2>/dev/null)" ] && [ ! -f /srv/state/networks.json ]; then
    log "the metadata block is installed, not turned on: turn it on once every API that uses the cloud's credentials is redeployed with \"cloudMetadata\": true (sudo systemctl enable --now katap-firewall; docs/updating.md)."
else
    systemctl enable katap-firewall.service
    systemctl restart katap-firewall.service
fi

# --- The edge -------------------------------------------------------------------
sudo -u "$DEPLOY_USER" "$KATAP_ROOT/bin/katap" edge up

log "done. Next:"
if jq -e '(.projects // {}) | length > 0' /srv/katap.json >/dev/null 2>&1; then
    log "  - after any change to /srv/katap.json: katap apply"
else
    log "  - describe your projects in /srv/katap.json (sudo nano /srv/katap.json), then: katap apply"
fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
