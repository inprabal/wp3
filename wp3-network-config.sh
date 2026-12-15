#!/usr/bin/env bash
#
# Shared validated WP3 network configuration loader.

WP3_NETWORK_SCRIPT_DIR="$(
  cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd
)"
WP3_CONFIG_FILE="${WP3_CONFIG_FILE:-$WP3_NETWORK_SCRIPT_DIR/wp3-isolation.conf}"

[[ -r "$WP3_CONFIG_FILE" ]] || {
  echo "ERROR: Cannot read WP3 configuration: $WP3_CONFIG_FILE" >&2
  return 1 2>/dev/null || exit 1
}

# This is a trusted local Bash configuration file.
# shellcheck disable=SC1090
source "$WP3_CONFIG_FILE"

WP3_BSSID="${WP3_BSSID:-}"
WP3_GATEWAY_INTERFACE="${WP3_GATEWAY_INTERFACE:-$WP3_INTERFACE}"
WP3_GATEWAY_MAC="${WP3_GATEWAY_MAC:-}"
WP3_ALLOW_GLOBAL_MACS="${WP3_ALLOW_GLOBAL_MACS:-false}"

required_variables=(
  WP3_INTERFACE
  UPLINK_INTERFACE
  WP3_NETNS
  VETH_HOST
  VETH_NS
  WP3_SUBNET
  WP3_GATEWAY
  WP3_DHCP_START
  WP3_DHCP_END
  WP3_SSID
  WP3_CHANNEL
  TRANSIT_SUBNET
  TRANSIT_HOST_IP
  TRANSIT_NS_IP
)

for variable in "${required_variables[@]}"; do
  [[ -n "${!variable:-}" ]] || {
    echo "ERROR: Missing $variable in $WP3_CONFIG_FILE" >&2
    return 1 2>/dev/null || exit 1
  }
done

command -v python3 >/dev/null 2>&1 || {
  echo "ERROR: python3 is required to validate WP3 network configuration." >&2
  return 1 2>/dev/null || exit 1
}

if ! derived_assignments="$(
  WP3_SUBNET="$WP3_SUBNET" \
  WP3_GATEWAY="$WP3_GATEWAY" \
  WP3_DHCP_START="$WP3_DHCP_START" \
  WP3_DHCP_END="$WP3_DHCP_END" \
  WP3_BSSID="$WP3_BSSID" \
  WP3_INTERFACE="$WP3_INTERFACE" \
  WP3_GATEWAY_INTERFACE="$WP3_GATEWAY_INTERFACE" \
  WP3_GATEWAY_MAC="$WP3_GATEWAY_MAC" \
  WP3_ALLOW_GLOBAL_MACS="$WP3_ALLOW_GLOBAL_MACS" \
  WP3_CONFIGURED_NETMASK="${WP3_NETMASK:-}" \
  WP3_CONFIGURED_BROADCAST="${WP3_BROADCAST:-}" \
  TRANSIT_SUBNET="$TRANSIT_SUBNET" \
  TRANSIT_HOST_IP="$TRANSIT_HOST_IP" \
  TRANSIT_NS_IP="$TRANSIT_NS_IP" \
  python3 - <<'PY'
import ipaddress
import os
import re
import shlex


def ipv4_network(name):
    value = os.environ[name]
    try:
        network = ipaddress.ip_network(value, strict=True)
    except ValueError as exc:
        raise SystemExit(f"ERROR: Invalid {name}: {exc}")
    if network.version != 4:
        raise SystemExit(f"ERROR: {name} must be an IPv4 network")
    return network


def ipv4_address(name):
    value = os.environ[name]
    try:
        address = ipaddress.ip_address(value)
    except ValueError as exc:
        raise SystemExit(f"ERROR: Invalid {name}: {exc}")
    if address.version != 4:
        raise SystemExit(f"ERROR: {name} must be an IPv4 address")
    return address


network = ipv4_network("WP3_SUBNET")
gateway = ipv4_address("WP3_GATEWAY")
dhcp_start = ipv4_address("WP3_DHCP_START")
dhcp_end = ipv4_address("WP3_DHCP_END")
transit = ipv4_network("TRANSIT_SUBNET")
transit_host = ipv4_address("TRANSIT_HOST_IP")
transit_ns = ipv4_address("TRANSIT_NS_IP")
bssid = os.environ["WP3_BSSID"].strip()
gateway_interface = os.environ["WP3_GATEWAY_INTERFACE"].strip()
gateway_mac = os.environ["WP3_GATEWAY_MAC"].strip()
allow_global_macs = os.environ["WP3_ALLOW_GLOBAL_MACS"].strip().lower()

