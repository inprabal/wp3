# WP3 Domain Blocking

## Purpose

WP3 can block selected domains for one connected client after the captive
portal starts. It covers both direct connections and, in managed mitmproxy
mode, transparently redirected HTTP and HTTPS connections.

See the traceable manual cases in
[`TEST_SCENARIOS.md`](TEST_SCENARIOS.md#domain-block-scenarios).

The implementation uses two standalone scripts:

- [`wp3-block-domains.sh`](wp3-block-domains.sh) resolves the supplied domains
  and blocks their current IPv4 addresses for one WP3 client across forwarded
  and transparently proxied traffic.
- [`wp3-unblock-domains.sh`](wp3-unblock-domains.sh) removes the dedicated
  firewall and proxy-policy chains created by the block script.

The scripts do not modify WP3 startup, shutdown, authorization, captive-portal,
or mitmproxy process configuration.

## How it works

Client traffic follows this path:

```text
Direct/non-proxied traffic:
  Wi-Fi client -> wlan2 -> WP3_DOMAIN_BLOCK -> WP3_AUTH -> Internet

Redirected HTTP/HTTPS in managed mitmproxy mode:
  Wi-Fi client -> WP3_MITM -> REDIRECT 8081
  -> WP3_MITM_INPUT -> WP3_MITM_POLICY
  -> WP3_DOMAIN_BLOCK_PROXY -> mitmproxy or REJECT
```

The block script creates `WP3_DOMAIN_BLOCK` for forwarded traffic and
`WP3_DOMAIN_BLOCK_PROXY` for redirected TCP/80 and TCP/443. The companion
matches conntrack's original destination address and port before
`WP3_MITM_INPUT` accepts traffic for mitmproxy.

The FORWARD jump is evaluated before `WP3_AUTH`. If managed proxy mode is
prepared, `WP3_MITM_POLICY` dispatches to the proxy companion before any
client accept. If the policy is enabled while proxy mode is stopped, managed
startup attaches the existing companion.

The block applies to the specified client IP only. Other WP3 clients continue
using the existing firewall policy.

## Requirements

- WP3 has started and the `wp3-ns` namespace exists.
- The client has an IPv4 address in the WP3 DHCP pool
  `172.16.0.100-172.16.0.150`.
- The host can resolve the requested domains using `getent ahostsv4`.
- The scripts are run from the WP3 project directory with `sudo`.
- Neither `WP3_AIRGAP` nor `WP3_AIRGAP_PROXY` is active.

For captive-portal testing, allow the device to complete portal authorization
before applying the domain block. Applying a broad network block before login
can alter captive detection or validation behavior.

## Find the client IP

Check current DHCP leases or the WP3 neighbor table:

```bash
sudo ip netns exec wp3-ns ip neigh show dev wlan2
```

The examples below use:

```text
172.16.0.142
```

Replace it with the current address of the test device.

## Block one domain

```bash
sudo ./wp3-block-domains.sh \
  172.16.0.142 \
  edge-staging.zimperium.com
```

## Block multiple domains

Pass every domain as a separate argument:

```bash
sudo ./wp3-block-domains.sh \
  172.16.0.142 \
  edge-staging.zimperium.com \
  gw-staging.zimperium.com
```

The script:

1. Validates the client IPv4 address.
2. Verifies that `wp3-ns` and its `FORWARD` chain exist.
3. Resolves every supplied domain to its current IPv4 addresses.
4. Refuses to continue while airgap or its proxy companion is active.
5. Creates or refreshes `WP3_DOMAIN_BLOCK` and
   `WP3_DOMAIN_BLOCK_PROXY`.
6. Adds client-specific forwarded rejects for the resolved addresses.
7. Adds paired original-port-80 and original-port-443 proxy rejects for the
   resolved addresses.
8. Inserts one FORWARD jump before normal authorization.
9. Attaches the proxy companion to `WP3_MITM_POLICY` when that dispatcher
   exists.
10. Displays both active chains and counters.

If none of the domains resolves to an IPv4 address, the script exits without
changing the existing firewall configuration.

## Running the block script multiple times

Each run replaces the previous `WP3_DOMAIN_BLOCK` and
`WP3_DOMAIN_BLOCK_PROXY` contents. Rules do not accumulate.

For example, this command:

```bash
sudo ./wp3-block-domains.sh \
  172.16.0.142 \
  example.com
```

replaces any earlier domain list with the current IPv4 addresses for
`example.com`.

To continue blocking several domains, include all of them in the latest
invocation:

```bash
sudo ./wp3-block-domains.sh \
  172.16.0.142 \
  edge-staging.zimperium.com \
  gw-staging.zimperium.com \
  example.com
```

Rerunning the command is also how to refresh addresses for cloud-hosted domains
whose DNS results may change.

Each run resets the dedicated chain's packet counters. Do not run multiple
instances concurrently because they rebuild the same chain.

## Verify the active block

Display the dedicated chain:

```bash
sudo ip netns exec wp3-ns iptables \
  -L WP3_DOMAIN_BLOCK \
  -n -v --line-numbers
```

Nonzero packet and byte counters on a `REJECT` rule confirm that traffic from
the client matched the block.

Watch counters while the application retries:

```bash
watch -n 1 \
  "sudo ip netns exec wp3-ns iptables \
   -L WP3_DOMAIN_BLOCK -n -v --line-numbers"
```

Confirm that `FORWARD` evaluates the block:

```bash
sudo ip netns exec wp3-ns iptables \
  -L FORWARD \
  -n -v --line-numbers
```

The jump to `WP3_DOMAIN_BLOCK` should appear before the jump to `WP3_AUTH`.

When managed mitmproxy mode is active, also inspect:

```bash
sudo ip netns exec wp3-ns iptables \
  -L WP3_DOMAIN_BLOCK_PROXY \
  -n -v --line-numbers

sudo ip netns exec wp3-ns iptables \
  -S WP3_MITM_POLICY
```

The proxy companion must contain paired original-port-80 and
original-port-443 rejects for each resolved address. The dispatcher must jump
to the companion before its final `RETURN`.

## Capture blocked connection attempts

Capture HTTPS attempts and firewall rejection traffic for the client:

```bash
sudo ip netns exec wp3-ns tcpdump \
  -ni wlan2 \
  'host 172.16.0.142 and (tcp port 443 or icmp)'
```

An application log may continue to show calls that create connections to a
blocked hostname. A connection-creation entry proves only that the application
attempted the connection. It does not prove that TCP or TLS succeeded.

Useful blocked-connection indicators include:

- TCP remains in `SYN_SENT`.
- No response bytes or packets are received.
- The connection remains in `preparing`.
- The connection is cancelled or fails without reaching `ready`.
- The corresponding `WP3_DOMAIN_BLOCK` counter increases.

## Remove the block

Run:

```bash
sudo ./wp3-unblock-domains.sh
```

The script removes:

- Every jump from `FORWARD` to `WP3_DOMAIN_BLOCK`
- All rules in `WP3_DOMAIN_BLOCK`
- The `WP3_DOMAIN_BLOCK` chain
- Every dispatcher jump from `WP3_MITM_POLICY` to
  `WP3_DOMAIN_BLOCK_PROXY`
- All rules in `WP3_DOMAIN_BLOCK_PROXY`
- The `WP3_DOMAIN_BLOCK_PROXY` chain

It does not change `WP3_AUTH`, `WP3_CAPTIVE`, portal authorization, or other
WP3 firewall infrastructure.

## Verify removal

The dedicated chain should no longer exist:

```bash
sudo ip netns exec wp3-ns iptables \
  -S WP3_DOMAIN_BLOCK
```

The expected result is an error indicating that the chain does not exist.

Confirm that no jump remains:

```bash
sudo ip netns exec wp3-ns iptables \
  -S FORWARD |
grep WP3_DOMAIN_BLOCK
```

No output means the jump was removed.

The proxy companion should also be absent:

```bash
sudo ip netns exec wp3-ns iptables \
  -S WP3_DOMAIN_BLOCK_PROXY

sudo ip netns exec wp3-ns iptables \
  -S WP3_MITM_POLICY |
grep WP3_DOMAIN_BLOCK_PROXY
```

## Interaction with WP3 shutdown

[`wp3-stop.sh`](wp3-stop.sh) stops application services but intentionally
preserves the namespace, interfaces, routes, firewall, and authorization
state. Managed stop removes `WP3_MITM_POLICY`, but it does not automatically
remove `WP3_DOMAIN_BLOCK` or `WP3_DOMAIN_BLOCK_PROXY`.

Use this shutdown sequence:

```bash
sudo ./wp3-unblock-domains.sh
bash ./wp3-stop.sh
```

If WP3 has already stopped, the unblock script can still run because
`wp3-stop.sh` preserves `wp3-ns`.

## Limitations

### IPv4 only

The block script resolves and blocks IPv4 addresses. If WP3 provides IPv6
connectivity, an application may use an IPv6 destination unless equivalent
IPv6 controls are added.

Check for IPv6 results with:

```bash
dig +short AAAA edge-staging.zimperium.com
```

### DNS addresses can change

The firewall stores the addresses returned when the block script runs.
Rerun the script to refresh cloud or CDN addresses.

### Shared destination addresses

Several domains may share a cloud or CDN address. Blocking that address can
also block unrelated services that use it. Use the scripts only in a
controlled test environment.

### Hostname and URL are different

The script blocks all traffic to the resolved destination addresses. It cannot
block only one HTTPS URL path. The firewall companion deliberately matches the
original destination IP and port rather than decrypted URL content.

### Cached and existing connections

The firewall block applies to packets sent after the rule is active, including
packets from an existing connection to a blocked address. Applications may
continue retrying or displaying cached connection state.

### One active block configuration

The scripts maintain one `WP3_DOMAIN_BLOCK` configuration. Running the block
script for a different client or domain list replaces the previous
configuration.

## Troubleshooting

### No domain resolved

Test resolution on the WP3 host:

```bash
getent ahostsv4 edge-staging.zimperium.com
```

The script makes no firewall change when none of the supplied domains resolves.

### The application still logs the hostname

This is expected if the application is retrying. Check firewall counters and
the final socket state rather than treating a connection attempt as success.

### Counters remain zero

Possible causes include:

- The device received a different DHCP address.
- The application is using IPv6.
- DNS returned new IPv4 addresses after the block was created.
- The application is using a different hostname.
- Traffic is leaving over cellular rather than the WP3 Wi-Fi path.

Refresh the block with the current client IP and complete domain list, then
capture traffic on `wlan2`.

### Restore normal connectivity

Run:

```bash
sudo ./wp3-unblock-domains.sh
```

Then verify that the dedicated chain and its `FORWARD` jump are absent.
