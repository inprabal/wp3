#!/usr/bin/env bash
#
# Bootstrap a fresh Kali installation for the fixed WP3 deployment.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODE="DRY-RUN"
WITH_ISOLATION=0
ATTACH_INTERFACE=0
EXPECTED_ROOT="/home/kali/wifipumpkin3"
FORWARDING_CONFIG="/etc/sysctl.d/90-wp3-forwarding.conf"
BOOTSTRAP_STATE="/var/lib/wp3-isolation/bootstrap.state"

PACKAGES=(
  arp-scan
  ca-certificates
  dnsmasq
  ethtool
  hostapd
  iproute2
  iptables
  iw
  net-tools
  network-manager
  patch
  procps
  python3
  python3-flask
  rfkill
  sudo
  tmux
  util-linux
  wifipumpkin3
  wpasupplicant
)

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-bootstrap-kali.sh [options]

Options:
  --apply               Install packages and apply host/deployment changes
  --with-isolation      Also run interactive isolation setup
  --attach-interface    Also perform the confirmed wlan2 namespace handoff
  -h, --help            Show this help

Prerequisites:
  - A Kali Linux installation with APT connectivity
  - This repository already copied to /home/kali/wifipumpkin3
  - The dedicated AP adapter connected as configured in wp3-isolation.conf

Default mode is read-only. The bootstrap installs the Kali wifipumpkin3
package and supporting packages, reserves hostapd/dnsmasq for the WP3-managed
runtime, enables IPv4 forwarding through a dedicated sysctl file, and then
invokes wp3-install-fixed-deployment.sh.
USAGE
}

while (($#)); do
  case "$1" in
    --apply)
      MODE="APPLY"
      shift
      ;;
    --with-isolation)
      WITH_ISOLATION=1
      shift
      ;;
    --attach-interface)
      ATTACH_INTERFACE=1
      WITH_ISOLATION=1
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

[[ $EUID -eq 0 ]] || { echo "ERROR: Run this bootstrap with sudo." >&2; exit 1; }

step=0
section() {
  ((step += 1))
  printf '\n========== BOOTSTRAP STEP %s: %s ==========\n' "$step" "$1"
}

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

echo "WP3 fresh-Kali bootstrap"
echo "Mode:              $MODE"
echo "Repository:        $SCRIPT_DIR"
echo "Create isolation:  $([[ $WITH_ISOLATION -eq 1 ]] && echo yes || echo no)"
echo "Attach interface:  $([[ $ATTACH_INTERFACE -eq 1 ]] && echo yes || echo no)"
echo
echo "Preconditions:"
echo "  - Kali has working APT connectivity."
echo "  - This repository is already at $EXPECTED_ROOT."
echo "  - eth0, wlan0 and wlan2 roles match wp3-isolation.conf."
echo "  - Management access does not depend on wlan2."
echo "  - The reproduced AP is intentionally open (enable_security=false)."

section "Validate Kali and repository prerequisites"

[[ -r /etc/os-release ]] || fail "Cannot identify the operating system."
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == "kali" ]] || fail \
  "This bootstrap supports Kali Linux only (detected: ${ID:-unknown})."
[[ "$SCRIPT_DIR" == "$EXPECTED_ROOT" ]] || fail \
  "Copy this repository to $EXPECTED_ROOT before running the bootstrap."
[[ -x "$SCRIPT_DIR/wp3-install-fixed-deployment.sh" ]] || fail \
  "Deployment installer is missing or not executable."
[[ -r /etc/apt/sources.list || -d /etc/apt/sources.list.d ]] || fail \
  "APT sources are unavailable."
command -v apt-get >/dev/null 2>&1 || fail "apt-get is unavailable."
command -v systemctl >/dev/null 2>&1 || fail "systemctl is unavailable."
command -v sysctl >/dev/null 2>&1 || fail "sysctl is unavailable."
id kali >/dev/null 2>&1 || fail "The required kali user does not exist."
echo "[PASS] Kali host and repository layout are supported."

section "Install Kali packages"

printf 'Required packages:\n'
printf '  %s\n' "${PACKAGES[@]}"

if [[ "$MODE" == "DRY-RUN" ]]; then
  echo "[CHANGE] Would run apt-get update."
  printf '[CHANGE] Would install:'
  printf ' %q' "${PACKAGES[@]}"
  printf '\n'
else
  apt-get -o Dpkg::Use-Pty=0 update
  DEBIAN_FRONTEND=noninteractive \
    apt-get -o Dpkg::Use-Pty=0 install -y -- "${PACKAGES[@]}"
fi

if [[ "$MODE" == "APPLY" ]]; then
  dpkg-query -W -f='${Status} ${Version}\n' wifipumpkin3 2>/dev/null |
    grep -q '^install ok installed ' ||
    fail "The Kali wifipumpkin3 package did not install successfully."
  [[ -x /usr/bin/wifipumpkin3 ]] || fail \
    "Expected executable is missing: /usr/bin/wifipumpkin3"
  [[ -d /usr/lib/python3/dist-packages/wifipumpkin3 ]] || fail \
    "Expected WP3 Python package directory is missing."
  echo "[PASS] WiFi-Pumpkin3 package installation verified."
fi

section "Reserve hostapd and dnsmasq for WP3"

for unit in hostapd.service dnsmasq.service; do
  if [[ "$MODE" == "DRY-RUN" ]]; then
    echo "[CHANGE] Would disable and stop host service when installed: $unit"
  elif systemctl list-unit-files --no-legend "$unit" 2>/dev/null |
       grep -q "^${unit}[[:space:]]"; then
    systemctl disable --now "$unit"
    echo "[APPLIED] Disabled host service: $unit"
  else
    echo "[OK] Host service unit is not installed: $unit"
  fi