if not re.fullmatch(r"[a-zA-Z0-9_.-]{1,15}", gateway_interface):
    raise SystemExit("ERROR: WP3_GATEWAY_INTERFACE must be a valid interface name")
if allow_global_macs not in {"true", "false"}:
    raise SystemExit("ERROR: WP3_ALLOW_GLOBAL_MACS must be true or false")


def normalize_mac(name, value):
    if not value:
        return "", []
    if not re.fullmatch(r"(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", value):
        raise SystemExit(f"ERROR: {name} must be a colon-separated MAC address")
    octets = [int(part, 16) for part in value.split(":")]
    if octets[0] & 1:
        raise SystemExit(f"ERROR: {name} must be a unicast address")
    if not any(octets):
        raise SystemExit(f"ERROR: {name} must not be the all-zero address")
    return ":".join(f"{octet:02X}" for octet in octets), octets


bssid, bssid_octets = normalize_mac("WP3_BSSID", bssid)
gateway_mac, gateway_mac_octets = normalize_mac(
    "WP3_GATEWAY_MAC", gateway_mac
)
split_identity = gateway_interface != os.environ["WP3_INTERFACE"]

if split_identity:
    if not bssid:
        raise SystemExit("ERROR: Split identity mode requires WP3_BSSID")
    if not gateway_mac:
        raise SystemExit("ERROR: Split identity mode requires WP3_GATEWAY_MAC")
    if bssid == gateway_mac:
        raise SystemExit(
            "ERROR: Split identity mode requires different BSSID and gateway MAC"
        )
    if (
        not bssid_octets[0] & 2 or not gateway_mac_octets[0] & 2
    ) and allow_global_macs != "true":
        raise SystemExit(
            "ERROR: Globally administered split-identity MACs require "
            "WP3_ALLOW_GLOBAL_MACS=true"
        )
elif gateway_mac:
    raise SystemExit(
        "ERROR: WP3_GATEWAY_MAC requires a distinct WP3_GATEWAY_INTERFACE"
    )

for label, address in (
    ("WP3_GATEWAY", gateway),
    ("WP3_DHCP_START", dhcp_start),
    ("WP3_DHCP_END", dhcp_end),
):
    if address not in network:
        raise SystemExit(f"ERROR: {label} must be inside WP3_SUBNET")
    if address in (network.network_address, network.broadcast_address):
        raise SystemExit(f"ERROR: {label} must be a usable host address")

if dhcp_start > dhcp_end:
    raise SystemExit("ERROR: WP3_DHCP_START must not exceed WP3_DHCP_END")
if dhcp_start <= gateway <= dhcp_end:
    raise SystemExit("ERROR: WP3_GATEWAY must not be inside the DHCP pool")
if network.overlaps(transit):
    raise SystemExit("ERROR: WP3_SUBNET must not overlap TRANSIT_SUBNET")

for label, address in (
    ("TRANSIT_HOST_IP", transit_host),
    ("TRANSIT_NS_IP", transit_ns),
):
    if address not in transit:
        raise SystemExit(f"ERROR: {label} must be inside TRANSIT_SUBNET")
    if address in (transit.network_address, transit.broadcast_address):
        raise SystemExit(f"ERROR: {label} must be a usable host address")
if transit_host == transit_ns:
    raise SystemExit("ERROR: Transit host and namespace addresses must differ")

configured_netmask = os.environ.get("WP3_CONFIGURED_NETMASK")
if configured_netmask and configured_netmask != str(network.netmask):
    raise SystemExit(
        "ERROR: WP3_NETMASK does not match WP3_SUBNET "
        f"(expected {network.netmask})"
    )

configured_broadcast = os.environ.get("WP3_CONFIGURED_BROADCAST")
if configured_broadcast and configured_broadcast != str(network.broadcast_address):
    raise SystemExit(
        "ERROR: WP3_BROADCAST does not match WP3_SUBNET "
        f"(expected {network.broadcast_address})"
    )

