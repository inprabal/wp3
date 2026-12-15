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

expect_split_valid() {
  local name="$1"
  local config="$2"

  output="$(
    WP3_CONFIG_FILE="$config" bash -c '
      set -e
      source "$1"
      printf "%s|%s|%s|%s\n" \
        "$WP3_SPLIT_IDENTITY" \
        "$WP3_CLIENT_INTERFACE" \
        "$WP3_BSSID" \
        "$WP3_GATEWAY_MAC"
    ' bash "$LOADER"
  )"

  [[ "$output" == "true|br-wp3|02:11:22:33:44:55|02:AA:BB:CC:DD:EE" ||
     "$output" == "true|br-wp3|00:1A:2B:3C:4D:5E|00:13:37:AA:B1:80" ]] || {
    echo "[FAIL] $name: unexpected output: $output" >&2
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

cp "$TMPDIR/current.conf" "$TMPDIR/local-split.conf"
cat >>"$TMPDIR/local-split.conf" <<'EOF'
WP3_BSSID="02:11:22:33:44:55"
WP3_GATEWAY_INTERFACE="br-wp3"
WP3_GATEWAY_MAC="02:AA:BB:CC:DD:EE"
EOF
expect_split_valid "local split identity" "$TMPDIR/local-split.conf"

cp "$TMPDIR/current.conf" "$TMPDIR/global-split.conf"
cat >>"$TMPDIR/global-split.conf" <<'EOF'
WP3_BSSID="00:1a:2b:3c:4d:5e"
WP3_GATEWAY_INTERFACE="br-wp3"
WP3_GATEWAY_MAC="00:13:37:aa:b1:80"
EOF
expect_invalid \
  "global split identity without opt-in" \
  "$TMPDIR/global-split.conf" \
  "WP3_ALLOW_GLOBAL_MACS=true"

echo 'WP3_ALLOW_GLOBAL_MACS="true"' >>"$TMPDIR/global-split.conf"
expect_split_valid "global split identity with opt-in" "$TMPDIR/global-split.conf"

cp "$TMPDIR/current.conf" "$TMPDIR/missing-gateway-mac.conf"
cat >>"$TMPDIR/missing-gateway-mac.conf" <<'EOF'
WP3_BSSID="02:11:22:33:44:55"
WP3_GATEWAY_INTERFACE="br-wp3"
EOF
expect_invalid \
  "split identity without gateway MAC" \
  "$TMPDIR/missing-gateway-mac.conf" \
  "Split identity mode requires WP3_GATEWAY_MAC"

cp "$TMPDIR/local-split.conf" "$TMPDIR/same-macs.conf"
sed -i.bak \
  's/WP3_GATEWAY_MAC=.*/WP3_GATEWAY_MAC="02:11:22:33:44:55"/' \
  "$TMPDIR/same-macs.conf"
rm -f "$TMPDIR/same-macs.conf.bak"
expect_invalid \
  "split identity with identical MACs" \
  "$TMPDIR/same-macs.conf" \
  "requires different BSSID and gateway MAC"

cp "$TMPDIR/local-split.conf" "$TMPDIR/invalid-interface.conf"
sed -i.bak \
  's/WP3_GATEWAY_INTERFACE=.*/WP3_GATEWAY_INTERFACE="bridge name too long"/' \
  "$TMPDIR/invalid-interface.conf"
rm -f "$TMPDIR/invalid-interface.conf.bak"
expect_invalid \
  "invalid gateway interface" \
  "$TMPDIR/invalid-interface.conf" \
  "WP3_GATEWAY_INTERFACE must be a valid interface name"

cp "$TMPDIR/local-split.conf" "$TMPDIR/reserved-interface.conf"
sed -i.bak \
  's/WP3_GATEWAY_INTERFACE=.*/WP3_GATEWAY_INTERFACE="eth0"/' \
  "$TMPDIR/reserved-interface.conf"
rm -f "$TMPDIR/reserved-interface.conf.bak"
expect_invalid \
  "reserved gateway interface" \
  "$TMPDIR/reserved-interface.conf" \
  "conflicts with reserved interface: eth0"

echo
echo "Passed $pass_count network configuration tests."
