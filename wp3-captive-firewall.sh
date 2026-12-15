#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

NS="$WP3_NETNS"
AP="$WP3_CLIENT_INTERFACE"

echo "Preparing WP3 captive HTTP redirection..."

ip netns exec "$NS" iptables -t nat -N WP3_CAPTIVE 2>/dev/null || true

ip netns exec "$NS" iptables -t nat -C WP3_CAPTIVE \
    -p tcp --dport 80 -j REDIRECT --to-ports 8080 2>/dev/null ||
ip netns exec "$NS" iptables -t nat -A WP3_CAPTIVE \
    -p tcp --dport 80 -j REDIRECT --to-ports 8080

ip netns exec "$NS" iptables -t nat -C PREROUTING \
    -i "$AP" -p tcp --dport 80 -j WP3_CAPTIVE 2>/dev/null ||
ip netns exec "$NS" iptables -t nat -I PREROUTING 1 \
    -i "$AP" -p tcp --dport 80 -j WP3_CAPTIVE

echo "WP3 captive HTTP redirection rules installed."
