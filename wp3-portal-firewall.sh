#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

NS="$WP3_NETNS"
AP="$WP3_CLIENT_INTERFACE"
PORTAL_IP="$WP3_GATEWAY"

echo "Allowing access to WP3 captive portal..."

ip netns exec "$NS" iptables -C INPUT \
    -i "$AP" -s "$WP3_SUBNET" \
    -d "$PORTAL_IP" -p tcp --dport 8080 \
    -j ACCEPT 2>/dev/null ||
ip netns exec "$NS" iptables -A INPUT \
    -i "$AP" -s "$WP3_SUBNET" \
    -d "$PORTAL_IP" -p tcp --dport 8080 \
    -j ACCEPT

echo "Captive portal access rule prepared."
