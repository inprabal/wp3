#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"
NS="$WP3_NETNS"
CHAIN="WP3_DNS_OUTAGE"

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0"
    exit 1
fi

if ! ip netns list | grep -Eq "^${NS}([[:space:]]|$)"; then
    echo "ERROR: Network namespace $NS does not exist."
    exit 1
fi

for base_chain in INPUT FORWARD; do
    while ip netns exec "$NS" iptables -w \
        -C "$base_chain" -j "$CHAIN" 2>/dev/null; do
        ip netns exec "$NS" iptables -w \
            -D "$base_chain" -j "$CHAIN"
    done
done

if ip netns exec "$NS" iptables -w -S "$CHAIN" >/dev/null 2>&1; then
    ip netns exec "$NS" iptables -w -F "$CHAIN"
    ip netns exec "$NS" iptables -w -X "$CHAIN"
    echo "DNS outage has been removed."
else
    echo "DNS outage is not active; nothing to remove."
fi
