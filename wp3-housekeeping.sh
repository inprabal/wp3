#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${WP3_HOUSEKEEPING_ROOT:-$SCRIPT_DIR}"
STATE_DIR="$ROOT/mitmproxy/.state"
REPORT_DIR="$ROOT/reports"
BASELINE_DIR="$ROOT/baseline"
BASELINE_CLEANUP="${WP3_BASELINE_CLEANUP:-$ROOT/wp3-baseline-cleanup.sh}"
LOCK_DIR="$ROOT/.wp3-housekeeping.lock"

KEEP_PROXY_RUNS="${WP3_HOUSEKEEPING_KEEP_PROXY_RUNS:-5}"
KEEP_REPORTS="${WP3_HOUSEKEEPING_KEEP_REPORTS:-20}"
MODE="DRY-RUN"
BYTES_SELECTED=0
FILES_SELECTED=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [--apply]

Dry-run is the default. Retention:
  completed mitmproxy runs: $KEEP_PROXY_RUNS
  verifier reports:         $KEEP_REPORTS
  baselines:                delegated to wp3-baseline-cleanup.sh

Environment variables:
  WP3_HOUSEKEEPING_KEEP_PROXY_RUNS  Completed proxy runs to retain
  WP3_HOUSEKEEPING_KEEP_REPORTS     Verifier reports to retain
EOF
}