done

if [[ "$MODE" == "APPLY" ]]; then
  for process in hostapd dnsmasq mitmdump; do
    if pgrep -x "$process" >/dev/null 2>&1; then
      fail "Process remains active after service preparation: $process"
    fi
  done
  if pgrep -f '/usr/bin/wifipumpkin3|wp3-portal\.py' >/dev/null 2>&1; then
    fail "A WP3 or portal process is already active."
  fi
fi

section "Enable host IPv4 forwarding"

forwarding_content=$'# Managed by wp3-bootstrap-kali.sh\nnet.ipv4.ip_forward=1'
if [[ -f "$FORWARDING_CONFIG" ]] &&
   cmp -s <(printf '%s\n' "$forwarding_content") "$FORWARDING_CONFIG"; then
  echo "[OK] $FORWARDING_CONFIG is already configured."
elif [[ "$MODE" == "DRY-RUN" ]]; then
  echo "[CHANGE] Would write $FORWARDING_CONFIG"
else
  if [[ -f "$FORWARDING_CONFIG" ]]; then
    backup="${FORWARDING_CONFIG}.backup-$(date '+%Y%m%d-%H%M%S')"
    cp -a -- "$FORWARDING_CONFIG" "$backup"
    echo "[BACKUP] $backup"
  fi
  temporary="$(mktemp /etc/sysctl.d/.90-wp3-forwarding.conf.XXXXXX)"
  trap 'rm -f -- "${temporary:-}"' EXIT
  printf '%s\n' "$forwarding_content" >"$temporary"
  chmod 0644 "$temporary"
  chown root:root "$temporary"
  mv -f -- "$temporary" "$FORWARDING_CONFIG"
  temporary=""
  trap - EXIT
  sysctl -w net.ipv4.ip_forward=1 >/dev/null
  echo "[APPLIED] Enabled host IPv4 forwarding."
fi

if [[ "$MODE" == "APPLY" ]]; then
  [[ "$(sysctl -n net.ipv4.ip_forward)" == "1" ]] ||
    fail "Host IPv4 forwarding is not enabled."
fi

section "Run fixed deployment installer"

deployment_args=()
[[ "$MODE" == "APPLY" ]] && deployment_args+=(--apply)
[[ "$WITH_ISOLATION" -eq 1 ]] && deployment_args+=(--with-isolation)
[[ "$ATTACH_INTERFACE" -eq 1 ]] && deployment_args+=(--attach-interface)

packages_ready=true
for package in "${PACKAGES[@]}"; do
  if ! dpkg-query -W -f='${Status}\n' "$package" 2>/dev/null |
       grep -qx 'install ok installed'; then
    packages_ready=false
    break
  fi
done

if [[ "$MODE" == "DRY-RUN" && "$packages_ready" != true ]]; then
  echo "[CHANGE] Deployment installer will run after APT installs WP3."
  printf '  sudo %q' "$SCRIPT_DIR/wp3-install-fixed-deployment.sh"
  if ((${#deployment_args[@]})); then
    printf ' %q' "${deployment_args[@]}"
  fi
  printf '\n'
else
  "$SCRIPT_DIR/wp3-install-fixed-deployment.sh" "${deployment_args[@]}"
fi

section "Record bootstrap state"

if [[ "$MODE" == "DRY-RUN" ]]; then
  echo "[CHANGE] Would record package and repository state in $BOOTSTRAP_STATE"
else
  install -d -o root -g root -m 0700 "$(dirname "$BOOTSTRAP_STATE")"
  wp3_version="$(dpkg-query -W -f='${Version}' wifipumpkin3)"
  repository_commit="unavailable"
  if command -v git >/dev/null 2>&1 &&
     git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    repository_commit="$(git -C "$SCRIPT_DIR" rev-parse HEAD)"
  fi

  cat >"$BOOTSTRAP_STATE" <<STATE
BOOTSTRAP_COMPLETE=1
BOOTSTRAP_DATE=$(date --iso-8601=seconds)
KALI_VERSION=${VERSION_ID:-unknown}
WP3_PACKAGE_VERSION=$wp3_version
REPOSITORY_PATH=$SCRIPT_DIR
REPOSITORY_COMMIT=$repository_commit
STATE
  chmod 0600 "$BOOTSTRAP_STATE"
  echo "[APPLIED] Recorded bootstrap state: $BOOTSTRAP_STATE"
fi

section "Bootstrap summary"

if [[ "$MODE" == "DRY-RUN" ]]; then
  echo "DRY RUN COMPLETE. No packages, files, services or networking changed."
  echo "Review the output, then rerun with --apply."
else
  echo "FRESH-KALI WP3 BOOTSTRAP COMPLETE."
  echo "Required manual postconditions:"
  echo "  - Complete isolation/interface stages if they were not requested."
  echo "  - Start WP3 as kali and enter start in its tmux console."
  echo "  - Validate a real client on Zimperium-WP3-Lab."
  echo "  - Treat unresolved wp3-verify.sh failures as incomplete installation."
  if (( ATTACH_INTERFACE )); then
    echo "Next: run as kali: bash $EXPECTED_ROOT/wp3-start.sh"
  elif (( WITH_ISOLATION )); then
    echo "Next: attach wlan2, then run wp3-start.sh as kali."
  else
    echo "Next: rerun with --with-isolation when ready to create networking."
  fi
fi
