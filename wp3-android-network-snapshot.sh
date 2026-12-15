#!/usr/bin/env bash
#
# Capture a bounded Android Wi-Fi snapshot through ADB for AP comparisons.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LABEL="wp3"
SSID=""
GATEWAY=""
OUTPUT=""
ADB_SERIAL="${ADB_SERIAL:-}"

usage() {
  cat <<'USAGE'
Usage: ./wp3-android-network-snapshot.sh [options]

Options:
  --label NAME       Snapshot label, such as wp3 or hak5
  --ssid SSID        Expected SSID
  --gateway IP       Expected IPv4 gateway
  --output PATH      Output report path
  --serial SERIAL    ADB device serial
  -h, --help         Show this help

Defaults come from wp3-isolation.conf. The report captures processed Android
Wi-Fi, address, route, neighbor, DNS, validation, captive-portal and VPN data.
It does not capture raw 802.11 beacon or probe-response frames.
USAGE
}

while (($#)); do
  case "$1" in
    --label)
      [[ $# -ge 2 ]] || { echo "Missing --label value" >&2; exit 2; }
      LABEL="$2"
      shift 2
      ;;
    --ssid)
      [[ $# -ge 2 ]] || { echo "Missing --ssid value" >&2; exit 2; }
      SSID="$2"
      shift 2
      ;;
    --gateway)
      [[ $# -ge 2 ]] || { echo "Missing --gateway value" >&2; exit 2; }
      GATEWAY="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "Missing --output path" >&2; exit 2; }
      OUTPUT="$2"
      shift 2
      ;;
    --serial)
      [[ $# -ge 2 ]] || { echo "Missing --serial value" >&2; exit 2; }
      ADB_SERIAL="$2"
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

[[ "$LABEL" =~ ^[a-zA-Z0-9._-]+$ ]] || {
  echo "ERROR: --label may contain only letters, numbers, dot, underscore and hyphen." >&2
  exit 2
}

if [[ -z "$SSID" || -z "$GATEWAY" ]]; then
  WP3_CONFIG_FILE="$SCRIPT_DIR/wp3-isolation.conf"
  # shellcheck source=wp3-network-config.sh
  source "$SCRIPT_DIR/wp3-network-config.sh"
  SSID="${SSID:-$WP3_SSID}"
  GATEWAY="${GATEWAY:-$WP3_GATEWAY}"
fi

command -v adb >/dev/null 2>&1 || {
  echo "ERROR: adb is not available in PATH." >&2
  exit 1
}

ADB=(adb)
[[ -z "$ADB_SERIAL" ]] || ADB+=(-s "$ADB_SERIAL")

[[ "$("${ADB[@]}" get-state 2>/dev/null)" == "device" ]] || {
  echo "ERROR: No authorized ADB device is ready." >&2
  exit 1
}

if [[ -z "$OUTPUT" ]]; then
  OUTPUT="$SCRIPT_DIR/reports/android-network-${LABEL}-$(date '+%Y%m%d-%H%M%S').txt"
fi
install -d -m 0700 "$(dirname -- "$OUTPUT")"

scan_tmp="$(mktemp)"
connectivity_tmp="$(mktemp)"
cleanup() {
  rm -f -- "$scan_tmp" "$connectivity_tmp"
}
trap cleanup EXIT

capture() {
  local title="$1"
  shift
  {
    echo
    echo "===== $title ====="
    "$@"
  } >>"$OUTPUT" 2>&1 || {
    status=$?
    printf '[ERROR] Command exited with status %d\n' "$status" >>"$OUTPUT"
    return "$status"
  }
}

{
  echo "Android Wi-Fi network snapshot"
  echo "Captured: $(date '+%Y-%m-%dT%H:%M:%S%z')"
  echo "Label: $LABEL"
  echo "Expected SSID: $SSID"
  echo "Expected gateway: $GATEWAY"
  echo "ADB serial: ${ADB_SERIAL:-default device}"
} >"$OUTPUT"

capture "DEVICE" "${ADB[@]}" shell getprop ro.product.model
capture "ANDROID VERSION" "${ADB[@]}" shell getprop ro.build.version.release
capture "WI-FI STATUS" "${ADB[@]}" shell cmd wifi status

"${ADB[@]}" shell cmd wifi list-scan-results >"$scan_tmp"
{
  echo
  echo "===== TARGET SCAN RESULTS ====="
  if ! grep -F "$SSID" "$scan_tmp"; then
    echo "[WARN] Expected SSID was not present in the current scan cache."
  fi
} >>"$OUTPUT"

capture "WLAN0 ADDRESSES" "${ADB[@]}" shell ip addr show wlan0
capture "IPV4 ROUTES" "${ADB[@]}" shell ip route show
capture "IPV6 ROUTES" "${ADB[@]}" shell ip -6 route show
capture "GATEWAY NEIGHBOR" "${ADB[@]}" shell ip neigh show "$GATEWAY"

{
  echo
  echo "===== DNS PROPERTIES ====="
  if ! "${ADB[@]}" shell getprop |
      grep -Ei '\[net\..*dns|dns[0-9]*\]'; then
    echo "[INFO] Android did not expose legacy DNS system properties."
  fi
} >>"$OUTPUT"

"${ADB[@]}" shell dumpsys connectivity >"$connectivity_tmp"
{
  echo
  echo "===== CURRENT WI-FI CONNECTIVITY ====="
  if ! grep -F "SSID=\"$SSID\"" "$connectivity_tmp" |
      grep -m 1 'NetworkAgentInfo'; then
    echo "[WARN] No matching Wi-Fi NetworkAgentInfo record was found."
  fi
  echo
  echo "===== VPN CONNECTIVITY ====="
  if ! grep 'ni{VPN CONNECTED' "$connectivity_tmp"; then
    echo "[INFO] No connected VPN NetworkAgentInfo record was found."
  fi
} >>"$OUTPUT"

chmod 0600 "$OUTPUT"
echo "Android network snapshot saved to: $OUTPUT"
