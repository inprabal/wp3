#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"
NS="$WP3_NETNS"
CHAIN="WP3_DOMAIN_BLOCK"
PROXY_CHAIN="WP3_DOMAIN_BLOCK_PROXY"
MITM_POLICY_CHAIN="WP3_MITM_POLICY"

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0"
    exit 1
fi

if ! ip netns list | grep -Eq "^${NS}([[:space:]]|$)"; then
    echo "ERROR: Network namespace $NS does not exist."
    exit 1
fi

if ip netns exec "$NS" iptables -S "$MITM_POLICY_CHAIN" >/dev/null 2>&1; then
    while ip netns exec "$NS" iptables \
        -C "$MITM_POLICY_CHAIN" -j "$PROXY_CHAIN" 2>/dev/null; do
        ip netns exec "$NS" iptables \
            -D "$MITM_POLICY_CHAIN" -j "$PROXY_CHAIN"
    done
fi

while ip netns exec "$NS" iptables -C FORWARD -j "$CHAIN" 2>/dev/null; do
    ip netns exec "$NS" iptables -D FORWARD -j "$CHAIN"
done

removed=0
if ip netns exec "$NS" iptables -S "$CHAIN" >/dev/null 2>&1; then
    ip netns exec "$NS" iptables -F "$CHAIN"
    ip netns exec "$NS" iptables -X "$CHAIN"
    removed=1
fi
if ip netns exec "$NS" iptables -S "$PROXY_CHAIN" >/dev/null 2>&1; then
    ip netns exec "$NS" iptables -F "$PROXY_CHAIN"
    ip netns exec "$NS" iptables -X "$PROXY_CHAIN"
    removed=1
fi

if (( removed )); then
    echo "Domain blocking and proxy policy have been removed."
else
    echo "Domain blocking is not active; nothing to remove."
fi
