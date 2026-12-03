#!/usr/bin/env bash

set -euo pipefail

NS="wp3-ns"
CHAIN="WP3_DNS_OUTAGE"
MITM_INPUT_CHAIN="WP3_MITM_INPUT"
CLIENT="${1:-}"
MODE="${2:-total}"

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0 <client-ip> [google|cloudflare|both|total]"
    exit 1
fi

if [[ -z "$CLIENT" || $# -gt 2 ]]; then
    echo "Usage: sudo $0 <client-ip> [google|cloudflare|both|total]"
    echo "Example: sudo $0 172.16.0.142 google"
    exit 1
fi

case "$MODE" in
    google)
        TARGETS=("8.8.8.8" "8.8.4.4")
        ;;
    cloudflare)
        TARGETS=("1.1.1.1" "1.0.0.1")
        ;;
    both)
        TARGETS=("8.8.8.8" "8.8.4.4" "1.1.1.1" "1.0.0.1")
        ;;
    total)
        TARGETS=()
        ;;
    *)
        echo "ERROR: Unknown mode: $MODE"
        echo "Choose google, cloudflare, both, or total."
        exit 1
        ;;
esac

python3 - "$CLIENT" <<'PY'
import ipaddress
import sys

try:
    ip = ipaddress.ip_address(sys.argv[1])
except ValueError:
    raise SystemExit("Invalid client IP address")

if ip.version != 4:
    raise SystemExit("IPv4 addresses only")

if not ipaddress.ip_address("172.16.0.100") <= ip <= ipaddress.ip_address("172.16.0.150"):
    raise SystemExit("Client IP must be within 172.16.0.100-172.16.0.150")
PY

if ! ip netns list | grep -Eq "^${NS}([[:space:]]|$)"; then
    echo "ERROR: Network namespace $NS does not exist."
    exit 1
fi

for base_chain in INPUT FORWARD; do
    if ! ip netns exec "$NS" iptables -w -S "$base_chain" >/dev/null 2>&1; then
        echo "ERROR: Cannot access the $base_chain chain in namespace $NS."
        exit 1
    fi
done

mitm_input_hook_count="$(
    ip netns exec "$NS" iptables -w -S INPUT |
        awk -v rule="-A INPUT -j $MITM_INPUT_CHAIN" \
            '$0 == rule { count += 1 } END { print count + 0 }'
)"
input_position=1

case "$mitm_input_hook_count" in
    0)
        ;;
    1)
        first_non_outage_rule="$(
            ip netns exec "$NS" iptables -w -S INPUT |
                awk -v outage_rule="-A INPUT -j $CHAIN" \
                    '$1 == "-A" && $2 == "INPUT" && $0 != outage_rule { print; exit }'
        )"
        if [[ "$first_non_outage_rule" != "-A INPUT -j $MITM_INPUT_CHAIN" ]]; then
            echo "ERROR: $MITM_INPUT_CHAIN must be the first non-outage INPUT rule." >&2
            echo "No DNS-outage rules were changed." >&2
            exit 1
        fi
        input_position=2
        ;;
    *)
        echo "ERROR: INPUT has duplicate $MITM_INPUT_CHAIN hooks." >&2
        echo "No DNS-outage rules were changed." >&2
        exit 1
        ;;
esac

ip netns exec "$NS" iptables -w -N "$CHAIN" 2>/dev/null || true
ip netns exec "$NS" iptables -w -F "$CHAIN"

if [[ "$MODE" == "total" ]]; then
    # Silent drops exercise resolver and application timeout handling.
    ip netns exec "$NS" iptables -w -A "$CHAIN" \
        -s "$CLIENT/32" \
        -p udp --dport 53 \
        -j DROP

    ip netns exec "$NS" iptables -w -A "$CHAIN" \
        -s "$CLIENT/32" \
        -p tcp --dport 53 \
        -j DROP

    ip netns exec "$NS" iptables -w -A "$CHAIN" \
        -s "$CLIENT/32" \
        -p tcp --dport 853 \
        -j DROP
else
    for target in "${TARGETS[@]}"; do
        ip netns exec "$NS" iptables -w -A "$CHAIN" \
            -s "$CLIENT/32" \
            -d "$target/32" \
            -j DROP
    done
fi

ip netns exec "$NS" iptables -w -A "$CHAIN" -j RETURN

for base_chain in INPUT FORWARD; do
    while ip netns exec "$NS" iptables -w \
        -C "$base_chain" -j "$CHAIN" 2>/dev/null; do
        ip netns exec "$NS" iptables -w \
            -D "$base_chain" -j "$CHAIN"
    done
done

ip netns exec "$NS" iptables -w \
    -I INPUT "$input_position" -j "$CHAIN"
ip netns exec "$NS" iptables -w \
    -I FORWARD 1 -j "$CHAIN"

echo
echo "DNS outage mode '$MODE' is active for $CLIENT."
if [[ "$MODE" == "total" ]]; then
    echo "Blocked with silent DROP:"
    echo "  - UDP port 53"
    echo "  - TCP port 53"
    echo "  - TCP port 853"
else
    echo "Blocked provider endpoint addresses:"
    printf '  - %s\n' "${TARGETS[@]}"
fi
echo
if (( input_position == 2 )); then
    echo "The chain is INPUT rule 2 after $MITM_INPUT_CHAIN."
else
    echo "The chain is INPUT rule 1."
fi
echo "The chain is FORWARD rule 1."
echo "Run sudo ./wp3-disable-dns-outage.sh to restore DNS."
echo
ip netns exec "$NS" iptables -w \
    -L "$CHAIN" -n -v --line-numbers
