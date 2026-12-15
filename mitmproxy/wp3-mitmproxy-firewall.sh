#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../wp3-network-config.sh
source "$ROOT/wp3-network-config.sh"
NS="${WP3_MITMPROXY_NAMESPACE:-$WP3_NETNS}"
AP="${WP3_MITMPROXY_AP_INTERFACE:-$WP3_CLIENT_INTERFACE}"
UPLINK="${WP3_MITMPROXY_UPLINK:-$VETH_NS}"
PROXY_PORT="${WP3_MITMPROXY_PORT:-8081}"
STATE_DIR="${WP3_MITMPROXY_STATE_DIR:-$SCRIPT_DIR/.state}"
MODE_MARKER="$STATE_DIR/mode-active"
CHAIN="WP3_MITM"
INPUT_CHAIN="WP3_MITM_INPUT"
POLICY_CHAIN="WP3_MITM_POLICY"
QUIC_CHAIN="WP3_MITM_QUIC"
AIRGAP_PROXY_CHAIN="WP3_AIRGAP_PROXY"
DOMAIN_BLOCK_PROXY_CHAIN="WP3_DOMAIN_BLOCK_PROXY"
AUTH_CHAIN="WP3_AUTH"
CAPTIVE_CHAIN="WP3_CAPTIVE"
MODE="DRY-RUN"
ACTION="${1:-}"
CLIENT=""
COMPOSITE_OPERATION=0
CLIENT_IPV4_ERE='[0-9]{1,3}(\.[0-9]{1,3}){3}'

usage() {
    cat <<EOF
Usage:
  sudo $(basename "$0") apply [--apply]
  sudo $(basename "$0") remove [--apply]
  sudo $(basename "$0") status
  sudo $(basename "$0") verify-base
  sudo $(basename "$0") verify-mode
  sudo $(basename "$0") prepare-mode [--apply]
  sudo $(basename "$0") sync-clients [--apply]
  sudo $(basename "$0") disable-all-clients [--apply]
  sudo $(basename "$0") enable-client <client-ip> [--apply]
  sudo $(basename "$0") disable-client <client-ip> [--apply]

Protocol-specific diagnostic and recovery actions:
  sudo $(basename "$0") sync-http [--apply]
  sudo $(basename "$0") disable-all-http [--apply]
  sudo $(basename "$0") disable-all-https [--apply]
  sudo $(basename "$0") unprepare-mode [--apply]
  sudo $(basename "$0") prepare-http <client-ip> [--apply]
  sudo $(basename "$0") enable-http <client-ip> [--apply]
  sudo $(basename "$0") disable-http <client-ip> [--apply]
  sudo $(basename "$0") unprepare-http <client-ip> [--apply]
  sudo $(basename "$0") enable-https <client-ip> [--apply]
  sudo $(basename "$0") disable-https <client-ip> [--apply]

Mutating operations are dry runs unless --apply is supplied.
EOF
}

