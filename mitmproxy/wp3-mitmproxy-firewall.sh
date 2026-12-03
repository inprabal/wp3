#!/usr/bin/env bash

set -euo pipefail

NS="${WP3_MITMPROXY_NAMESPACE:-wp3-ns}"
AP="${WP3_MITMPROXY_AP_INTERFACE:-wlan2}"
CHAIN="WP3_MITM"
CAPTIVE_CHAIN="WP3_CAPTIVE"
MODE="DRY-RUN"
ACTION="${1:-}"

usage() {
    cat <<EOF
Usage:
  sudo $(basename "$0") apply [--apply]
  sudo $(basename "$0") remove [--apply]
  sudo $(basename "$0") status

Mutating operations are dry runs unless --apply is supplied.
EOF
}

if [[ "$ACTION" != "apply" && "$ACTION" != "remove" &&
      "$ACTION" != "status" ]]; then
    usage >&2
    exit 2
fi

if [[ "${2:-}" == "--apply" ]]; then
    MODE="APPLY"
elif [[ $# -gt 1 ]]; then
    usage >&2
    exit 2
fi

if [[ "$ACTION" == "status" && "$MODE" == "APPLY" ]]; then
    usage >&2
    exit 2
fi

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

chain_exists() {
    iptables_ns -t nat -S "$CHAIN" >/dev/null 2>&1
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

captive_hook_line() {
    iptables_ns -t nat -L PREROUTING -n --line-numbers |
        awk -v chain="$CAPTIVE_CHAIN" '$2 == chain { print $1; exit }'
}

mitm_hook_line() {
    iptables_ns -t nat -L PREROUTING -n --line-numbers |
        awk -v chain="$CHAIN" '$2 == chain { print $1; exit }'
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

validate_owned_rules() {
    local exact_count all_count unexpected_rules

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
                grep -Ev -- "^-N $CHAIN$|^-A $CHAIN -j RETURN$" || true
        )"
        if [[ -n "$unexpected_rules" ]]; then
            echo "ERROR: $CHAIN contains rules not owned by Step 2:" >&2
            printf '%s\n' "$unexpected_rules" >&2
            exit 1
        fi
    fi
}

show_status() {
    local captive_line mitm_line

    echo "WP3 mitmproxy firewall status"
    echo "  Namespace: $NS"
    echo "  AP:        $AP"

    if ! chain_exists; then
        echo "  Chain:     absent"
        echo "  Hook:      absent"
        return 1
    fi

    captive_line="$(captive_hook_line)"
    mitm_line="$(mitm_hook_line)"

    echo "  Chain:     present"
    echo "  Captive:   PREROUTING line ${captive_line:-missing}"
    echo "  Hook:      PREROUTING line ${mitm_line:-missing}"
    echo
    iptables_ns -t nat -S "$CHAIN"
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
}

apply_chain() {
    local captive_line

    validate_captive_prerequisites
    validate_owned_rules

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
esac
