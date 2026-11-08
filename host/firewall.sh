#!/usr/bin/env bash
#
# Keeps containers away from the cloud's metadata server, the service that hands
# out this machine's credentials: an application tricked into fetching a URL (SSRF)
# would otherwise get them. Run as root by katap-firewall.service after Docker
# starts, and by host/provision.sh. Idempotent.
#
# Traffic Docker forwards for a container passes the DOCKER-USER chain, which
# Docker itself never edits. Rejected there: every container's traffic to the
# metadata addresses, except from KATAP_CLOUD_SUBNET, the network a component joins
# only when katap.json gives it "cloudMetadata": true (docs/reference.md, "Cloud
# metadata"). The host itself (rclone, for backups) is not a container and is not
# affected.
set -euo pipefail

KATAP_ROOT="${KATAP_ROOT:-/srv/katap}"
KATAP_SRV="${KATAP_SRV:-/srv}"

# The value of <key> in the edge settings: the tool's defaults, then this host's.
setting() {
    local value='' file
    for file in "$KATAP_ROOT/edge/edge.env" "$KATAP_SRV/edge/edge.env"; do
        [ -f "$file" ] || continue
        # The first line for a key, as bin/katap reads it (file_get).
        ! grep -qE "^$1=" "$file" || value="$(grep -E "^$1=" "$file" | head -n 1 | cut -d= -f2-)"
    done
    printf '%s' "$value"
}

# The rules, as iptables arguments after the chain, in the order they must apply.
# AWS, GCP, Azure, DigitalOcean and Hetzner serve metadata at 169.254.169.254,
# Alibaba Cloud at 100.100.100.200, Tencent Cloud at 169.254.0.23, Azure's
# WireServer at 168.63.129.16; AWS also at fd00:ec2::254 over IPv6. TCP only, and
# never port 53: on Google Cloud and Azure the same address is the VM's DNS
# resolver, which every container needs.
metadata_rules() {
    local cloud="$1" address
    for address in 169.254.169.254 100.100.100.200 169.254.0.23 168.63.129.16; do
        echo "-s $cloud -d $address -j RETURN"
        echo "-d $address -p tcp ! --dport 53 -j REJECT --reject-with tcp-reset"
    done
}

apply_rules() {
    local cloud args rules=() i
    cloud="$(setting KATAP_CLOUD_SUBNET)"
    [ -n "$cloud" ] || { echo "katap-firewall: no KATAP_CLOUD_SUBNET in the edge settings." >&2; exit 1; }
    iptables -N DOCKER-USER 2>/dev/null || true
    # Inserted in reverse at the top, so they apply in order before anything else.
    mapfile -t rules < <(metadata_rules "$cloud")
    for (( i = ${#rules[@]} - 1; i >= 0; i-- )); do
        read -ra args <<<"${rules[i]}"
        iptables -C DOCKER-USER "${args[@]}" 2>/dev/null || iptables -I DOCKER-USER 1 "${args[@]}"
    done
    if command -v ip6tables >/dev/null; then
        ip6tables -N DOCKER-USER 2>/dev/null || true
        ip6tables -C DOCKER-USER -d fd00:ec2::254 -p tcp ! --dport 53 -j REJECT --reject-with tcp-reset 2>/dev/null \
            || ip6tables -I DOCKER-USER 1 -d fd00:ec2::254 -p tcp ! --dport 53 -j REJECT --reject-with tcp-reset
    fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    apply_rules
fi