case "$ACTION" in
    apply|remove|prepare-mode|sync-http|sync-clients|disable-all-http|disable-all-https|disable-all-clients|unprepare-mode)
        if [[ "${2:-}" == "--apply" ]]; then
            MODE="APPLY"
        elif [[ $# -gt 1 ]]; then
            usage >&2
            exit 2
        fi
        ;;
    status|verify-base|verify-mode)
        if [[ $# -gt 1 ]]; then
            usage >&2
            exit 2
        fi
        ;;
    prepare-http|enable-http|disable-http|unprepare-http|enable-https|disable-https|enable-client|disable-client)
        CLIENT="${2:-}"
        if [[ -z "$CLIENT" ]]; then
            usage >&2
            exit 2
        fi
        if [[ "${3:-}" == "--apply" ]]; then
            MODE="APPLY"
        elif [[ $# -gt 2 ]]; then
            usage >&2
            exit 2
        fi
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac

if [[ $EUID -ne 0 ]]; then
    echo "Run with sudo: sudo $0 $*" >&2
    exit 1
fi

if ! ip netns list | grep -Eq "^${NS}([[:space:]]|$)"; then
    echo "ERROR: Network namespace does not exist: $NS" >&2
    exit 1
fi

iptables_ns() {
    ip netns exec "$NS" iptables -w "$@"
}

validate_client() {
    wp3_validate_client_ip "$CLIENT"
}

chain_exists() {
    iptables_ns -t nat -S "$CHAIN" >/dev/null 2>&1
}

input_chain_exists() {
    iptables_ns -S "$INPUT_CHAIN" >/dev/null 2>&1
}

policy_chain_exists() {
    iptables_ns -S "$POLICY_CHAIN" >/dev/null 2>&1
}

airgap_proxy_chain_exists() {
    iptables_ns -S "$AIRGAP_PROXY_CHAIN" >/dev/null 2>&1
}

domain_block_proxy_chain_exists() {
    iptables_ns -S "$DOMAIN_BLOCK_PROXY_CHAIN" >/dev/null 2>&1
}

exact_hook_exists() {
    iptables_ns -t nat -C PREROUTING \
        -i "$AP" -p tcp --dport 80 -j "$CHAIN" 2>/dev/null
}

https_hook_exists() {
    iptables_ns -t nat -C PREROUTING \
        -i "$AP" -p tcp --dport 443 -j "$CHAIN" 2>/dev/null
}

exact_hook_count() {
    iptables_ns -t nat -S PREROUTING |
        grep -Fxc -- "-A PREROUTING -i $AP -p tcp -m tcp --dport 80 -j $CHAIN" ||
        true
}

https_hook_count() {
    iptables_ns -t nat -S PREROUTING |
        grep -Fxc -- "-A PREROUTING -i $AP -p tcp -m tcp --dport 443 -j $CHAIN" ||
        true
}

all_hook_count() {
    iptables_ns -t nat -S PREROUTING |
        grep -Ec -- "^-A PREROUTING .* -j $CHAIN$" ||
        true
}

quic_chain_exists() {
    iptables_ns -S "$QUIC_CHAIN" >/dev/null 2>&1
}

quic_hook_exists() {
    iptables_ns -C FORWARD -j "$QUIC_CHAIN" 2>/dev/null
}

quic_hook_count() {
    iptables_ns -S FORWARD |
        grep -Fxc -- "-A FORWARD -j $QUIC_CHAIN" ||
        true
}

all_quic_hook_count() {
    iptables_ns -S FORWARD |
        grep -Ec -- "^-A FORWARD( .*)? -j $QUIC_CHAIN$" ||
        true
}

input_hook_exists() {
    iptables_ns -C INPUT -j "$INPUT_CHAIN" 2>/dev/null
}

input_hook_count() {
    iptables_ns -S INPUT |
        grep -Fxc -- "-A INPUT -j $INPUT_CHAIN" ||
        true
}

all_input_hook_count() {
    iptables_ns -S INPUT |
        grep -Ec -- "^-A INPUT( .*)? -j $INPUT_CHAIN$" ||
        true
}

policy_dispatch_exists() {
    iptables_ns -C "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 80 \
        -j "$POLICY_CHAIN" 2>/dev/null
}

https_policy_dispatch_exists() {
    iptables_ns -C "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 443 \
        -j "$POLICY_CHAIN" 2>/dev/null
}

policy_return_exists() {
    iptables_ns -C "$POLICY_CHAIN" -j RETURN 2>/dev/null
}

policy_target_hook_count() {
    local target="$1"

    if ! policy_chain_exists; then
        echo 0
        return
    fi
    iptables_ns -S "$POLICY_CHAIN" |
        grep -Fxc -- "-A $POLICY_CHAIN -j $target" ||
        true
}

active_proxy_policy_chain() {
    local airgap=0 domain_block=0

    airgap_proxy_chain_exists && airgap=1
    domain_block_proxy_chain_exists && domain_block=1

    if (( airgap && domain_block )); then
        echo "ERROR: Both proxy policy chains exist; only one may be active." >&2
        return 1
    fi
    if (( airgap )); then
        printf '%s\n' "$AIRGAP_PROXY_CHAIN"
    elif (( domain_block )); then
        printf '%s\n' "$DOMAIN_BLOCK_PROXY_CHAIN"
    fi
}

client_redirect_exists() {
    iptables_ns -t nat -C "$CHAIN" \
        -s "$CLIENT/32" -p tcp --dport 80 \
        -j REDIRECT --to-ports "$PROXY_PORT" 2>/dev/null
}

https_client_redirect_exists() {
    iptables_ns -t nat -C "$CHAIN" \
        -s "$CLIENT/32" -p tcp --dport 443 \
        -j REDIRECT --to-ports "$PROXY_PORT" 2>/dev/null
}

client_redirect_count() {
    if ! chain_exists; then
        echo 0
        return
    fi
    iptables_ns -t nat -S "$CHAIN" |
        grep -Ec -- \
            "^-A $CHAIN -s $CLIENT_IPV4_ERE/32 -p tcp -m tcp --dport 80 -j REDIRECT --to-ports $PROXY_PORT$" ||
        true
}

https_client_redirect_count() {
    if ! chain_exists; then
        echo 0
        return
    fi
    iptables_ns -t nat -S "$CHAIN" |
        grep -Ec -- \
            "^-A $CHAIN -s $CLIENT_IPV4_ERE/32 -p tcp -m tcp --dport 443 -j REDIRECT --to-ports $PROXY_PORT$" ||
        true
}

client_input_accept_exists() {
    iptables_ns -C "$INPUT_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 80 \
        -j ACCEPT 2>/dev/null
}

https_client_input_accept_exists() {
    iptables_ns -C "$INPUT_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 443 \
        -j ACCEPT 2>/dev/null
}

client_input_accept_count() {
    if ! input_chain_exists; then
        echo 0
        return
    fi
    iptables_ns -S "$INPUT_CHAIN" |
        grep -Ec -- \
            "^-A $INPUT_CHAIN -s $CLIENT_IPV4_ERE/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j ACCEPT$" ||
        true
}

https_client_input_accept_count() {
    if ! input_chain_exists; then
        echo 0
        return
    fi
    iptables_ns -S "$INPUT_CHAIN" |
        grep -Ec -- \
            "^-A $INPUT_CHAIN -s $CLIENT_IPV4_ERE/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 443 -j ACCEPT$" ||
        true
}

quic_client_reject_exists() {
    iptables_ns -C "$QUIC_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p udp --dport 443 \
        -j REJECT --reject-with icmp-port-unreachable 2>/dev/null
}

quic_client_reject_count() {
    if ! quic_chain_exists; then
        echo 0
        return
    fi
    iptables_ns -S "$QUIC_CHAIN" |
        grep -Ec -- \
            "^-A $QUIC_CHAIN -s $CLIENT_IPV4_ERE/32 -i $AP -p udp -m udp --dport 443 -j REJECT --reject-with icmp-port-unreachable$" ||
        true
}

prepared_clients() {
    if ! input_chain_exists; then
        return
    fi
    iptables_ns -S "$INPUT_CHAIN" |
        sed -nE \
            "s/^-A $INPUT_CHAIN -s ([0-9.]+)\\/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j ACCEPT$/\\1/p"
}

redirected_clients() {
    if ! chain_exists; then
        return
    fi
    iptables_ns -t nat -S "$CHAIN" |
        sed -nE \
            "s/^-A $CHAIN -s ([0-9.]+)\\/32 -p tcp -m tcp --dport 80 -j REDIRECT --to-ports $PROXY_PORT$/\\1/p"
}

https_redirected_clients() {
    if ! chain_exists; then
        return
    fi
    iptables_ns -t nat -S "$CHAIN" |
        sed -nE \
            "s/^-A $CHAIN -s ([0-9.]+)\\/32 -p tcp -m tcp --dport 443 -j REDIRECT --to-ports $PROXY_PORT$/\\1/p"
}

https_prepared_clients() {
    if ! input_chain_exists; then
        return
    fi
    iptables_ns -S "$INPUT_CHAIN" |
        sed -nE \
            "s/^-A $INPUT_CHAIN -s ([0-9.]+)\\/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 443 -j ACCEPT$/\\1/p"
}

quic_rejected_clients() {
    if ! quic_chain_exists; then
        return
    fi
    iptables_ns -S "$QUIC_CHAIN" |
        sed -nE \
            "s/^-A $QUIC_CHAIN -s ([0-9.]+)\\/32 -i $AP -p udp -m udp --dport 443 -j REJECT --reject-with icmp-port-unreachable$/\\1/p"
}

https_pilot_clients() {
    printf '%s\n%s\n%s\n' \
        "$(https_redirected_clients)" \
        "$(https_prepared_clients)" \
        "$(quic_rejected_clients)" |
        sed '/^$/d' |
        sort -u
}

authorized_clients() {
    local client

    iptables_ns -S "$AUTH_CHAIN" |
        sed -nE \
            "s/^-A $AUTH_CHAIN -s ([0-9.]+)\\/32 -o $UPLINK -j ACCEPT$/\\1/p" |
        while IFS= read -r client; do
            if iptables_ns -t nat -C "$CAPTIVE_CHAIN" \
                -s "$client/32" -j RETURN 2>/dev/null; then
                printf '%s\n' "$client"
            fi
        done
}

validate_owned_client_addresses() {
    local client

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        if ! wp3_validate_client_ip "$client" >/dev/null 2>&1; then
            echo "ERROR: Proxy rule contains a client outside the configured DHCP range: $client" >&2
            return 1
        fi
    done < <(
        printf '%s\n%s\n%s\n%s\n%s\n' \
            "$(redirected_clients)" \
            "$(prepared_clients)" \
            "$(https_redirected_clients)" \
            "$(https_prepared_clients)" \
            "$(quic_rejected_clients)" |
            sed '/^$/d' |
            sort -u
    )
}

direct_reject_exists() {
    iptables_ns -C "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -j REJECT --reject-with tcp-reset 2>/dev/null
}

input_return_exists() {
    iptables_ns -C "$INPUT_CHAIN" -j RETURN 2>/dev/null
}

proxy_listener_ready() {
    ip netns exec "$NS" ss -H -lnt "sport = :$PROXY_PORT" |
        grep -Fq "0.0.0.0:$PROXY_PORT"
}

captive_hook_line() {
    iptables_ns -t nat -L PREROUTING -n --line-numbers |
        awk -v chain="$CAPTIVE_CHAIN" '$2 == chain { print $1; exit }'
}

mitm_hook_line() {
    iptables_ns -t nat -L PREROUTING -n --line-numbers |
        awk -v chain="$CHAIN" '$2 == chain { print $1; exit }'
}

https_hook_line() {
    iptables_ns -t nat -L PREROUTING -n --line-numbers |
        awk -v chain="$CHAIN" \
            '$2 == chain && $3 == "tcp" && $0 ~ /dpt:443/ { print $1; exit }'
}

input_hook_line() {
    iptables_ns -L INPUT -n --line-numbers |
        awk -v chain="$INPUT_CHAIN" '$2 == chain { print $1; exit }'
}

quic_hook_line() {
    iptables_ns -L FORWARD -n --line-numbers |
        awk -v chain="$QUIC_CHAIN" '$2 == chain { print $1; exit }'
}

auth_hook_line() {
    iptables_ns -L FORWARD -n --line-numbers |
        awk -v chain="$AUTH_CHAIN" '$2 == chain { print $1; exit }'
}

validate_captive_prerequisites() {
    if ! iptables_ns -t nat -S "$CAPTIVE_CHAIN" >/dev/null 2>&1; then
        echo "ERROR: Captive chain does not exist: $CAPTIVE_CHAIN" >&2
        exit 1
    fi

    if ! iptables_ns -t nat -C PREROUTING \
        -i "$AP" -p tcp --dport 80 -j "$CAPTIVE_CHAIN" 2>/dev/null; then
        echo "ERROR: Expected $CAPTIVE_CHAIN TCP/80 hook is absent." >&2
        exit 1
    fi
}

client_is_authorized() {
    local client="$1"

    iptables_ns -C "$AUTH_CHAIN" \
        -s "$client/32" -o "$UPLINK" -j ACCEPT 2>/dev/null &&
        iptables_ns -t nat -C "$CAPTIVE_CHAIN" \
            -s "$client/32" -j RETURN 2>/dev/null
}

validate_authorized_client() {
    if ! client_is_authorized "$CLIENT"; then
        echo "ERROR: $CLIENT is not fully authorized in $AUTH_CHAIN and $CAPTIVE_CHAIN." >&2
        exit 1
    fi
}

verify_active_policy_https_support() {
    local active_policy rule twin rules

    active_policy="$(active_proxy_policy_chain)" || return 1
    [[ -n "$active_policy" ]] || return 0

    rules="$(iptables_ns -S "$active_policy")"
    if ! grep -Fq -- '--ctorigdstport 80' <<<"$rules" ||
       ! grep -Fq -- '--ctorigdstport 443' <<<"$rules"; then
        echo "ERROR: $active_policy must contain paired TCP/80 and TCP/443 rules." >&2
        return 1
    fi
    while IFS= read -r rule; do
        [[ -z "$rule" ]] && continue
        twin="${rule/--ctorigdstport 80/--ctorigdstport 443}"
        if ! grep -Fxq -- "$twin" <<<"$rules"; then
            echo "ERROR: $active_policy lacks the TCP/443 twin for:" >&2
            printf '%s\n' "$rule" >&2
            return 1
        fi
    done < <(grep -F -- '--ctorigdstport 80' <<<"$rules" || true)

    while IFS= read -r rule; do
        [[ -z "$rule" ]] && continue
        twin="${rule/--ctorigdstport 443/--ctorigdstport 80}"
        if ! grep -Fxq -- "$twin" <<<"$rules"; then
            echo "ERROR: $active_policy lacks the TCP/80 twin for:" >&2
            printf '%s\n' "$rule" >&2
            return 1
        fi
    done < <(grep -F -- '--ctorigdstport 443' <<<"$rules" || true)
}

validate_owned_rules() {
    local exact_count all_count unexpected_rules
    local exact_input_count all_input_count unexpected_input_rules
    local active_policy unexpected_policy_rules unexpected_quic_rules

    exact_count="$(exact_hook_count)"
    all_count="$(all_hook_count)"
    if (( all_count != exact_count + $(https_hook_count) )); then
        echo "ERROR: Unexpected PREROUTING reference to $CHAIN:" >&2
        iptables_ns -t nat -S PREROUTING |
            grep -E -- "^-A PREROUTING .* -j $CHAIN$" >&2 || true
        exit 1
    fi

    if chain_exists; then
        unexpected_rules="$(
            iptables_ns -t nat -S "$CHAIN" |
                grep -Ev -- \
                    "^-N $CHAIN$|^-A $CHAIN -s $CLIENT_IPV4_ERE/32 -p tcp -m tcp --dport (80|443) -j REDIRECT --to-ports $PROXY_PORT$|^-A $CHAIN -j RETURN$" ||
                true
        )"
        if [[ -n "$unexpected_rules" ]]; then
            echo "ERROR: $CHAIN contains rules not owned by WP3 mitmproxy:" >&2
            printf '%s\n' "$unexpected_rules" >&2
            exit 1
        fi
    fi

    exact_input_count="$(input_hook_count)"
    all_input_count="$(all_input_hook_count)"
    if (( all_input_count != exact_input_count )); then
        echo "ERROR: Unexpected INPUT reference to $INPUT_CHAIN:" >&2
        iptables_ns -S INPUT |
            grep -E -- "^-A INPUT( .*)? -j $INPUT_CHAIN$" >&2 || true
        exit 1
    fi

    if input_chain_exists; then
        unexpected_input_rules="$(
            iptables_ns -S "$INPUT_CHAIN" |
                grep -Ev -- \
                    "^-N $INPUT_CHAIN$|^-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport (80|443) -j $POLICY_CHAIN$|^-A $INPUT_CHAIN -s $CLIENT_IPV4_ERE/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport (80|443) -j ACCEPT$|^-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -j REJECT --reject-with tcp-reset$|^-A $INPUT_CHAIN -j RETURN$" ||
                true
        )"
        if [[ -n "$unexpected_input_rules" ]]; then
            echo "ERROR: $INPUT_CHAIN contains rules not owned by WP3 mitmproxy:" >&2
            printf '%s\n' "$unexpected_input_rules" >&2
            exit 1
        fi
    fi

    if { input_chain_exists && ! policy_chain_exists; } ||
       { ! input_chain_exists && policy_chain_exists; }; then
        echo "ERROR: $INPUT_CHAIN and $POLICY_CHAIN must exist together." >&2
        exit 1
    fi

    if ! active_policy="$(active_proxy_policy_chain)"; then
        exit 1
    fi
    if policy_chain_exists; then
        unexpected_policy_rules="$(
            iptables_ns -S "$POLICY_CHAIN" |
                grep -Ev -- \
                    "^-N $POLICY_CHAIN$|^-A $POLICY_CHAIN -j $AIRGAP_PROXY_CHAIN$|^-A $POLICY_CHAIN -j $DOMAIN_BLOCK_PROXY_CHAIN$|^-A $POLICY_CHAIN -j RETURN$" ||
                true
        )"
        if [[ -n "$unexpected_policy_rules" ]]; then
            echo "ERROR: $POLICY_CHAIN contains rules not owned by WP3 mitmproxy:" >&2
            printf '%s\n' "$unexpected_policy_rules" >&2
            exit 1
        fi
        if [[ -n "$active_policy" ]]; then
            if (( $(policy_target_hook_count "$active_policy") != 1 )); then
                echo "ERROR: $POLICY_CHAIN does not dispatch to $active_policy exactly once." >&2
                exit 1
            fi
        elif (( $(policy_target_hook_count "$AIRGAP_PROXY_CHAIN") != 0 ||
                  $(policy_target_hook_count "$DOMAIN_BLOCK_PROXY_CHAIN") != 0 )); then
            echo "ERROR: $POLICY_CHAIN dispatches to an inactive proxy policy." >&2
            exit 1
        fi
    fi

    if (( $(all_quic_hook_count) != $(quic_hook_count) )); then
        echo "ERROR: Unexpected FORWARD reference to $QUIC_CHAIN:" >&2
        iptables_ns -S FORWARD |
            grep -E -- "^-A FORWARD( .*)? -j $QUIC_CHAIN$" >&2 || true
        exit 1
    fi
    if quic_chain_exists; then
        unexpected_quic_rules="$(
            iptables_ns -S "$QUIC_CHAIN" |
                grep -Ev -- \
                    "^-N $QUIC_CHAIN$|^-A $QUIC_CHAIN -s $CLIENT_IPV4_ERE/32 -i $AP -p udp -m udp --dport 443 -j REJECT --reject-with icmp-port-unreachable$|^-A $QUIC_CHAIN -j RETURN$" ||
                true
        )"
        if [[ -n "$unexpected_quic_rules" ]]; then
            echo "ERROR: $QUIC_CHAIN contains rules not owned by WP3 mitmproxy:" >&2
            printf '%s\n' "$unexpected_quic_rules" >&2
            exit 1
        fi
    elif (( $(all_quic_hook_count) != 0 )); then
        echo "ERROR: FORWARD references absent chain $QUIC_CHAIN." >&2
        exit 1
    fi

    validate_owned_client_addresses || exit 1
}