values = {
    "WP3_SUBNET": str(network),
    "WP3_NETWORK_ADDRESS": str(network.network_address),
    "WP3_PREFIX_LENGTH": str(network.prefixlen),
    "WP3_NETMASK": str(network.netmask),
    "WP3_BROADCAST": str(network.broadcast_address),
    "WP3_GATEWAY": str(gateway),
    "WP3_GATEWAY_CIDR": f"{gateway}/{network.prefixlen}",
    "WP3_DHCP_START": str(dhcp_start),
    "WP3_DHCP_END": str(dhcp_end),
    "WP3_DHCP_RANGE": f"{dhcp_start}/{dhcp_end}",
    "WP3_BSSID": bssid,
    "WP3_GATEWAY_INTERFACE": gateway_interface,
    "WP3_GATEWAY_MAC": gateway_mac,
    "WP3_ALLOW_GLOBAL_MACS": allow_global_macs,
    "WP3_SPLIT_IDENTITY": "true" if split_identity else "false",
    "WP3_CLIENT_INTERFACE": gateway_interface,
}

for key, value in values.items():
    print(f"{key}={shlex.quote(value)}")
PY
)"; then
  return 1 2>/dev/null || exit 1
fi

eval "$derived_assignments"
unset derived_assignments

if [[ "$WP3_SPLIT_IDENTITY" == "true" ]]; then
  for reserved_interface in \
    "$UPLINK_INTERFACE" "$VETH_HOST" "$VETH_NS" lo; do
    [[ "$WP3_GATEWAY_INTERFACE" != "$reserved_interface" ]] || {
      echo "ERROR: WP3_GATEWAY_INTERFACE conflicts with reserved interface: $reserved_interface" >&2
      return 1 2>/dev/null || exit 1
    }
  done
  for protected_interface in "${PROTECTED_INTERFACES[@]:-}"; do
    [[ "$WP3_GATEWAY_INTERFACE" != "$protected_interface" ]] || {
      echo "ERROR: WP3_GATEWAY_INTERFACE conflicts with protected interface: $protected_interface" >&2
      return 1 2>/dev/null || exit 1
    }
  done
fi

export \
  WP3_SUBNET \
  WP3_NETWORK_ADDRESS \
  WP3_PREFIX_LENGTH \
  WP3_NETMASK \
  WP3_BROADCAST \
  WP3_GATEWAY \
  WP3_GATEWAY_CIDR \
  WP3_DHCP_START \
  WP3_DHCP_END \
  WP3_DHCP_RANGE \
  WP3_BSSID \
  WP3_GATEWAY_INTERFACE \
  WP3_GATEWAY_MAC \
  WP3_ALLOW_GLOBAL_MACS \
  WP3_SPLIT_IDENTITY \
  WP3_CLIENT_INTERFACE

wp3_validate_client_ip() {
  local client_ip="${1:-}"

  WP3_CLIENT_IP="$client_ip" \
  WP3_DHCP_START="$WP3_DHCP_START" \
  WP3_DHCP_END="$WP3_DHCP_END" \
  python3 - <<'PY'
import ipaddress
import os

try:
    client = ipaddress.ip_address(os.environ["WP3_CLIENT_IP"])
except ValueError as exc:
    raise SystemExit(f"ERROR: Invalid client IP address: {exc}")

first = ipaddress.ip_address(os.environ["WP3_DHCP_START"])
last = ipaddress.ip_address(os.environ["WP3_DHCP_END"])

if client.version != 4:
    raise SystemExit("ERROR: IPv4 client addresses only")
if not first <= client <= last:
    raise SystemExit(
        f"ERROR: Client IP must be within {first}-{last}"
    )
PY
}

wp3_each_dhcp_ip() {
  WP3_DHCP_START="$WP3_DHCP_START" \
  WP3_DHCP_END="$WP3_DHCP_END" \
  python3 - <<'PY'
import ipaddress
import os

first = ipaddress.ip_address(os.environ["WP3_DHCP_START"])
last = ipaddress.ip_address(os.environ["WP3_DHCP_END"])

current = first
while current <= last:
    print(current)
    current += 1
PY
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  cat <<PROFILE
WP3 network configuration is valid.
SSID:       $WP3_SSID
BSSID:      ${WP3_BSSID:-adapter default}
Interface:  $WP3_INTERFACE
Client IF:  $WP3_CLIENT_INTERFACE
Gateway MAC:${WP3_GATEWAY_MAC:-interface default}
Namespace:  $WP3_NETNS
Subnet:     $WP3_SUBNET
Gateway:    $WP3_GATEWAY_CIDR
DHCP range: $WP3_DHCP_START-$WP3_DHCP_END
Netmask:    $WP3_NETMASK
Broadcast:  $WP3_BROADCAST
PROFILE
fi
