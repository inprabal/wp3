#!/usr/bin/env bash
#
# Reproduce the established fixed 172.16.0.0/24 WP3 deployment on Kali.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODE="DRY-RUN"
WITH_ISOLATION=0
ATTACH_INTERFACE=0
PORTAL_USER="${WP3_PORTAL_USER:-kali}"
EXPECTED_ROOT="/home/kali/wifipumpkin3"
WP3_PACKAGE_ROOT="/usr/lib/python3/dist-packages/wifipumpkin3"
WP3_DEFAULT_TREE="$WP3_PACKAGE_ROOT/data/config"
WP3_USER_ROOT="/home/kali/.config/wifipumpkin3"
WP3_ACTIVE_CONFIG="$WP3_USER_ROOT/config/app/config.ini"

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-install-fixed-deployment.sh [options]

Options:
  --apply               Apply software and configuration changes
  --with-isolation      Also run isolation setup (interactive with --apply)
  --attach-interface    Also move wlan2 into wp3-ns after isolation setup
  -h, --help            Show this help

Default mode is a read-only dry run. The installer prepares the fixed
172.16.0.0/24 deployment but does not start WP3 or the captive portal.
--attach-interface implies --with-isolation and requires a separate explicit
confirmation before host networking is changed.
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

[[ $EUID -eq 0 ]] || { echo "ERROR: Run this installer with sudo." >&2; exit 1; }

step=0
section() {
  ((step += 1))
  printf '\n========== STEP %s: %s ==========\n' "$step" "$1"
}

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

echo "WP3 fixed deployment installer"
echo "Mode:              $MODE"
echo "Repository:        $SCRIPT_DIR"
echo "Portal user:       $PORTAL_USER"
echo "Create isolation:  $([[ $WITH_ISOLATION -eq 1 ]] && echo yes || echo no)"
echo "Attach interface:  $([[ $ATTACH_INTERFACE -eq 1 ]] && echo yes || echo no)"
echo
echo "Preconditions:"
echo "  - WiFi-Pumpkin3 is installed from Kali APT."
echo "  - No WP3 runtime from an earlier attempt is active."
echo "  - wp3-isolation.conf describes this host and its interfaces."
echo "  - Independent management access remains available."

section "Validate installation layout"

[[ "$SCRIPT_DIR" == "$EXPECTED_ROOT" ]] || fail \
  "Current scripts require the repository at $EXPECTED_ROOT (found $SCRIPT_DIR)."
id "$PORTAL_USER" >/dev/null 2>&1 || fail "Required user does not exist: $PORTAL_USER"
PORTAL_GROUP="$(id -gn "$PORTAL_USER")"
[[ -d "$WP3_PACKAGE_ROOT" ]] || fail \
  "Install WiFi-Pumpkin3 before running this installer."
[[ -d "$WP3_DEFAULT_TREE" ]] || fail \
  "WP3 default configuration tree is missing: $WP3_DEFAULT_TREE"

required_commands=(
  awk cmp cp dnsmasq flock grep hostapd install ip iptables iw patch
  pgrep python3 runuser sha256sum sudo sysctl tmux visudo wifipumpkin3
)
missing_commands=()
for command in "${required_commands[@]}"; do
  command -v "$command" >/dev/null 2>&1 || missing_commands+=("$command")
