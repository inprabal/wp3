#!/usr/bin/env bash
#
# Read-only Wi-Fi hardware, capability, state and Raspberry Pi health report.
# This script does not change interface type, channel, power, namespace or
# NetworkManager state. Packet injection is intentionally not tested.

set -u
export LC_ALL=C

INTERFACE=""
NAMESPACE="all"
OUTPUT=""
SELECT_INTERACTIVELY="false"

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-wifi-inventory.sh [options]

Options:
  --interface NAME       Report only this wireless interface
  --namespace SCOPE      host, all, or a named network namespace (default: all)
  --select               Prompt for the interface and namespace
  --output FILE          Also write the report to FILE
  -h, --help             Show this help

The report is read-only. Running with sudo provides the most complete hardware
and namespace information. Supported modes are driver-advertised capabilities;
the script does not switch modes or test packet injection.
USAGE
}

while (($#)); do
  case "$1" in
    --interface)
      [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --interface" >&2; exit 2; }
      INTERFACE="$2"
      shift 2
      ;;
    --namespace)
      [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --namespace" >&2; exit 2; }
      NAMESPACE="$2"
      shift 2
      ;;
    --select)
      SELECT_INTERACTIVELY="true"
      shift
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "ERROR: Missing value for --output" >&2; exit 2; }
      OUTPUT="$2"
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

if [[ "$SELECT_INTERACTIVELY" == "true" ]]; then
  if [[ ! -t 0 ]]; then
    echo "ERROR: --select requires an interactive terminal." >&2
    exit 2
  fi

  echo "Enter the interface exactly as shown by 'ip link' (for example wlan1)."
  read -rp "Wireless interface [all]: " selected_interface
  read -rp "Namespace (host, all, or a named namespace) [all]: " selected_namespace
  INTERFACE="${selected_interface:-$INTERFACE}"
  NAMESPACE="${selected_namespace:-$NAMESPACE}"
fi

