#!/usr/bin/env bash
#
# Manage the optional split AP-BSSID/gateway-MAC bridge topology.

set -Eeuo pipefail
umask 077
export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
WP3_CONFIG_FILE="${WP3_CONFIG_FILE:-$SCRIPT_DIR/wp3-isolation.conf}"
# shellcheck source=wp3-network-config.sh
source "$SCRIPT_DIR/wp3-network-config.sh"

ACTION="${1:-}"
APPLY=0

usage() {
  cat <<'USAGE'
Usage: sudo ./wp3-identity-topology.sh prepare|reconcile|restore|status [--apply]

prepare    Create and validate the configured bridge before WP3 starts.
reconcile Move the WP3 gateway address to the bridge after hostapd starts.
restore    Remove the managed bridge and restore the original AP identity.
status     Show configured and runtime identity state.

Mutating actions are dry-run-only unless --apply is supplied.
USAGE
}

[[ "$ACTION" =~ ^(prepare|reconcile|restore|status)$ ]] || {
  usage >&2
  exit 2
}
shift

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

STATE_DIR="${WP3_STATE_DIR:-/var/lib/wp3-isolation}"
STATE_FILE="$STATE_DIR/split-identity.state"
NS="$WP3_NETNS"
AP="$WP3_INTERFACE"
CLIENT="$WP3_CLIENT_INTERFACE"

namespace_exists() {
  ip netns list | awk '{print $1}' | grep -Fxq "$NS"
}

namespace_interface_exists() {
  ip netns exec "$NS" ip link show "$1" >/dev/null 2>&1
}

interface_mac() {
  ip netns exec "$NS" cat "/sys/class/net/$1/address"
}

interface_type() {
  ip netns exec "$NS" iw dev "$1" info |
    awk '$1 == "type" {print $2; exit}'
}

restore_interface_type() {
  local interface="$1"
  local desired_type="$2"
  local setter_type="$desired_type"

  [[ "$(interface_type "$interface")" != "$desired_type" ]] || return 0
  if [[ "$setter_type" == "AP" ]]; then
    setter_type="__ap"
  fi
  ip netns exec "$NS" iw dev "$interface" set type "$setter_type"
}

interface_has_gateway() {
  ip netns exec "$NS" ip -4 address show dev "$1" |
    grep -Fq "$WP3_GATEWAY_CIDR"
}

ap_master() {
  ip netns exec "$NS" ip -o link show "$AP" |
    sed -n 's/.* master \([^ ]*\).*/\1/p'
}

services_stopped() {
  local pid command

  tmux has-session -t wp3 2>/dev/null && {
    echo "ERROR: WP3 tmux session is still running." >&2
    return 1
  }

  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    command="$(ps -p "$pid" -o args= 2>/dev/null || true)"
    if [[ "$command" =~ (wifipumpkin3|hostapd|dnsmasq|wp3-portal\.py|mitmdump) ]]; then
      echo "ERROR: WP3 service is still running: $command" >&2
      return 1
    fi
  done < <(ip netns pids "$NS" 2>/dev/null || true)
}

require_runtime_base() {
  namespace_exists || {
    echo "ERROR: Namespace does not exist: $NS" >&2
    return 1
  }
  namespace_interface_exists "$AP" || {
    echo "ERROR: AP interface $AP is not present in $NS." >&2
    return 1
  }
}

verify_split_runtime() {
  namespace_interface_exists "$CLIENT" || {
    echo "ERROR: Gateway bridge $CLIENT is missing." >&2
    return 1
  }
  [[ "$(ap_master)" == "$CLIENT" ]] || {
    echo "ERROR: $AP is not attached to $CLIENT." >&2
    return 1
  }
  [[ "$(interface_mac "$AP")" == "${WP3_BSSID,,}" ]] || {
    echo "ERROR: $AP does not use configured BSSID $WP3_BSSID." >&2
    return 1
  }
  [[ "$(interface_mac "$CLIENT")" == "${WP3_GATEWAY_MAC,,}" ]] || {
    echo "ERROR: $CLIENT does not use gateway MAC $WP3_GATEWAY_MAC." >&2
    return 1
  }
}

