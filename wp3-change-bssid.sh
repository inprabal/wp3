#!/usr/bin/env bash
#
# Safely change the dedicated WP3 access-point BSSID while the AP is stopped.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
NETWORK_CONFIG="$SCRIPT_DIR/wp3-isolation.conf"
WP3_CONFIG="/home/kali/.config/wifipumpkin3/config/app/config.ini"
WP3_DEFAULT_CONFIG="/usr/lib/python3/dist-packages/wifipumpkin3/data/config/app/config.ini"
MODE="DRY-RUN"
REQUESTED_BSSID=""

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-change-bssid.sh BSSID [options]

Options:
  --apply                     Back up and apply the BSSID change
  --network-config PATH       Central WP3 profile
  --wp3-config PATH           Active Kali-user WP3 config.ini
  --wp3-default-config PATH   Installed WP3 default config.ini
  -h, --help                  Show this help

Without --apply, validates the requested locally administered unicast BSSID,
checks that the access point is stopped, and previews the change.
USAGE
}

[[ $# -ge 1 ]] || { usage >&2; exit 2; }
if [[ "$1" == "-h" || "$1" == "--help" ]]; then
  usage
  exit 0
fi

REQUESTED_BSSID="$1"
shift

while (($#)); do
  case "$1" in
    --apply)
      MODE="APPLY"
      shift
      ;;
    --network-config)
      [[ $# -ge 2 ]] || { echo "Missing --network-config path" >&2; exit 2; }
      NETWORK_CONFIG="$2"
      shift 2
      ;;
    --wp3-config)
      [[ $# -ge 2 ]] || { echo "Missing --wp3-config path" >&2; exit 2; }
      WP3_CONFIG="$2"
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

[[ $EUID -eq 0 ]] || {
  echo "ERROR: Run with sudo." >&2
  exit 1
}

for command in ip pgrep python3 tmux; do
  command -v "$command" >/dev/null 2>&1 || {
    echo "ERROR: Required command not found: $command" >&2
    exit 1
  }
done

TARGET_BSSID="$(
  REQUESTED_BSSID="$REQUESTED_BSSID" python3 - <<'PY'
import os
import re

value = os.environ["REQUESTED_BSSID"].strip()
if not re.fullmatch(r"(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", value):
    raise SystemExit("ERROR: BSSID must be six colon-separated hexadecimal octets")

octets = [int(part, 16) for part in value.split(":")]
if octets[0] & 1:
    raise SystemExit("ERROR: BSSID must be a unicast address")
if not octets[0] & 2:
    raise SystemExit(
        "ERROR: BSSID must be locally administered (for example 02:11:22:33:44:55)"
    )
if not any(octets):
    raise SystemExit("ERROR: BSSID must not be the all-zero address")

print(":".join(f"{octet:02X}" for octet in octets))
PY
)"

WP3_CONFIG_FILE="$NETWORK_CONFIG"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

for file in "$NETWORK_CONFIG" "$WP3_CONFIG" "$WP3_DEFAULT_CONFIG"; do
  [[ -f "$file" ]] || {
    echo "ERROR: Required configuration is missing: $file" >&2
    exit 1
  }
done

ip netns list | awk '{print $1}' | grep -Fxq "$WP3_NETNS" || {
  echo "ERROR: Network namespace does not exist: $WP3_NETNS" >&2
  exit 1
}
ip netns exec "$WP3_NETNS" ip link show "$WP3_INTERFACE" >/dev/null 2>&1 || {
  echo "ERROR: Interface $WP3_INTERFACE is not present in $WP3_NETNS." >&2
  exit 1
}

active_components=()
tmux has-session -t wp3 2>/dev/null && active_components+=("tmux session wp3")
ip netns exec "$WP3_NETNS" pgrep -x hostapd >/dev/null 2>&1 &&
  active_components+=("hostapd")
ip netns exec "$WP3_NETNS" \
  pgrep -f '(^|[ /])wifipumpkin3([[:space:]]|$)' >/dev/null 2>&1 &&
  active_components+=("wifipumpkin3")

if ((${#active_components[@]})); then
  echo "ERROR: The WP3 access point is running." >&2
  printf '  Active: %s\n' "${active_components[@]}" >&2
  echo "Stop it first with: bash ~/wifipumpkin3/wp3-stop.sh" >&2
  exit 1
fi

CURRENT_BSSID="$(
  ip netns exec "$WP3_NETNS" \
    cat "/sys/class/net/$WP3_INTERFACE/address"
)"
CURRENT_BSSID="${CURRENT_BSSID^^}"

if ip -o link show |
   awk -v mac="$TARGET_BSSID" '
     BEGIN { mac = tolower(mac) }
     tolower($0) ~ "link/ether " mac "([[:space:]]|$)" { found = 1 }
     END { exit(found ? 0 : 1) }
   '; then
  echo "ERROR: BSSID $TARGET_BSSID is already used by a host interface." >&2
  exit 1
fi

namespace_conflict="$(
  ip netns exec "$WP3_NETNS" ip -o link show |
    awk -v mac="$TARGET_BSSID" -v expected="$WP3_INTERFACE" '
      BEGIN { mac = tolower(mac) }
      tolower($0) ~ "link/ether " mac "([[:space:]]|$)" {
        interface = $2
        sub(/:$/, "", interface)
        sub(/@.*/, "", interface)
        if (interface != expected)
          print interface
      }
    '
)"
if [[ -n "$namespace_conflict" ]]; then
  echo "ERROR: BSSID $TARGET_BSSID is already used inside $WP3_NETNS by:" >&2
  printf '  %s\n' "$namespace_conflict" >&2
  exit 1
fi

validate_and_update_configs() {
  local action="$1"

  python3 - \
    "$action" \
    "$TARGET_BSSID" \
    "$NETWORK_CONFIG" \
    "$WP3_CONFIG" \
    "$WP3_DEFAULT_CONFIG" <<'PY'
import os
from pathlib import Path
import re
import stat
import sys
import tempfile

action = sys.argv[1]
target = sys.argv[2]
network_path = Path(sys.argv[3])
ini_paths = [Path(value) for value in sys.argv[4:]]


def atomic_write(path, content):
    metadata = path.stat()
    descriptor, temporary_name = tempfile.mkstemp(
        dir=path.parent,
        prefix=f".{path.name}.",
    )
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary_name, stat.S_IMODE(metadata.st_mode))
        os.chown(temporary_name, metadata.st_uid, metadata.st_gid)
        os.replace(temporary_name, path)
    except BaseException:
        try:
            os.unlink(temporary_name)
        except FileNotFoundError:
            pass
        raise


network_text = network_path.read_text(encoding="utf-8")
network_pattern = re.compile(r'(?m)^(\s*WP3_BSSID\s*=\s*)["\']?[^"\'\n]*["\']?\s*$')
if len(network_pattern.findall(network_text)) != 1:
    raise SystemExit(
        f"ERROR: Expected exactly one WP3_BSSID assignment in {network_path}"
    )
updated_network = network_pattern.sub(rf'\1"{target}"', network_text)

updated_ini = {}
for path in ini_paths:
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    accesspoint_sections = [
        index
        for index, line in enumerate(lines)
        if re.fullmatch(r"\s*\[accesspoint\]\s*", line)
    ]
    if len(accesspoint_sections) != 1:
        raise SystemExit(
            f"ERROR: Expected exactly one [accesspoint] section in {path}"
        )

    start = accesspoint_sections[0] + 1
    end = len(lines)
    for index in range(start, len(lines)):
        if re.fullmatch(r"\s*\[[^\]]+\]\s*", lines[index]):
            end = index
            break

    matches = [
        index
        for index in range(start, end)
        if re.match(r"^\s*bssid\s*=", lines[index], re.IGNORECASE)
    ]
    if len(matches) != 1:
        raise SystemExit(
            f"ERROR: Expected exactly one bssid setting in [accesspoint] in {path}"
        )

    index = matches[0]
    newline = "\n" if lines[index].endswith("\n") else ""
    prefix = re.match(r"^(\s*bssid\s*=\s*)", lines[index], re.IGNORECASE).group(1)
    lines[index] = f"{prefix}{target}{newline}"
    updated_ini[path] = "".join(lines)

if action == "apply":
    atomic_write(network_path, updated_network)
    for path, content in updated_ini.items():
        atomic_write(path, content)

    if f'WP3_BSSID="{target}"' not in network_path.read_text(encoding="utf-8"):
        raise SystemExit(f"ERROR: Failed to verify {network_path}")
    for path in ini_paths:
        content = path.read_text(encoding="utf-8")
        if not re.search(
            rf"(?mi)^\s*bssid\s*=\s*{re.escape(target)}\s*$",
            content,
        ):
            raise SystemExit(f"ERROR: Failed to verify {path}")
PY
}

validate_and_update_configs validate

echo "WP3 BSSID change"
echo "Mode:               $MODE"
echo "Namespace:          $WP3_NETNS"
echo "AP interface:       $WP3_INTERFACE"
echo "Current interface:  $CURRENT_BSSID"
echo "Requested BSSID:    $TARGET_BSSID"
echo "Network profile:    $NETWORK_CONFIG"
echo "Active WP3 config:  $WP3_CONFIG"
echo "Default WP3 config: $WP3_DEFAULT_CONFIG"

if [[ "$MODE" != "APPLY" ]]; then
  echo "DRY RUN ONLY. Rerun with --apply to perform the change."
  exit 0
fi

timestamp="$(date '+%Y%m%d-%H%M%S')"
network_backup="$NETWORK_CONFIG.bak-bssid-$timestamp"
active_backup="$WP3_CONFIG.bak-bssid-$timestamp"
default_backup="$WP3_DEFAULT_CONFIG.bak-bssid-$timestamp"

cp --preserve=mode,ownership,timestamps "$NETWORK_CONFIG" "$network_backup"
cp --preserve=mode,ownership,timestamps "$WP3_CONFIG" "$active_backup"
cp --preserve=mode,ownership,timestamps "$WP3_DEFAULT_CONFIG" "$default_backup"

link_details="$(
  ip netns exec "$WP3_NETNS" ip -o link show "$WP3_INTERFACE"
)"
link_flags="${link_details#*<}"
link_flags="${link_flags%%>*}"
interface_was_up=0
[[ ",$link_flags," == *,UP,* ]] && interface_was_up=1

rollback() {
  local rollback_failed=0

  echo "ERROR: BSSID change failed; rolling back." >&2
  cp --preserve=mode,ownership,timestamps \
    "$network_backup" "$NETWORK_CONFIG" || rollback_failed=1
  cp --preserve=mode,ownership,timestamps \
    "$active_backup" "$WP3_CONFIG" || rollback_failed=1
  cp --preserve=mode,ownership,timestamps \
    "$default_backup" "$WP3_DEFAULT_CONFIG" || rollback_failed=1
  ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" down ||
    rollback_failed=1
  ip netns exec "$WP3_NETNS" \
    ip link set dev "$WP3_INTERFACE" address "$CURRENT_BSSID" ||
    rollback_failed=1
  if (( interface_was_up )); then
    ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" up ||
      rollback_failed=1
  fi
  if (( rollback_failed )); then
    echo "ERROR: Rollback was incomplete; inspect the saved backups and interface." >&2
    return 1
  fi
  echo "[ROLLED BACK] Configuration and interface address were restored." >&2
}

apply_change() {
  validate_and_update_configs apply || return 1
  ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" down || return 1
  ip netns exec "$WP3_NETNS" \
    ip link set dev "$WP3_INTERFACE" address "$TARGET_BSSID" || return 1
  if (( interface_was_up )); then
    ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" up || return 1
  fi

  local actual
  actual="$(
    ip netns exec "$WP3_NETNS" \
      cat "/sys/class/net/$WP3_INTERFACE/address"
  )" || return 1
  [[ "${actual^^}" == "$TARGET_BSSID" ]] || {
    echo "ERROR: Runtime interface address is ${actual^^}, expected $TARGET_BSSID." >&2
    return 1
  }
}

if ! apply_change; then
  if ! rollback; then
    exit 1
  fi
  exit 1
fi

echo "[APPLIED] BSSID changed to $TARGET_BSSID."
echo "[BACKUP] $network_backup"
echo "[BACKUP] $active_backup"
echo "[BACKUP] $default_backup"
echo "Restart WP3, then verify the generated hostapd configuration and advertised BSSID."
