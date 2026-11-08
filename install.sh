#!/usr/bin/env bash
#
# Installs Katap on an Ubuntu or Debian server, or upgrades it in place.
#
#   curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/main/install.sh | sudo bash
#   curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/main/install.sh | sudo bash -s -- --version v1.2.0
#
# This script is served from main, so it does as little as possible: it finds the
# release (the latest GitHub Release, or --version), resolves its tag to a commit,
# checks the tool out at /srv/katap at exactly that commit, records it in
# /etc/katap/release, and hands over to that release's own host/provision.sh.
# Everything after the checkout is the release's code, not main's.
#
# Running it again upgrades to the latest release and keeps every project, secret
# and backup: they live under /srv, outside the tool. It refuses, changing nothing:
#   - a tool checkout with local changes (they would be lost, or run as root);
#   - a release older than this installer supports;
#   - a release tag that is not signed by a key this host trusts
#     (/etc/katap/release-signers, pinned at the first install; docs/releasing.md);
#   - an older release than the one installed, unless --allow-downgrade.
# Read a release's notes before moving to it, a new major version above all.
#
# Options: see usage below (`--help`). It asks nothing: no token, no prompt.
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: curl -fsSL https://raw.githubusercontent.com/jaylordibe/katap/main/install.sh | sudo bash -s -- [options]

  --version vX.Y.Z   install or move to this release (default: the latest GitHub Release)
  --allow-downgrade  allow --version to name a release older than the one installed
  --no-harden-ssh    passed to provision.sh: leave sshd's settings as they are
                     (by default password login goes off once a key login is proven)
  -h, --help         this text
USAGE
}

# The keys that sign Katap's releases, as an OpenSSH allowed-signers file: pinned on
# a host at its first install, then trusted from there on; a release signed by a
# key pinned here can name the next key in its release-signers file. A copy of the
# repository's release-signers file (tests/run.sh checks the two agree).
RELEASE_SIGNERS=''

