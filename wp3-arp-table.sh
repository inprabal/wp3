#!/usr/bin/env bash
#
# Read-only WP3 client inventory from neighbor, Wi-Fi station, DHCP lease and
# authorization firewall state.

set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
WP3_CONFIG_FILE="${WP3_CONFIG_FILE:-$SCRIPT_DIR/wp3-isolation.conf}"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

NAMESPACE="$WP3_NETNS"
INTERFACE="$WP3_CLIENT_INTERFACE"
RADIO_INTERFACE="$WP3_INTERFACE"
LEASE_FILE="/var/lib/misc/dnsmasq.leases"

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-arp-table.sh [options]

Options:
  --namespace NAME    WP3 network namespace (default: configured namespace)
  --interface NAME    Client-facing neighbor interface
                      (default: configured WP3 client interface)
  --radio-interface NAME
                      Wi-Fi station interface
                      (default: configured WP3 AP interface)
  --lease-file FILE   dnsmasq lease file
                      (default: /var/lib/misc/dnsmasq.leases)
  -h, --help          Show this help

This script is read-only. It does not probe clients, alter neighbor entries,
change firewall rules or modify DHCP leases.
USAGE
}

while (($#)); do
  case "$1" in
    --namespace)
      [[ $# -ge 2 ]] || {
        echo "ERROR: Missing value for --namespace." >&2
        exit 2
      }
      NAMESPACE="$2"
      shift 2
      ;;
    --interface)
      [[ $# -ge 2 ]] || {
        echo "ERROR: Missing value for --interface." >&2
        exit 2
      }
      INTERFACE="$2"
      shift 2
      ;;
    --radio-interface)
      [[ $# -ge 2 ]] || {
        echo "ERROR: Missing value for --radio-interface." >&2
        exit 2
      }
      RADIO_INTERFACE="$2"
      shift 2
      ;;
    --lease-file)
      [[ $# -ge 2 ]] || {
        echo "ERROR: Missing value for --lease-file." >&2
        exit 2
      }
      LEASE_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$EUID" -ne 0 ]]; then
  echo "ERROR: Run this script with sudo." >&2
  exit 1
fi

if [[ ! "$NAMESPACE" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "ERROR: Invalid namespace: $NAMESPACE" >&2
  exit 2
fi

if [[ ! "$INTERFACE" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "ERROR: Invalid interface name: $INTERFACE" >&2
  exit 2
fi
if [[ ! "$RADIO_INTERFACE" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "ERROR: Invalid radio interface name: $RADIO_INTERFACE" >&2
  exit 2
fi

for command in ip iw iptables awk grep sort; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "ERROR: Required command not found: $command" >&2
    exit 1
  fi
done

if ! ip netns list | awk '{print $1}' | grep -Fxq -- "$NAMESPACE"; then
  echo "ERROR: Network namespace does not exist: $NAMESPACE" >&2
  exit 1
fi

if ! ip netns exec "$NAMESPACE" ip link show "$INTERFACE" >/dev/null 2>&1; then
  echo "ERROR: Interface $INTERFACE is not present in $NAMESPACE." >&2
  exit 1
fi
if ! ip netns exec "$NAMESPACE" \
  ip link show "$RADIO_INTERFACE" >/dev/null 2>&1; then
  echo "ERROR: Radio interface $RADIO_INTERFACE is not present in $NAMESPACE." >&2
  exit 1
fi

section() {
  printf '\n========== %s ==========\n' "$1"
}

neighbor_record() {
  local client_ip="$1"

  ip netns exec "$NAMESPACE" \
    ip -4 neigh show "$client_ip" dev "$INTERFACE" |
    awk '
      {
        state = $NF
        for (i = 1; i <= NF; i++) {
          if ($i == "lladdr") {
            print $(i + 1), state
            found = 1
            exit
          }
        }
      }
      END {
        if (!found)
          print "-", state ? state : "UNKNOWN"
      }
    '
}

lease_record() {
  local client_ip="$1"

  if [[ ! -r "$LEASE_FILE" ]]; then
    printf '%s\n' "- -"
    return
  fi

  awk -v ip="$client_ip" '
    $3 == ip {
      hostname = ($4 == "" ? "-" : $4)
      print $2, hostname
      found = 1
      exit
    }
    END {
      if (!found)
        print "- -"
    }
  ' "$LEASE_FILE"
}

echo "WP3 CLIENT ADDRESS REPORT"
echo "Namespace:  $NAMESPACE"
echo "Client IF:  $INTERFACE"
echo "Radio IF:   $RADIO_INTERFACE"
echo "Lease file: $LEASE_FILE"

section "IPv4 neighbor table"
NEIGHBORS="$(
  ip netns exec "$NAMESPACE" ip -4 neigh show dev "$INTERFACE"
)"
if [[ -n "$NEIGHBORS" ]]; then
  printf '%s\n' "$NEIGHBORS"
else
  echo "No IPv4 neighbor entries."
fi

section "Associated Wi-Fi stations"
STATIONS="$(
  ip netns exec "$NAMESPACE" iw dev "$RADIO_INTERFACE" station dump |
    awk '$1 == "Station" {print $2}'
)"
if [[ -n "$STATIONS" ]]; then
  printf '%s\n' "$STATIONS"
else
  echo "No associated stations."
fi

section "Current DHCP leases"
if [[ -r "$LEASE_FILE" ]]; then
  if [[ -s "$LEASE_FILE" ]]; then
    printf '%-15s %-17s %-24s %s\n' \
      "IP" "MAC" "HOSTNAME" "EXPIRY"
    awk '{
      hostname = ($4 == "" ? "-" : $4)
      printf "%-15s %-17s %-24s %s\n", $3, $2, hostname, $1
    }' "$LEASE_FILE"
  else
    echo "DHCP lease file is empty."
  fi
else
  echo "DHCP lease file is not readable."
fi

section "Authorized clients"
if ! AUTH_RULES="$(
  ip netns exec "$NAMESPACE" iptables -S WP3_AUTH 2>&1
)"; then
  echo "WP3_AUTH is unavailable:"
  printf '%s\n' "$AUTH_RULES"
  exit 1
fi

AUTHORIZED_IPS="$(
  awk '
    $1 == "-A" && $2 == "WP3_AUTH" {
      source = ""
      target = ""
      for (i = 3; i <= NF; i++) {
        if ($i == "-s")
          source = $(i + 1)
        if ($i == "-j")
          target = $(i + 1)
      }
      if (target == "ACCEPT" &&
          source ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/32$/) {
        sub(/\/32$/, "", source)
        print source
      }
    }
  ' <<<"$AUTH_RULES" |
    sort -Vu
)"

if [[ -z "$AUTHORIZED_IPS" ]]; then
  echo "No authorized client IPs."
  exit 0
fi

printf '%-15s %-17s %-12s %-17s %-24s\n' \
  "IP" "NEIGHBOR MAC" "STATE" "LEASE MAC" "HOSTNAME"

while IFS= read -r client_ip; do
  read -r neighbor_mac neighbor_state < <(neighbor_record "$client_ip")
  read -r lease_mac hostname < <(lease_record "$client_ip")

  printf '%-15s %-17s %-12s %-17s %-24s\n' \
    "$client_ip" \
    "$neighbor_mac" \
    "$neighbor_state" \
    "$lease_mac" \
    "$hostname"
done <<<"$AUTHORIZED_IPS"