show_status() {
    local captive_line mitm_line input_line
    local status=0

    echo "WP3 mitmproxy firewall status"
    echo "  Namespace: $NS"
    echo "  AP:        $AP"
    echo "  Port:      $PROXY_PORT"

    if ! chain_exists; then
        echo "  NAT chain: absent"
        echo "  NAT hook:  absent"
        status=1
    else
        captive_line="$(captive_hook_line)"
        mitm_line="$(mitm_hook_line)"

        echo "  NAT chain: present"
        echo "  Captive:   PREROUTING line ${captive_line:-missing}"
        echo "  NAT hook:  PREROUTING line ${mitm_line:-missing}"
        echo
        iptables_ns -t nat -S "$CHAIN"
    fi

    echo
    if ! input_chain_exists; then
        echo "  INPUT chain: absent"
        echo "  INPUT hook:  absent"
        echo "  Policy:      absent"
    else
        input_line="$(input_hook_line)"
        echo "  INPUT chain: present"
        echo "  INPUT hook:  INPUT line ${input_line:-missing}"
        echo
        iptables_ns -S "$INPUT_CHAIN"
        echo
        iptables_ns -S "$POLICY_CHAIN"
    fi

    echo
    if quic_chain_exists; then
        echo "  QUIC chain: present"
        echo "  QUIC hook:  FORWARD line $(quic_hook_line)"
        echo
        iptables_ns -S "$QUIC_CHAIN"
    else
        echo "  QUIC chain: absent"
        echo "  QUIC hook:  absent"
    fi

    return "$status"
}

