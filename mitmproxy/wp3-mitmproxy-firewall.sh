#!/usr/bin/env bash

set -euo pipefail

NS="${WP3_MITMPROXY_NAMESPACE:-wp3-ns}"
AP="${WP3_MITMPROXY_AP_INTERFACE:-wlan2}"
UPLINK="${WP3_MITMPROXY_UPLINK:-veth-wp3-ns}"
PROXY_PORT="${WP3_MITMPROXY_PORT:-8081}"
CHAIN="WP3_MITM"
INPUT_CHAIN="WP3_MITM_INPUT"
POLICY_CHAIN="WP3_MITM_POLICY"
AIRGAP_PROXY_CHAIN="WP3_AIRGAP_PROXY"
DOMAIN_BLOCK_PROXY_CHAIN="WP3_DOMAIN_BLOCK_PROXY"
AUTH_CHAIN="WP3_AUTH"
CAPTIVE_CHAIN="WP3_CAPTIVE"
MODE="DRY-RUN"
ACTION="${1:-}"
CLIENT=""

usage() {
    cat <<EOF
Usage:
  sudo $(basename "$0") apply [--apply]
  sudo $(basename "$0") remove [--apply]
  sudo $(basename "$0") status
  sudo $(basename "$0") verify-base
  sudo $(basename "$0") verify-mode
  sudo $(basename "$0") prepare-mode [--apply]
  sudo $(basename "$0") sync-http [--apply]
  sudo $(basename "$0") disable-all-http [--apply]
  sudo $(basename "$0") unprepare-mode [--apply]
  sudo $(basename "$0") prepare-http <client-ip> [--apply]
  sudo $(basename "$0") enable-http <client-ip> [--apply]
  sudo $(basename "$0") disable-http <client-ip> [--apply]
  sudo $(basename "$0") unprepare-http <client-ip> [--apply]

Mutating operations are dry runs unless --apply is supplied.
EOF
}

case "$ACTION" in
    apply|remove|prepare-mode|sync-http|disable-all-http|unprepare-mode)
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
    prepare-http|enable-http|disable-http|unprepare-http)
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
    python3 - "$CLIENT" <<'PY'
import ipaddress
import sys

try:
    client = ipaddress.ip_address(sys.argv[1])
except ValueError:
    raise SystemExit("ERROR: Invalid client IP address")

if client.version != 4:
    raise SystemExit("ERROR: IPv4 addresses only")

first = ipaddress.ip_address("172.16.0.100")
last = ipaddress.ip_address("172.16.0.150")
if not first <= client <= last:
    raise SystemExit(
        "ERROR: Client IP must be within 172.16.0.100-172.16.0.150"
    )
PY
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

exact_hook_count() {
    iptables_ns -t nat -S PREROUTING |
        grep -Fxc -- "-A PREROUTING -i $AP -p tcp -m tcp --dport 80 -j $CHAIN" ||
        true
}