validate_positive_integer() {
    local name="$1"
    local value="$2"

    if [[ ! "$value" =~ ^[0-9]+$ ]] || (( 10#$value < 1 )); then
        echo "ERROR: $name must be a positive integer." >&2
        exit 2
    fi
}

if [[ "${1:-}" == "--apply" ]]; then
    MODE="APPLY"
elif [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    usage
    exit 0
elif [[ $# -gt 0 ]]; then
    usage >&2
    exit 2
fi

validate_positive_integer \
    "WP3_HOUSEKEEPING_KEEP_PROXY_RUNS" "$KEEP_PROXY_RUNS"
validate_positive_integer \
    "WP3_HOUSEKEEPING_KEEP_REPORTS" "$KEEP_REPORTS"

for directory in "$STATE_DIR" "$REPORT_DIR" "$BASELINE_DIR"; do
    if [[ -L "$directory" ]]; then
        echo "ERROR: Refusing symlinked housekeeping directory: $directory" >&2
        exit 1
    fi
done

if [[ ! -x "$BASELINE_CLEANUP" ]]; then
    echo "ERROR: Baseline cleanup helper is not executable: $BASELINE_CLEANUP" >&2
    exit 1
fi

if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "ERROR: Another WP3 housekeeping process is active: $LOCK_DIR" >&2
    exit 1
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

file_size() {
    wc -c <"$1" | tr -d '[:space:]'
}

select_file() {
    local path="$1"
    local size

    if [[ ! -e "$path" ]]; then
        return 0
    fi
    if [[ -L "$path" || ! -f "$path" ]]; then
        echo "ERROR: Refusing non-regular cleanup target: $path" >&2
        exit 1
    fi

    size="$(file_size "$path")"
    BYTES_SELECTED=$((BYTES_SELECTED + size))
    FILES_SELECTED=$((FILES_SELECTED + 1))

    if [[ "$MODE" == "APPLY" ]]; then
        rm -f -- "$path"
        printf '[DELETED] %s (%s bytes)\n' "$path" "$size"
    else
        printf '[WOULD DELETE] %s (%s bytes)\n' "$path" "$size"
    fi
}

active_run_timestamp() {
    local info_file="$STATE_DIR/current-run.env"
    local line_count log_line log_path log_name

    [[ -e "$info_file" ]] || return 0
    if [[ -L "$info_file" || ! -f "$info_file" ]]; then
        echo "ERROR: Invalid current-run metadata file: $info_file" >&2
        exit 1
    fi

    line_count="$(grep -c '^LOG_FILE=' "$info_file" || true)"
    if [[ "$line_count" != "1" ]]; then
        echo "ERROR: current-run metadata must contain one LOG_FILE entry." >&2
        exit 1
    fi

    log_line="$(grep '^LOG_FILE=' "$info_file")"
    log_path="${log_line#LOG_FILE=}"
    log_name="${log_path##*/}"
    if [[ ! "$log_name" =~ ^mitmdump-([0-9]{8}-[0-9]{6})\.log$ ]]; then
        echo "ERROR: Invalid LOG_FILE in current-run metadata." >&2
        exit 1
    fi
    printf '%s\n' "${BASH_REMATCH[1]}"
}

validate_runtime_metadata() {
    local pid_file="$STATE_DIR/mitmdump.pid"
    local pid

    if [[ ! -e "$pid_file" ]]; then
        return 0
    fi
    if [[ -L "$pid_file" || ! -f "$pid_file" ]]; then
        echo "ERROR: Invalid mitmdump PID file: $pid_file" >&2
        exit 1
    fi

    pid="$(cat "$pid_file")"
    if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
        echo "ERROR: Invalid mitmdump PID file content." >&2
        exit 1
    fi

    if kill -0 "$pid" 2>/dev/null &&
       [[ ! -f "$STATE_DIR/current-run.env" ]]; then
        echo "ERROR: Running mitmdump has no current-run metadata; refusing cleanup." >&2
        exit 1
    fi
}

collect_proxy_runs() {
    local path name

    [[ -d "$STATE_DIR" ]] || return
    shopt -s nullglob
    for path in \
        "$STATE_DIR"/mitmdump-*.log \
        "$STATE_DIR"/mitmdump-*.flows \
        "$STATE_DIR"/diagnostic-*.jsonl; do
        name="${path##*/}"
        if [[ "$name" =~ ^mitmdump-([0-9]{8}-[0-9]{6})\.(log|flows)$ ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
        elif [[ "$name" =~ ^diagnostic-([0-9]{8}-[0-9]{6})\.jsonl$ ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
        fi
    done | sort -ru
    shopt -u nullglob
}

cleanup_proxy_runs() {
    local active_timestamp completed_seen timestamp
    local -a timestamps

    active_timestamp="$(active_run_timestamp)"
    timestamps=()
    while IFS= read -r timestamp; do
        [[ -n "$timestamp" ]] && timestamps+=("$timestamp")
    done < <(collect_proxy_runs)

    echo "Mitmproxy run retention:"
    echo "  Active run: ${active_timestamp:-none}"
    echo "  Keep completed runs: $KEEP_PROXY_RUNS"

    if [[ -z "${timestamps[0]+set}" ]]; then
        return 0
    fi

    completed_seen=0
    for timestamp in "${timestamps[@]}"; do
        if [[ "$timestamp" == "$active_timestamp" ]]; then
            echo "[KEEP ACTIVE] $timestamp"
            continue
        fi

        if (( completed_seen < KEEP_PROXY_RUNS )); then
            echo "[KEEP] $timestamp"
            completed_seen=$((completed_seen + 1))
            continue
        fi

        select_file "$STATE_DIR/mitmdump-$timestamp.log"
        select_file "$STATE_DIR/mitmdump-$timestamp.flows"
        select_file "$STATE_DIR/diagnostic-$timestamp.jsonl"
    done
    return 0
}

collect_reports() {
    local path

    [[ -d "$REPORT_DIR" ]] || return
    shopt -s nullglob
    for path in "$REPORT_DIR"/wp3-verify-*.txt; do
        basename "$path"
    done | sort -r
    shopt -u nullglob
}

cleanup_reports() {
    local report index
    local -a reports

    reports=()
    while IFS= read -r report; do
        [[ -n "$report" ]] && reports+=("$report")
    done < <(collect_reports)

    echo
    echo "Verifier report retention:"
    echo "  Keep reports: $KEEP_REPORTS"

    if [[ -z "${reports[0]+set}" ]]; then
        return 0
    fi

    index=0
    for report in "${reports[@]}"; do
        if (( index < KEEP_REPORTS )); then
            echo "[KEEP] $report"
        else
            select_file "$REPORT_DIR/$report"
        fi
        index=$((index + 1))
    done
    return 0
}

cleanup_baselines() {
    echo
    echo "Baseline retention:"

    if [[ "$MODE" == "APPLY" ]]; then
        "$BASELINE_CLEANUP" --apply
    else
        "$BASELINE_CLEANUP"
    fi
}

report_deployment_backups() {
    local count

    count="$(
        find "$ROOT" -mindepth 1 -maxdepth 1 -type d \
            -name '.step*-backup-*' 2>/dev/null | wc -l |
            tr -d '[:space:]'
    )"
    echo
    echo "Deployment backups:"
    echo "  Found: $count"
    echo "  Automatic deletion: disabled"
}

echo "WP3 Housekeeping"
echo "Mode: $MODE"
echo "Root: $ROOT"
echo

validate_runtime_metadata
cleanup_proxy_runs
cleanup_reports
cleanup_baselines
report_deployment_backups

echo
printf 'Selected files: %s\n' "$FILES_SELECTED"
printf 'Selected bytes: %s\n' "$BYTES_SELECTED"
if [[ "$MODE" == "DRY-RUN" ]]; then
    echo "No proxy or report files were deleted."
    echo "Re-run with --apply after reviewing every target."
else
    echo "Housekeeping apply completed."
fi
