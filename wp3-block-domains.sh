#!/usr/bin/env bash

set -euo pipefail

NS="wp3-ns"
CHAIN="WP3_DOMAIN_BLOCK"
PROXY_CHAIN="WP3_DOMAIN_BLOCK_PROXY"
AIRGAP_CHAIN="WP3_AIRGAP"
AIRGAP_PROXY_CHAIN="WP3_AIRGAP_PROXY"
MITM_POLICY_CHAIN="WP3_MITM_POLICY"
AP="wlan2"
PROXY_PORT="8081"
CLIENT="${1:-}"

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0 <client-ip> <domain> [domain ...]"
    exit 1
fi

if [[ -z "$CLIENT" ]]; then
    echo "Usage: sudo $0 <client-ip> <domain> [domain ...]"
    echo "Example: sudo $0 172.16.0.142 edge-staging.zimperium.com gw-staging.zimperium.com"
    exit 1
fi

shift

if (( $# == 0 )); then
    echo "ERROR: Specify at least one domain to block."
    echo "Usage: sudo $0 <client-ip> <domain> [domain ...]"
    exit 1
fi

DOMAINS=("$@")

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

if ! ip netns exec "$NS" iptables -S FORWARD >/dev/null 2>&1; then
    echo "ERROR: Cannot access the FORWARD chain in namespace $NS."
    exit 1
fi

if ip netns exec "$NS" iptables -C FORWARD -j "$AIRGAP_CHAIN" 2>/dev/null ||
   ip netns exec "$NS" iptables -S "$AIRGAP_PROXY_CHAIN" >/dev/null 2>&1; then
    echo "ERROR: $AIRGAP_CHAIN is active."
    echo "Run sudo ./wp3-disable-airgap.sh before blocking domains."
    exit 1
fi

declare -A resolved=()

for domain in "${DOMAINS[@]}"; do
    while read -r address; do
        if [[ "$address" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            resolved["$address"]="$domain"
        fi
    done < <(getent ahostsv4 "$domain" | awk '{print $1}' | sort -u)
done

if (( ${#resolved[@]} == 0 )); then
    echo "ERROR: None of the requested domains resolved to an IPv4 address."
    echo "No firewall rules were changed."
    exit 1
fi

ip netns exec "$NS" iptables -N "$CHAIN" 2>/dev/null || true
ip netns exec "$NS" iptables -F "$CHAIN"
ip netns exec "$NS" iptables -N "$PROXY_CHAIN" 2>/dev/null || true
ip netns exec "$NS" iptables -F "$PROXY_CHAIN"

for address in "${!resolved[@]}"; do
    domain="${resolved[$address]}"
    echo "Blocking $domain at $address for $CLIENT"
    ip netns exec "$NS" iptables -A "$CHAIN" \
        -s "$CLIENT/32" -d "$address/32" \
        -j REJECT --reject-with icmp-admin-prohibited
    ip netns exec "$NS" iptables -A "$PROXY_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdst "$address/32" --ctorigdstport 80 \
        -j REJECT --reject-with tcp-reset
    ip netns exec "$NS" iptables -A "$PROXY_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdst "$address/32" --ctorigdstport 443 \
        -j REJECT --reject-with tcp-reset
done

ip netns exec "$NS" iptables -A "$CHAIN" -j RETURN
ip netns exec "$NS" iptables -A "$PROXY_CHAIN" -j RETURN

while ip netns exec "$NS" iptables -C FORWARD -j "$CHAIN" 2>/dev/null; do
    ip netns exec "$NS" iptables -D FORWARD -j "$CHAIN"
done

ip netns exec "$NS" iptables -I FORWARD 1 -j "$CHAIN"

if ip netns exec "$NS" iptables -S "$MITM_POLICY_CHAIN" >/dev/null 2>&1; then
    while ip netns exec "$NS" iptables \
        -C "$MITM_POLICY_CHAIN" -j "$PROXY_CHAIN" 2>/dev/null; do
        ip netns exec "$NS" iptables \
            -D "$MITM_POLICY_CHAIN" -j "$PROXY_CHAIN"
    done
    ip netns exec "$NS" iptables -I "$MITM_POLICY_CHAIN" 1 -j "$PROXY_CHAIN"
fi

echo
echo "Domain blocking is active for $CLIENT."
echo "Resolved IPv4 addresses are blocked before WP3_AUTH is evaluated."
echo "Redirected HTTP and HTTPS are blocked by original destination before proxy acceptance."
echo "Run sudo ./wp3-unblock-domains.sh to remove the block."
echo
ip netns exec "$NS" iptables -L "$CHAIN" -n -v --line-numbers
echo
ip netns exec "$NS" iptables -L "$PROXY_CHAIN" -n -v --line-numbers
