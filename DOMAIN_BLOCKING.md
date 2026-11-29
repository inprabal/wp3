# WP3 Domain Blocking

## Purpose

WP3 can block selected domains for one connected client after the captive
portal starts. This is useful when an application ignores the configured HTTP
proxy and opens direct connections to an external endpoint.

The implementation uses two standalone scripts:

- [`wp3-block-domains.sh`](wp3-block-domains.sh) resolves the supplied domains
  and blocks their current IPv4 addresses for one WP3 client.
- [`wp3-unblock-domains.sh`](wp3-unblock-domains.sh) removes the dedicated
  firewall chain and all blocks created by the block script.

The scripts do not modify WP3 startup, shutdown, authorization, captive-portal,
or Squid configuration.

## How it works

Client traffic follows this path:

```text
Wi-Fi client
  -> wlan2 inside wp3-ns
  -> WP3 firewall
  -> host network
  -> Squid or Internet
```

The block script creates a dedicated `WP3_DOMAIN_BLOCK` chain in the
`wp3-ns` namespace and inserts its jump at the beginning of `FORWARD`. This
causes the domain-address block to be evaluated before `WP3_AUTH` permits an
authorized client to reach the Internet.

The block applies to the specified client IP only. Other WP3 clients continue
using the existing firewall policy.

## Requirements

- WP3 has started and the `wp3-ns` namespace exists.
- The client has an IPv4 address in the WP3 DHCP pool
  `172.16.0.100-172.16.0.150`.
- The host can resolve the requested domains using `getent ahostsv4`.
- The scripts are run from the WP3 project directory with `sudo`.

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
4. Creates or refreshes `WP3_DOMAIN_BLOCK`.
5. Adds client-specific `REJECT` rules for the resolved addresses.
6. Inserts one jump to the chain before the normal WP3 authorization policy.
7. Displays the active rules and counters.

If none of the domains resolves to an IPv4 address, the script exits without
changing the existing firewall configuration.

## Running the block script multiple times

Each run replaces the previous `WP3_DOMAIN_BLOCK` contents. Rules do not
accumulate.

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

## Interaction with WP3 shutdown

[`wp3-stop.sh`](wp3-stop.sh) stops application services but intentionally
preserves the namespace, interfaces, routes, firewall, and authorization
state. It does not automatically remove `WP3_DOMAIN_BLOCK`.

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
block only one HTTPS URL path because the path is encrypted inside TLS.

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