show_status() {
  echo "Split identity:     $WP3_SPLIT_IDENTITY"
  echo "AP interface:       $AP"
  echo "Configured BSSID:   ${WP3_BSSID:-adapter default}"
  echo "Client interface:   $CLIENT"
  echo "Gateway MAC:        ${WP3_GATEWAY_MAC:-interface default}"

  if ! namespace_exists; then
    echo "Runtime:            namespace missing"
    return
  fi

  if namespace_interface_exists "$AP"; then
    echo "Runtime AP MAC:     $(interface_mac "$AP")"
    echo "Runtime AP master:  $(ap_master)"
  else
    echo "Runtime AP:         missing"
  fi

  if namespace_interface_exists "$CLIENT"; then
    echo "Runtime client MAC: $(interface_mac "$CLIENT")"
    if interface_has_gateway "$CLIENT"; then
      echo "Gateway address:    $WP3_GATEWAY_CIDR on $CLIENT"
    else
      echo "Gateway address:    absent from $CLIENT"
    fi
  fi

  if [[ -f "$STATE_FILE" ]]; then
    echo "Managed state:      $STATE_FILE"
  else
    echo "Managed state:      absent"
  fi
}

if [[ "$ACTION" == "status" ]]; then
  show_status
  exit 0
fi

if [[ "$WP3_SPLIT_IDENTITY" != "true" ]]; then
  echo "[OK] Split identity mode is disabled; no topology change is required."
  exit 0
fi

if ((APPLY)); then
  [[ $EUID -eq 0 ]] || {
    echo "ERROR: --apply must be run with sudo." >&2
    exit 1
  }
fi

require_runtime_base

case "$ACTION" in
  prepare)
    services_stopped

    if [[ -f "$STATE_FILE" ]]; then
      verify_split_runtime
      echo "[OK] Split identity topology is already prepared."
      exit 0
    fi

    namespace_interface_exists "$CLIENT" && {
      echo "ERROR: Refusing to adopt existing interface $CLIENT." >&2
      exit 1
    }

    echo "Prepare split identity topology:"
    echo "  $AP BSSID:       $WP3_BSSID"
    echo "  $CLIENT MAC:     $WP3_GATEWAY_MAC"
    echo "  Gateway address: $WP3_GATEWAY_CIDR"

    if (( ! APPLY )); then
      echo "DRY RUN ONLY. Rerun with --apply to prepare the topology."
      exit 0
    fi

    original_mac="$(interface_mac "$AP")"
    original_type="$(interface_type "$AP")"
    original_up=0
    if ip netns exec "$NS" ip link show "$AP" |
       head -n 1 |
       grep -q '<[^>]*UP'; then
      original_up=1
    fi
    gateway_was_on_ap=0
    interface_has_gateway "$AP" && gateway_was_on_ap=1
    created_bridge=0
    attached_ap=0
    changed_ap_mac=0

    rollback_prepare() {
      local status=$?
      set +e
      if ((status != 0)); then
        echo "ERROR: Split identity preparation failed; rolling back." >&2
        ip netns exec "$NS" ip link set "$AP" down
        if ((attached_ap)); then
          ip netns exec "$NS" ip link set "$AP" nomaster
        fi
        if ((created_bridge)); then
          ip netns exec "$NS" ip link set "$CLIENT" down
          ip netns exec "$NS" ip link delete "$CLIENT" type bridge
        fi
        if ((changed_ap_mac)); then
          restore_interface_type "$AP" "$original_type"
          ip netns exec "$NS" ip link set "$AP" address "$original_mac"
        fi
        if ((gateway_was_on_ap)); then
          ip netns exec "$NS" ip address replace "$WP3_GATEWAY_CIDR" dev "$AP"
        fi
        if ((original_up)); then
          ip netns exec "$NS" ip link set "$AP" up
        fi
      fi
      exit "$status"
    }
    trap rollback_prepare EXIT

    ip netns exec "$NS" ip link set "$AP" down
    ip netns exec "$NS" ip link set "$AP" address "$WP3_BSSID"
    changed_ap_mac=1
    ip netns exec "$NS" ip link add "$CLIENT" type bridge
    created_bridge=1
    ip netns exec "$NS" ip link set "$AP" master "$CLIENT"
    attached_ap=1
    ip netns exec "$NS" ip link set "$CLIENT" address "$WP3_GATEWAY_MAC"
    ip netns exec "$NS" ip link set "$CLIENT" up
    ip netns exec "$NS" ip link set "$AP" up

    if ((gateway_was_on_ap)); then
      ip netns exec "$NS" ip address del "$WP3_GATEWAY_CIDR" dev "$AP"
      ip netns exec "$NS" ip address replace "$WP3_GATEWAY_CIDR" dev "$CLIENT"
    fi

    verify_split_runtime
    install -d -m 0700 "$STATE_DIR"
    cat >"$STATE_FILE" <<STATE
