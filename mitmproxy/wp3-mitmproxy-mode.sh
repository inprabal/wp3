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
    echo "Usage: sudo $(basename "$0") <start|stop|status>"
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
    if [[ ! -f "$MARKER" ]]; then
        echo "WP3 mitmproxy mode is inactive."
        return 1
    fi

    env WP3_MITMPROXY_HOST=0.0.0.0 "$CONTROL" status
    "$FIREWALL" verify-mode
    echo "WP3 mitmproxy mode is active."
}

start_mode() {
    prepare_state_dir
    lock_mode

    if [[ -f "$MARKER" ]]; then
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
    if ! env WP3_MITMPROXY_HOST=0.0.0.0 "$CONTROL" start 9>&-; then
        "$FIREWALL" unprepare-mode --apply || true
        exit 1
    fi

    install -o root -g root -m 0644 /dev/null "$MARKER"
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
        start_mode
        ;;
    stop)
        stop_mode
        ;;
    status)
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
