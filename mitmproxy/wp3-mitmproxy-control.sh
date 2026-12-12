#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../wp3-network-config.sh
source "$SCRIPT_DIR/../wp3-network-config.sh"
NS="${WP3_MITMPROXY_NAMESPACE:-$WP3_NETNS}"
RUN_USER="${WP3_MITMPROXY_USER:-kali}"
LISTEN_HOST="${WP3_MITMPROXY_HOST:-127.0.0.1}"
LISTEN_PORT="${WP3_MITMPROXY_PORT:-8081}"
STATE_DIR="${WP3_MITMPROXY_STATE_DIR:-$SCRIPT_DIR/.state}"
CONF_DIR="$STATE_DIR/conf"
DIAGNOSTIC_ADDON="$SCRIPT_DIR/addons/wp3_diagnostic.py"
THROTTLE_ADDON="$SCRIPT_DIR/addons/wp3_throttle.py"
RESPONSE_MODIFIER_ADDON="$SCRIPT_DIR/addons/wp3_response_modifier.py"
THROTTLE_PROFILES="$SCRIPT_DIR/addons/wp3_profiles.py"
THROTTLE_RULES_CLI="$SCRIPT_DIR/wp3-mitmproxy-rules.py"
THROTTLE_RULES_FILE="$STATE_DIR/throttle-rules.json"
RULE_MODE="${WP3_MITMPROXY_RULE_MODE:-throttle}"
PID_FILE="$STATE_DIR/mitmdump.pid"
INFO_FILE="$STATE_DIR/current-run.env"
START_TIMEOUT="${WP3_MITMPROXY_START_TIMEOUT:-10}"
STOP_TIMEOUT="${WP3_MITMPROXY_STOP_TIMEOUT:-10}"

IP_BIN="${IP_BIN:-/usr/sbin/ip}"
MITMDUMP_BIN="${MITMDUMP_BIN:-/usr/bin/mitmdump}"
SETPRIV_BIN="${SETPRIV_BIN:-/usr/bin/setpriv}"
PYTHON_BIN="${PYTHON_BIN:-/usr/bin/python3}"

usage() {
    cat <<EOF
Usage: sudo $(basename "$0") <start|stop|status>

Environment variables:
  WP3_MITMPROXY_NAMESPACE      Network namespace (default: wp3-ns)
  WP3_MITMPROXY_USER           Runtime user (default: kali)
  WP3_MITMPROXY_HOST           Listen address (default: 127.0.0.1)
  WP3_MITMPROXY_PORT           Listen port (default: 8081)
  WP3_MITMPROXY_STATE_DIR      PID, log and capture directory
  WP3_MITMPROXY_RULE_MODE      throttle, response-modifier or none
  WP3_MITMPROXY_START_TIMEOUT  Startup timeout in seconds (default: 10)
  WP3_MITMPROXY_STOP_TIMEOUT   Stop timeout in seconds (default: 10)
  PYTHON_BIN                   Python 3 executable (default: /usr/bin/python3)
EOF
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        echo "Run with sudo: sudo $0 $*" >&2
        exit 1
    fi
}

validate_positive_integer() {
    local name="$1"
    local value="$2"

    if [[ ! "$value" =~ ^[0-9]+$ ]] || (( 10#$value < 1 )); then
        echo "ERROR: $name must be a positive integer." >&2
        exit 2
    fi
}

validate_rule_mode() {
    case "$RULE_MODE" in
        throttle|response-modifier|none)
            ;;
        *)
            echo "ERROR: Unsupported WP3_MITMPROXY_RULE_MODE: $RULE_MODE" >&2
            exit 2
            ;;
    esac
}

