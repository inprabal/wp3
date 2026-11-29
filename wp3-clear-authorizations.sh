#!/usr/bin/env bash

set -euo pipefail

NS="wp3-ns"
UPLINK="veth-wp3-ns"
POOL_PREFIX="172.16.0"
POOL_FIRST=100
POOL_LAST=150

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0"
    exit 1
fi

if ! ip netns list | grep -q "^${NS}[[:space:]]"; then
    echo "ERROR: Network namespace $NS does not exist."
    exit 1
fi

if ! ip netns exec "$NS" iptables -S WP3_AUTH >/dev/null 2>&1; then
    echo "ERROR: WP3_AUTH chain does not exist in namespace $NS."
    exit 1
fi

has_captive_chain=false
if ip netns exec "$NS" iptables -t nat -S WP3_CAPTIVE >/dev/null 2>&1; then
    has_captive_chain=true
fi

filter_count=0
nat_count=0

echo "Removing all WP3 client authorizations..."

for host in $(seq "$POOL_FIRST" "$POOL_LAST"); do
    client="${POOL_PREFIX}.${host}"

    while ip netns exec "$NS" iptables -C WP3_AUTH \
        -s "$client/32" -o "$UPLINK" -j ACCEPT 2>/dev/null; do
        ip netns exec "$NS" iptables -D WP3_AUTH \
            -s "$client/32" -o "$UPLINK" -j ACCEPT
        ((filter_count += 1))
    done

    if [[ "$has_captive_chain" == true ]]; then
        while ip netns exec "$NS" iptables -t nat -C WP3_CAPTIVE \
            -s "$client/32" -j RETURN 2>/dev/null; do
            ip netns exec "$NS" iptables -t nat -D WP3_CAPTIVE \
                -s "$client/32" -j RETURN
            ((nat_count += 1))
        done
    fi
done

echo "WP3_AUTH: removed $filter_count authorised-client rule(s)."

if [[ "$has_captive_chain" == true ]]; then
    echo "WP3_CAPTIVE: removed $nat_count authorised-client bypass rule(s)."
else
    echo "WP3_CAPTIVE chain is absent; no captive bypass rules exist to remove."
fi

echo "All WP3 client authorizations have been cleared."
