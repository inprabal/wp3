#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

NAMESPACE="$WP3_NETNS"
CONFIG="/etc/wp3/dnsmasq.conf"
PIDFILE="/run/wp3-dnsmasq.pid"
LOGFILE="/var/log/wp3-dnsmasq.log"

echo "Starting WP3 DHCP/DNS service..."

# Confirm the namespace and AP interface exist
ip netns exec "$NAMESPACE" ip link show "$WP3_INTERFACE" >/dev/null

# Prevent duplicate instances
if ip netns exec "$NAMESPACE" pgrep -x dnsmasq >/dev/null 2>&1; then
    echo "ERROR: dnsmasq is already running in $NAMESPACE"
    exit 1
fi

# Start dnsmasq inside the WP3 network namespace
ip netns exec "$NAMESPACE" dnsmasq \
    --conf-file="$CONFIG" \
    --pid-file="$PIDFILE" \
    --log-facility="$LOGFILE"

echo "WP3 DHCP/DNS service started."
echo "DHCP range: $WP3_DHCP_START-$WP3_DHCP_END"
echo "Gateway/DNS: $WP3_GATEWAY"
