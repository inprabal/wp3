#!/usr/bin/env bash

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PATCH_FILE="$ROOT/wp3-route-exists-idempotent.patch"
TMPDIR="$(mktemp -d)"
trap 'rm -rf -- "$TMPDIR"' EXIT

TARGET_DIR="$TMPDIR/usr/lib/python3/dist-packages/wifipumpkin3/core/wirelessmode"
TARGET="$TARGET_DIR/static.py"
mkdir -p "$TARGET_DIR"

cat >"$TARGET" <<'PY'
        # set interface using ifconfig, synchronously and in order
        for line in self.SettingsAP["interface"]:
            result = run(line, shell=True, capture_output=True, text=True)
            if result.returncode != 0:
                raise RuntimeError(
                    "WP3 interface command failed: {}: {}".format(
                        line, result.stderr.strip()
                    )
                )
        # check if dhcp option is enabled.
PY

patch --dry-run --forward --batch -p1 -d "$TMPDIR" \
  <"$PATCH_FILE" >/dev/null
patch --forward --batch -p1 -d "$TMPDIR" <"$PATCH_FILE" >/dev/null

grep -Fq 'line.startswith("route add ")' "$TARGET"
grep -Fq '"SIOCADDRT: File exists" in result.stderr' "$TARGET"
grep -Fq 'raise RuntimeError(' "$TARGET"

patch --dry-run --reverse --batch -p1 -d "$TMPDIR" \
  <"$PATCH_FILE" >/dev/null

echo "[PASS] WP3 duplicate-route patch applies and preserves fatal errors"
