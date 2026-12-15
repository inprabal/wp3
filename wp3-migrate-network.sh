#!/usr/bin/env bash
#
# Migrate the WP3 client network without rebuilding isolation infrastructure.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ACTIVE_CONFIG="$SCRIPT_DIR/wp3-isolation.conf"
PROPOSED_CONFIG=""
MODE="DRY-RUN"
CONFIRMATION=""
STATE_ROOT="/var/lib/wp3-isolation/network-migrations"
WP3_CONFIG="/home/kali/.config/wifipumpkin3/config/app/config.ini"
WP3_DEFAULT_CONFIG="/usr/lib/python3/dist-packages/wifipumpkin3/data/config/app/config.ini"
DNSMASQ_CONFIG="/etc/wp3/dnsmasq.conf"
LEASE_FILE="/var/lib/misc/dnsmasq.leases"
DHCP_UI_FILE="/usr/lib/python3/dist-packages/wifipumpkin3/core/ui/dhcpConfig.py"
DHCP_UI_PATCH="$SCRIPT_DIR/wp3-dhcp-ui-configurable.patch"
AUTHORIZER="/usr/local/sbin/wp3-authorize"
AUTHORIZER_SUDOERS="/etc/sudoers.d/wp3-authorize"

usage() {
  cat <<'USAGE'
Usage:
  ./wp3-migrate-network.sh --network-config PATH
  sudo ./wp3-migrate-network.sh --network-config PATH --apply \
    --confirm MIGRATE-WP3-NETWORK

The proposed PATH must be a separate copy of wp3-isolation.conf containing
the new client subnet, gateway, DHCP range, netmask and broadcast.

Dry-run validates the proposed profile, topology and route conflicts.
Apply requires all WP3 application services to be stopped. It preserves the
network namespace, AP interface placement, veth pair and transit network.
USAGE
}