if [[ -n "$INTERFACE" && ! "$INTERFACE" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "ERROR: Invalid interface name: $INTERFACE" >&2
  exit 2
fi

if [[ "$NAMESPACE" != "all" && "$NAMESPACE" != "host" &&
      ! "$NAMESPACE" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
  echo "ERROR: Invalid namespace: $NAMESPACE" >&2
  exit 2
fi

if [[ -n "$OUTPUT" ]]; then
  OUTPUT_DIR="$(dirname -- "$OUTPUT")"
  if [[ ! -d "$OUTPUT_DIR" ]]; then
    echo "ERROR: Output directory does not exist: $OUTPUT_DIR" >&2
    exit 2
  fi
  exec > >(tee "$OUTPUT") 2>&1
fi

have() {
  command -v "$1" >/dev/null 2>&1
}

section() {
  printf '\n========== %s ==========\n' "$1"
}

subsection() {
  printf '\n--- %s ---\n' "$1"
}

run_in_context() {
  local context="$1"
  shift
  if [[ "$context" == "host" ]]; then
    "$@"
  else
    ip netns exec "$context" "$@"
  fi
}

mode_supported() {
  local phy_info="$1"
  local mode="$2"
  if grep -qE "^[[:space:]]*\\*[[:space:]]+${mode}$" <<< "$phy_info"; then
    printf 'yes'
  else
    printf 'no'
  fi
}

print_temperature_zones() {
  local zone type temp
  local found=0

  for zone in /sys/class/thermal/thermal_zone*; do
    [[ -d "$zone" ]] || continue
    found=1
    type="$(cat "$zone/type" 2>/dev/null || printf 'unknown')"
    temp="$(cat "$zone/temp" 2>/dev/null || true)"
    if [[ "$temp" =~ ^[0-9]+$ ]]; then
      awk -v type="$type" -v temp="$temp" \
        'BEGIN { printf "%-24s %.1f C\n", type ":", temp / 1000 }'
    else
      printf '%-24s unavailable\n' "$type:"
    fi
  done

  ((found)) || echo "No thermal zones exposed through sysfs."
}

report_interface() {
  local context="$1"
  local iface="$2"
  local iw_info phy_number phy phy_info driver_info

  iw_info="$(run_in_context "$context" iw dev "$iface" info 2>&1)" || {
    subsection "$iface (namespace: $context)"
    echo "The interface exists, but iw could not read it as a wireless interface:"
    echo "$iw_info"
    echo
    echo "IP link and traffic counters:"
    run_in_context "$context" ip -details -statistics link show dev "$iface" 2>&1 || true
    echo
    echo "Driver and bus:"
    if have ethtool; then
      run_in_context "$context" ethtool -i "$iface" 2>&1 || true
    else
      echo "ethtool is not installed."
    fi
    echo
    echo "Possible causes include a missing driver or firmware, a non-wireless"
    echo "interface using that name, or an interface located in another namespace."
    return
  }

  phy_number="$(awk '/wiphy/ {print $2; exit}' <<< "$iw_info")"
  phy="phy${phy_number}"

  subsection "$iface (namespace: $context, PHY: ${phy:-unknown})"

  echo "Current wireless state:"
  echo "$iw_info"

  echo
  echo "IP link and traffic counters:"
  run_in_context "$context" ip -details -statistics link show dev "$iface" 2>&1 || true
  run_in_context "$context" ip -brief address show dev "$iface" 2>&1 || true

  echo
  echo "Driver and bus:"
  if have ethtool; then
    driver_info="$(run_in_context "$context" ethtool -i "$iface" 2>&1)" || true
    echo "${driver_info:-Driver information unavailable.}"
  else
    echo "ethtool is not installed."
  fi

  echo
  echo "Connection, signal and bitrate:"
  run_in_context "$context" iw dev "$iface" link 2>&1 || true

  echo
  echo "Associated stations (primarily useful for AP interfaces):"
  run_in_context "$context" iw dev "$iface" station dump 2>&1 || true

  echo
  echo "Power-save state:"
  run_in_context "$context" iw dev "$iface" get power_save 2>&1 || true

  if [[ -z "$phy_number" ]]; then
    echo
    echo "PHY capability details unavailable."
    return
  fi

  phy_info="$(run_in_context "$context" iw phy "$phy" info 2>&1)" || {
    echo
    echo "Unable to read capabilities for $phy:"
    echo "$phy_info"
    return
  }

  echo
  echo "Advertised mode summary:"
  printf '  managed:     %s\n' "$(mode_supported "$phy_info" "managed")"
  printf '  AP:          %s\n' "$(mode_supported "$phy_info" "AP")"
  printf '  monitor:     %s\n' "$(mode_supported "$phy_info" "monitor")"
  printf '  P2P-client:  %s\n' "$(mode_supported "$phy_info" "P2P-client")"
  printf '  P2P-GO:      %s\n' "$(mode_supported "$phy_info" "P2P-GO")"
  echo "  injection:   not tested (advertised monitor mode does not prove injection)"

  echo
  echo "Supported interface modes:"
  sed -n '/Supported interface modes:/,/Band [0-9]/p' <<< "$phy_info" |
    sed '$d' || true

  echo
  echo "Valid concurrent interface combinations:"
  if grep -q "interface combinations are not supported" <<< "$phy_info"; then
    echo "Interface combinations are not supported."
  elif grep -q "valid interface combinations" <<< "$phy_info"; then
    sed -n '/valid interface combinations:/,/^$/p' <<< "$phy_info"
  else
    echo "No concurrency information advertised by the driver."
  fi

  echo
  echo "Bands, frequencies, channels and transmit-power limits:"
  sed -n '/Band [0-9]:/,/Supported commands:/p' <<< "$phy_info" |
    sed '/Supported commands:/d' || true
}

echo "WP3 READ-ONLY WI-FI INVENTORY"
echo "Date:              $(date -Is 2>/dev/null || date)"
echo "Host:              $(hostname)"
echo "Kernel:            $(uname -r)"
echo "Architecture:      $(uname -m)"
echo "Run as:            $(id -un) (UID $(id -u))"
echo "Namespace scope:   $NAMESPACE"
echo "Interface filter:  ${INTERFACE:-all}"
echo
echo "This report does not change wireless or network configuration."
echo "Capabilities are driver-advertised; monitor stability and injection are not tested."

section "COMMAND AVAILABILITY"
for command in ip iw ethtool rfkill nmcli lsusb lspci vcgencmd; do
  if have "$command"; then
    printf '%-12s %s\n' "$command" "$(command -v "$command")"
  else
    printf '%-12s %s\n' "$command" "not installed"
  fi
done

if ! have ip || ! have iw; then
  echo
  echo "ERROR: Both ip and iw are required for wireless interface discovery." >&2
  exit 1
fi

section "SYSTEM WIRELESS OVERVIEW"
echo "Regulatory domain:"
iw reg get 2>&1 || true

echo
echo "RF kill state:"
if have rfkill; then
  rfkill list 2>&1 || true
else
  echo "rfkill is not installed."
fi

echo
echo "NetworkManager device state:"
if have nmcli; then
  nmcli -f DEVICE,TYPE,STATE,CONNECTION device status 2>&1 || true
else
  echo "nmcli is not installed."
fi

section "HARDWARE INVENTORY"
if have lsusb; then
  echo "USB devices:"
  lsusb 2>&1 || true
  echo
  echo "USB topology and active drivers:"
  lsusb -t 2>&1 || true
  echo
  echo "USB device power descriptors:"
  lsusb -v 2>/dev/null |
    awk '
      /^Bus [0-9]+ Device [0-9]+: ID / { device=$0 }
      /MaxPower/ {
        if (device != last_device) {
          print device
          last_device=device
        }
        sub(/^[[:space:]]+/, "")
        print "  " $0
      }
    ' || true
else
  echo "lsusb is not installed; USB chipset and power details unavailable."
fi

echo
if have lspci; then
  echo "PCI network devices:"
  lspci -nnk 2>&1 |
    grep -A 3 -Ei 'network controller|wireless|ethernet controller' || true
else
  echo "lspci is not installed."
fi

section "WIRELESS INTERFACES"
contexts=("host")
if [[ "$NAMESPACE" == "all" ]]; then
  while IFS= read -r netns; do
    [[ -n "$netns" ]] && contexts+=("$netns")
  done < <(ip netns list 2>/dev/null | awk '{print $1}')
elif [[ "$NAMESPACE" != "host" ]]; then
  if ! ip netns list 2>/dev/null | awk '{print $1}' | grep -Fxq "$NAMESPACE"; then
    echo "ERROR: Network namespace does not exist: $NAMESPACE" >&2
    exit 1
  fi
  contexts=("$NAMESPACE")
fi

found_interfaces=0
for context in "${contexts[@]}"; do
  if [[ -n "$INTERFACE" ]]; then
    if run_in_context "$context" ip link show dev "$INTERFACE" >/dev/null 2>&1; then
      found_interfaces=$((found_interfaces + 1))
      report_interface "$context" "$INTERFACE"
    fi
    continue
  fi

  while IFS= read -r iface; do
    [[ -n "$iface" ]] || continue
    found_interfaces=$((found_interfaces + 1))
    report_interface "$context" "$iface"
  done < <(run_in_context "$context" iw dev 2>/dev/null |
    awk '$1 == "Interface" {print $2}')
done

if ((found_interfaces == 0)); then
  echo "No matching wireless interfaces were found in the selected namespace scope."
  if [[ -n "$INTERFACE" ]]; then
    echo "Requested interface: $INTERFACE"
    echo "Check all namespaces with: sudo ip netns list"
    echo "Check host interfaces with: ip -brief link"
  fi
  if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo to inspect interfaces inside named network namespaces."
  fi
fi

section "RASPBERRY PI TEMPERATURE, THROTTLING AND POWER"
print_temperature_zones

if have vcgencmd; then
  echo
  echo "Raspberry Pi firmware health:"
  vcgencmd measure_temp 2>&1 || true
  vcgencmd get_throttled 2>&1 || true
  vcgencmd measure_volts core 2>&1 || true
else
  echo
  echo "vcgencmd is unavailable; firmware throttling and core-voltage data not reported."
fi

echo
echo "Power-supply and thermal messages from this boot:"
if have journalctl; then
  journalctl -k -b --no-pager 2>/dev/null |
    grep -Ei 'under.?voltage|voltage normal|throttl|over.?temp|thermal' |
    tail -n 50 || true
else
  echo "journalctl is not installed."
fi

section "INTERPRETATION NOTES"
cat <<'NOTES'
- "AP: yes" means the kernel driver advertises AP mode; it does not prove that
  hostapd or WiFi-Pumpkin3 will start successfully with the desired settings.
- "monitor: yes" does not prove stable channel hopping or packet injection.
- Injection is deliberately not tested because that requires active frame
  transmission and could disrupt nearby networks.
- Current TX power appears in "Current wireless state"; per-channel maximums
  appear in the PHY capability section and remain subject to the regulatory domain.
- For association/authentication analysis, use a dedicated monitor interface
  locked to the AP channel. Do not channel-hop the radio hosting the AP.
- get_throttled=0x0 indicates no current or historical firmware throttle flags.
  Any nonzero value should be decoded against Raspberry Pi documentation.
NOTES

echo
echo "Inventory complete: $found_interfaces wireless interface(s) reported."