all_hook_count() {
    iptables_ns -t nat -S PREROUTING |
        grep -Ec -- "^-A PREROUTING .* -j $CHAIN$" ||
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

client_redirect_count() {
    if ! chain_exists; then
        echo 0
        return
    fi
    iptables_ns -t nat -S "$CHAIN" |
        grep -Ec -- \
            "^-A $CHAIN -s 172\\.16\\.0\\.[0-9]+/32 -p tcp -m tcp --dport 80 -j REDIRECT --to-ports $PROXY_PORT$" ||
        true
}

client_input_accept_exists() {
    iptables_ns -C "$INPUT_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 80 \
        -j ACCEPT 2>/dev/null
}

client_input_accept_count() {
    if ! input_chain_exists; then
        echo 0
        return
    fi
    iptables_ns -S "$INPUT_CHAIN" |
        grep -Ec -- \
            "^-A $INPUT_CHAIN -s 172\\.16\\.0\\.[0-9]+/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j ACCEPT$" ||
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

input_hook_line() {
    iptables_ns -L INPUT -n --line-numbers |
        awk -v chain="$INPUT_CHAIN" '$2 == chain { print $1; exit }'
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

validate_owned_rules() {
    local exact_count all_count unexpected_rules
    local exact_input_count all_input_count unexpected_input_rules
    local active_policy unexpected_policy_rules

    exact_count="$(exact_hook_count)"
    all_count="$(all_hook_count)"
    if (( all_count != exact_count )); then
        echo "ERROR: Unexpected PREROUTING reference to $CHAIN:" >&2
        iptables_ns -t nat -S PREROUTING |
            grep -E -- "^-A PREROUTING .* -j $CHAIN$" >&2 || true
        exit 1
    fi

    if chain_exists; then
        unexpected_rules="$(
            iptables_ns -t nat -S "$CHAIN" |
                grep -Ev -- \
                    "^-N $CHAIN$|^-A $CHAIN -s 172\\.16\\.0\\.[0-9]+/32 -p tcp -m tcp --dport 80 -j REDIRECT --to-ports $PROXY_PORT$|^-A $CHAIN -j RETURN$" ||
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
                    "^-N $INPUT_CHAIN$|^-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j $POLICY_CHAIN$|^-A $INPUT_CHAIN -s 172\\.16\\.0\\.[0-9]+/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j ACCEPT$|^-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -j REJECT --reject-with tcp-reset$|^-A $INPUT_CHAIN -j RETURN$" ||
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

    return "$status"
}

verify_applied_state() {
    local captive_line mitm_line chain_rules

    exact_hook_exists || {
        echo "ERROR: $CHAIN hook verification failed." >&2
        return 1
    }

    if (( $(exact_hook_count) != 1 || $(all_hook_count) != 1 )); then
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

    if input_chain_exists || policy_chain_exists ||
       (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Step 2 state must not contain proxy INPUT chains." >&2
        return 1
    fi
}

verify_nat_base() {
    local captive_line mitm_line last_rule

    exact_hook_exists || {
        echo "ERROR: $CHAIN hook verification failed." >&2
        return 1
    }

    if (( $(exact_hook_count) != 1 || $(all_hook_count) != 1 )); then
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
}

verify_mode_structure() {
    local active_policy first_rule input_line last_rule policy_rule_count rule_count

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
    policy_return_exists || return 1

    first_rule="$(iptables_ns -S "$INPUT_CHAIN" | grep '^-A ' | head -n 1)"
    if [[ "$first_rule" != "-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j $POLICY_CHAIN" ]]; then
        echo "ERROR: $INPUT_CHAIN must dispatch proxy policy before client accepts." >&2
        return 1
    fi

    rule_count="$(
        iptables_ns -S "$INPUT_CHAIN" | grep -c '^-A ' || true
    )"
    if (( rule_count != $(client_input_accept_count) + 3 )); then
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

verify_client_enabled() {
    verify_mode_prepared || return 1

    client_input_accept_exists || return 1
    client_redirect_exists || return 1
}

verify_active_mode() {
    local client

    validate_owned_rules
    verify_mode_prepared
    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        return 1
    fi
    if (( $(client_redirect_count) != $(client_input_accept_count) )); then
        echo "ERROR: Per-client redirect and INPUT accept counts differ." >&2
        return 1
    fi

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        CLIENT="$client"
        validate_authorized_client
        client_input_accept_exists || return 1
    done < <(redirected_clients)

    while IFS= read -r client; do
        [[ -z "$client" ]] && continue
        CLIENT="$client"
        client_redirect_exists || return 1
    done < <(prepared_clients)

    echo "WP3 mitmproxy firewall mode is active and consistent."
}

apply_chain() {
    local captive_line

    validate_captive_prerequisites
    validate_owned_rules

    if (( $(client_redirect_count) != 0 )) ||
       input_chain_exists || (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Disable and unprepare HTTP proxy routing before applying Step 2." >&2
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

    if (( $(client_redirect_count) != 0 )) ||
       input_chain_exists || (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Disable and unprepare HTTP proxy routing before removing Step 2." >&2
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
    echo "HTTP proxy mode protection prepared."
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
        iptables_ns -I "$INPUT_CHAIN" 2 \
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

    validate_client
    validate_captive_prerequisites
    validate_owned_rules
    validate_authorized_client
    verify_mode_prepared

    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        exit 1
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
        iptables_ns -I "$INPUT_CHAIN" 2 \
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

    if ! verify_client_enabled; then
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

unprepare_mode() {
    validate_owned_rules

    if (( $(client_redirect_count) != 0 )); then
        echo "ERROR: Disable all HTTP redirects before removing INPUT protection." >&2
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
    echo "HTTP proxy mode protection removed."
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
    disable-all-http)
        disable_all_http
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
esac