verify_applied_state() {
    local captive_line mitm_line chain_rules

    exact_hook_exists || {
        echo "ERROR: $CHAIN hook verification failed." >&2
        return 1
    }

    if (( $(exact_hook_count) != 1 || $(https_hook_count) != 0 ||
          $(all_hook_count) != 1 )); then
        echo "ERROR: Expected exactly one $CHAIN PREROUTING hook." >&2
        return 1
    fi

    captive_line="$(captive_hook_line)"
    mitm_line="$(mitm_hook_line)"
    if [[ -z "$captive_line" || -z "$mitm_line" ]] ||
       (( mitm_line != captive_line + 1 )); then
        echo "ERROR: $CHAIN is not immediately after $CAPTIVE_CHAIN." >&2
        return 1
    fi

    chain_rules="$(iptables_ns -t nat -S "$CHAIN")"
    if [[ "$chain_rules" != "$(
        printf '%s\n%s' "-N $CHAIN" "-A $CHAIN -j RETURN"
    )" ]]; then
        echo "ERROR: $CHAIN must contain only RETURN." >&2
        printf '%s\n' "$chain_rules" >&2
        return 1
    fi

    if iptables_ns -t nat -S |
        grep -E -- "(REDIRECT|DNAT|TPROXY).*8081|8081.*(REDIRECT|DNAT|TPROXY)" \
            >/dev/null; then
        echo "ERROR: A NAT rule unexpectedly targets port 8081." >&2
        return 1
    fi

    if input_chain_exists || policy_chain_exists || quic_chain_exists ||
       (( $(all_input_hook_count) != 0 || $(all_quic_hook_count) != 0 )); then
        echo "ERROR: Step 2 state must not contain proxy INPUT chains." >&2
        return 1
    fi
}

verify_nat_base() {
    local captive_line https_line mitm_line last_rule

    exact_hook_exists || {
        echo "ERROR: $CHAIN hook verification failed." >&2
        return 1
    }

    if (( $(exact_hook_count) != 1 || $(https_hook_count) > 1 ||
          $(all_hook_count) != 1 + $(https_hook_count) )); then
        echo "ERROR: Unexpected $CHAIN PREROUTING hook count." >&2
        return 1
    fi

    captive_line="$(captive_hook_line)"
    mitm_line="$(mitm_hook_line)"
    if [[ -z "$captive_line" || -z "$mitm_line" ]] ||
       (( mitm_line != captive_line + 1 )); then
        echo "ERROR: $CHAIN is not immediately after $CAPTIVE_CHAIN." >&2
        return 1
    fi

    if (( $(https_client_redirect_count) > 0 )); then
        if (( $(https_hook_count) != 1 )); then
            echo "ERROR: HTTPS redirects require exactly one TCP/443 hook." >&2
            return 1
        fi
        https_line="$(https_hook_line)"
        if [[ -z "$https_line" ]] || (( https_line != mitm_line + 1 )); then
            echo "ERROR: The TCP/443 $CHAIN hook must immediately follow TCP/80." >&2
            return 1
        fi
    elif (( $(https_hook_count) != 0 )); then
        echo "ERROR: TCP/443 hook exists without an HTTPS redirect." >&2
        return 1
    fi

    if (( $(
        iptables_ns -t nat -S "$CHAIN" |
            grep -Fxc -- "-A $CHAIN -j RETURN" || true
    ) != 1 )); then
        echo "ERROR: $CHAIN must contain exactly one RETURN." >&2
        return 1
    fi

    last_rule="$(iptables_ns -t nat -S "$CHAIN" | tail -n 1)"
    if [[ "$last_rule" != "-A $CHAIN -j RETURN" ]]; then
        echo "ERROR: $CHAIN must end with RETURN." >&2
        return 1
    fi
}

verify_mode_prepared() {
    local client

    verify_mode_structure || return 1

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        if ! client_is_authorized "$client"; then
            echo "ERROR: INPUT protection exists for unauthorized client $client." >&2
            return 1
        fi
    done < <(prepared_clients)

    verify_https_state
}

verify_mode_structure() {
    local active_policy first_rule input_line last_rule policy_rule_count rule_count
    local second_rule

    verify_nat_base || return 1

    if ! input_chain_exists; then
        echo "ERROR: $INPUT_CHAIN is absent." >&2
        return 1
    fi
    if (( $(input_hook_count) != 1 || $(all_input_hook_count) != 1 )); then
        echo "ERROR: Expected exactly one INPUT hook to $INPUT_CHAIN." >&2
        return 1
    fi

    input_line="$(input_hook_line)"
    if [[ "$input_line" != "1" ]]; then
        echo "ERROR: $INPUT_CHAIN must be the first INPUT rule." >&2
        return 1
    fi

    direct_reject_exists || return 1
    input_return_exists || return 1
    policy_dispatch_exists || return 1
    https_policy_dispatch_exists || return 1
    policy_return_exists || return 1

    first_rule="$(iptables_ns -S "$INPUT_CHAIN" | grep '^-A ' | head -n 1)"
    if [[ "$first_rule" != "-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j $POLICY_CHAIN" ]]; then
        echo "ERROR: $INPUT_CHAIN must dispatch proxy policy before client accepts." >&2
        return 1
    fi

    second_rule="$(iptables_ns -S "$INPUT_CHAIN" | grep '^-A ' | sed -n '2p')"
    if [[ "$second_rule" != "-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 443 -j $POLICY_CHAIN" ]]; then
        echo "ERROR: $INPUT_CHAIN must dispatch HTTPS policy before client accepts." >&2
        return 1
    fi

    rule_count="$(
        iptables_ns -S "$INPUT_CHAIN" | grep -c '^-A ' || true
    )"
    if (( rule_count != $(client_input_accept_count) +
          $(https_client_input_accept_count) + 4 )); then
        echo "ERROR: $INPUT_CHAIN contains an unexpected number of rules." >&2
        return 1
    fi

    last_rule="$(iptables_ns -S "$INPUT_CHAIN" | tail -n 1)"
    if [[ "$last_rule" != "-A $INPUT_CHAIN -j RETURN" ]]; then
        echo "ERROR: $INPUT_CHAIN must end with RETURN." >&2
        return 1
    fi

    if ! active_policy="$(active_proxy_policy_chain)"; then
        return 1
    fi
    policy_rule_count="$(
        iptables_ns -S "$POLICY_CHAIN" | grep -c '^-A ' || true
    )"
    if [[ -n "$active_policy" ]]; then
        if (( policy_rule_count != 2 ||
              $(policy_target_hook_count "$active_policy") != 1 )); then
            echo "ERROR: $POLICY_CHAIN does not match active policy $active_policy." >&2
            return 1
        fi
    elif (( policy_rule_count != 1 )); then
        echo "ERROR: $POLICY_CHAIN must contain only RETURN without an active policy." >&2
        return 1
    fi
    last_rule="$(iptables_ns -S "$POLICY_CHAIN" | tail -n 1)"
    if [[ "$last_rule" != "-A $POLICY_CHAIN -j RETURN" ]]; then
        echo "ERROR: $POLICY_CHAIN must end with RETURN." >&2
        return 1
    fi
}

