#!/bin/bash
set -euo pipefail

CLIENT="${1:-}"
ROOT="${WP3_ROOT:-/home/kali/wifipumpkin3}"
# shellcheck source=wp3-network-config.sh
source "$ROOT/wp3-network-config.sh"
NS="$WP3_NETNS"
PROXY_STATE_DIR="$ROOT/mitmproxy/.state"
PROXY_MARKER="$PROXY_STATE_DIR/mode-active"
PROXY_LOCK="$PROXY_STATE_DIR/mode.lock"
PROXY_FIREWALL="$ROOT/mitmproxy/wp3-mitmproxy-firewall.sh"
AUTH_ADDED=0
CAPTIVE_ADDED=0
PROXY_ENABLED=0

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0 <client-ip>"
    exit 1
fi

if [[ -z "$CLIENT" ]]; then
    echo "Usage: $0 <client-ip>"
    exit 1
fi

wp3_validate_client_ip "$CLIENT"

# Insert the authorised client after the nine destination blocks.
# The final rule in WP3_AUTH is DROP.
if ! ip netns exec "$NS" iptables -C WP3_AUTH \
    -s "$CLIENT/32" -o "$VETH_NS" -j ACCEPT 2>/dev/null; then
    ip netns exec "$NS" iptables -I WP3_AUTH 10 \
        -s "$CLIENT/32" -o "$VETH_NS" -j ACCEPT
    AUTH_ADDED=1
fi

# Exempt this authorised client from captive HTTP redirection.
if ! ip netns exec "$NS" iptables -t nat -C WP3_CAPTIVE \
    -s "$CLIENT/32" -j RETURN 2>/dev/null; then
    ip netns exec "$NS" iptables -t nat -I WP3_CAPTIVE 1 \
        -s "$CLIENT/32" -j RETURN
    CAPTIVE_ADDED=1
fi

rollback_authorization() {
    if (( CAPTIVE_ADDED )); then
        ip netns exec "$NS" iptables -t nat -D WP3_CAPTIVE \
            -s "$CLIENT/32" -j RETURN 2>/dev/null || true
    fi
    if (( AUTH_ADDED )); then
        ip netns exec "$NS" iptables -D WP3_AUTH \
            -s "$CLIENT/32" -o "$VETH_NS" -j ACCEPT 2>/dev/null || true
    fi
}

if [[ -f "$PROXY_MARKER" ]]; then
    if [[ ! -x "$PROXY_FIREWALL" ]]; then
        rollback_authorization
        echo "ERROR: Proxy mode is active but its firewall helper is unavailable." >&2
        exit 1
    fi

    exec 9>"$PROXY_LOCK"
    if ! flock -w 3 -x 9; then
        rollback_authorization
        echo "ERROR: Timed out waiting for the proxy-mode lifecycle lock." >&2
        exit 1
    fi

    if [[ -f "$PROXY_MARKER" ]] &&
       ! "$PROXY_FIREWALL" enable-client "$CLIENT" --apply; then
        rollback_authorization
        echo "ERROR: HTTP+HTTPS proxy routing failed; client authorization was rolled back." >&2
        exit 1
    elif [[ -f "$PROXY_MARKER" ]]; then
        PROXY_ENABLED=1
    fi
fi

if (( PROXY_ENABLED )); then
    echo "Client $CLIENT authorised for HTTP and HTTPS interception."
else
    echo "Client $CLIENT authorised."
fi
