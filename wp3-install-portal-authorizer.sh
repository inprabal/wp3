#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="$SCRIPT_DIR/wp3-authorize.sh"
TARGET="/usr/local/sbin/wp3-authorize"
SUDOERS_TARGET="/etc/sudoers.d/wp3-authorize"
PROXY_FIREWALL="$SCRIPT_DIR/mitmproxy/wp3-mitmproxy-firewall.sh"
PORTAL_USER="${WP3_PORTAL_USER:-kali}"
MODE="DRY-RUN"

if [[ "${1:-}" == "--apply" ]]; then
    MODE="APPLY"
elif [[ $# -gt 0 ]]; then
    echo "Usage: sudo $0 [--apply]"
    exit 2
fi

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0 [--apply]"
    exit 1
fi

if [[ ! -f "$SOURCE" ]]; then
    echo "ERROR: Authorization source not found: $SOURCE"
    exit 1
fi

if [[ ! -x "$PROXY_FIREWALL" ]]; then
    echo "ERROR: Proxy firewall helper is missing or not executable: $PROXY_FIREWALL"
    exit 1
fi

if ! id "$PORTAL_USER" >/dev/null 2>&1; then
    echo "ERROR: Portal user does not exist: $PORTAL_USER"
    exit 1
fi

if ! command -v visudo >/dev/null 2>&1; then
    echo "ERROR: visudo is required to validate the sudoers rule."
    exit 1
fi

bash -n "$SOURCE"
bash -n "$PROXY_FIREWALL"

echo "WP3 portal authorizer installation"
echo "Mode: $MODE"
echo "Source: $SOURCE"
echo "Target: $TARGET"
echo "Portal user: $PORTAL_USER"

if [[ "$MODE" == "DRY-RUN" ]]; then
    echo
    echo "Would install:"
    echo "  $SOURCE -> $TARGET (root:root 0755)"
    echo "  $SUDOERS_TARGET (root:root 0440)"
    echo
    echo "Run with --apply to install."
    exit 0
fi

if [[ -f "$TARGET" ]] && ! cmp -s "$SOURCE" "$TARGET"; then
    backup="${TARGET}.bak-$(date '+%Y%m%d-%H%M%S')"
    cp -p -- "$TARGET" "$backup"
    echo "Backed up existing helper to $backup"
fi

install -o root -g root -m 0755 "$SOURCE" "$TARGET"

sudoers_tmp="$(mktemp)"
trap 'rm -f -- "$sudoers_tmp"' EXIT
printf '%s ALL=(root) NOPASSWD: %s\n' "$PORTAL_USER" "$TARGET" >"$sudoers_tmp"
chmod 0440 "$sudoers_tmp"
visudo -cf "$sudoers_tmp" >/dev/null
install -o root -g root -m 0440 "$sudoers_tmp" "$SUDOERS_TARGET"
visudo -cf "$SUDOERS_TARGET" >/dev/null

source_hash="$(sha256sum "$SOURCE" | awk '{print $1}')"
target_hash="$(sha256sum "$TARGET" | awk '{print $1}')"

if [[ "$source_hash" != "$target_hash" ]]; then
    echo "ERROR: Installed helper does not match its source."
    exit 1
fi

echo
echo "WP3 portal authorizer installed successfully."
echo "SHA256: $target_hash"