WP3_NETNS=$NS
WP3_INTERFACE=$AP
WP3_GATEWAY_INTERFACE=$CLIENT
ORIGINAL_MAC=$original_mac
ORIGINAL_TYPE=$original_type
ORIGINAL_UP=$original_up
GATEWAY_WAS_ON_AP=$gateway_was_on_ap
STATE
    chmod 0600 "$STATE_FILE"
    trap - EXIT
    echo "[APPLIED] Split identity topology prepared."
    ;;

  reconcile)
    [[ -f "$STATE_FILE" ]] || {
      echo "ERROR: Split identity state is missing: $STATE_FILE" >&2
      exit 1
    }
    verify_split_runtime

    echo "Reconcile gateway address onto $CLIENT: $WP3_GATEWAY_CIDR"
    if (( ! APPLY )); then
      echo "DRY RUN ONLY. Rerun with --apply to reconcile the gateway."
      exit 0
    fi

    if interface_has_gateway "$AP"; then
      ip netns exec "$NS" ip address del "$WP3_GATEWAY_CIDR" dev "$AP"
    fi
    ip netns exec "$NS" ip address replace "$WP3_GATEWAY_CIDR" dev "$CLIENT"
    interface_has_gateway "$CLIENT"
    echo "[APPLIED] Gateway address is on $CLIENT."
    ;;

  restore)
    [[ -f "$STATE_FILE" ]] || {
      echo "[OK] Split identity topology state is already absent."
      exit 0
    }
    services_stopped

    declare -A state=()
    while IFS='=' read -r key value; do
      [[ -n "$key" ]] && state["$key"]="$value"
    done <"$STATE_FILE"

    for key in WP3_NETNS WP3_INTERFACE WP3_GATEWAY_INTERFACE \
      ORIGINAL_MAC ORIGINAL_TYPE ORIGINAL_UP GATEWAY_WAS_ON_AP; do
      [[ -n "${state[$key]:-}" ]] || {
        echo "ERROR: Split identity state is missing $key." >&2
        exit 1
      }
    done
    [[ "${state[WP3_NETNS]}" == "$NS" &&
       "${state[WP3_INTERFACE]}" == "$AP" &&
       "${state[WP3_GATEWAY_INTERFACE]}" == "$CLIENT" ]] || {
      echo "ERROR: Split identity state does not match configuration." >&2
      exit 1
    }

    echo "Restore original AP identity and remove $CLIENT."
    if (( ! APPLY )); then
      echo "DRY RUN ONLY. Rerun with --apply to restore the topology."
      exit 0
    fi

    if namespace_interface_exists "$CLIENT"; then
      ip netns exec "$NS" ip address del "$WP3_GATEWAY_CIDR" \
        dev "$CLIENT" 2>/dev/null || true
    fi
    ip netns exec "$NS" ip link set "$AP" down
    ip netns exec "$NS" ip link set "$AP" nomaster 2>/dev/null || true
    if namespace_interface_exists "$CLIENT"; then
      ip netns exec "$NS" ip link set "$CLIENT" down
      ip netns exec "$NS" ip link delete "$CLIENT" type bridge
    fi
    restore_interface_type "$AP" "${state[ORIGINAL_TYPE]}"
    ip netns exec "$NS" ip link set "$AP" address "${state[ORIGINAL_MAC]}"
    if [[ "${state[GATEWAY_WAS_ON_AP]}" == "1" ]]; then
      ip netns exec "$NS" ip address replace "$WP3_GATEWAY_CIDR" dev "$AP"
    fi
    if [[ "${state[ORIGINAL_UP]}" == "1" ]]; then
      ip netns exec "$NS" ip link set "$AP" up
    fi
    rm -f -- "$STATE_FILE"
    echo "[APPLIED] Original AP topology restored."
    ;;
esac
