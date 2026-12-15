#!/usr/bin/env bash

set -euo pipefail

ROOT="${WP3_ROOT:-/home/kali/wifipumpkin3}"
# shellcheck source=wp3-network-config.sh
source "$ROOT/wp3-network-config.sh"
NS="$WP3_NETNS"
UPLINK="$VETH_NS"
PROXY_STATE_DIR="$ROOT/mitmproxy/.state"
PROXY_MARKER="$PROXY_STATE_DIR/mode-active"
PROXY_LOCK="$PROXY_STATE_DIR/mode.lock"
PROXY_FIREWALL="$ROOT/mitmproxy/wp3-mitmproxy-firewall.sh"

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
proxy_state_present=false
mapfile -t CLIENTS < <(wp3_each_dhcp_ip)

if [[ -f "$PROXY_MARKER" ]]; then
    proxy_state_present=true
else
    for client in "${CLIENTS[@]}"; do

        if ip netns exec "$NS" iptables -t nat -C WP3_MITM \
               -s "$client/32" -p tcp --dport 80 \
               -j REDIRECT --to-ports 8081 2>/dev/null ||
           ip netns exec "$NS" iptables -C WP3_MITM_INPUT \
               -i "$WP3_CLIENT_INTERFACE" -s "$client/32" -p tcp --dport 8081 \
               -m conntrack --ctorigdstport 80 -j ACCEPT 2>/dev/null ||
           ip netns exec "$NS" iptables -t nat -C WP3_MITM \
               -s "$client/32" -p tcp --dport 443 \
               -j REDIRECT --to-ports 8081 2>/dev/null ||
           ip netns exec "$NS" iptables -C WP3_MITM_INPUT \
               -i "$WP3_CLIENT_INTERFACE" -s "$client/32" -p tcp --dport 8081 \
               -m conntrack --ctorigdstport 443 -j ACCEPT 2>/dev/null ||
           ip netns exec "$NS" iptables -C WP3_MITM_QUIC \
               -i "$WP3_CLIENT_INTERFACE" -s "$client/32" -p udp --dport 443 \
               -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; then
            proxy_state_present=true
            break
        fi
    done
fi

echo "Removing all WP3 client authorizations..."

if [[ "$proxy_state_present" == true ]]; then
    if [[ ! -x "$PROXY_FIREWALL" ]]; then
        echo "ERROR: Proxy routing exists but its firewall helper is unavailable." >&2
        exit 1
    fi

    exec 9>"$PROXY_LOCK"
    if ! flock -w 3 -x 9; then
        echo "ERROR: Timed out waiting for the proxy-mode lifecycle lock." >&2
        exit 1
    fi

    "$PROXY_FIREWALL" disable-all-clients --apply
fi

for client in "${CLIENTS[@]}"; do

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
