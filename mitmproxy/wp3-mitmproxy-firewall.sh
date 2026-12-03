#!/usr/bin/env bash

set -euo pipefail

NS="${WP3_MITMPROXY_NAMESPACE:-wp3-ns}"
AP="${WP3_MITMPROXY_AP_INTERFACE:-wlan2}"
UPLINK="${WP3_MITMPROXY_UPLINK:-veth-wp3-ns}"
PROXY_PORT="${WP3_MITMPROXY_PORT:-8081}"
CHAIN="WP3_MITM"
INPUT_CHAIN="WP3_MITM_INPUT"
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
  sudo $(basename "$0") prepare-http <client-ip> [--apply]
  sudo $(basename "$0") enable-http <client-ip> [--apply]
  sudo $(basename "$0") disable-http <client-ip> [--apply]
  sudo $(basename "$0") unprepare-http <client-ip> [--apply]

Mutating operations are dry runs unless --apply is supplied.
EOF
}

case "$ACTION" in
    apply|remove)
        if [[ "${2:-}" == "--apply" ]]; then
            MODE="APPLY"
        elif [[ $# -gt 1 ]]; then
            usage >&2
            exit 2
        fi
        ;;
    status)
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

if ! ip netns list | grep -q "^${NS}[[:space:]]"; then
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

validate_authorized_client() {
    if ! iptables_ns -C "$AUTH_CHAIN" \
        -s "$CLIENT/32" -o "$UPLINK" -j ACCEPT 2>/dev/null; then
        echo "ERROR: $CLIENT is not authorized in $AUTH_CHAIN." >&2
        exit 1
    fi

    if ! iptables_ns -t nat -C "$CAPTIVE_CHAIN" \
        -s "$CLIENT/32" -j RETURN 2>/dev/null; then
        echo "ERROR: $CLIENT has no captive bypass in $CAPTIVE_CHAIN." >&2
        exit 1
    fi
}

prepared_client() {
    if ! input_chain_exists; then
        return
    fi
    iptables_ns -S "$INPUT_CHAIN" |
        sed -nE \
            "s/^-A $INPUT_CHAIN -s ([0-9.]+)\\/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j ACCEPT$/\\1/p"
}

redirected_client() {
    if ! chain_exists; then
        return
    fi
    iptables_ns -t nat -S "$CHAIN" |
        sed -nE \
            "s/^-A $CHAIN -s ([0-9.]+)\\/32 -p tcp -m tcp --dport 80 -j REDIRECT --to-ports $PROXY_PORT$/\\1/p"
}

validate_owned_rules() {
    local exact_count all_count unexpected_rules
    local exact_input_count all_input_count unexpected_input_rules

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
                    "^-N $INPUT_CHAIN$|^-A $INPUT_CHAIN -s 172\\.16\\.0\\.[0-9]+/32 -i $AP -p tcp -m tcp --dport $PROXY_PORT -m conntrack --ctorigdstport 80 -j ACCEPT$|^-A $INPUT_CHAIN -i $AP -p tcp -m tcp --dport $PROXY_PORT -j REJECT --reject-with tcp-reset$|^-A $INPUT_CHAIN -j RETURN$" ||
                true
        )"
        if [[ -n "$unexpected_input_rules" ]]; then
            echo "ERROR: $INPUT_CHAIN contains rules not owned by WP3 mitmproxy:" >&2
            printf '%s\n' "$unexpected_input_rules" >&2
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
    else
        input_line="$(input_hook_line)"
        echo "  INPUT chain: present"
        echo "  INPUT hook:  INPUT line ${input_line:-missing}"
        echo
        iptables_ns -S "$INPUT_CHAIN"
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

    if input_chain_exists || (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Step 2 state must not contain $INPUT_CHAIN." >&2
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

verify_prepared_state() {
    local prepared input_line last_rule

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

    prepared="$(prepared_client)"
    if [[ "$prepared" != "$CLIENT" ]] ||
       (( $(client_input_accept_count) != 1 )); then
        echo "ERROR: $INPUT_CHAIN is not prepared for $CLIENT." >&2
        return 1
    fi

    client_input_accept_exists || return 1
    direct_reject_exists || return 1
    input_return_exists || return 1

    if (( $(
        iptables_ns -S "$INPUT_CHAIN" | grep -c '^-A ' || true
    ) != 3 )); then
        echo "ERROR: $INPUT_CHAIN must contain exactly three rules." >&2
        return 1
    fi

    last_rule="$(iptables_ns -S "$INPUT_CHAIN" | tail -n 1)"
    if [[ "$last_rule" != "-A $INPUT_CHAIN -j RETURN" ]]; then
        echo "ERROR: $INPUT_CHAIN must end with RETURN." >&2
        return 1
    fi
}

verify_enabled_state() {
    local redirected

    verify_prepared_state || return 1

    redirected="$(redirected_client)"
    if [[ "$redirected" != "$CLIENT" ]] ||
       (( $(client_redirect_count) != 1 )); then
        echo "ERROR: $CHAIN is not enabled only for $CLIENT." >&2
        return 1
    fi
    client_redirect_exists || return 1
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

prepare_http() {
    local existing_prepared

    validate_client
    validate_captive_prerequisites
    validate_owned_rules
    verify_nat_base
    validate_authorized_client

    if (( $(client_redirect_count) != 0 )); then
        echo "ERROR: Disable existing HTTP redirects before preparation." >&2
        exit 1
    fi

    existing_prepared="$(prepared_client)"
    if [[ -n "$existing_prepared" && "$existing_prepared" != "$CLIENT" ]]; then
        echo "ERROR: INPUT protection is already prepared for $existing_prepared." >&2
        exit 1
    fi

    echo "WP3 mitmproxy HTTP preparation"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Create $INPUT_CHAIN and place its hook first in INPUT."
    echo "  - Allow redirected original TCP/80 from $CLIENT to local port $PROXY_PORT."
    echo "  - Reject direct $AP connections to local port $PROXY_PORT."
    echo "  - Do not create a NAT redirect."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'prepare-http $CLIENT --apply' to execute."
        return
    fi

    if input_chain_exists && verify_prepared_state 2>/dev/null; then
        echo
        echo "$INPUT_CHAIN is already prepared correctly for $CLIENT."
        return
    fi

    iptables_ns -N "$INPUT_CHAIN" 2>/dev/null || true
    iptables_ns -F "$INPUT_CHAIN"
    iptables_ns -A "$INPUT_CHAIN" \
        -i "$AP" -s "$CLIENT/32" \
        -p tcp --dport "$PROXY_PORT" \
        -m conntrack --ctorigdstport 80 \
        -j ACCEPT
    iptables_ns -A "$INPUT_CHAIN" \
        -i "$AP" -p tcp --dport "$PROXY_PORT" \
        -j REJECT --reject-with tcp-reset
    iptables_ns -A "$INPUT_CHAIN" -j RETURN

    while input_hook_exists; do
        iptables_ns -D INPUT -j "$INPUT_CHAIN"
    done
    iptables_ns -I INPUT 1 -j "$INPUT_CHAIN"

    if ! verify_prepared_state; then
        while input_hook_exists; do
            iptables_ns -D INPUT -j "$INPUT_CHAIN" || true
        done
        iptables_ns -F "$INPUT_CHAIN" 2>/dev/null || true
        iptables_ns -X "$INPUT_CHAIN" 2>/dev/null || true
        echo "ERROR: HTTP preparation failed and was rolled back." >&2
        exit 1
    fi

    echo
    echo "HTTP INPUT protection prepared for $CLIENT."
}

enable_http() {
    local existing_redirect

    validate_client
    validate_captive_prerequisites
    validate_owned_rules
    validate_authorized_client
    verify_prepared_state

    existing_redirect="$(redirected_client)"
    if [[ -n "$existing_redirect" && "$existing_redirect" != "$CLIENT" ]]; then
        echo "ERROR: HTTP redirect is already enabled for $existing_redirect." >&2
        exit 1
    fi

    if ! proxy_listener_ready; then
        echo "ERROR: Expected proxy listener is absent at 0.0.0.0:$PROXY_PORT." >&2
        exit 1
    fi

    echo "WP3 mitmproxy HTTP enable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned change:"
    echo "  - Redirect authorized TCP/80 from $CLIENT to local port $PROXY_PORT."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'enable-http $CLIENT --apply' to execute."
        return
    fi

    if client_redirect_exists && verify_enabled_state 2>/dev/null; then
        echo
        echo "HTTP redirect is already enabled correctly for $CLIENT."
        return
    fi

    iptables_ns -t nat -I "$CHAIN" 1 \
        -s "$CLIENT/32" -p tcp --dport 80 \
        -j REDIRECT --to-ports "$PROXY_PORT"

    if ! verify_enabled_state; then
        while client_redirect_exists; do
            iptables_ns -t nat -D "$CHAIN" \
                -s "$CLIENT/32" -p tcp --dport 80 \
                -j REDIRECT --to-ports "$PROXY_PORT" || true
        done
        echo "ERROR: HTTP redirect failed and was rolled back." >&2
        exit 1
    fi

    echo
    echo "HTTP redirect enabled for $CLIENT."
}

disable_http() {
    validate_client
    validate_owned_rules

    echo "WP3 mitmproxy HTTP disable"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned change:"
    echo "  - Remove the TCP/80 redirect for $CLIENT."
    echo "  - Keep INPUT protection until the proxy is stopped."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'disable-http $CLIENT --apply' to execute."
        return
    fi

    while client_redirect_exists; do
        iptables_ns -t nat -D "$CHAIN" \
            -s "$CLIENT/32" -p tcp --dport 80 \
            -j REDIRECT --to-ports "$PROXY_PORT"
    done

    if client_redirect_exists; then
        echo "ERROR: Failed to remove the HTTP redirect for $CLIENT." >&2
        exit 1
    fi

    echo
    echo "HTTP redirect disabled for $CLIENT."
}

unprepare_http() {
    local existing_prepared

    validate_client
    validate_owned_rules

    if (( $(client_redirect_count) != 0 )); then
        echo "ERROR: Disable all HTTP redirects before removing INPUT protection." >&2
        exit 1
    fi

    if proxy_listener_ready; then
        echo "ERROR: Stop the 0.0.0.0:$PROXY_PORT listener before removing INPUT protection." >&2
        exit 1
    fi

    existing_prepared="$(prepared_client)"
    if [[ -n "$existing_prepared" && "$existing_prepared" != "$CLIENT" ]]; then
        echo "ERROR: INPUT protection belongs to $existing_prepared, not $CLIENT." >&2
        exit 1
    fi

    echo "WP3 mitmproxy HTTP preparation removal"
    echo "Mode: $MODE"
    echo "Client: $CLIENT"
    echo
    echo "Planned changes:"
    echo "  - Remove the INPUT hook to $INPUT_CHAIN."
    echo "  - Flush and delete $INPUT_CHAIN."
    echo "  - Leave the Step 2 NAT chain intact."

    if [[ "$MODE" == "DRY-RUN" ]]; then
        echo
        echo "No firewall rules were changed."
        echo "Run with 'unprepare-http $CLIENT --apply' to execute."
        return
    fi

    while input_hook_exists; do
        iptables_ns -D INPUT -j "$INPUT_CHAIN"
    done
    if input_chain_exists; then
        iptables_ns -F "$INPUT_CHAIN"
        iptables_ns -X "$INPUT_CHAIN"
    fi

    if input_chain_exists || (( $(all_input_hook_count) != 0 )); then
        echo "ERROR: Failed to remove $INPUT_CHAIN." >&2
        exit 1
    fi

    verify_applied_state
    echo
    echo "HTTP INPUT protection removed for $CLIENT."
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
