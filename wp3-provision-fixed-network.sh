#!/usr/bin/env bash
#
# Provision the currently supported fixed WP3 profile on a Kali installation.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
NETWORK_CONFIG="$SCRIPT_DIR/wp3-isolation.conf"
WP3_CONFIG="/home/kali/.config/wifipumpkin3/config/app/config.ini"
WP3_DEFAULT_CONFIG="/usr/lib/python3/dist-packages/wifipumpkin3/data/config/app/config.ini"
DNSMASQ_CONFIG="/etc/wp3/dnsmasq.conf"
MODE="DRY-RUN"

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-provision-fixed-network.sh [options]

Options:
  --apply                     Back up and update the target files
  --network-config PATH       Network profile to validate and provision
  --wp3-config PATH           Active Kali-user WP3 config.ini
  --wp3-default-config PATH   Installed WP3 default config.ini
  --dnsmasq-config PATH       dnsmasq configuration target
  -h, --help                  Show this help

Without --apply, validates inputs and previews the files that would change.
All network values are validated and derived from the selected network
configuration. Unrelated WP3 application-profile settings remain fixed.
USAGE
}

while (($#)); do
  case "$1" in
    --apply)
      MODE="APPLY"
      shift
      ;;
    --wp3-config)
      [[ $# -ge 2 ]] || { echo "Missing --wp3-config path" >&2; exit 2; }
      WP3_CONFIG="$2"
      shift 2
      ;;
    --network-config)
      [[ $# -ge 2 ]] || {
        echo "Missing --network-config path" >&2
        exit 2
      }
      NETWORK_CONFIG="$2"
      shift 2
      ;;
    --wp3-default-config)
      [[ $# -ge 2 ]] || {
        echo "Missing --wp3-default-config path" >&2
        exit 2
      }
      WP3_DEFAULT_CONFIG="$2"
      shift 2
      ;;
    --dnsmasq-config)
      [[ $# -ge 2 ]] || { echo "Missing --dnsmasq-config path" >&2; exit 2; }
      DNSMASQ_CONFIG="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$MODE" == "APPLY" && $EUID -ne 0 ]]; then
  echo "ERROR: --apply must be run with sudo." >&2
  exit 1
fi

WP3_CONFIG_FILE="$NETWORK_CONFIG"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

for file in "$WP3_CONFIG" "$WP3_DEFAULT_CONFIG"; do
  [[ -f "$file" ]] || {
    echo "ERROR: Required WP3 configuration is missing: $file" >&2
    exit 1
  }
done

command -v python3 >/dev/null 2>&1 || {
  echo "ERROR: python3 is required." >&2
  exit 1
}

echo "WP3 fixed-profile provisioner"
echo "Mode:               $MODE"
echo "Network config:     $NETWORK_CONFIG"
echo "Network:            $WP3_SUBNET"
echo "Gateway:            $WP3_GATEWAY"
echo "DHCP range:         $WP3_DHCP_START-$WP3_DHCP_END"
echo "SSID:               $WP3_SSID"
echo "BSSID:              ${WP3_BSSID:-adapter default}"
echo "AP interface:       $WP3_INTERFACE"
echo "Gateway interface:  $WP3_CLIENT_INTERFACE"
echo "Gateway MAC:        ${WP3_GATEWAY_MAC:-interface default}"
echo "Channel:            $WP3_CHANNEL"
echo "Active WP3 config:  $WP3_CONFIG"
echo "Default WP3 config: $WP3_DEFAULT_CONFIG"
echo "dnsmasq config:     $DNSMASQ_CONFIG"

timestamp="$(date '+%Y%m%d-%H%M%S')"

update_wp3_config() {
  local path="$1"

  python3 - \
    "$path" \
    "$MODE" \
    "$timestamp" \
    "$WP3_SSID" \
    "$WP3_BSSID" \
    "$WP3_INTERFACE" \
    "$WP3_CHANNEL" \
    "$WP3_NETWORK_ADDRESS" \
    "$WP3_NETMASK" \
    "$WP3_BROADCAST" \
    "$WP3_GATEWAY" \
    "$WP3_DHCP_START" \
    "$WP3_DHCP_END" \
    "$WP3_CLIENT_INTERFACE" \
    "$WP3_SPLIT_IDENTITY" <<'PY'
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tempfile

path = Path(sys.argv[1])
mode = sys.argv[2]
timestamp = sys.argv[3]
ssid = sys.argv[4]
bssid = sys.argv[5]
interface = sys.argv[6]
channel = sys.argv[7]
network_address = sys.argv[8]
netmask = sys.argv[9]
broadcast = sys.argv[10]
gateway = sys.argv[11]
dhcp_start = sys.argv[12]
dhcp_end = sys.argv[13]
gateway_interface = sys.argv[14]
split_identity = sys.argv[15] == "true"

try:
    with path.open(encoding="utf-8") as handle:
        lines = handle.readlines()
except OSError as exc:
    raise SystemExit(f"ERROR: Cannot read {path}: {exc}")

network_values = {
    "broadcast": broadcast,
    "leasetimeDef": "600",
    "leasetimeMax": "7200",
    "netmask": netmask,
    "range": f"{dhcp_start}/{dhcp_end}",
    "router": gateway,
    "subnet": network_address,
}

section_updates = {
    "Class-B-Address": network_values,
    "dhcp": {**network_values, "classtype": "B"},
    "accesspoint": {
        "ssid": ssid,
        "channel": channel,
        "interface": interface,
        "dhcpd_server": "false",
        "pydhcp_server": "false",
        "pydns_server": "false",
        "pydns_verbose": "false",
        "enable_hostapd_config": "true",
        "enable_security": "false",
        "status_ap": "false",
    },
    "ap_mode": {
        "docker": "false",
        "karma": "false",
        "restapi": "false",
        "static": "true",
    },
    "mitm_modules": {
        "responder": "false",
        "sniffkin3": "false",
    },
    "proxy_plugins": {
        "captiveflask": "false",
        "evilqr3": "false",
        "noproxy": "true",
        "phishkin3": "false",
        "pumpkinproxy": "false",
    },
    "hostapd_config": {
        "hw_mode": "g",
        "ieee80211n": "1",
        "wmm_enabled": "1",
        "ignore_broadcast_ssid": "0",
        "skip_inactivity_poll": "1",
    },
}

if bssid:
    section_updates["accesspoint"]["bssid"] = bssid
if split_identity:
    section_updates["hostapd_config"]["bridge"] = gateway_interface

sections = []
for index, line in enumerate(lines):
    match = re.match(r"^\s*\[([^\]]+)\]\s*$", line)
    if match:
        sections.append((match.group(1), index))

changes = []
for section, updates in section_updates.items():
    starts = [index for name, index in sections if name == section]
    if len(starts) != 1:
        raise SystemExit(
            f"ERROR: Expected exactly one [{section}] section in {path}"
        )

    start = starts[0]
    end = next(
        (index for _, index in sections if index > start),
        len(lines),
    )
    insertions = []

    for key, value in updates.items():
        matches = []
        pattern = re.compile(rf"^(\s*){re.escape(key)}\s*=(.*?)(\r?\n)?$")
        for index in range(start + 1, end):
            match = pattern.match(lines[index])
            if match:
                matches.append((index, match))

        if len(matches) > 1:
            raise SystemExit(
                f"ERROR: Duplicate [{section}] {key} entries in {path}"
            )

        if not matches:
            changes.append(f"[{section}] {key}: <missing> -> {value!r}")
            insertions.append(f"{key}={value}\n")
            continue

        index, match = matches[0]
        old = match.group(2).strip()
        if old != value:
            changes.append(f"[{section}] {key}: {old!r} -> {value!r}")
            newline = match.group(3) or "\n"
            lines[index] = f"{match.group(1)}{key}={value}{newline}"

    if insertions:
        lines[end:end] = insertions
        sections = [
            (name, index + len(insertions) if index >= end else index)
            for name, index in sections
        ]

if not split_identity:
    sections = []
    for index, line in enumerate(lines):
        match = re.match(r"^\s*\[([^\]]+)\]\s*$", line)
        if match:
            sections.append((match.group(1), index))
    starts = [index for name, index in sections if name == "hostapd_config"]
    start = starts[0]
    end = next(
        (index for _, index in sections if index > start),
        len(lines),
    )
    bridge_pattern = re.compile(r"^\s*bridge\s*=(.*?)(\r?\n)?$")
    bridge_matches = [
        (index, bridge_pattern.match(lines[index]))
        for index in range(start + 1, end)
        if bridge_pattern.match(lines[index])
    ]
    if len(bridge_matches) > 1:
        raise SystemExit(
            f"ERROR: Duplicate [hostapd_config] bridge entries in {path}"
        )
    if bridge_matches:
        index, match = bridge_matches[0]
        changes.append(
            f"[hostapd_config] bridge: {match.group(1).strip()!r} -> <removed>"
        )
        del lines[index]

if not changes:
    print(f"[OK] {path}: already configured")
    raise SystemExit(0)

print(f"[CHANGE] {path}")
for change in changes:
    print(f"  {change}")

if mode != "APPLY":
    raise SystemExit(0)

backup = path.with_name(f"{path.name}.backup-fixed-profile-{timestamp}")
shutil.copy2(path, backup)

original = path.stat()
fd, temporary_name = tempfile.mkstemp(
    dir=path.parent,
    prefix=f".{path.name}.",
    text=True,
)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.writelines(lines)
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(temporary_name, stat.S_IMODE(original.st_mode))
    os.chown(temporary_name, original.st_uid, original.st_gid)
    os.replace(temporary_name, path)
except BaseException:
    try:
        os.unlink(temporary_name)
    except FileNotFoundError:
        pass
    raise

print(f"[APPLIED] {path}")
print(f"[BACKUP] {backup}")
PY
}

update_wp3_config "$WP3_CONFIG"
update_wp3_config "$WP3_DEFAULT_CONFIG"

dnsmasq_content="$(cat <<EOF
# Managed by wp3-provision-fixed-network.sh
interface=$WP3_CLIENT_INTERFACE
bind-interfaces
listen-address=$WP3_GATEWAY
dhcp-authoritative
dhcp-range=$WP3_DHCP_START,$WP3_DHCP_END,$WP3_NETMASK,10m
dhcp-option=option:router,$WP3_GATEWAY
dhcp-option=option:dns-server,$WP3_GATEWAY
no-resolv
server=1.1.1.1
server=8.8.8.8
domain-needed
bogus-priv
EOF
)"

