#!/usr/bin/env bash
# WP3 complete service and firewall startup
# Does not modify host isolation infrastructure.

set -euo pipefail

ROOT="/home/kali/wifipumpkin3"
# shellcheck source=wp3-network-config.sh
source "$ROOT/wp3-network-config.sh"
NS="$WP3_NETNS"
AP="$WP3_INTERFACE"
CLIENT="$WP3_CLIENT_INTERFACE"
LOGDIR="/var/log/wp3"
PROXY_MODE="portal"
PROXY_RULE_MODE="none"
PROXY_MODE_HELPER="$ROOT/mitmproxy/wp3-mitmproxy-mode.sh"

if [[ $# -gt 2 ]] || [[ $# -ge 1 && "$1" != "mitmproxy" ]]; then
    echo "Usage: bash $0 [mitmproxy [throttle|response-modifier|none]]"
    exit 2
fi
if [[ "${1:-}" == "mitmproxy" ]]; then
    PROXY_MODE="mitmproxy"
    PROXY_RULE_MODE="${2:-throttle}"
    case "$PROXY_RULE_MODE" in
        throttle|response-modifier|none)
            ;;
        *)
            echo "ERROR: Unsupported mitmproxy rule mode: $PROXY_RULE_MODE" >&2
            echo "Usage: bash $0 [mitmproxy [throttle|response-modifier|none]]" >&2
            exit 2
            ;;
    esac
fi

if [[ $EUID -eq 0 ]]; then
    echo "Run as kali: bash ~/wifipumpkin3/wp3-start.sh"
    exit 1
fi

capture() {
    echo
    echo "===== $1 snapshot ====="
    "$ROOT/wp3-capture-baseline.sh" || {
        echo "ERROR: Snapshot failed."
        exit 1
    }
}

capture "BEFORE START"
sudo -v

if [[ "$PROXY_MODE" == "portal" ]] &&
   { sudo test -f "$ROOT/mitmproxy/.state/mode-active" ||
     sudo env WP3_MITMPROXY_HOST=0.0.0.0 \
         "$ROOT/mitmproxy/wp3-mitmproxy-control.sh" status >/dev/null 2>&1 ||
     sudo ip netns exec "$NS" iptables -S WP3_MITM_INPUT >/dev/null 2>&1 ||
     sudo ip netns exec "$NS" iptables -S WP3_MITM_QUIC >/dev/null 2>&1 ||
     sudo ip netns exec "$NS" iptables -t nat -C PREROUTING \
         -i "$CLIENT" -p tcp --dport 443 -j WP3_MITM 2>/dev/null ||
     sudo ip netns exec "$NS" iptables -t nat -S WP3_MITM 2>/dev/null |
         grep -q -- '--to-ports 8081'; }; then
    echo "ERROR: mitmproxy runtime state is already active."
    echo "Run bash $ROOT/wp3-stop.sh before starting portal-only mode."
    exit 1
fi

sudo ip netns list | grep -q "^${NS}[[:space:]]" || {
    echo "ERROR: Namespace $NS does not exist."
    exit 1
}

sudo ip netns exec "$NS" ip link show "$AP" >/dev/null 2>&1 || {
    echo "ERROR: $AP is unavailable inside $NS."
    exit 1
}

sudo "$ROOT/wp3-identity-topology.sh" prepare --apply

sudo install -d -o kali -g kali "$LOGDIR"


echo
echo "Starting WP3 tmux session..."

if ! sudo tmux has-session -t wp3 2>/dev/null; then
    sudo tmux new-session -d -s wp3 \
        "ip netns exec $NS env HOME=/home/kali /usr/bin/wifipumpkin3 -i $AP"

    sudo tmux pipe-pane -o -t wp3 \
        "cat >> /var/log/wp3/wifipumpkin3.log"
fi

echo
echo "=================================================="
echo "Attach to WP3 console."
echo "Type: start"
echo "Wait until the AP has started successfully."
echo "Then detach using: Ctrl+B, followed by D"
echo "=================================================="
read -r -p "Press ENTER when ready to attach to WP3..."

