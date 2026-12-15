#!/usr/bin/env bash
#
# Safely enable or disable separate AP BSSID and gateway MAC identities.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$SCRIPT_DIR/wp3-isolation.conf"
ACTION="${1:-}"
APPLY=0
BSSID="00:1a:2b:3c:4d:5e"
GATEWAY_INTERFACE="br-wp3"
GATEWAY_MAC="00:13:37:aa:b1:80"
ALLOW_GLOBAL_MACS="false"

usage() {
  cat <<'USAGE'
Usage:
  ./wp3-configure-split-identity.sh enable [options]
  ./wp3-configure-split-identity.sh disable [--apply]

Options:
  --bssid MAC                  AP BSSID (default 00:1a:2b:3c:4d:5e)
  --gateway-interface NAME    Gateway bridge (default br-wp3)
  --gateway-mac MAC           Gateway MAC (default 00:13:37:aa:b1:80)
  --allow-global-macs         Required for globally administered lab MACs
  --apply                     Back up, apply and provision the configuration
  -h, --help                  Show this help

Without --apply, this script validates and previews the complete change.
Run only in an isolated authorized lab with the impersonated device powered off.
USAGE
}

[[ "$ACTION" =~ ^(enable|disable)$ ]] || {
  usage >&2
  exit 2
}
shift

while (($#)); do
  case "$1" in
    --bssid)
      [[ $# -ge 2 ]] || { echo "Missing --bssid value" >&2; exit 2; }
      BSSID="$2"
      shift 2
      ;;
    --gateway-interface)
      [[ $# -ge 2 ]] || {
        echo "Missing --gateway-interface value" >&2
        exit 2
      }
      GATEWAY_INTERFACE="$2"
      shift 2
      ;;
    --gateway-mac)
      [[ $# -ge 2 ]] || { echo "Missing --gateway-mac value" >&2; exit 2; }
      GATEWAY_MAC="$2"
      shift 2
      ;;
    --allow-global-macs)
      ALLOW_GLOBAL_MACS="true"
      shift
      ;;
    --apply)
      APPLY=1
      shift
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

[[ -r "$CONFIG" ]] || {
  echo "ERROR: Cannot read $CONFIG" >&2
  exit 1
}

if [[ "$ACTION" == "disable" ]]; then
  BSSID=""
  GATEWAY_INTERFACE=""
  GATEWAY_MAC=""
  ALLOW_GLOBAL_MACS="false"
fi

candidate="$(mktemp)"
cleanup() {
  rm -f -- "$candidate"
}
trap cleanup EXIT
cp -- "$CONFIG" "$candidate"

python3 - \
  "$candidate" \
  "$BSSID" \
  "$GATEWAY_INTERFACE" \
  "$GATEWAY_MAC" \
  "$ALLOW_GLOBAL_MACS" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
values = {
    "WP3_BSSID": sys.argv[2],
    "WP3_GATEWAY_INTERFACE": sys.argv[3],
    "WP3_GATEWAY_MAC": sys.argv[4],
    "WP3_ALLOW_GLOBAL_MACS": sys.argv[5],
}
lines = path.read_text(encoding="utf-8").splitlines(keepends=True)

for key, value in values.items():
    matches = [
        index
        for index, line in enumerate(lines)
        if re.match(rf"^\s*{re.escape(key)}=", line)
    ]
    if len(matches) != 1:
        raise SystemExit(f"ERROR: Expected exactly one {key} assignment in {path}")
    lines[matches[0]] = f'{key}="{value}"\n'

path.write_text("".join(lines), encoding="utf-8")
PY

WP3_CONFIG_FILE="$candidate" \
  bash "$SCRIPT_DIR/wp3-network-config.sh" >/dev/null

echo "WP3 split identity configuration"
echo "Action:            $ACTION"
echo "Mode:              $([[ $APPLY -eq 1 ]] && echo APPLY || echo DRY-RUN)"
if [[ "$ACTION" == "enable" ]]; then
  echo "BSSID:             $BSSID"
  echo "Gateway interface: $GATEWAY_INTERFACE"
  echo "Gateway MAC:       $GATEWAY_MAC"
fi
echo
diff -u --label current/wp3-isolation.conf \
  --label proposed/wp3-isolation.conf "$CONFIG" "$candidate" || true

"$SCRIPT_DIR/wp3-provision-fixed-network.sh" \
  --network-config "$candidate"

if (( ! APPLY )); then
  echo
  echo "DRY RUN ONLY. Rerun with --apply after reviewing the diff."
  exit 0
fi

[[ $EUID -eq 0 ]] || {
  echo "ERROR: --apply must be run with sudo." >&2
  exit 1
}
[[ -t 0 ]] || {
  echo "ERROR: --apply requires an interactive terminal." >&2
  exit 1
}

if tmux has-session -t wp3 2>/dev/null; then
  echo "ERROR: Stop WP3 before changing split identity configuration." >&2
  exit 1
fi

WP3_CONFIG_FILE="$CONFIG"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"
while IFS= read -r pid; do
  [[ -n "$pid" ]] || continue
  command="$(ps -p "$pid" -o args= 2>/dev/null || true)"
  if [[ "$command" =~ (wifipumpkin3|hostapd|dnsmasq|wp3-portal\.py|mitmdump) ]]; then
    echo "ERROR: Stop WP3 service before changing identity: $command" >&2
    exit 1
  fi
done < <(ip netns pids "$WP3_NETNS" 2>/dev/null || true)

confirmation="DISABLE-SPLIT-IDENTITY"
if [[ "$ACTION" == "enable" ]]; then
  confirmation="ENABLE-SPLIT-IDENTITY"
fi
read -r -p "Type exactly $confirmation to continue: " answer
[[ "$answer" == "$confirmation" ]] || {
  echo "Cancelled."
  exit 0
}

if [[ "$ACTION" == "disable" ]]; then
  "$SCRIPT_DIR/wp3-identity-topology.sh" restore --apply
fi

timestamp="$(date '+%Y%m%d-%H%M%S')"
backup="${CONFIG}.backup-split-identity-${timestamp}"
cp -a -- "$CONFIG" "$backup"

restore_configuration() {
  local status=$?
  if ((status != 0)); then
    echo "ERROR: Configuration failed; restoring $backup." >&2
    cp -a -- "$backup" "$CONFIG"
    "$SCRIPT_DIR/wp3-provision-fixed-network.sh" \
      --apply --network-config "$CONFIG" || true
  fi
  exit "$status"
}
trap restore_configuration ERR

mode="$(stat -c '%a' "$CONFIG")"
owner="$(stat -c '%u:%g' "$CONFIG")"
install -m "$mode" -o "${owner%:*}" -g "${owner#*:}" "$candidate" "$CONFIG"
"$SCRIPT_DIR/wp3-provision-fixed-network.sh" \
  --apply --network-config "$CONFIG"

trap - ERR
echo "[APPLIED] Split identity configuration $ACTION completed."
echo "[BACKUP] $backup"
if [[ "$ACTION" == "enable" ]]; then
  echo "Next: run bash $SCRIPT_DIR/wp3-start.sh"
else
  echo "Original AP topology is restored."
fi
