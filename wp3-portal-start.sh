#!/bin/bash
set -euo pipefail

ROOT="/home/kali/wifipumpkin3"
# shellcheck source=wp3-network-config.sh
source "$ROOT/wp3-network-config.sh"
cd "$ROOT"

echo "Starting WP3 captive portal inside wp3-ns..."

sudo ip netns exec "$WP3_NETNS" \
    runuser -u kali -- \
    env \
      "WP3_SUBNET=$WP3_SUBNET" \
      "WP3_GATEWAY=$WP3_GATEWAY" \
      "WP3_PORTAL_PORT=8080" \
    /usr/bin/python3 "$ROOT/wp3-portal.py"