done
if ((${#missing_commands[@]})); then
  fail "Missing required commands: ${missing_commands[*]}"
fi
if ! command -v ip6tables-legacy >/dev/null 2>&1 &&
   ! command -v ip6tables >/dev/null 2>&1; then
  fail "Missing required IPv6 firewall command: ip6tables-legacy or ip6tables"
fi
if (( ATTACH_INTERFACE )) && ! command -v nmcli >/dev/null 2>&1; then
  fail "nmcli is required when --attach-interface is requested."
fi
echo "[PASS] Installation layout and required commands are available."

section "Verify patch integrity"

(
  cd "$SCRIPT_DIR"
  sha256sum -c wp3-core-20261120.patch.sha256
  sha256sum -c wp3-route-exists-idempotent.patch.sha256
  sha256sum -c wp3-config-80211n-20261129.patch.sha256
  sha256sum -c wp3-dhcp-ui-configurable.patch.sha256
)

apply_patch_file() {
  local patch_file="$1"
  local label="$2"

  if patch --dry-run --forward --batch -p1 -d / \
      <"$patch_file" >/dev/null 2>&1; then
    if [[ "$MODE" == "APPLY" ]]; then
      patch --forward --batch --backup --version-control=numbered \
        -p1 -d / <"$patch_file"
      echo "[APPLIED] $label"
    else
      echo "[CHANGE] $label is ready to apply."
    fi
  elif patch --dry-run --reverse --batch -p1 -d / \
      <"$patch_file" >/dev/null 2>&1; then
    echo "[OK] $label is already applied."
  else
    fail "$label does not apply cleanly and is not detected as already applied."
  fi
}

section "Apply WP3 core patch"
apply_patch_file "$SCRIPT_DIR/wp3-core-20261120.patch" "WP3 core patch"

section "Apply idempotent WP3 route patch"
apply_patch_file \
  "$SCRIPT_DIR/wp3-route-exists-idempotent.patch" \
  "Idempotent WP3 route patch"

section "Apply configurable WP3 DHCP UI patch"
apply_patch_file \
  "$SCRIPT_DIR/wp3-dhcp-ui-configurable.patch" \
  "Configurable WP3 DHCP UI patch"

section "Initialize Kali-user WP3 configuration"

if [[ -f "$WP3_ACTIVE_CONFIG" ]]; then
  echo "[OK] Active WP3 configuration exists: $WP3_ACTIVE_CONFIG"
elif [[ "$MODE" == "DRY-RUN" ]]; then
  echo "[CHANGE] Would initialize $WP3_USER_ROOT from $WP3_DEFAULT_TREE"
else
  [[ ! -e "$WP3_USER_ROOT" ]] || fail \
    "$WP3_USER_ROOT exists but $WP3_ACTIVE_CONFIG is missing; inspect it manually."
  install -d -o "$PORTAL_USER" -g "$PORTAL_GROUP" -m 0700 "$WP3_USER_ROOT"
  cp -a -- "$WP3_DEFAULT_TREE" "$WP3_USER_ROOT/"
  chown -R "$PORTAL_USER:$PORTAL_GROUP" "$WP3_USER_ROOT"
  echo "[APPLIED] Initialized WP3 configuration for $PORTAL_USER."
fi

if [[ "$MODE" == "DRY-RUN" && ! -f "$WP3_ACTIVE_CONFIG" ]]; then
  echo "[INFO] Remaining config-dependent dry-run steps describe apply-time work."
else
  section "Apply 802.11n configuration patch"
  apply_patch_file \
    "$SCRIPT_DIR/wp3-config-80211n-20261129.patch" \
    "WP3 802.11n configuration patch"
fi

section "Provision fixed WP3 profile and dnsmasq configuration"

provision_args=()
[[ "$MODE" == "APPLY" ]] && provision_args+=(--apply)
if [[ -f "$WP3_ACTIVE_CONFIG" ]]; then
  "$SCRIPT_DIR/wp3-provision-fixed-network.sh" "${provision_args[@]}"
else
  echo "[CHANGE] Fixed network provisioning will run after config initialization."
fi

section "Install captive portal authorizer"

authorizer_args=()
[[ "$MODE" == "APPLY" ]] && authorizer_args+=(--apply)
WP3_PORTAL_USER="$PORTAL_USER" \
  "$SCRIPT_DIR/wp3-install-portal-authorizer.sh" "${authorizer_args[@]}"

section "Validate isolation prerequisites"
"$SCRIPT_DIR/wp3-isolation-preflight.sh"

if (( WITH_ISOLATION )); then
  section "Create isolated namespace topology"
  if [[ -f /var/lib/wp3-isolation/setup.state ]] &&
     ip netns list | awk '{print $1}' | grep -Fxq wp3-ns; then
    echo "[OK] Isolation topology is already recorded and present."
  else
    isolation_args=()
    [[ "$MODE" == "APPLY" ]] && isolation_args+=(--apply)
    "$SCRIPT_DIR/wp3-isolation-setup.sh" "${isolation_args[@]}"
  fi
else
  echo "[INFO] Isolation creation was not requested."
fi

if (( ATTACH_INTERFACE )); then
  section "Attach dedicated wireless interface"
  handoff_args=(attach)
  [[ "$MODE" == "APPLY" ]] && handoff_args+=(--apply)
  "$SCRIPT_DIR/wp3-interface-handoff.sh" "${handoff_args[@]}"
else
  echo "[INFO] Wireless interface handoff was not requested."
fi

section "Installation summary"
if [[ "$MODE" == "DRY-RUN" ]]; then
  echo "DRY RUN COMPLETE. No installer-managed files or network state changed."
  echo "Review all steps, then rerun with --apply."
else
  echo "FIXED WP3 DEPLOYMENT PREPARATION COMPLETE."
  echo "Required manual postconditions:"
  echo "  - Complete any isolation/interface stages not requested in this run."
  echo "  - Start wp3-start.sh as kali and type start in the WP3 tmux console."
  echo "  - Validate a real client DHCP, portal authorization and internet flow."
  if (( ATTACH_INTERFACE )); then
    echo "Next: run as kali: bash $EXPECTED_ROOT/wp3-start.sh"
  elif (( WITH_ISOLATION )); then
    echo "Next: attach wlan2 with wp3-interface-handoff.sh, then start WP3."
  else
    echo "Next: create isolation with --with-isolation, attach wlan2, then start WP3."
  fi
fi
