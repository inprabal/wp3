#!/usr/bin/env bash

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PROVISIONER="$ROOT/wp3-provision-fixed-network.sh"
TMPDIR="$(mktemp -d)"
trap 'rm -rf -- "$TMPDIR"' EXIT

cat >"$TMPDIR/network.conf" <<'EOF'
WP3_INTERFACE="wlan2"
UPLINK_INTERFACE="eth0"
WP3_NETNS="wp3-ns"
VETH_HOST="veth-wp3-host"
VETH_NS="veth-wp3-ns"
WP3_SSID="Zimperium-WP3-Lab"
WP3_BSSID="02:11:22:33:44:55"
WP3_CHANNEL="11"
WP3_SUBNET="172.16.42.0/24"
WP3_GATEWAY="172.16.42.1"
WP3_NETMASK="255.255.255.0"
WP3_BROADCAST="172.16.42.255"
WP3_DHCP_START="172.16.42.100"
WP3_DHCP_END="172.16.42.150"
TRANSIT_SUBNET="169.254.250.0/30"
TRANSIT_HOST_IP="169.254.250.1"
TRANSIT_NS_IP="169.254.250.2"
EOF

cat >"$TMPDIR/wp3.ini" <<'EOF'
[Class-B-Address]
broadcast=172.16.0.255
leasetimeDef=600
leasetimeMax=7200
netmask=255.255.255.0
range=172.16.0.100/172.16.0.150
router=172.16.0.1
subnet=172.16.0.0

[accesspoint]
ssid=Zimperium-WP3-Lab
bssid=BC:F6:85:03:36:5B
channel=11
interface=wlan2
dhcpd_server=false
pydhcp_server=false
pydns_server=false
pydns_verbose=false
enable_hostapd_config=true
enable_security=false
status_ap=false

[ap_mode]
docker=false
karma=false
restapi=false
static=true

[dhcp]
broadcast=172.16.0.255
classtype=B
leasetimeDef=600
leasetimeMax=7200
netmask=255.255.255.0
range=172.16.0.100/172.16.0.150
router=172.16.0.1
subnet=172.16.0.0

[mitm_modules]
responder=false
sniffkin3=false

[proxy_plugins]
captiveflask=false
evilqr3=false
noproxy=true
phishkin3=false
pumpkinproxy=false

[hostapd_config]
bridge=stale-bridge
hw_mode=g
ieee80211n=1
wmm_enabled=1
ignore_broadcast_ssid=0
skip_inactivity_poll=1
EOF

cp "$TMPDIR/wp3.ini" "$TMPDIR/default.ini"

cat >"$TMPDIR/dnsmasq" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$TMPDIR/dnsmasq"

PATH="$TMPDIR:$PATH" "$PROVISIONER" \
  --network-config "$TMPDIR/network.conf" \
  --wp3-config "$TMPDIR/wp3.ini" \
  --wp3-default-config "$TMPDIR/default.ini" \
  --dnsmasq-config "$TMPDIR/dnsmasq.conf" >"$TMPDIR/output"

expected_lines=(
  "Network:            172.16.42.0/24"
  "[accesspoint] bssid: 'BC:F6:85:03:36:5B' -> '02:11:22:33:44:55'"
  "[Class-B-Address] broadcast: '172.16.0.255' -> '172.16.42.255'"
  "[dhcp] range: '172.16.0.100/172.16.0.150' -> '172.16.42.100/172.16.42.150'"
  "[hostapd_config] bridge: 'stale-bridge' -> <removed>"
  "listen-address=172.16.42.1"
  "dhcp-range=172.16.42.100,172.16.42.150,255.255.255.0,10m"
  "dhcp-option=option:router,172.16.42.1"
)

for expected in "${expected_lines[@]}"; do
  grep -Fq "$expected" "$TMPDIR/output" || {
    echo "[FAIL] Missing expected output: $expected" >&2
    exit 1
  }
done

cat >>"$TMPDIR/network.conf" <<'EOF'
WP3_GATEWAY_INTERFACE="br-wp3"
WP3_GATEWAY_MAC="02:AA:BB:CC:DD:EE"
EOF

PATH="$TMPDIR:$PATH" "$PROVISIONER" \
  --network-config "$TMPDIR/network.conf" \
  --wp3-config "$TMPDIR/wp3.ini" \
  --wp3-default-config "$TMPDIR/default.ini" \
  --dnsmasq-config "$TMPDIR/dnsmasq.conf" >"$TMPDIR/split-output"

split_expected_lines=(
  "Gateway interface:  br-wp3"
  "[hostapd_config] bridge: 'stale-bridge' -> 'br-wp3'"
  "interface=br-wp3"
)

for expected in "${split_expected_lines[@]}"; do
  grep -Fq "$expected" "$TMPDIR/split-output" || {
    echo "[FAIL] Missing split-identity output: $expected" >&2
    exit 1
  }
done

echo "[PASS] Configurable WP3 and dnsmasq profile rendering"
