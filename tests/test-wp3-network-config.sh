#!/usr/bin/env bash

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
LOADER="$ROOT/wp3-network-config.sh"
TMPDIR="$(mktemp -d)"
trap 'rm -rf -- "$TMPDIR"' EXIT

pass_count=0

write_config() {
  local path="$1"
  local subnet="$2"
  local gateway="$3"
  local start="$4"
  local end="$5"
  local netmask="$6"
  local broadcast="$7"

  cat >"$path" <<EOF
WP3_INTERFACE="wlan2"
UPLINK_INTERFACE="eth0"
WP3_NETNS="wp3-ns"
VETH_HOST="veth-wp3-host"
VETH_NS="veth-wp3-ns"
WP3_SSID="Zimperium-WP3-Lab"
WP3_BSSID=""
WP3_CHANNEL="11"
WP3_SUBNET="$subnet"
WP3_GATEWAY="$gateway"
WP3_NETMASK="$netmask"
WP3_BROADCAST="$broadcast"
WP3_DHCP_START="$start"
WP3_DHCP_END="$end"
TRANSIT_SUBNET="169.254.250.0/30"
TRANSIT_HOST_IP="169.254.250.1"
TRANSIT_NS_IP="169.254.250.2"
EOF
}

expect_valid() {
  local name="$1"
  local config="$2"
  local expected_subnet="$3"
  local expected_gateway_cidr="$4"
  local expected_range="$5"

  output="$(
    WP3_CONFIG_FILE="$config" bash -c '
      set -e
      source "$1"
      printf "%s|%s|%s\n" \
        "$WP3_SUBNET" "$WP3_GATEWAY_CIDR" "$WP3_DHCP_RANGE"
    ' bash "$LOADER"
  )"

  [[ "$output" == "$expected_subnet|$expected_gateway_cidr|$expected_range" ]] || {
    echo "[FAIL] $name: unexpected output: $output" >&2
    exit 1
  }
  echo "[PASS] $name"
  ((pass_count += 1))
}

expect_invalid() {
  local name="$1"
  local config="$2"
  local expected_error="$3"

  if output="$(
    WP3_CONFIG_FILE="$config" bash -c 'set -e; source "$1"' bash "$LOADER" 2>&1
  )"; then
    echo "[FAIL] $name: invalid configuration was accepted" >&2
    exit 1
  fi
  grep -Fq "$expected_error" <<<"$output" || {
    echo "[FAIL] $name: unexpected error: $output" >&2
    exit 1
  }
  echo "[PASS] $name"
  ((pass_count += 1))
}

write_config \
  "$TMPDIR/current.conf" \
  "172.16.0.0/24" \
  "172.16.0.1" \
  "172.16.0.100" \
  "172.16.0.150" \
  "255.255.255.0" \
  "172.16.0.255"
expect_valid \
  "current profile" \
  "$TMPDIR/current.conf" \
  "172.16.0.0/24" \
  "172.16.0.1/24" \
  "172.16.0.100/172.16.0.150"

write_config \
  "$TMPDIR/migrated.conf" \
  "172.16.42.0/24" \
  "172.16.42.1" \
  "172.16.42.100" \
  "172.16.42.150" \
  "255.255.255.0" \
  "172.16.42.255"
expect_valid \
  "172.16.42 profile" \
  "$TMPDIR/migrated.conf" \
  "172.16.42.0/24" \
  "172.16.42.1/24" \
  "172.16.42.100/172.16.42.150"

write_config \
  "$TMPDIR/gateway-outside.conf" \
  "172.16.42.0/24" \
  "172.16.43.1" \
  "172.16.42.100" \
  "172.16.42.150" \
  "255.255.255.0" \
  "172.16.42.255"
expect_invalid \
  "gateway outside subnet" \
  "$TMPDIR/gateway-outside.conf" \
  "WP3_GATEWAY must be inside WP3_SUBNET"

write_config \
  "$TMPDIR/gateway-in-pool.conf" \
  "172.16.42.0/24" \
  "172.16.42.100" \
  "172.16.42.100" \
  "172.16.42.150" \
  "255.255.255.0" \
  "172.16.42.255"
expect_invalid \
  "gateway inside DHCP pool" \
  "$TMPDIR/gateway-in-pool.conf" \
  "WP3_GATEWAY must not be inside the DHCP pool"

write_config \
  "$TMPDIR/reversed-pool.conf" \
  "172.16.42.0/24" \
  "172.16.42.1" \
  "172.16.42.150" \
  "172.16.42.100" \
  "255.255.255.0" \
  "172.16.42.255"
expect_invalid \
  "reversed DHCP pool" \
  "$TMPDIR/reversed-pool.conf" \
  "WP3_DHCP_START must not exceed WP3_DHCP_END"

write_config \
  "$TMPDIR/wrong-netmask.conf" \
  "172.16.42.0/24" \
  "172.16.42.1" \
  "172.16.42.100" \
  "172.16.42.150" \
  "255.240.0.0" \
  "172.16.42.255"
expect_invalid \
  "inconsistent netmask" \
  "$TMPDIR/wrong-netmask.conf" \
  "WP3_NETMASK does not match WP3_SUBNET"

cp "$TMPDIR/current.conf" "$TMPDIR/multicast-bssid.conf"
sed -i.bak \
  's/^WP3_BSSID=.*/WP3_BSSID="03:11:22:33:44:55"/' \
  "$TMPDIR/multicast-bssid.conf"
rm -f "$TMPDIR/multicast-bssid.conf.bak"
expect_invalid \
  "multicast BSSID" \
  "$TMPDIR/multicast-bssid.conf" \
  "WP3_BSSID must be a unicast address"

cp "$TMPDIR/current.conf" "$TMPDIR/invalid-bssid.conf"
sed -i.bak \
  's/^WP3_BSSID=.*/WP3_BSSID="not-a-mac"/' \
  "$TMPDIR/invalid-bssid.conf"
rm -f "$TMPDIR/invalid-bssid.conf.bak"
expect_invalid \
  "malformed BSSID" \
  "$TMPDIR/invalid-bssid.conf" \
  "WP3_BSSID must be a colon-separated MAC address"

echo
echo "Passed $pass_count network configuration tests."
