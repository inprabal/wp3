#!/usr/bin/env bash
set -euo pipefail

BASELINE_DIR="$(cd "$(dirname "$0")" && pwd)/baseline"
MODE="DRY-RUN"
KEEP_LATEST=3

if [[ "${1:-}" == "--apply" ]]; then
    MODE="APPLY"
elif [[ $# -gt 0 ]]; then
    echo "Usage: $0 [--apply]"
    exit 1
fi

if [[ ! -d "$BASELINE_DIR" ]]; then
    echo "[ERROR] Baseline directory not found: $BASELINE_DIR"
    exit 1
fi

# Original reference baselines: never delete these.
declare -A PROTECTED=(
    ["current-20261120-171719"]=1
    ["current-20261120-173548"]=1
    ["current-20261121-140822"]=1
)

mapfile -t BASELINES < <(
    find "$BASELINE_DIR" -mindepth 1 -maxdepth 1 \
        -type d -name 'current-*' -printf '%f\n' | sort -r
)

echo "WP3 Baseline Cleanup"
echo "Mode: $MODE"
echo "Keeping latest $KEEP_LATEST + protected references"
echo

for i in "${!BASELINES[@]}"; do
    name="${BASELINES[$i]}"
    path="$BASELINE_DIR/$name"

    if [[ -n "${PROTECTED[$name]:-}" || "$i" -lt "$KEEP_LATEST" ]]; then
        echo "[KEEP]   $name"
    else
        if [[ "$MODE" == "APPLY" ]]; then
            rm -rf -- "$path"
            echo "[DELETED] $name"
        else
            echo "[WOULD DELETE] $name"
        fi
    fi
done

echo
echo "Cleanup finished. Mode: $MODE"