dnsmasq_changed=true
if [[ -f "$DNSMASQ_CONFIG" ]] &&
   cmp -s <(printf '%s\n' "$dnsmasq_content") "$DNSMASQ_CONFIG"; then
  dnsmasq_changed=false
fi

if [[ "$dnsmasq_changed" == false ]]; then
  echo "[OK] $DNSMASQ_CONFIG: already configured"
elif [[ "$MODE" == "DRY-RUN" ]]; then
  echo "[CHANGE] $DNSMASQ_CONFIG"
  printf '%s\n' "$dnsmasq_content" | sed 's/^/  /'
else
  install -d -o root -g root -m 0755 "$(dirname "$DNSMASQ_CONFIG")"
  if [[ -f "$DNSMASQ_CONFIG" ]]; then
    backup="${DNSMASQ_CONFIG}.backup-fixed-network-${timestamp}"
    cp -a -- "$DNSMASQ_CONFIG" "$backup"
    echo "[BACKUP] $backup"
  fi
  temporary="$(mktemp "$(dirname "$DNSMASQ_CONFIG")/.dnsmasq.conf.XXXXXX")"
  trap 'rm -f -- "${temporary:-}"' EXIT
  printf '%s\n' "$dnsmasq_content" >"$temporary"
  chmod 0644 "$temporary"
  chown root:root "$temporary"
  mv -f -- "$temporary" "$DNSMASQ_CONFIG"
  temporary=""
  trap - EXIT
  echo "[APPLIED] $DNSMASQ_CONFIG"
fi

if command -v dnsmasq >/dev/null 2>&1; then
  if [[ "$MODE" == "APPLY" || "$dnsmasq_changed" == false ]]; then
    dnsmasq --test --conf-file="$DNSMASQ_CONFIG"
  else
    echo "[INFO] dnsmasq syntax validation will run after --apply."
  fi
else
  echo "ERROR: dnsmasq is required to validate the generated configuration." >&2
  exit 1
fi

echo
if [[ "$MODE" == "DRY-RUN" ]]; then
  echo "DRY RUN COMPLETE. No files were modified."
else
  echo "FIXED WP3 PROFILE PROVISIONING COMPLETE."
fi
