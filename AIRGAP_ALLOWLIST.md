# WP3 Airgap Allowlist

## Purpose

WP3 airgap mode restricts one connected client to a small set of explicitly
allowed domains. All other forwarded IPv4 traffic from that client is
rejected. In managed mitmproxy mode, the same resolved-address allowlist is
also enforced against the original destination of redirected HTTP and HTTPS
before mitmproxy accepts the connection.

This is useful for testing an application in a controlled environment where
only selected backend services should remain reachable.

See the traceable manual cases in
[`TEST_SCENARIOS.md`](TEST_SCENARIOS.md#airgap-allowlist-scenarios).

The implementation uses two standalone scripts:

- [`wp3-enable-airgap.sh`](wp3-enable-airgap.sh) resolves the supplied domains,
  allows their current IPv4 addresses for one client, and rejects every other
  forwarded or transparently proxied IPv4 destination for that client.
- [`wp3-disable-airgap.sh`](wp3-disable-airgap.sh) removes the airgap firewall
  and proxy-policy chains and restores normal WP3 behavior.

The scripts do not modify WP3 startup, shutdown, authorization,
captive-portal, or mitmproxy process configuration.

## How it works

Client traffic follows this path:

```text
Direct/non-proxied traffic:
  Wi-Fi client -> wlan2 -> WP3_AIRGAP -> WP3_AUTH -> Internet

Redirected HTTP/HTTPS in managed mitmproxy mode:
  Wi-Fi client -> WP3_MITM -> REDIRECT 8081
  -> WP3_MITM_INPUT -> WP3_MITM_POLICY
  -> WP3_AIRGAP_PROXY -> mitmproxy or REJECT
```

The enable script creates two dedicated chains in `wp3-ns`:

- `WP3_AIRGAP` for traffic evaluated in `FORWARD`;
- `WP3_AIRGAP_PROXY` for redirected TCP/80 and TCP/443, matched using
  conntrack's original destination address and port.

It inserts `WP3_AIRGAP` at the beginning of `FORWARD`. If managed proxy mode
is prepared, it inserts `WP3_AIRGAP_PROXY` at the beginning of
`WP3_MITM_POLICY`. If the policy is enabled while proxy mode is stopped, the
companion chain remains ready and managed startup attaches it.

The chain applies rules in this order:

```text
Specified client + allowed destination IP -> RETURN
Specified client + allowed destination IP -> RETURN
Specified client + any other destination  -> REJECT
Any other client                          -> RETURN
```

Allowed destinations use `RETURN`, not `ACCEPT`. This returns processing to
the normal `FORWARD` chain, where the existing `WP3_AUTH` policy still decides
whether the client is authorized. Airgap mode therefore does not bypass the
captive portal or normal WP3 authorization.

The policy applies only to the specified client IP. Other WP3 clients continue
using the existing firewall policy.

## Requirements

- WP3 has started and the `wp3-ns` namespace exists.
- The client has an IPv4 address in the WP3 DHCP pool
  `172.16.0.100-172.16.0.150`.
- The host can resolve every requested domain using `getent ahostsv4`.
- Python 3 is available for client-address validation.
- The scripts are run from the WP3 project directory with `sudo`.
- Neither `WP3_DOMAIN_BLOCK` nor `WP3_DOMAIN_BLOCK_PROXY` is active.

Allow the device to complete captive-portal authorization before enabling
airgap mode. Enabling restrictive forwarding before login may change captive
detection or prevent the expected validation flow.

## Find the client IP

Check the WP3 neighbor table:

```bash
sudo ip netns exec wp3-ns ip neigh show dev wlan2
```

The examples below use:

```text
172.16.0.142
```

Replace it with the current address of the test device.

## Disable selective domain blocking first

Airgap mode and selective domain blocking are separate policies. The enable
script refuses to activate while `WP3_DOMAIN_BLOCK` is attached to
`FORWARD`.

Remove the selective block first:

```bash
sudo ./wp3-unblock-domains.sh
```

This avoids confusing overlap between a domain denylist and the airgap
allowlist.

## Enable airgap mode

Pass the client IP followed by every domain that the client should be allowed
to reach:

```bash
sudo ./wp3-enable-airgap.sh \
  172.16.0.142 \
  edge-staging.zimperium.com \
  gw-staging.zimperium.com
```

At least one domain is required.

The script:

1. Validates the client IPv4 address.
2. Verifies that `wp3-ns` and its `FORWARD` chain exist.
3. Refuses to continue if `WP3_DOMAIN_BLOCK` is active.
4. Resolves every supplied domain to its current IPv4 addresses.
5. Exits without changing firewall rules if any domain fails to resolve.
6. Creates or refreshes `WP3_AIRGAP` and `WP3_AIRGAP_PROXY`.
7. Adds client-specific `RETURN` rules for allowed destination addresses.
8. Adds paired original-port-80 and original-port-443 `RETURN` rules for each
   allowed destination in the proxy companion.
9. Adds client-specific final rejects for every other forwarded or redirected
   destination.
10. Adds generic `RETURN` rules so other clients remain unaffected.
11. Inserts one jump to `WP3_AIRGAP` at the beginning of `FORWARD`.
12. Attaches `WP3_AIRGAP_PROXY` to `WP3_MITM_POLICY` when that dispatcher
    exists.
13. Displays both active chains and counters.

## Running the enable script multiple times

Each successful run replaces the previous `WP3_AIRGAP` and
`WP3_AIRGAP_PROXY` contents. Rules do not accumulate.

Always include the complete set of domains that should remain allowed:

```bash
sudo ./wp3-enable-airgap.sh \
  172.16.0.142 \
  edge-staging.zimperium.com \
  gw-staging.zimperium.com \
  example.com
```

If a later command contains only `example.com`, the previous Zimperium
addresses are no longer allowed.

Rerunning the command is also how to refresh addresses for cloud-hosted
domains whose DNS results may change. Each run resets the dedicated chain's
packet counters. Do not run multiple instances concurrently because they
rebuild the same chain.

## Verify the active allowlist

Display the dedicated chain:

```bash
sudo ip netns exec wp3-ns iptables \
  -L WP3_AIRGAP \
  -n -v --line-numbers
```

Expected rule order:

1. One or more allowed destination rules with target `RETURN`
2. A client-specific rule with target `REJECT`
3. A final generic rule with target `RETURN`

Watch counters while the application runs:

```bash
watch -n 1 \
  "sudo ip netns exec wp3-ns iptables \
   -L WP3_AIRGAP -n -v --line-numbers"
```

Interpret the counters as follows:

- Increasing counters on an allowed `RETURN` rule show traffic to an
  allowlisted destination.
- Increasing counters on the client-specific `REJECT` rule show attempts to
  reach destinations outside the allowlist.
- The final generic `RETURN` counter represents traffic from other clients.

Confirm that `FORWARD` evaluates airgap mode before normal authorization:

```bash
sudo ip netns exec wp3-ns iptables \
  -L FORWARD \
  -n -v --line-numbers
```

The jump to `WP3_AIRGAP` should appear before the jump to `WP3_AUTH`.

When managed mitmproxy mode is active, also inspect:

```bash
sudo ip netns exec wp3-ns iptables \
  -L WP3_AIRGAP_PROXY \
  -n -v --line-numbers

sudo ip netns exec wp3-ns iptables \
  -S WP3_MITM_POLICY
```

`WP3_AIRGAP_PROXY` must contain paired original-port-80 and
original-port-443 rules. `WP3_MITM_POLICY` must jump to it before its final
`RETURN`. Increasing companion counters prove redirected traffic was evaluated
before proxy acceptance.

## Capture network attempts

Capture client traffic and firewall rejection responses:

```bash
sudo ip netns exec wp3-ns tcpdump \
  -ni wlan2 \
  'host 172.16.0.142 and (tcp port 443 or udp port 443 or icmp)'
```

Application logs may still show connection creation calls for denied
destinations. Such an entry proves only that the application attempted a
connection. It does not prove that TCP, QUIC, or TLS succeeded.

Useful blocked-connection indicators include:

- TCP remains in `SYN_SENT`.
- No response bytes or packets are received.
- The connection remains in `preparing`.
- The connection is cancelled or fails without reaching `ready`.
- The `WP3_AIRGAP` `REJECT` counter increases.

## Disable airgap mode

Run:

```bash
sudo ./wp3-disable-airgap.sh
```

The script removes:

- Every jump from `FORWARD` to `WP3_AIRGAP`
- All rules in `WP3_AIRGAP`
- The `WP3_AIRGAP` chain
- Every dispatcher jump from `WP3_MITM_POLICY` to `WP3_AIRGAP_PROXY`
- All rules in `WP3_AIRGAP_PROXY`
- The `WP3_AIRGAP_PROXY` chain

The command is idempotent. Running it when airgap mode is not active reports
that there is nothing to remove.

It does not change `WP3_AUTH`, `WP3_CAPTIVE`, portal authorization, selective
domain-block rules, or other WP3 firewall infrastructure.

## Verify removal

The dedicated chain should no longer exist:

```bash
sudo ip netns exec wp3-ns iptables \
  -S WP3_AIRGAP
```

The expected result is an error indicating that the chain does not exist.

Confirm that no jump remains:

```bash
sudo ip netns exec wp3-ns iptables \
  -S FORWARD |
grep WP3_AIRGAP
```

No output means the jump was removed.

The proxy companion should also be absent:

```bash
sudo ip netns exec wp3-ns iptables \
  -S WP3_AIRGAP_PROXY

sudo ip netns exec wp3-ns iptables \
  -S WP3_MITM_POLICY |
grep WP3_AIRGAP_PROXY
```

An absent companion chain and no dispatcher output confirm complete removal.

## Interaction with WP3 shutdown

[`wp3-stop.sh`](wp3-stop.sh) stops application services but intentionally
preserves the namespace, interfaces, routes, firewall, and authorization
state. Managed stop removes `WP3_MITM_POLICY`, but it does not automatically
remove `WP3_AIRGAP` or `WP3_AIRGAP_PROXY`.

Use this shutdown sequence:

```bash
sudo ./wp3-disable-airgap.sh
bash ./wp3-stop.sh
```

If WP3 has already stopped, the disable script can still run while `wp3-ns`
continues to exist.

## Discover required dependencies

An application may need more domains than its primary API endpoints. Common
dependencies include:

- Authentication and token services
- CDN and object-storage hosts
- Certificate OCSP or CRL endpoints
- Push-notification services
- Time synchronization
- DNS resolvers
- Telemetry or configuration services

Start with the minimum intended domain set and monitor the `REJECT` counter
and packet capture to identify missing dependencies. Add only dependencies
that are required for the test.

If the device sends DNS queries to an external resolver, that resolver's
domain or IP must also be reachable. DNS handled locally by WP3 does not pass
through the forwarded-destination policy.

## Limitations

### IPv4 only

The script creates `iptables` rules for IPv4 addresses. It does not create
`ip6tables` rules. If the client receives working IPv6 connectivity, traffic
may bypass this policy.

Disable IPv6 for the test network or add equivalent IPv6 controls before
treating the environment as isolated.

### DNS addresses can change

Domains are resolved only when the enable script runs. Existing rules are not
automatically updated when DNS results change.

Rerun the complete enable command to refresh the allowlist.

### Shared addresses broaden access

Several hostnames may share one CDN or cloud-provider IP address. Allowing an
address for one domain may also make other services on that address reachable.

The firewall matches destination IP addresses, not DNS names, TLS SNI values,
or HTTP hostnames.

### URL paths cannot be filtered

These firewall chains cannot allow one HTTPS URL path while rejecting another
path on the same destination. Although mitmproxy can inspect trusted HTTPS,
this airgap policy intentionally matches only the original destination IP and
port.

### Cellular traffic is outside WP3

The policy controls traffic forwarded through `wp3-ns`. It cannot block
traffic that the device sends over cellular or another network interface.

Disable cellular and other fallback networks during controlled tests.

### Local namespace traffic is not filtered

The chain is attached to `FORWARD`. Traffic terminating on WP3 itself uses the
namespace's `INPUT` path and is not controlled by `WP3_AIRGAP`.

### This is not a cryptographic airgap

The script creates a practical test allowlist at the WP3 forwarding boundary.
Because it relies on current IP addresses and does not control cellular,
IPv6, shared hosting, or other physical interfaces, it should not be treated
as a high-assurance or cryptographic isolation boundary.

## Troubleshooting

### `WP3_DOMAIN_BLOCK is active`

Remove the selective domain block and retry:

```bash
sudo ./wp3-unblock-domains.sh
```

### A domain does not resolve

Check it from the host:

```bash
getent ahostsv4 edge-staging.zimperium.com
```

The enable script changes no firewall rules unless every supplied domain
resolves to at least one IPv4 address.

### An allowed service does not work

Check:

1. The device is still using the client IP supplied to the script.
2. The client completed captive-portal authorization.
3. The domain's current addresses match the `WP3_AIRGAP` rules.
4. All authentication, CDN, certificate, DNS, and other dependencies are
   included.
5. The service is not selecting an IPv6 address.
6. `WP3_AUTH` permits the client after the allowed rule returns to it.

### A denied service still works

Check:

1. Cellular and other network interfaces are disabled.
2. IPv6 is disabled or separately controlled.
3. The destination does not share an allowed IPv4 address.
4. The application is not using an already established path outside WP3.
5. The `WP3_AIRGAP` `REJECT` counter increases during the attempt.

### The client IP changed

DHCP may assign a different address after reconnection. Rerun the complete
enable command with the client's current IP and every allowed domain.