# Everything is inside main, called on the last line: a download cut short runs
# nothing at all.
main() {
    local repo_url="${KATAP_REPO_URL:-https://github.com/jaylordibe/katap.git}"
    local api_url="${KATAP_API_URL:-https://api.github.com/repos/jaylordibe/katap}"
    # Test seams: where the tool and the release record go, and what runs after.
    local root="${KATAP_INSTALL_ROOT:-/srv/katap}"
    local release_file="${KATAP_RELEASE_FILE:-/etc/katap/release}"
    local provision="${KATAP_PROVISION:-$root/host/provision.sh}"
    local signers="${KATAP_SIGNERS_FILE:-/etc/katap/release-signers}"
    # The first release whose provision.sh this installer knows how to call.
    local oldest=1.1.0

    die() { echo "install: $*" >&2; exit 1; }
    log() { echo "install: $*"; }

    local version='' pass=() downgrade=false
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --version) [ "$#" -ge 2 ] || die "--version needs a release, e.g. --version v1.1.0."; version="$2"; shift 2 ;;
            --allow-downgrade) downgrade=true; shift ;;
            --no-harden-ssh) pass+=("$1"); shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option '$1'." ;;
        esac
    done

    [ "$(id -u)" -eq 0 ] || die "run as root: curl -fsSL <url> | sudo bash"

    local need=() tool
    for tool in git curl jq ssh-keygen; do
        command -v "$tool" >/dev/null || need+=("$tool")
    done
    if [ "${#need[@]}" -gt 0 ]; then
        command -v apt-get >/dev/null || die "install ${need[*]} first (Katap supports Ubuntu and Debian)."
        log "installing ${need[*]}."
        DEBIAN_FRONTEND=noninteractive apt-get update -q >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get install -y -q ca-certificates "${need[@]/ssh-keygen/openssh-client}" >/dev/null
    fi

    # --- Which release ----------------------------------------------------------
    local tag
    if [ -n "$version" ]; then
        tag="$version"
    else
        local latest code
        latest="$(mktemp)"
        # shellcheck disable=SC2064 # expanded now: the trap outlives main's locals
        trap "rm -f '$latest'" EXIT
        code="$(curl -sSL --proto '=https,file' -o "$latest" -w '%{http_code}' "$api_url/releases/latest" 2>/dev/null)" \
            || die "could not reach GitHub ($api_url); Katap was not installed or changed."
        case "$code" in
            2*|000) tag="$(jq -r '.tag_name // empty' "$latest" 2>/dev/null || true)" ;;
            404) tag='' ;;
            403|429) die "GitHub refused the request (rate limit); try again later, or pass --version vX.Y.Z. Katap was not installed or changed." ;;
            *) die "GitHub answered HTTP $code for $api_url/releases/latest; Katap was not installed or changed." ;;
        esac
        rm -f "$latest"
        trap - EXIT
        [ -n "$tag" ] || die "no published release of Katap found ($api_url/releases/latest); pass --version vX.Y.Z of a release at or after v$oldest. Katap was not installed or changed."
    fi
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'$tag' is not a release (expected vX.Y.Z)."
    version_at_least "${tag#v}" "$oldest" || die "$tag is older than this installer supports ($oldest); install it by hand as its own README says."

    # A new major version changes how deploys work, so moving to one (or back from
    # one) is never a side effect of re-running the installer: it is named.
    # A checkout without a release record (v1.0.0 was cloned by hand) is read from
    # its tag; one that names no release is never moved without --version.
    local installed=''
    [ ! -f "$release_file" ] || installed="$(sed -n 's/^tag=//p' "$release_file" | tail -n 1)"
    if [ -z "$installed" ] && [ -e "$root/.git" ]; then
        installed="$(git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$root" describe --tags --exact-match HEAD 2>/dev/null || true)"
        [ -n "$version" ] || [[ "$installed" =~ ^v[0-9]+\. ]] \
            || die "$root is a Katap checkout with no release record ($release_file); run the installer with --version vX.Y.Z, after reading docs/updating.md. Katap was not changed."
    fi
    if [ -z "$version" ] && [[ "$installed" =~ ^v([0-9]+)\. ]] && [ "${BASH_REMATCH[1]}" != "$(cut -d. -f1 <<<"${tag#v}")" ]; then
        die "this server runs $installed and the latest release is $tag, of another major version, which changes how deploys work. Read its notes (docs/updating.md), then run the installer with --version $tag. Katap was not changed."
    fi
    # An older release than the one installed is a deliberate act: a signed but
    # superseded release may carry what its successor fixed.
    if [[ "$installed" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$downgrade" = false ] && ! version_at_least "${tag#v}" "${installed#v}"; then
        die "$tag is older than $installed, which this server runs; pass --allow-downgrade as well to go back to it. Katap was not changed."
    fi

    # The keys this host trusts: pinned at its first install, from this installer.
    if [ ! -s "$signers" ]; then
        local first="${KATAP_RELEASE_SIGNERS:-}"
        [ -n "$first" ] || first="$RELEASE_SIGNERS"
        [ -f "$first" ] && first="$(cat "$first")"
        [ -n "$first" ] || die "this installer pins no release-signing key yet, so no release can be verified (docs/releasing.md). Katap was not installed or changed."
        install -d -m 0755 "$(dirname "$signers")"
        printf '%s\n' "$first" > "$signers.tmp"
        chmod 0644 "$signers.tmp"
        mv "$signers.tmp" "$signers"
        log "pinned the release-signing keys in $signers."
    fi

    # The tag object and the commit it names, as GitHub has them now. A release is an
    # annotated, signed tag: a lightweight one carries no signature at all.
    local refs commit tag_object
    refs="$(git ls-remote "$repo_url" "refs/tags/$tag" "refs/tags/$tag^{}")" || die "could not reach $repo_url."
    tag_object="$(awk -v t="refs/tags/$tag" '$2 == t { print $1 }' <<<"$refs")"
    commit="$(awk -v t="refs/tags/$tag^{}" '$2 == t { print $1 }' <<<"$refs")"
    [[ "$tag_object" =~ ^[0-9a-f]{40}$ ]] || die "no release $tag in $repo_url."
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "$tag is a lightweight tag, which carries no signature; a release is a tag signed with a release key (docs/releasing.md). Katap was not installed or changed."

    # --- The checkout -------------------------------------------------------------
    # Hooks and fsmonitor off: git as root must never run anything a checkout
    # carries. No safe.directory: a tool directory root does not own is refused,
    # never trusted.
    g() { git -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$root" "$@"; }
    if [ ! -e "$root/.git" ]; then
        [ ! -e "$root" ] || [ -z "$(ls -A "$root")" ] || die "$root exists and is not a Katap checkout; move it away first."
        log "installing Katap $tag."
        git -c core.hooksPath=/dev/null clone --quiet --no-checkout "$repo_url" "$root" || die "could not clone $repo_url."
    else
        local changes
        changes="$(g status --porcelain 2>&1)" || die "could not read $root with git ($changes); nothing was changed."
        [ -z "$changes" ] || die "$root has local changes, which an upgrade would lose; nothing was changed:"$'\n'"$changes"
        local current
        current="$(sed -n 's/^tag=//p' "$release_file" 2>/dev/null || true)"
        if [ "$(g rev-parse HEAD 2>/dev/null)" = "$commit" ]; then
            log "Katap $tag is already installed; running its provisioning again."
        else
            log "upgrading Katap${current:+ from $current} to $tag."
        fi
        # Only this release's tag, into FETCH_HEAD: local tags are never rewritten.
        g fetch --quiet "$repo_url" "refs/tags/$tag" || die "could not fetch $tag from $repo_url; nothing was changed."
    fi
    g cat-file -e "$commit^{commit}" 2>/dev/null || die "$repo_url does not have $commit; nothing was changed."
    # The tag must be the one asked for (a signed tag of one release can be pushed
    # under another's name), name this commit, and be signed by a pinned key.
    [ "$(g cat-file -t "$tag_object" 2>/dev/null)" = tag ] || die "$tag is not a tag object in $repo_url; nothing was changed."
    local header
    header="$(g cat-file tag "$tag_object" | sed '/^$/q')"
    grep -qxF "tag $tag" <<<"$header" || die "the tag published as $tag says it is $(sed -n 's/^tag //p' <<<"$header"); nothing was changed."
    grep -qxF "object $commit" <<<"$header" || die "the tag $tag does not name $commit; nothing was changed."
    # An SSH signature only: git would check an OpenPGP one against root's own
    # keyring, not the pinned keys.
    local body
    body="$(g cat-file tag "$tag_object")"
    if ! grep -qxF -- '-----BEGIN SSH SIGNATURE-----' <<<"$body" || grep -qE -- '-----BEGIN (PGP|SIGNED MESSAGE)' <<<"$body"; then
        die "$tag is not signed with an SSH key, so it is not a Katap release this host trusts; nothing was changed (docs/releasing.md)."
    fi
    g -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$signers" -c gpg.openpgp.program=false -c gpg.x509.program=false \
        verify-tag "$tag_object" >/dev/null 2>&1 \
        || die "$tag is not signed by a key in $signers, so it is not a Katap release this host trusts; nothing was changed (docs/releasing.md)."
    g checkout --quiet --detach "$commit"
    [ "$(g rev-parse HEAD)" = "$commit" ] || die "$root is not at $commit after the checkout."

    install -d -m 0755 "$(dirname "$release_file")"
    local tmp
    tmp="$(mktemp "$release_file.XXXXXX")"
    printf 'tag=%s\ncommit=%s\n' "$tag" "$commit" > "$tmp"
    chmod 0644 "$tmp"
    mv "$tmp" "$release_file"
    # A release signed by a pinned key may name the keys after it: only a newer
    # release than the one installed (a downgrade never brings back a retired key),
    # and only a list with a key in it.
    local named=''
    ! g cat-file -e "$commit:release-signers" 2>/dev/null || named="$(g show "$commit:release-signers" | grep -vE '^[[:space:]]*(#|$)' || true)"
    if [ -n "$named" ] && { [ -z "$installed" ] || ! version_at_least "${installed#v}" "${tag#v}"; } \
        && [ "$named" != "$(grep -vE '^[[:space:]]*(#|$)' "$signers" || true)" ]; then
        printf '%s\n' "$named" > "$signers.tmp"
        chmod 0644 "$signers.tmp"
        mv "$signers.tmp" "$signers"
        log "the release-signing keys in $signers are now $tag's."
    fi
    log "Katap $tag (${commit:0:12}) is at $root."

    exec "$provision" "${pass[@]}"
}

# <a> >= <b>, both X.Y.Z.
version_at_least() {
    local a b i
    IFS=. read -ra a <<<"$1"
    IFS=. read -ra b <<<"$2"
    for i in 0 1 2; do
        [ "${a[$i]}" -eq "${b[$i]}" ] || { [ "${a[$i]}" -gt "${b[$i]}" ]; return; }
    done
}

main "$@"
