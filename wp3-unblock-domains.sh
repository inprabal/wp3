#!/usr/bin/env bash

set -euo pipefail

NS="wp3-ns"
CHAIN="WP3_DOMAIN_BLOCK"

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0"
    exit 1
fi

if ! ip netns list | grep -q "^${NS}[[:space:]]"; then
    echo "ERROR: Network namespace $NS does not exist."
    exit 1
fi

while ip netns exec "$NS" iptables -C FORWARD -j "$CHAIN" 2>/dev/null; do
    ip netns exec "$NS" iptables -D FORWARD -j "$CHAIN"
done

if ip netns exec "$NS" iptables -S "$CHAIN" >/dev/null 2>&1; then
    ip netns exec "$NS" iptables -F "$CHAIN"
    ip netns exec "$NS" iptables -X "$CHAIN"
    echo "Domain blocking has been removed."
else
    echo "Domain blocking is not active; nothing to remove."
fi
