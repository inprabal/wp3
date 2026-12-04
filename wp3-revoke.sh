#!/usr/bin/env bash

set -euo pipefail

NS="wp3-ns"
CLIENT="${1:-}"
ROOT="${WP3_ROOT:-/home/kali/wifipumpkin3}"
PROXY_STATE_DIR="$ROOT/mitmproxy/.state"
PROXY_MARKER="$PROXY_STATE_DIR/mode-active"
PROXY_LOCK="$PROXY_STATE_DIR/mode.lock"
PROXY_FIREWALL="$ROOT/mitmproxy/wp3-mitmproxy-firewall.sh"

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0 <client-ip>"
    exit 1
fi

if [[ -z "$CLIENT" ]]; then
    echo "Usage: sudo $0 <client-ip>"
    echo "Example: sudo $0 172.16.0.105"
    exit 1
fi

# Validate that the client belongs to the WP3 DHCP pool.
python3 - "$CLIENT" <<'PY'
import ipaddress
import sys

try:
    ip = ipaddress.ip_address(sys.argv[1])
except ValueError:
    raise SystemExit("Invalid IP address")

if ip.version != 4:
    raise SystemExit("IPv4 addresses only")

if not ipaddress.ip_address("172.16.0.100") <= ip <= ipaddress.ip_address("172.16.0.150"):
    raise SystemExit("IP must be within 172.16.0.100-172.16.0.150")
PY

if ! ip netns list | grep -q "^${NS}\b"; then
    echo "ERROR: Network namespace $NS does not exist."
    exit 1
fi

# Verify both chains exist.
ip netns exec "$NS" iptables -S WP3_AUTH >/dev/null
ip netns exec "$NS" iptables -t nat -S WP3_CAPTIVE >/dev/null

remove_rule() {
    local table="$1"
    local chain="$2"
    shift 2

    local count=0

    while ip netns exec "$NS" iptables -t "$table" -C "$chain" "$@" 2>/dev/null; do
        ip netns exec "$NS" iptables -t "$table" -D "$chain" "$@"
        ((count += 1))
    done

    echo "$chain: removed $count matching rule(s)"
}

echo "Revoking WP3 authorization for $CLIENT..."

if [[ -f "$PROXY_MARKER" ]] ||
   ip netns exec "$NS" iptables -t nat -C WP3_MITM \
       -s "$CLIENT/32" -p tcp --dport 80 \
       -j REDIRECT --to-ports 8081 2>/dev/null ||
   ip netns exec "$NS" iptables -C WP3_MITM_INPUT \
       -i wlan2 -s "$CLIENT/32" -p tcp --dport 8081 \
       -m conntrack --ctorigdstport 80 -j ACCEPT 2>/dev/null ||
   ip netns exec "$NS" iptables -t nat -C WP3_MITM \
       -s "$CLIENT/32" -p tcp --dport 443 \
       -j REDIRECT --to-ports 8081 2>/dev/null ||
   ip netns exec "$NS" iptables -C WP3_MITM_INPUT \
       -i wlan2 -s "$CLIENT/32" -p tcp --dport 8081 \
       -m conntrack --ctorigdstport 443 -j ACCEPT 2>/dev/null ||
   ip netns exec "$NS" iptables -C WP3_MITM_QUIC \
       -i wlan2 -s "$CLIENT/32" -p udp --dport 443 \
       -j REJECT --reject-with icmp-port-unreachable 2>/dev/null; then
    if [[ ! -x "$PROXY_FIREWALL" ]]; then
        echo "ERROR: Proxy routing exists but its firewall helper is unavailable." >&2
        exit 1
    fi

    exec 9>"$PROXY_LOCK"
    if ! flock -w 3 -x 9; then
        echo "ERROR: Timed out waiting for the proxy-mode lifecycle lock." >&2
        exit 1
    fi
    "$PROXY_FIREWALL" disable-client "$CLIENT" --apply
fi

remove_rule filter WP3_AUTH \
    -s "$CLIENT/32" -o veth-wp3-ns -j ACCEPT

remove_rule nat WP3_CAPTIVE \
    -s "$CLIENT/32" -j RETURN

echo "Authorization revoked for $CLIENT."
echo "The client must complete the captive portal again."