verify_https_state() {
    local accept_clients accept_count auth_line client client_count
    local quic_clients quic_line redirect_clients redirect_count reject_count

    redirect_count="$(https_client_redirect_count)"
    accept_count="$(https_client_input_accept_count)"
    reject_count="$(quic_client_reject_count)"
    redirect_clients="$(https_redirected_clients | sort -u)"
    accept_clients="$(https_prepared_clients | sort -u)"
    quic_clients="$(quic_rejected_clients | sort -u)"
    client_count="$(https_pilot_clients | wc -l | tr -d ' ')"

    if (( redirect_count == 0 && accept_count == 0 && reject_count == 0 )); then
        if (( $(https_hook_count) != 0 || $(all_quic_hook_count) != 0 )) ||
           quic_chain_exists; then
            echo "ERROR: Orphaned HTTPS or QUIC infrastructure exists." >&2
            return 1
        fi
        return 0
    fi

    if (( redirect_count != client_count ||
          accept_count != client_count ||
          reject_count != client_count ||
          client_count < 1 || $(https_hook_count) != 1 ||
          $(quic_hook_count) != 1 || $(all_quic_hook_count) != 1 )); then
        echo "ERROR: HTTPS redirect, INPUT accept and QUIC client counts differ." >&2
        return 1
    fi

    if [[ "$redirect_clients" != "$accept_clients" ||
          "$redirect_clients" != "$quic_clients" ]]; then
        echo "ERROR: HTTPS redirect, INPUT accept and QUIC client sets differ." >&2
        return 1
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        if ! (
            CLIENT="$client"
            https_client_redirect_exists &&
                https_client_input_accept_exists &&
                quic_client_reject_exists
        ); then
            return 1
        fi
        client_is_authorized "$client" || {
            echo "ERROR: HTTPS client $client is not authorized." >&2
            return 1
        }
    done <<<"$redirect_clients"

    if [[ "$(iptables_ns -S "$QUIC_CHAIN" | tail -n 1)" != "-A $QUIC_CHAIN -j RETURN" ]]; then
        echo "ERROR: $QUIC_CHAIN must end with RETURN." >&2
        return 1
    fi

    quic_line="$(quic_hook_line)"
    auth_line="$(auth_hook_line)"
    if [[ -z "$quic_line" || -z "$auth_line" ]] ||
       (( quic_line >= auth_line )); then
        echo "ERROR: $QUIC_CHAIN must be evaluated before $AUTH_CHAIN." >&2
        return 1
    fi

    verify_active_policy_https_support
}

verify_client_enabled() {
    verify_mode_prepared || return 1

    client_input_accept_exists || return 1
    client_redirect_exists || return 1
}

verify_active_mode() {
    local authorized authorized_count client http_accepts http_redirects
    local https_accepts https_redirects quic_rejects

    validate_owned_rules
    verify_mode_prepared
    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        return 1
    fi
    authorized="$(authorized_clients | sort -u)"
    http_redirects="$(redirected_clients | sort -u)"
    http_accepts="$(prepared_clients | sort -u)"
    https_redirects="$(https_redirected_clients | sort -u)"
    https_accepts="$(https_prepared_clients | sort -u)"
    quic_rejects="$(quic_rejected_clients | sort -u)"
    authorized_count="$(
        if [[ -n "$authorized" ]]; then
            printf '%s\n' "$authorized" | wc -l | tr -d ' '
        else
            echo 0
        fi
    )"

    if [[ "$authorized" != "$http_redirects" ||
          "$authorized" != "$http_accepts" ||
          "$authorized" != "$https_redirects" ||
          "$authorized" != "$https_accepts" ||
          "$authorized" != "$quic_rejects" ]]; then
        echo "ERROR: Authorized and HTTP/HTTPS/QUIC client sets differ." >&2
        echo "Authorized clients:" >&2
        printf '%s\n' "$authorized" >&2
        echo "HTTP redirects:" >&2
        printf '%s\n' "$http_redirects" >&2
        echo "HTTP accepts:" >&2
        printf '%s\n' "$http_accepts" >&2
        echo "HTTPS redirects:" >&2
        printf '%s\n' "$https_redirects" >&2
        echo "HTTPS accepts:" >&2
        printf '%s\n' "$https_accepts" >&2
        echo "QUIC rejects:" >&2
        printf '%s\n' "$quic_rejects" >&2
        return 1
    fi

    if (( $(client_redirect_count) != authorized_count ||
          $(client_input_accept_count) != authorized_count ||
          $(https_client_redirect_count) != authorized_count ||
          $(https_client_input_accept_count) != authorized_count ||
          $(quic_client_reject_count) != authorized_count )); then
        echo "ERROR: Duplicate or mismatched per-client proxy rule counts." >&2
        return 1
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        client_is_authorized "$client" || return 1
    done <<<"$authorized"

    echo "WP3 mitmproxy firewall mode is active and consistent."
}