sudo tmux attach-session -t wp3

echo
echo "Reconciling and checking client gateway interface..."

sudo "$ROOT/wp3-identity-topology.sh" reconcile --apply

if ! sudo ip netns exec "$NS" ip -4 addr show dev "$CLIENT" |
    grep -Fq "$WP3_GATEWAY_CIDR"; then
    echo "ERROR: Gateway address $WP3_GATEWAY_CIDR not found on $CLIENT."
    echo "Firewall initialization aborted."
    exit 1
fi

echo
echo "Starting DHCP/DNS..."

if ! sudo ip netns exec "$NS" pgrep -x dnsmasq >/dev/null 2>&1; then
    sudo bash "$ROOT/wp3-dnsmasq-start.sh"
else
    echo "dnsmasq already running."
fi


echo
echo "Applying persistent runtime firewall policy..."

# 1. Permit established return traffic to namespace services.
sudo ip netns exec "$NS" iptables -C INPUT \
    -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null ||
sudo ip netns exec "$NS" iptables -I INPUT 1 \
    -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

echo "Installing AP services firewall..."
sudo bash "$ROOT/wp3-ap-services-firewall.sh"

# 2. Captive HTTP redirection.
sudo bash "$ROOT/wp3-captive-firewall.sh"

# 3. Explicit portal access.
sudo bash "$ROOT/wp3-portal-firewall.sh"

# 4. Authorised-client forwarding policy.
sudo bash "$ROOT/wp3-internet-firewall.sh"

# 5. Empty mitmproxy base chain for both portal-only and proxy modes.
sudo "$ROOT/mitmproxy/wp3-mitmproxy-firewall.sh" apply --apply

echo
echo "Starting Flask captive portal..."

if ! pgrep -f '^/usr/bin/python3 /home/kali/wifipumpkin3/wp3-portal.py$' >/dev/null 2>&1; then
    printf -v portal_command '%q ' \
        nohup ip netns exec "$NS" runuser -u kali -- env \
        "WP3_SUBNET=$WP3_SUBNET" \
        "WP3_GATEWAY=$WP3_GATEWAY" \
        "WP3_PORTAL_PORT=8080" \
        /usr/bin/python3 "$ROOT/wp3-portal.py"
    sudo sh -c "$portal_command >> /var/log/wp3/portal.log 2>&1 </dev/null &"
else
    echo "Flask portal already running."
fi

sleep 3

if [[ "$PROXY_MODE" == "mitmproxy" ]]; then
    echo
    echo "Starting protected per-client HTTP+HTTPS mitmproxy mode..."
    echo "Behavior mode: $PROXY_RULE_MODE"
    if ! sudo "$PROXY_MODE_HELPER" start "$PROXY_RULE_MODE"; then
        echo "ERROR: mitmproxy mode failed to start."
        echo "Captive portal services remain in safe portal-only mode."
        exit 1
    fi
else
    echo
    echo "Portal-only mode selected; mitmproxy was not started."
fi

echo
echo "===== FIREWALL VERIFICATION ====="
sudo ip netns exec "$NS" iptables -S INPUT
sudo ip netns exec "$NS" iptables -S FORWARD
sudo ip netns exec "$NS" iptables -S WP3_AUTH
sudo ip netns exec "$NS" iptables -t nat -S

echo
echo "===== PROCESS STATUS ====="
pgrep -a -f 'wifipumpkin3|hostapd|wp3-portal.py' || true

echo
echo "===== DNSMASQ STATUS ====="
sudo ip netns exec "$NS" pgrep -a dnsmasq || true

capture "AFTER START"

echo
echo "WP3 startup and firewall initialization completed."
echo "Mode: $PROXY_MODE"
if [[ "$PROXY_MODE" == "mitmproxy" ]]; then
    echo "Behavior mode: $PROXY_RULE_MODE"
fi
echo "Host isolation infrastructure was not modified."