validate_environment() {
    validate_rule_mode
    validate_positive_integer "WP3_MITMPROXY_PORT" "$LISTEN_PORT"
    if (( 10#$LISTEN_PORT > 65535 )); then
        echo "ERROR: WP3_MITMPROXY_PORT must not exceed 65535." >&2
        exit 2
    fi
    validate_positive_integer "WP3_MITMPROXY_START_TIMEOUT" "$START_TIMEOUT"
    validate_positive_integer "WP3_MITMPROXY_STOP_TIMEOUT" "$STOP_TIMEOUT"

    [[ -x "$IP_BIN" ]] || {
        echo "ERROR: ip executable not found: $IP_BIN" >&2
        exit 1
    }
    [[ -x "$MITMDUMP_BIN" ]] || {
        echo "ERROR: mitmdump executable not found: $MITMDUMP_BIN" >&2
        exit 1
    }
    [[ -x "$SETPRIV_BIN" ]] || {
        echo "ERROR: setpriv executable not found: $SETPRIV_BIN" >&2
        exit 1
    }
    [[ -x "$PYTHON_BIN" ]] || {
        echo "ERROR: Python executable not found: $PYTHON_BIN" >&2
        exit 1
    }
    [[ -r "$DIAGNOSTIC_ADDON" ]] || {
        echo "ERROR: Diagnostic addon not readable: $DIAGNOSTIC_ADDON" >&2
        exit 1
    }
    if [[ "$RULE_MODE" == "throttle" ]]; then
        [[ -r "$THROTTLE_ADDON" ]] || {
            echo "ERROR: Throttle addon not readable: $THROTTLE_ADDON" >&2
            exit 1
        }
        [[ -r "$THROTTLE_PROFILES" ]] || {
            echo "ERROR: Throttle profiles not readable: $THROTTLE_PROFILES" >&2
            exit 1
        }
        [[ -r "$THROTTLE_RULES_CLI" ]] || {
            echo "ERROR: Throttle rules CLI not readable: $THROTTLE_RULES_CLI" >&2
            exit 1
        }
    elif [[ "$RULE_MODE" == "response-modifier" ]]; then
        [[ -r "$RESPONSE_MODIFIER_ADDON" ]] || {
            echo "ERROR: Response modifier addon not readable: $RESPONSE_MODIFIER_ADDON" >&2
            exit 1
        }
    fi
    id "$RUN_USER" >/dev/null 2>&1 || {
        echo "ERROR: Runtime user does not exist: $RUN_USER" >&2
        exit 1
    }
    "$IP_BIN" netns list | grep -Eq "^${NS}([[:space:]]|$)" || {
        echo "ERROR: Network namespace does not exist: $NS" >&2
        exit 1
    }
}

read_pid() {
    local pid

    [[ -f "$PID_FILE" ]] || return 1
    pid="$(cat "$PID_FILE")"
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "$pid"
}

is_running() {
    local pid

    pid="$(read_pid)" || return 1
    kill -0 "$pid" 2>/dev/null
}

listener_is_ready() {
    "$IP_BIN" netns exec "$NS" \
        ss -H -lnt "sport = :$LISTEN_PORT" |
        grep -Fq "${LISTEN_HOST}:${LISTEN_PORT}"
}

remove_runtime_files() {
    rm -f -- "$PID_FILE" "$INFO_FILE"
}

start_proxy() {
    local run_group run_uid run_gid timestamp log_file capture_file
    local diagnostic_file pid elapsed
    local -a behavior_args

    validate_environment
    run_group="$(id -gn "$RUN_USER")"
    run_uid="$(id -u "$RUN_USER")"
    run_gid="$(id -g "$RUN_USER")"
    install -d -o "$RUN_USER" -g "$run_group" -m 0750 "$STATE_DIR"
    install -d -o "$RUN_USER" -g "$run_group" -m 0700 "$CONF_DIR"
    behavior_args=()
    if [[ "$RULE_MODE" == "throttle" ]]; then
        if [[ ! -e "$THROTTLE_RULES_FILE" ]]; then
            install -o "$RUN_USER" -g "$run_group" -m 0640 \
                /dev/null "$THROTTLE_RULES_FILE"
            printf '{\n  "rules": [],\n  "version": 1\n}\n' \
                >"$THROTTLE_RULES_FILE"
        fi
        if [[ -L "$THROTTLE_RULES_FILE" ]] ||
           [[ ! -f "$THROTTLE_RULES_FILE" ]]; then
            echo "ERROR: Throttle rules path must be a regular file: $THROTTLE_RULES_FILE" >&2
            exit 1
        fi
        if ! "$SETPRIV_BIN" \
            --reuid="$run_uid" \
            --regid="$run_gid" \
            --init-groups \
            "$PYTHON_BIN" "$THROTTLE_RULES_CLI" \
            --file "$THROTTLE_RULES_FILE" validate; then
            echo "ERROR: Refusing startup with invalid throttle rules." >&2
            exit 1
        fi
        behavior_args=(
            -s "$THROTTLE_ADDON"
            --set "wp3_throttle_rules=$THROTTLE_RULES_FILE"
        )
    elif [[ "$RULE_MODE" == "response-modifier" ]]; then
        behavior_args=(-s "$RESPONSE_MODIFIER_ADDON")
    fi

    if is_running; then
        echo "ERROR: mitmdump is already running with PID $(read_pid)." >&2
        exit 1
    fi
    remove_runtime_files

    if "$IP_BIN" netns exec "$NS" \
        ss -H -lnt "sport = :$LISTEN_PORT" | grep -q .; then
        echo "ERROR: Port $LISTEN_PORT is already listening inside $NS." >&2
        exit 1
    fi

    timestamp="$(date '+%Y%m%d-%H%M%S')"
    log_file="$STATE_DIR/mitmdump-$timestamp.log"
    capture_file="$STATE_DIR/mitmdump-$timestamp.flows"
    diagnostic_file="$STATE_DIR/diagnostic-$timestamp.jsonl"
    install -o "$RUN_USER" -g "$run_group" -m 0640 /dev/null "$log_file"
    install -o "$RUN_USER" -g "$run_group" -m 0640 /dev/null "$capture_file"
    install -o "$RUN_USER" -g "$run_group" -m 0640 /dev/null "$diagnostic_file"

    "$IP_BIN" netns exec "$NS" \
        "$SETPRIV_BIN" \
        --reuid="$run_uid" \
        --regid="$run_gid" \
        --init-groups \
        "$MITMDUMP_BIN" \
        --mode transparent \
        --listen-host "$LISTEN_HOST" \
        --listen-port "$LISTEN_PORT" \
        --set confdir="$CONF_DIR" \
        --set block_global=false \
        -s "$DIAGNOSTIC_ADDON" \
        --set wp3_diagnostic_log="$diagnostic_file" \
        "${behavior_args[@]}" \
        --save-stream-file "$capture_file" \
        >"$log_file" 2>&1 &
    pid=$!

    printf '%s\n' "$pid" >"$PID_FILE"
    {
        printf 'NAMESPACE=%q\n' "$NS"
        printf 'LISTEN_HOST=%q\n' "$LISTEN_HOST"
        printf 'LISTEN_PORT=%q\n' "$LISTEN_PORT"
        printf 'CONF_DIR=%q\n' "$CONF_DIR"
        printf 'LOG_FILE=%q\n' "$log_file"
        printf 'CAPTURE_FILE=%q\n' "$capture_file"
        printf 'DIAGNOSTIC_LOG=%q\n' "$diagnostic_file"
        printf 'RULE_MODE=%q\n' "$RULE_MODE"
        if [[ "$RULE_MODE" == "throttle" ]]; then
            printf 'THROTTLE_RULES=%q\n' "$THROTTLE_RULES_FILE"
        fi
    } >"$INFO_FILE"
    chown "$RUN_USER:$run_group" "$INFO_FILE"

    elapsed=0
    while (( elapsed < START_TIMEOUT )); do
        if ! kill -0 "$pid" 2>/dev/null; then
            wait "$pid" 2>/dev/null || true
            echo "ERROR: mitmdump exited during startup. Log: $log_file" >&2
            tail -n 30 "$log_file" >&2
            remove_runtime_files
            exit 1
        fi

        if listener_is_ready; then
            echo "WP3 mitmproxy started."
            echo "  PID:       $pid"
            echo "  Namespace: $NS"
            echo "  Mode:      transparent"
            echo "  Listener:  $LISTEN_HOST:$LISTEN_PORT"
            echo "  Log:       $log_file"
            echo "  Capture:   $capture_file"
            echo "  Diagnostic: $diagnostic_file"
            echo "  Behavior mode: $RULE_MODE"
            if [[ "$RULE_MODE" == "throttle" ]]; then
                echo "  Throttle rules: $THROTTLE_RULES_FILE"
            fi
            echo "  Redirect:  not configured"
            return
        fi

        sleep 1
        ((elapsed += 1))
    done

    echo "ERROR: mitmdump did not listen within ${START_TIMEOUT}s." >&2
    stop_proxy
    exit 1
}

stop_proxy() {
    local pid elapsed

    pid="$(read_pid)" || {
        echo "WP3 mitmproxy is not running."
        remove_runtime_files
        return
    }

    if ! kill -0 "$pid" 2>/dev/null; then
        echo "WP3 mitmproxy is not running; removing stale state."
        remove_runtime_files
        return
    fi

    if ! ps -p "$pid" -o command= | grep -q '[m]itmdump'; then
        echo "ERROR: PID $pid does not belong to mitmdump; refusing to stop it." >&2
        exit 1
    fi

    kill -TERM "$pid"
    elapsed=0
    while kill -0 "$pid" 2>/dev/null && (( elapsed < STOP_TIMEOUT )); do
        sleep 1
        ((elapsed += 1))
    done

    if kill -0 "$pid" 2>/dev/null; then
        echo "ERROR: mitmdump did not stop within ${STOP_TIMEOUT}s." >&2
        exit 1
    fi

    wait "$pid" 2>/dev/null || true
    remove_runtime_files
    echo "WP3 mitmproxy stopped."
}

show_status() {
    local pid

    validate_environment
    if ! is_running; then
        echo "WP3 mitmproxy is not running."
        exit 1
    fi

    pid="$(read_pid)"
    if ! ps -p "$pid" -o command= | grep -q '[m]itmdump'; then
        echo "ERROR: PID $pid does not belong to mitmdump." >&2
        exit 1
    fi
    if ! listener_is_ready; then
        echo "ERROR: mitmdump PID $pid is running without the expected listener." >&2
        exit 1
    fi

    echo "WP3 mitmproxy is running with PID $pid."
    cat "$INFO_FILE"
}

require_root "${1:-status}"

case "${1:-}" in
    start)
        start_proxy
        ;;
    stop)
        stop_proxy
        ;;
    status)
        show_status
        ;;
    help|-h|--help)
        usage
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
