#!/usr/bin/env bash
#
# Move the dedicated WP3 wireless interface into or out of the WP3 namespace.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$SCRIPT_DIR/wp3-isolation.conf"
ACTION=""
APPLY=0

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-interface-handoff.sh attach|detach [--apply]

Without --apply, validates state and prints the planned transition.
attach moves the configured WP3 interface into the configured namespace.
detach returns it to the host namespace and restores NetworkManager ownership
when the attach operation recorded that it was previously managed.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -ge 1 ]] || { usage >&2; exit 2; }
ACTION="$1"
shift

case "$ACTION" in
  attach|detach) ;;
  *) echo "Unknown action: $ACTION" >&2; usage >&2; exit 2 ;;
esac

while (($#)); do
  case "$1" in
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

[[ $EUID -eq 0 ]] || { echo "ERROR: Run with sudo." >&2; exit 1; }
[[ -r "$CONFIG" ]] || { echo "ERROR: Cannot read $CONFIG" >&2; exit 1; }

# shellcheck disable=SC1090
source "$CONFIG"

: "${WP3_NETNS:?Missing WP3_NETNS}"
: "${WP3_INTERFACE:?Missing WP3_INTERFACE}"
: "${UPLINK_INTERFACE:?Missing UPLINK_INTERFACE}"
: "${WP3_STATE_DIR:?Missing WP3_STATE_DIR}"

STATE_FILE="$WP3_STATE_DIR/interface.state"

if [[ "$WP3_INTERFACE" == "$UPLINK_INTERFACE" ]]; then
  echo "ERROR: Refusing to move the configured uplink: $WP3_INTERFACE" >&2
  exit 1
fi

for protected in "${PROTECTED_INTERFACES[@]:-}"; do
  if [[ "$WP3_INTERFACE" == "$protected" ]]; then
    echo "ERROR: Refusing to move protected interface: $WP3_INTERFACE" >&2
    exit 1
  fi
done

ip netns list | awk '{print $1}' | grep -Fxq "$WP3_NETNS" || {
  echo "ERROR: Namespace does not exist: $WP3_NETNS" >&2
  exit 1
}

host_has_interface=false
namespace_has_interface=false
ip link show "$WP3_INTERFACE" >/dev/null 2>&1 && host_has_interface=true
ip netns exec "$WP3_NETNS" \
  ip link show "$WP3_INTERFACE" >/dev/null 2>&1 &&
  namespace_has_interface=true

if [[ "$ACTION" == "attach" ]]; then
  if [[ "$namespace_has_interface" == true && "$host_has_interface" == false ]]; then
    echo "[OK] $WP3_INTERFACE is already inside $WP3_NETNS."
    exit 0
  fi
  if [[ "$host_has_interface" != true || "$namespace_has_interface" == true ]]; then
    echo "ERROR: Ambiguous interface ownership for $WP3_INTERFACE." >&2
    exit 1
  fi
  if ip -4 route show default |
     awk -v dev="$WP3_INTERFACE" '
       $1 == "default" {
         for (i = 1; i <= NF; i++)
           if ($i == "dev" && $(i + 1) == dev)
             found = 1
       }
       END { exit(found ? 0 : 1) }
     '; then
    echo "ERROR: $WP3_INTERFACE carries a default route; refusing to move it." >&2
    exit 1
  fi

  echo "Planned transition: host $WP3_INTERFACE -> $WP3_NETNS"
  echo "NetworkManager will release the interface when available."
  confirmation="MOVE-WP3-INTERFACE"
else
  if [[ -f "$WP3_STATE_DIR/split-identity.state" ]]; then
    echo "ERROR: Split identity topology is active." >&2
    echo "Stop WP3, then run wp3-identity-topology.sh restore --apply first." >&2
    exit 1
  fi
  if [[ "$host_has_interface" == true && "$namespace_has_interface" == false ]]; then
    echo "[OK] $WP3_INTERFACE is already in the host namespace."
    exit 0
  fi
  if [[ "$namespace_has_interface" != true || "$host_has_interface" == true ]]; then
    echo "ERROR: Ambiguous interface ownership for $WP3_INTERFACE." >&2
    exit 1
  fi

  echo "Planned transition: $WP3_NETNS $WP3_INTERFACE -> host"
  confirmation="RETURN-WP3-INTERFACE"
fi

if (( ! APPLY )); then
  echo "DRY RUN ONLY. Rerun with --apply to perform the transition."
  exit 0
fi

[[ -t 0 ]] || {
  echo "ERROR: --apply requires an interactive terminal." >&2
  exit 1
}
read -r -p "Type exactly $confirmation to continue: " answer
[[ "$answer" == "$confirmation" ]] || { echo "Cancelled."; exit 0; }

if [[ "$ACTION" == "attach" ]]; then
  nm_managed="unknown"
  if command -v nmcli >/dev/null 2>&1; then
    nm_managed="$(
      nmcli -g GENERAL.MANAGED device show "$WP3_INTERFACE" 2>/dev/null ||
        printf 'unknown'
    )"
    nmcli device disconnect "$WP3_INTERFACE" >/dev/null 2>&1 || true
    nmcli device set "$WP3_INTERFACE" managed no
  fi

  install -d -m 0700 "$WP3_STATE_DIR"
  [[ ! -e "$STATE_FILE" ]] || {
    echo "ERROR: Interface state already exists: $STATE_FILE" >&2
    exit 1
  }

  moved=0
  restore_on_error() {
    rc=$?
    if (( rc != 0 && moved )); then
      ip netns exec "$WP3_NETNS" \
        ip link set "$WP3_INTERFACE" netns 1 2>/dev/null || true
      if [[ "$nm_managed" == "yes" ]] && command -v nmcli >/dev/null 2>&1; then
        nmcli device set "$WP3_INTERFACE" managed yes >/dev/null 2>&1 || true
      fi
    fi
    exit "$rc"
  }
  trap restore_on_error EXIT

  ip link set "$WP3_INTERFACE" down
  ip link set "$WP3_INTERFACE" netns "$WP3_NETNS"
  moved=1
  ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" up
  ip netns exec "$WP3_NETNS" iw dev "$WP3_INTERFACE" info >/dev/null

  cat >"$STATE_FILE" <<STATE
WP3_INTERFACE=$WP3_INTERFACE
WP3_NETNS=$WP3_NETNS
NM_MANAGED=$nm_managed
STATE
  chmod 0600 "$STATE_FILE"
  trap - EXIT
  echo "[APPLIED] $WP3_INTERFACE is now inside $WP3_NETNS."
  echo "[STATE] $STATE_FILE"
else
  nm_managed="unknown"
  if [[ -f "$STATE_FILE" ]]; then
    while IFS='=' read -r key value; do
      case "$key" in
        WP3_INTERFACE)
          [[ "$value" == "$WP3_INTERFACE" ]] || {
            echo "ERROR: Interface state does not match configuration." >&2
            exit 1
          }
          ;;
        WP3_NETNS)
          [[ "$value" == "$WP3_NETNS" ]] || {
            echo "ERROR: Namespace state does not match configuration." >&2
            exit 1
          }
          ;;
        NM_MANAGED) nm_managed="$value" ;;
      esac
    done <"$STATE_FILE"
  fi

  ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" down
  ip netns exec "$WP3_NETNS" ip link set "$WP3_INTERFACE" netns 1

  if [[ "$nm_managed" == "yes" ]] && command -v nmcli >/dev/null 2>&1; then
    nmcli device set "$WP3_INTERFACE" managed yes
  fi
  rm -f -- "$STATE_FILE"
  echo "[APPLIED] $WP3_INTERFACE is now in the host namespace."
fi