apply_chain() {
    local captive_line

    validate_captive_prerequisites
    validate_owned_rules

    if (( $(client_redirect_count) != 0 ||
          $(https_client_redirect_count) != 0 ||
          $(https_hook_count) != 0 ||
          $(all_quic_hook_count) != 0 )) ||
       input_chain_exists || quic_chain_exists ||
       (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Disable and unprepare proxy routing before applying Step 2." >&2
        exit 1
    fi

    echo "WP3 mitmproxy firewall apply"
    echo "Mode: $MODE"
    echo
    echo "Planned changes:"
    echo "  - Create $CHAIN if absent."
    echo "  - Set $CHAIN to RETURN only."
    echo "  - Place its $AP TCP/80 hook immediately after $CAPTIVE_CHAIN."
    echo "  - Do not redirect traffic to mitmproxy."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'apply --apply' to execute."
        return
    fi

    if chain_exists && verify_applied_state 2>/dev/null; then
        echo
        echo "$CHAIN is already configured correctly."
        return
    fi

    iptables_ns -t nat -N "$CHAIN" 2>/dev/null || true
    iptables_ns -t nat -F "$CHAIN"
    iptables_ns -t nat -A "$CHAIN" -j RETURN

    while exact_hook_exists; do
        iptables_ns -t nat -D PREROUTING \
            -i "$AP" -p tcp --dport 80 -j "$CHAIN"
    done

    captive_line="$(captive_hook_line)"
    iptables_ns -t nat -I PREROUTING "$((captive_line + 1))" \
        -i "$AP" -p tcp --dport 80 -j "$CHAIN"

    if ! verify_applied_state; then
        while exact_hook_exists; do
            iptables_ns -t nat -D PREROUTING \
                -i "$AP" -p tcp --dport 80 -j "$CHAIN" || true
        done
        iptables_ns -t nat -F "$CHAIN" 2>/dev/null || true
        iptables_ns -t nat -X "$CHAIN" 2>/dev/null || true
        echo "ERROR: Apply verification failed; Step 2 rules were rolled back." >&2
        exit 1
    fi

    echo
    echo "$CHAIN applied successfully with no proxy redirect."
    show_status
}

remove_chain() {
    validate_owned_rules

    if (( $(client_redirect_count) != 0 ||
          $(https_client_redirect_count) != 0 ||
          $(https_hook_count) != 0 ||
          $(all_quic_hook_count) != 0 )) ||
       input_chain_exists || quic_chain_exists ||
       (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Disable and unprepare proxy routing before removing Step 2." >&2
        exit 1
    fi

    echo "WP3 mitmproxy firewall removal"
    echo "Mode: $MODE"
    echo
    echo "Planned changes:"
    echo "  - Remove the owned $AP TCP/80 jump to $CHAIN."
    echo "  - Flush and delete $CHAIN."
    echo "  - Leave captive, authorization and unrelated rules unchanged."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'remove --apply' to execute."
        return
    fi

    while exact_hook_exists; do
        iptables_ns -t nat -D PREROUTING \
            -i "$AP" -p tcp --dport 80 -j "$CHAIN"
    done

    if chain_exists; then
        iptables_ns -t nat -F "$CHAIN"
        iptables_ns -t nat -X "$CHAIN"
    fi

    if chain_exists || (( $(all_hook_count) != 0 )); then
        echo "ERROR: $CHAIN removal verification failed." >&2
        exit 1
    fi

    echo
    echo "$CHAIN removal completed."
}

install_mode_rules() {
    local active_policy

    active_policy="$(active_proxy_policy_chain)"
    iptables_ns -N "$POLICY_CHAIN"
    if [[ -n "$active_policy" ]]; then
        iptables_ns -A "$POLICY_CHAIN" -j "$active_policy"
    fi
    iptables_ns -A "$POLICY_CHAIN" -j RETURN

    iptables_ns -N "$INPUT_CHAIN"
    iptables_ns -A "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 80 \
        -j "$POLICY_CHAIN"
    iptables_ns -A "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 443 \
        -j "$POLICY_CHAIN"
    iptables_ns -A "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -j REJECT --reject-with tcp-reset
    iptables_ns -A "$INPUT_CHAIN" -j RETURN
    iptables_ns -I INPUT 1 -j "$INPUT_CHAIN"
}

prepare_mode() {
    validate_captive_prerequisites
    validate_owned_rules
    verify_nat_base

    echo "WP3 mitmproxy mode preparation"
    echo "Mode: $MODE"
    echo
    echo "Planned changes:"
    echo "  - Create $INPUT_CHAIN and $POLICY_CHAIN."
    echo "  - Dispatch redirected HTTP through proxy policy before client accepts."
    echo "  - Place the $INPUT_CHAIN hook first in INPUT."
    echo "  - Reject direct $AP connections to local port $PROXY_PORT."
    echo "  - Keep per-client accepts and NAT redirects empty."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'prepare-mode --apply' to execute."
        return
    fi

    if input_chain_exists; then
        verify_mode_prepared
        echo
        echo "$INPUT_CHAIN is already prepared."
        return
    fi

    install_mode_rules
    if ! verify_mode_prepared; then
        while input_hook_exists; do
            iptables_ns -D INPUT -j "$INPUT_CHAIN" || true
        done
        iptables_ns -F "$INPUT_CHAIN" 2>/dev/null || true
        iptables_ns -X "$INPUT_CHAIN" 2>/dev/null || true
        iptables_ns -F "$POLICY_CHAIN" 2>/dev/null || true
        iptables_ns -X "$POLICY_CHAIN" 2>/dev/null || true
        echo "ERROR: Mode preparation failed and was rolled back." >&2
        exit 1
    fi

    echo
    echo "HTTP and HTTPS proxy mode protection prepared."
}

prepare_http() {
    validate_client
    validate_captive_prerequisites
    validate_owned_rules
    verify_nat_base
    validate_authorized_client

    echo "WP3 mitmproxy HTTP preparation"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Prepare protected proxy mode if needed."
    echo "  - Allow redirected original TCP/80 from $CLIENT to port $PROXY_PORT."
    echo "  - Do not create a NAT redirect."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'prepare-http $CLIENT --apply' to execute."
        return
    fi

    if input_chain_exists; then
        verify_mode_prepared
    else
        install_mode_rules
    fi
    if ! client_input_accept_exists; then
        iptables_ns -I "$INPUT_CHAIN" 3 \
            -i "$AP" -s "$CLIENT/32" \
            -p tcp --dport "$PROXY_PORT" \
            -m conntrack --ctorigdstport 80 \
            -j ACCEPT
    fi

    verify_mode_prepared
    client_input_accept_exists
    echo
    echo "HTTP INPUT protection prepared for $CLIENT."
}

enable_http() {
    local accept_added=0 redirect_added=0

    if (( ! COMPOSITE_OPERATION )); then
        validate_client
        validate_captive_prerequisites
        validate_owned_rules
        validate_authorized_client
        verify_mode_prepared

        if ! proxy_listener_ready; then
            echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
            exit 1
        fi
    fi

    echo "WP3 mitmproxy HTTP enable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Allow redirected original TCP/80 from $CLIENT to port $PROXY_PORT."
    echo "  - Redirect authorized TCP/80 from $CLIENT to port $PROXY_PORT."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'enable-http $CLIENT --apply' to execute."
        return
    fi

    if ! client_input_accept_exists; then
        iptables_ns -I "$INPUT_CHAIN" 3 \
            -i "$AP" -s "$CLIENT/32" \
            -p tcp --dport "$PROXY_PORT" \
            -m conntrack --ctorigdstport 80 \
            -j ACCEPT
        accept_added=1
    fi
    if ! client_redirect_exists; then
        iptables_ns -t nat -I "$CHAIN" 1 \
            -s "$CLIENT/32" -p tcp --dport 80 \
            -j REDIRECT --to-ports "$PROXY_PORT"
        redirect_added=1
    fi

    if { (( COMPOSITE_OPERATION )) &&
         { ! client_redirect_exists || ! client_input_accept_exists; }; } ||
       { (( ! COMPOSITE_OPERATION )) && ! verify_client_enabled; }; then
        if (( redirect_added )); then
            while client_redirect_exists; do
                iptables_ns -t nat -D "$CHAIN" \
                    -s "$CLIENT/32" -p tcp --dport 80 \
                    -j REDIRECT --to-ports "$PROXY_PORT" || true
            done
        fi
        if (( accept_added )); then
            while client_input_accept_exists; do
                iptables_ns -D "$INPUT_CHAIN" \
                    -i "$AP" -s "$CLIENT/32" \
                    -p tcp --dport "$PROXY_PORT" \
                    -m conntrack --ctorigdstport 80 \
                    -j ACCEPT || true
            done
        fi
        echo "ERROR: HTTP enable failed and was rolled back." >&2
        exit 1
    fi

    echo
    echo "HTTP redirect enabled for $CLIENT."
}

disable_client_rules() {
    while client_redirect_exists; do
        iptables_ns -t nat -D "$CHAIN" \
            -s "$CLIENT/32" -p tcp --dport 80 \
            -j REDIRECT --to-ports "$PROXY_PORT"
    done
    if input_chain_exists; then
        while client_input_accept_exists; do
            iptables_ns -D "$INPUT_CHAIN" \
                -i "$AP" -s "$CLIENT/32" \
                -p tcp --dport "$PROXY_PORT" \
                -m conntrack --ctorigdstport 80 \
                -j ACCEPT
        done
    fi
}

disable_http() {
    validate_client
    validate_owned_rules

    echo "WP3 mitmproxy HTTP disable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Remove the TCP/80 redirect for $CLIENT."
    echo "  - Remove the matching INPUT accept."
    echo "  - Keep mode-level direct-port rejection active."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'disable-http $CLIENT --apply' to execute."
        return
    fi

    disable_client_rules
    if client_redirect_exists || client_input_accept_exists; then
        echo "ERROR: Failed to remove HTTP proxy rules for $CLIENT." >&2
        exit 1
    fi

    echo
    echo "HTTP proxy rules disabled for $CLIENT."
}

sync_http() {
    local client

    validate_captive_prerequisites
    validate_owned_rules
    verify_mode_structure
    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        exit 1
    fi

    echo "WP3 mitmproxy authorized-client synchronization"
    echo "Mode: $MODE"
    echo "Authorized clients:"
    authorized_clients | sed 's/^/  - /'

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'sync-http --apply' to execute."
        return
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        if ! client_is_authorized "$client"; then
            CLIENT="$client"
            disable_client_rules
        fi
    done < <(printf '%s\n%s\n' "$(redirected_clients)" "$(prepared_clients)" | sort -u)

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        CLIENT="$client"
        enable_http
    done < <(authorized_clients)

    echo
    echo "Authorized-client proxy rules synchronized."
}

disable_all_http() {
    local client

    validate_owned_rules
    echo "WP3 mitmproxy HTTP disable-all"
    echo "Mode: $MODE"
    echo
    echo "Planned change:"
    echo "  - Remove every owned per-client redirect and INPUT accept."
    echo "  - Keep mode-level direct-port rejection active."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'disable-all-http --apply' to execute."
        return
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        CLIENT="$client"
        disable_client_rules
    done < <(printf '%s\n%s\n' "$(redirected_clients)" "$(prepared_clients)" | sort -u)

    if (( $(client_redirect_count) != 0 || $(client_input_accept_count) != 0 )); then
        echo "ERROR: Failed to remove all per-client proxy rules." >&2
        exit 1
    fi

    echo
    echo "All per-client HTTP proxy rules disabled."
}

remove_https_client_rules() {
    while https_client_redirect_exists; do
        iptables_ns -t nat -D "$CHAIN" \
            -s "$CLIENT/32" -p tcp --dport 443 \
            -j REDIRECT --to-ports "$PROXY_PORT"
    done
    if input_chain_exists; then
        while https_client_input_accept_exists; do
            iptables_ns -D "$INPUT_CHAIN" \
                -i "$AP" -s "$CLIENT/32" \
                -p tcp --dport "$PROXY_PORT" \
                -m conntrack --ctorigdstport 443 \
                -j ACCEPT
        done
    fi
    if quic_chain_exists; then
        while quic_client_reject_exists; do
            iptables_ns -D "$QUIC_CHAIN" \
                -i "$AP" -s "$CLIENT/32" \
                -p udp --dport 443 \
                -j REJECT --reject-with icmp-port-unreachable
        done
    fi

    if (( $(https_client_redirect_count) == 0 &&
          $(https_client_input_accept_count) == 0 &&
          $(quic_client_reject_count) == 0 )); then
        while https_hook_exists; do
            iptables_ns -t nat -D PREROUTING \
                -i "$AP" -p tcp --dport 443 -j "$CHAIN"
        done
        while quic_hook_exists; do
            iptables_ns -D FORWARD -j "$QUIC_CHAIN"
        done
        if quic_chain_exists; then
            iptables_ns -F "$QUIC_CHAIN"
            iptables_ns -X "$QUIC_CHAIN"
        fi
    fi
}

enable_https() {
    local already_enabled=0 auth_line first_client=0 mitm_line

    if (( ! COMPOSITE_OPERATION )); then
        validate_client
        validate_captive_prerequisites
        validate_owned_rules
        validate_authorized_client
        verify_mode_prepared
        verify_active_policy_https_support

        if [[ ! -f "$MODE_MARKER" ]]; then
            echo "ERROR: Managed proxy mode marker is absent: $MODE_MARKER" >&2
            exit 1
        fi

        if ! proxy_listener_ready; then
            echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
            exit 1
        fi
    fi

    if https_client_redirect_exists &&
       https_client_input_accept_exists &&
       quic_client_reject_exists; then
        already_enabled=1
    fi

    echo "WP3 mitmproxy HTTPS enable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Redirect authorized TCP/443 from $CLIENT to port $PROXY_PORT."
    echo "  - Enforce original-destination policy before proxy acceptance."
    echo "  - Reject UDP/443 from $CLIENT before $AUTH_CHAIN to force TCP fallback."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'enable-https $CLIENT --apply' to execute."
        return
    fi

    if (( already_enabled )); then
        echo
        echo "HTTPS is already enabled for $CLIENT."
        return
    fi

    if (( $(https_client_redirect_count) == 0 )); then
        first_client=1
        auth_line="$(auth_hook_line)"
        if [[ -z "$auth_line" ]]; then
            echo "ERROR: Expected FORWARD hook to $AUTH_CHAIN is absent." >&2
            exit 1
        fi
    fi

    if (( first_client )); then
        if ! {
            iptables_ns -N "$QUIC_CHAIN" &&
            iptables_ns -A "$QUIC_CHAIN" \
                -i "$AP" -s "$CLIENT/32" \
                -p udp --dport 443 \
                -j REJECT --reject-with icmp-port-unreachable &&
            iptables_ns -A "$QUIC_CHAIN" -j RETURN &&
            iptables_ns -I FORWARD "$auth_line" -j "$QUIC_CHAIN" &&
            iptables_ns -I "$INPUT_CHAIN" 3 \
                -i "$AP" -s "$CLIENT/32" \
                -p tcp --dport "$PROXY_PORT" \
                -m conntrack --ctorigdstport 443 \
                -j ACCEPT &&
            iptables_ns -t nat -I "$CHAIN" 1 \
                -s "$CLIENT/32" -p tcp --dport 443 \
                -j REDIRECT --to-ports "$PROXY_PORT" &&
            mitm_line="$(mitm_hook_line)" &&
            iptables_ns -t nat -I PREROUTING "$((mitm_line + 1))" \
                -i "$AP" -p tcp --dport 443 -j "$CHAIN"
        }; then
            remove_https_client_rules || true
            echo "ERROR: HTTPS mutation failed and was rolled back." >&2
            exit 1
        fi
    elif ! {
        iptables_ns -I "$QUIC_CHAIN" 1 \
            -i "$AP" -s "$CLIENT/32" \
            -p udp --dport 443 \
            -j REJECT --reject-with icmp-port-unreachable &&
        iptables_ns -I "$INPUT_CHAIN" 3 \
            -i "$AP" -s "$CLIENT/32" \
            -p tcp --dport "$PROXY_PORT" \
            -m conntrack --ctorigdstport 443 \
            -j ACCEPT &&
        iptables_ns -t nat -I "$CHAIN" 1 \
            -s "$CLIENT/32" -p tcp --dport 443 \
            -j REDIRECT --to-ports "$PROXY_PORT"
    }; then
        remove_https_client_rules || true
        echo "ERROR: HTTPS mutation failed and was rolled back." >&2
        exit 1
    fi

    if ! https_client_redirect_exists ||
       ! https_client_input_accept_exists ||
       ! quic_client_reject_exists ||
       { (( ! COMPOSITE_OPERATION )) && ! verify_mode_prepared; }; then
        remove_https_client_rules || true
        echo "ERROR: HTTPS enable failed and was rolled back." >&2
        exit 1
    fi

    echo
    echo "HTTPS enabled for $CLIENT."
}

disable_https() {
    validate_client
    validate_owned_rules

    echo "WP3 mitmproxy HTTPS disable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Remove the TCP/443 redirect and matching INPUT accept for $CLIENT."
    echo "  - Remove the UDP/443 rejection for $CLIENT."
    echo "  - Remove HTTPS/QUIC hooks when no HTTPS client remains."
    echo "  - Keep managed HTTP routing active."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'disable-https $CLIENT --apply' to execute."
        return
    fi

    remove_https_client_rules
    if https_client_redirect_exists ||
       https_client_input_accept_exists ||
       quic_client_reject_exists; then
        echo "ERROR: Failed to remove HTTPS rules for $CLIENT." >&2
        exit 1
    fi
    verify_https_state

    echo
    echo "HTTPS disabled for $CLIENT."
}

disable_all_https() {
    local client

    validate_owned_rules
    echo "WP3 mitmproxy HTTPS disable-all"
    echo "Mode: $MODE"
    echo
    echo "Planned change:"
    echo "  - Remove every owned TCP/443 redirect and INPUT accept."
    echo "  - Remove every owned UDP/443 reject and HTTPS/QUIC hook."
    echo "  - Keep managed HTTP routing active."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'disable-all-https --apply' to execute."
        return
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        CLIENT="$client"
        remove_https_client_rules
    done < <(https_pilot_clients)

    while https_hook_exists; do
        iptables_ns -t nat -D PREROUTING \
            -i "$AP" -p tcp --dport 443 -j "$CHAIN"
    done
    while quic_hook_exists; do
        iptables_ns -D FORWARD -j "$QUIC_CHAIN"
    done
    if quic_chain_exists; then
        iptables_ns -F "$QUIC_CHAIN"
        iptables_ns -X "$QUIC_CHAIN"
    fi

    if (( $(https_client_redirect_count) != 0 ||
          $(https_client_input_accept_count) != 0 ||
          $(quic_client_reject_count) != 0 ||
          $(https_hook_count) != 0 ||
          $(all_quic_hook_count) != 0 )) ||
       quic_chain_exists; then
        echo "ERROR: Failed to remove all HTTPS rules." >&2
        exit 1
    fi

    echo
    echo "All HTTPS rules disabled."
}

enable_client() {
    local http_was_enabled=0 https_was_enabled=0
    local verification_scope="${1:-global}"

    if [[ "$verification_scope" != "global" &&
          "$verification_scope" != "batch" ]]; then
        echo "ERROR: Invalid client verification scope: $verification_scope" >&2
        exit 2
    fi

    validate_client
    validate_captive_prerequisites
    validate_owned_rules
    validate_authorized_client
    verify_mode_prepared
    verify_active_policy_https_support

    if [[ ! -f "$MODE_MARKER" ]]; then
        echo "ERROR: Managed proxy mode marker is absent: $MODE_MARKER" >&2
        exit 1
    fi
    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        exit 1
    fi

    if client_redirect_exists && client_input_accept_exists; then
        http_was_enabled=1
    fi
    if https_client_redirect_exists &&
       https_client_input_accept_exists &&
       quic_client_reject_exists; then
        https_was_enabled=1
    fi

    echo "WP3 mitmproxy client enable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Enable authorized TCP/80 interception."
    echo "  - Enable authorized TCP/443 interception."
    echo "  - Reject client UDP/443 to force TCP fallback."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        (
            COMPOSITE_OPERATION=1
            enable_http
        )
        echo
        (
            COMPOSITE_OPERATION=1
            enable_https
        )
        return
    fi

    if ! (
        COMPOSITE_OPERATION=1
        enable_http
    ); then
        echo "ERROR: HTTP client enable failed." >&2
        exit 1
    fi
    if ! (
        COMPOSITE_OPERATION=1
        enable_https
    ); then
        if (( ! http_was_enabled )); then
            "$SCRIPT_PATH" disable-http "$CLIENT" --apply || true
        fi
        echo "ERROR: HTTPS client enable failed; new HTTP state was rolled back." >&2
        exit 1
    fi

    if [[ "$verification_scope" == "global" ]] && ! verify_active_mode; then
        if (( ! https_was_enabled )); then
            "$SCRIPT_PATH" disable-https "$CLIENT" --apply || true
        fi
        if (( ! http_was_enabled )); then
            "$SCRIPT_PATH" disable-http "$CLIENT" --apply || true
        fi
        echo "ERROR: Composite client verification failed and new rules were rolled back." >&2
        exit 1
    fi

    echo
    echo "HTTP and HTTPS interception enabled for $CLIENT."
}

disable_client() {
    validate_client

    echo "WP3 mitmproxy client disable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Remove HTTPS and UDP/443 rules first."
    echo "  - Remove HTTP rules second."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        "$SCRIPT_PATH" disable-https "$CLIENT"
        echo
        "$SCRIPT_PATH" disable-http "$CLIENT"
        return
    fi

    "$SCRIPT_PATH" disable-https "$CLIENT" --apply
    "$SCRIPT_PATH" disable-http "$CLIENT" --apply

    if client_redirect_exists ||
       client_input_accept_exists ||
       https_client_redirect_exists ||
       https_client_input_accept_exists ||
       quic_client_reject_exists; then
        echo "ERROR: Failed to remove all proxy rules for $CLIENT." >&2
        exit 1
    fi

    echo
    echo "HTTP and HTTPS interception disabled for $CLIENT."
}

sync_clients() {
    local client

    validate_captive_prerequisites
    validate_owned_rules
    verify_mode_prepared
    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        exit 1
    fi

    echo "WP3 mitmproxy authorized-client HTTP+HTTPS synchronization"
    echo "Mode: $MODE"
    echo "Authorized clients:"
    authorized_clients | sed 's/^/  - /'

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'sync-clients --apply' to execute."
        return
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        if ! client_is_authorized "$client"; then
            "$SCRIPT_PATH" disable-client "$client" --apply
        fi
    done < <(
        printf '%s\n%s\n%s\n%s\n%s\n' \
            "$(redirected_clients)" \
            "$(prepared_clients)" \
            "$(https_redirected_clients)" \
            "$(https_prepared_clients)" \
            "$(quic_rejected_clients)" |
            sed '/^$/d' |
            sort -u
    )

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        CLIENT="$client" enable_client batch
    done < <(authorized_clients)

    if ! verify_active_mode; then
        "$SCRIPT_PATH" disable-all-clients --apply || true
        echo "ERROR: Client synchronization failed and all proxy client rules were removed." >&2
        exit 1
    fi
    echo
    echo "Authorized-client HTTP and HTTPS rules synchronized."
}

disable_all_clients() {
    validate_owned_rules

    echo "WP3 mitmproxy client disable-all"
    echo "Mode: $MODE"
    echo
    echo "Planned changes:"
    echo "  - Remove every HTTPS and UDP/443 client rule first."
    echo "  - Remove every HTTP client rule second."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        "$SCRIPT_PATH" disable-all-https
        echo
        "$SCRIPT_PATH" disable-all-http
        return
    fi

    "$SCRIPT_PATH" disable-all-https --apply
    "$SCRIPT_PATH" disable-all-http --apply

    if (( $(client_redirect_count) != 0 ||
          $(client_input_accept_count) != 0 ||
          $(https_client_redirect_count) != 0 ||
          $(https_client_input_accept_count) != 0 ||
          $(quic_client_reject_count) != 0 )); then
        echo "ERROR: Failed to remove all client proxy rules." >&2
        exit 1
    fi

    echo
    echo "All client HTTP and HTTPS rules disabled."
}

unprepare_mode() {
    validate_owned_rules

    if (( $(client_redirect_count) != 0 ||
          $(https_client_redirect_count) != 0 ||
          $(https_client_input_accept_count) != 0 ||
          $(quic_client_reject_count) != 0 ||
          $(https_hook_count) != 0 ||
          $(all_quic_hook_count) != 0 )) ||
       quic_chain_exists; then
        echo "ERROR: Disable all HTTP and HTTPS routing before removing INPUT protection." >&2
        exit 1
    fi
    if proxy_listener_ready; then
        echo "ERROR: Stop the 0.0.0.0:$PROXY_PORT listener before removing INPUT protection." >&2
        exit 1
    fi

    echo "WP3 mitmproxy mode preparation removal"
    echo "Mode: $MODE"
    echo
    echo "Planned changes:"
    echo "  - Remove the INPUT hook to $INPUT_CHAIN."
    echo "  - Flush and delete $INPUT_CHAIN and $POLICY_CHAIN."
    echo "  - Leave the Step 2 NAT chain intact."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'unprepare-mode --apply' to execute."
        return
    fi

    while input_hook_exists; do
        iptables_ns -D INPUT -j "$INPUT_CHAIN"
    done
    if input_chain_exists; then
        iptables_ns -F "$INPUT_CHAIN"
        iptables_ns -X "$INPUT_CHAIN"
    fi
    if policy_chain_exists; then
        iptables_ns -F "$POLICY_CHAIN"
        iptables_ns -X "$POLICY_CHAIN"
    fi

    if input_chain_exists || policy_chain_exists ||
       (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Failed to remove proxy INPUT protection chains." >&2
        exit 1
    fi

    verify_applied_state
    echo
    echo "HTTP and HTTPS proxy mode protection removed."
}

unprepare_http() {
    validate_client
    unprepare_mode
}

case "$ACTION" in
    apply)
        apply_chain
        ;;
    remove)
        remove_chain
        ;;
    status)
        validate_owned_rules
        show_status
        ;;
    verify-base)
        validate_owned_rules
        verify_applied_state
        echo "WP3 mitmproxy base firewall state is consistent."
        ;;
    verify-mode)
        verify_active_mode
        ;;
    prepare-mode)
        prepare_mode
        ;;
    sync-http)
        sync_http
        ;;
    sync-clients)
        sync_clients
        ;;
    disable-all-http)
        disable_all_http
        ;;
    disable-all-https)
        disable_all_https
        ;;
    disable-all-clients)
        disable_all_clients
        ;;
    unprepare-mode)
        unprepare_mode
        ;;
    prepare-http)
        prepare_http
        ;;
    enable-http)
        enable_http
        ;;
    disable-http)
        disable_http
        ;;
    unprepare-http)
        unprepare_http
        ;;
    enable-https)
        enable_https
        ;;
    disable-https)
        disable_https
        ;;
    enable-client)
        enable_client
        ;;
    disable-client)
        disable_client
        ;;
esac
