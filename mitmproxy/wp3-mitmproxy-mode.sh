#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_USER="${WP3_MITMPROXY_USER:-kali}"
STATE_DIR="${WP3_MITMPROXY_STATE_DIR:-$SCRIPT_DIR/.state}"
MARKER="$STATE_DIR/mode-active"
LOCK_FILE="$STATE_DIR/mode.lock"
FIREWALL="$SCRIPT_DIR/wp3-mitmproxy-firewall.sh"
CONTROL="$SCRIPT_DIR/wp3-mitmproxy-control.sh"

usage() {
    echo "Usage: sudo $(basename "$0") start [throttle|response-modifier|none]"
    echo "       sudo $(basename "$0") <stop|status>"
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        echo "Run with sudo: sudo $0 $*" >&2
        exit 1
    fi
}

prepare_state_dir() {
    local run_group

    id "$RUN_USER" >/dev/null 2>&1 || {
        echo "ERROR: Runtime user does not exist: $RUN_USER" >&2
        exit 1
    }
    run_group="$(id -gn "$RUN_USER")"
    install -d -o "$RUN_USER" -g "$run_group" -m 0750 "$STATE_DIR"
}

lock_mode() {
    exec 9>"$LOCK_FILE"
    chmod 0640 "$LOCK_FILE"
    flock -x 9
}

mode_status() {
    local rule_mode

    if [[ ! -f "$MARKER" ]]; then
        echo "WP3 mitmproxy mode is inactive."
        return 1
    fi

    rule_mode="$(marker_rule_mode)"
    env WP3_MITMPROXY_HOST=0.0.0.0 "$CONTROL" status
    "$FIREWALL" verify-mode
    echo "WP3 mitmproxy mode is active."
    echo "Behavior mode: $rule_mode"
}

validate_rule_mode() {
    case "$1" in
        throttle|response-modifier|none)
            ;;
        *)
            echo "ERROR: Unsupported mitmproxy rule mode: $1" >&2
            exit 2
            ;;
    esac
}

marker_rule_mode() {
    local line

    line="$(grep -E '^RULE_MODE=(throttle|response-modifier|none)$' \
        "$MARKER" 2>/dev/null || true)"
    if [[ -n "$line" ]]; then
        printf '%s\n' "${line#RULE_MODE=}"
    else
        printf '%s\n' "throttle"
    fi
}

start_mode() {
    local rule_mode="${1:-throttle}"

    validate_rule_mode "$rule_mode"
    prepare_state_dir
    lock_mode

    if [[ -f "$MARKER" ]]; then
        if [[ "$(marker_rule_mode)" != "$rule_mode" ]]; then
            echo "ERROR: Managed mitmproxy is already active with behavior mode $(marker_rule_mode)." >&2
            echo "Stop it before switching to $rule_mode." >&2
            exit 1
        fi
        mode_status
        return
    fi
    if env WP3_MITMPROXY_HOST=0.0.0.0 "$CONTROL" status >/dev/null 2>&1; then
        echo "ERROR: mitmproxy is running outside managed proxy mode." >&2
        exit 1
    fi

    "$FIREWALL" apply --apply
    "$FIREWALL" prepare-mode --apply

    # Keep the parent lock while preventing the long-lived mitmdump child from
    # inheriting it through the controller.
    if ! env WP3_MITMPROXY_HOST=0.0.0.0 \
        WP3_MITMPROXY_RULE_MODE="$rule_mode" \
        "$CONTROL" start 9>&-; then
        "$FIREWALL" unprepare-mode --apply || true
        exit 1
    fi

    printf 'RULE_MODE=%s\n' "$rule_mode" >"$MARKER"
    chown root:root "$MARKER"
    chmod 0644 "$MARKER"
    if ! "$FIREWALL" sync-clients --apply; then
        rm -f -- "$MARKER"
        "$FIREWALL" disable-all-clients --apply || true
        env WP3_MITMPROXY_HOST=0.0.0.0 "$CONTROL" stop || true
        "$FIREWALL" unprepare-mode --apply || true
        echo "ERROR: Proxy-mode startup failed and was rolled back." >&2
        exit 1
    fi

    mode_status
}

stop_mode() {
    prepare_state_dir
    lock_mode

    rm -f -- "$MARKER"
    "$FIREWALL" disable-all-clients --apply
    env WP3_MITMPROXY_HOST=0.0.0.0 "$CONTROL" stop
    "$FIREWALL" unprepare-mode --apply
    echo "WP3 mitmproxy mode stopped safely."
}

require_root "${1:-status}"

case "${1:-}" in
    start)
        if [[ $# -gt 2 ]]; then
            usage >&2
            exit 2
        fi
        start_mode "${2:-throttle}"
        ;;
    stop)
        if [[ $# -ne 1 ]]; then
            usage >&2
            exit 2
        fi
        stop_mode
        ;;
    status)
        if [[ $# -ne 1 ]]; then
            usage >&2
            exit 2
        fi
        mode_status
        ;;
    help|-h|--help)
        usage
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