while (($#)); do
  case "$1" in
    --network-config)
      [[ $# -ge 2 ]] || { echo "ERROR: Missing config path." >&2; exit 2; }
      PROPOSED_CONFIG="$2"
      shift 2
      ;;
    --apply)
      MODE="APPLY"
      shift
      ;;
    --confirm)
      [[ $# -ge 2 ]] || { echo "ERROR: Missing confirmation." >&2; exit 2; }
      CONFIRMATION="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

[[ -n "$PROPOSED_CONFIG" ]] || {
  echo "ERROR: --network-config PATH is required." >&2
  exit 2
}
[[ -r "$PROPOSED_CONFIG" ]] || {
  echo "ERROR: Cannot read proposed config: $PROPOSED_CONFIG" >&2
  exit 1
}
PROPOSED_CONFIG="$(realpath -e -- "$PROPOSED_CONFIG")"
ACTIVE_CONFIG="$(realpath -e -- "$ACTIVE_CONFIG")"
[[ "$PROPOSED_CONFIG" != "$ACTIVE_CONFIG" ]] || {
  echo "ERROR: Use a separate proposed config; do not edit the active file first." >&2
  exit 1
}

WP3_CONFIG_FILE="$ACTIVE_CONFIG"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

CURRENT_SUBNET="$WP3_SUBNET"
CURRENT_GATEWAY="$WP3_GATEWAY"
CURRENT_GATEWAY_CIDR="$WP3_GATEWAY_CIDR"
CURRENT_INTERFACE="$WP3_INTERFACE"
CURRENT_CLIENT_INTERFACE="$WP3_CLIENT_INTERFACE"
CURRENT_NETNS="$WP3_NETNS"
CURRENT_VETH_HOST="$VETH_HOST"
CURRENT_VETH_NS="$VETH_NS"
CURRENT_TRANSIT_SUBNET="$TRANSIT_SUBNET"
CURRENT_TRANSIT_HOST_IP="$TRANSIT_HOST_IP"
CURRENT_TRANSIT_NS_IP="$TRANSIT_NS_IP"

WP3_CONFIG_FILE="$PROPOSED_CONFIG"
source "$SCRIPT_DIR/wp3-network-config.sh"

[[ "$WP3_INTERFACE" == "$CURRENT_INTERFACE" &&
   "$WP3_CLIENT_INTERFACE" == "$CURRENT_CLIENT_INTERFACE" &&
   "$WP3_NETNS" == "$CURRENT_NETNS" &&
   "$VETH_HOST" == "$CURRENT_VETH_HOST" &&
   "$VETH_NS" == "$CURRENT_VETH_NS" &&
   "$TRANSIT_SUBNET" == "$CURRENT_TRANSIT_SUBNET" &&
   "$TRANSIT_HOST_IP" == "$CURRENT_TRANSIT_HOST_IP" &&
   "$TRANSIT_NS_IP" == "$CURRENT_TRANSIT_NS_IP" ]] || {
  echo "ERROR: In-place migration cannot change interface, namespace, veth, or transit topology." >&2
  exit 1
}

[[ "$WP3_SUBNET" != "$CURRENT_SUBNET" ]] || {
  echo "ERROR: Proposed subnet is unchanged: $WP3_SUBNET" >&2
  exit 1
}

if [[ "$MODE" == "APPLY" ]]; then
  [[ $EUID -eq 0 ]] || {
    echo "ERROR: --apply must be run with sudo." >&2
    exit 1
  }
  [[ "$CONFIRMATION" == "MIGRATE-WP3-NETWORK" ]] || {
    echo "ERROR: --apply requires --confirm MIGRATE-WP3-NETWORK" >&2
    exit 1
  }
fi

require_topology() {
  ip netns list | grep -Eq "^${WP3_NETNS}([[:space:]]|$)" || {
    echo "ERROR: Namespace $WP3_NETNS does not exist." >&2
    return 1
  }
  ip link show "$VETH_HOST" >/dev/null 2>&1 || {
    echo "ERROR: Host veth $VETH_HOST does not exist." >&2
    return 1
  }
  ip netns exec "$WP3_NETNS" ip link show "$VETH_NS" >/dev/null 2>&1 || {
    echo "ERROR: Namespace veth $VETH_NS does not exist." >&2
    return 1
  }
  ip netns exec "$WP3_NETNS" ip link show "$WP3_INTERFACE" >/dev/null 2>&1 || {
    echo "ERROR: $WP3_INTERFACE is not inside $WP3_NETNS." >&2
    return 1
  }
}

check_route_conflicts() {
  local routes
  routes="$(
    {
      ip -o -4 route show table all
      ip netns exec "$WP3_NETNS" ip -o -4 route show table all
    } 2>/dev/null
  )"
  ROUTES="$routes" \
  PROPOSED_SUBNET="$WP3_SUBNET" \
  CURRENT_SUBNET="$CURRENT_SUBNET" \
  python3 - <<'PY'
import ipaddress
import os

proposed = ipaddress.ip_network(os.environ["PROPOSED_SUBNET"])
current = ipaddress.ip_network(os.environ["CURRENT_SUBNET"])
conflicts = set()

for line in os.environ["ROUTES"].splitlines():
    token = line.split(maxsplit=1)[0] if line.split() else ""
    if token in {"", "default", "broadcast", "local", "unreachable"}:
        continue
    try:
        route = ipaddress.ip_network(token, strict=False)
    except ValueError:
        continue
    if route == current:
        continue
    if proposed.overlaps(route):
        conflicts.add(str(route))

if conflicts:
    raise SystemExit(
        "ERROR: Proposed WP3 subnet overlaps existing route(s): "
        + ", ".join(sorted(conflicts))
    )
PY
}

application_services_stopped() {
  local namespace_pids

  if tmux has-session -t wp3 2>/dev/null; then
    echo "ERROR: WP3 tmux session is still running." >&2
    return 1
  fi
  namespace_pids="$(ip netns pids "$WP3_NETNS" 2>/dev/null || true)"
  if [[ -n "$namespace_pids" ]] &&
     ps -o args= -p "$(tr '\n' ',' <<<"$namespace_pids" | sed 's/,$//')" |
       grep -Eq 'wifipumpkin3|hostapd|dnsmasq|wp3-portal\.py|mitmdump'; then
    echo "ERROR: WP3 application services are still running in $WP3_NETNS." >&2
    return 1
  fi
}

check_dhcp_ui_patch() {
  [[ -f "$DHCP_UI_FILE" ]] || {
    echo "ERROR: WP3 DHCP UI file is missing: $DHCP_UI_FILE" >&2
    return 1
  }
  [[ -r "$DHCP_UI_PATCH" ]] || {
    echo "ERROR: WP3 DHCP UI patch is missing: $DHCP_UI_PATCH" >&2
    return 1
  }

  if patch --dry-run --forward --batch -p1 -d / \
      <"$DHCP_UI_PATCH" >/dev/null 2>&1; then
    echo "[CHANGE] Configurable WP3 DHCP UI patch is ready to apply."
    DHCP_UI_PATCH_REQUIRED=true
  elif patch --dry-run --reverse --batch -p1 -d / \
      <"$DHCP_UI_PATCH" >/dev/null 2>&1; then
    echo "[OK] Configurable WP3 DHCP UI patch is already applied."
    DHCP_UI_PATCH_REQUIRED=false
  else
    echo "ERROR: Configurable WP3 DHCP UI patch does not apply cleanly." >&2
    return 1
  fi
}

echo "WP3 in-place network migration"
echo "Mode:              $MODE"
echo "Active config:     $ACTIVE_CONFIG"
echo "Proposed config:   $PROPOSED_CONFIG"
echo "Current network:   $CURRENT_SUBNET"
echo "Proposed network:  $WP3_SUBNET"
echo "Current gateway:   $CURRENT_GATEWAY_CIDR"
echo "Proposed gateway:  $WP3_GATEWAY_CIDR"
echo "Proposed DHCP:     $WP3_DHCP_START-$WP3_DHCP_END"
echo "Preserved:         $WP3_NETNS, $WP3_INTERFACE, $VETH_HOST, $VETH_NS"

if [[ $EUID -eq 0 ]]; then
  require_topology
  check_route_conflicts
  check_dhcp_ui_patch
elif [[ "$MODE" == "DRY-RUN" ]]; then
  echo "[INFO] Run the dry-run with sudo to include live topology and route checks."
fi

"$SCRIPT_DIR/wp3-provision-fixed-network.sh" \
  --network-config "$PROPOSED_CONFIG" \
  --wp3-config "$WP3_CONFIG" \
  --wp3-default-config "$WP3_DEFAULT_CONFIG" \
  --dnsmasq-config "$DNSMASQ_CONFIG"
"$SCRIPT_DIR/wp3-install-portal-authorizer.sh"

if [[ "$MODE" == "DRY-RUN" ]]; then
  echo
  echo "DRY RUN COMPLETE. No state was changed."
  echo "Before apply, stop WP3 with: bash $SCRIPT_DIR/wp3-stop.sh"
  exit 0
fi

application_services_stopped

timestamp="$(date '+%Y%m%d-%H%M%S')"
SNAPSHOT_DIR="$STATE_ROOT/$timestamp"
install -d -o root -g root -m 0700 "$SNAPSHOT_DIR"

snapshot_file() {
  local source="$1"
  local name="$2"
  if [[ -e "$source" ]]; then
    cp -a -- "$source" "$SNAPSHOT_DIR/$name"
  fi
}

snapshot_file "$ACTIVE_CONFIG" wp3-isolation.conf
snapshot_file "$WP3_CONFIG" active-config.ini
snapshot_file "$WP3_DEFAULT_CONFIG" default-config.ini
snapshot_file "$DNSMASQ_CONFIG" dnsmasq.conf
snapshot_file "$LEASE_FILE" dnsmasq.leases
snapshot_file "$DHCP_UI_FILE" dhcpConfig.py
snapshot_file "$AUTHORIZER" wp3-authorize
snapshot_file "$AUTHORIZER_SUDOERS" wp3-authorize.sudoers
ip -details address show >"$SNAPSHOT_DIR/host-addresses.txt"
ip route show table all >"$SNAPSHOT_DIR/host-routes.txt"
ip netns exec "$WP3_NETNS" ip -details address show \
  >"$SNAPSHOT_DIR/namespace-addresses.txt"
ip netns exec "$WP3_NETNS" ip route show table all \
  >"$SNAPSHOT_DIR/namespace-routes.txt"
ip netns exec "$WP3_NETNS" iptables-save >"$SNAPSHOT_DIR/namespace-iptables.save"

rollback_required=true
restore_snapshot() {
  local status=$?
  set +e
  if [[ "$rollback_required" == true ]]; then
    echo "ERROR: Migration failed; restoring snapshot $SNAPSHOT_DIR" >&2
    cp -a -- "$SNAPSHOT_DIR/wp3-isolation.conf" "$ACTIVE_CONFIG"
    cp -a -- "$SNAPSHOT_DIR/active-config.ini" "$WP3_CONFIG"
    cp -a -- "$SNAPSHOT_DIR/default-config.ini" "$WP3_DEFAULT_CONFIG"
    cp -a -- "$SNAPSHOT_DIR/dhcpConfig.py" "$DHCP_UI_FILE"
    if [[ -e "$SNAPSHOT_DIR/wp3-authorize" ]]; then
      cp -a -- "$SNAPSHOT_DIR/wp3-authorize" "$AUTHORIZER"
    else
      rm -f -- "$AUTHORIZER"
    fi
    if [[ -e "$SNAPSHOT_DIR/wp3-authorize.sudoers" ]]; then
      cp -a -- "$SNAPSHOT_DIR/wp3-authorize.sudoers" "$AUTHORIZER_SUDOERS"
    else
      rm -f -- "$AUTHORIZER_SUDOERS"
    fi
    [[ ! -e "$SNAPSHOT_DIR/dnsmasq.conf" ]] ||
      cp -a -- "$SNAPSHOT_DIR/dnsmasq.conf" "$DNSMASQ_CONFIG"
    [[ -e "$SNAPSHOT_DIR/dnsmasq.conf" ]] ||
      rm -f -- "$DNSMASQ_CONFIG"
    if [[ -e "$SNAPSHOT_DIR/dnsmasq.leases" ]]; then
      cp -a -- "$SNAPSHOT_DIR/dnsmasq.leases" "$LEASE_FILE"
    else
      rm -f -- "$LEASE_FILE"
    fi
    ip netns exec "$WP3_NETNS" ip addr del "$WP3_GATEWAY_CIDR" \
      dev "$WP3_CLIENT_INTERFACE" 2>/dev/null || true
    ip netns exec "$WP3_NETNS" ip addr replace "$CURRENT_GATEWAY_CIDR" \
      dev "$WP3_CLIENT_INTERFACE"
    ip route replace "$CURRENT_SUBNET" via "$CURRENT_TRANSIT_NS_IP" \
      dev "$VETH_HOST"
    ip route del "$WP3_SUBNET" via "$TRANSIT_NS_IP" \
      dev "$VETH_HOST" 2>/dev/null || true
    ip netns exec "$WP3_NETNS" iptables-restore \
      <"$SNAPSHOT_DIR/namespace-iptables.save"
    echo "Snapshot restored. Application services remain stopped." >&2
  fi
  exit "$status"
}
trap restore_snapshot ERR

"$SCRIPT_DIR/wp3-provision-fixed-network.sh" \
  --apply \
  --network-config "$PROPOSED_CONFIG" \
  --wp3-config "$WP3_CONFIG" \
  --wp3-default-config "$WP3_DEFAULT_CONFIG" \
  --dnsmasq-config "$DNSMASQ_CONFIG"
"$SCRIPT_DIR/wp3-install-portal-authorizer.sh" --apply

if [[ "$DHCP_UI_PATCH_REQUIRED" == true ]]; then
  patch --forward --batch --backup --version-control=numbered \
    -p1 -d / <"$DHCP_UI_PATCH"
fi

install -o root -g root -m 0644 "$PROPOSED_CONFIG" "$ACTIVE_CONFIG"

ip netns exec "$WP3_NETNS" ip addr del "$CURRENT_GATEWAY_CIDR" \
  dev "$WP3_CLIENT_INTERFACE"
ip netns exec "$WP3_NETNS" ip addr add "$WP3_GATEWAY_CIDR" \
  dev "$WP3_CLIENT_INTERFACE"
ip route replace "$WP3_SUBNET" via "$TRANSIT_NS_IP" dev "$VETH_HOST"
ip route del "$CURRENT_SUBNET" via "$CURRENT_TRANSIT_NS_IP" \
  dev "$VETH_HOST" 2>/dev/null || true

if ip netns exec "$WP3_NETNS" iptables -S WP3_AUTH >/dev/null 2>&1; then
  ip netns exec "$WP3_NETNS" iptables -F WP3_AUTH
  ip netns exec "$WP3_NETNS" iptables -A WP3_AUTH -j DROP
fi
for table_chain in \
  "filter WP3_PORTAL_INPUT" \
  "filter WP3_MITM_INPUT" \
  "filter WP3_MITM_QUIC" \
  "nat WP3_CAPTIVE" \
  "nat WP3_MITM"; do
  read -r table chain <<<"$table_chain"
  ip netns exec "$WP3_NETNS" iptables -t "$table" -F "$chain" \
    2>/dev/null || true
done

rm -f -- "$LEASE_FILE"

require_topology
ip netns exec "$WP3_NETNS" ip -4 addr show dev "$WP3_CLIENT_INTERFACE" |
  grep -Fq "$WP3_GATEWAY_CIDR"
ip route show "$WP3_SUBNET" |
  grep -Fq "via $TRANSIT_NS_IP dev $VETH_HOST"

rollback_required=false
trap - ERR

echo
echo "MIGRATION COMPLETE."
echo "Snapshot: $SNAPSHOT_DIR"
echo "Application services remain stopped."
echo "Next: review $ACTIVE_CONFIG, then run bash $SCRIPT_DIR/wp3-start.sh"
