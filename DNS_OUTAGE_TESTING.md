# WP3 DNS Outage Testing

## Purpose

This guide describes how to block Google DNS, Cloudflare DNS, both providers,
or all conventional DNS access for one WP3 client. The tests do not disconnect
Wi-Fi. The primary objective is to verify that an Android or iOS MTD
application and its on-device VPN:

- Do not crash when DNS is unavailable
- Do not enter an uncontrolled restart loop
- Report or tolerate resolver failures
- Recover after DNS service returns

See the traceable manual cases in
[`TEST_SCENARIOS.md`](TEST_SCENARIOS.md#dns-outage-scenarios).

The implementation uses two standalone scripts:

- [`wp3-enable-dns-outage.sh`](wp3-enable-dns-outage.sh) creates a
  client-specific DNS timeout.
- [`wp3-disable-dns-outage.sh`](wp3-disable-dns-outage.sh) removes the test
  rules and restores normal DNS handling.

The scripts do not modify WP3 startup, shutdown, captive-portal, DHCP,
dnsmasq, authorization, mitmproxy routing, or application configuration.

## Why this method is used

Applying the failure at WP3 provides the same initial test environment for
Android and iOS:

- Android does not need root.
- iOS does not need jailbreak.
- Rules are controlled from one location.
- Only the selected WP3 client is affected.
- WP3's DNS service remains available to other clients.

The enable script supports provider-specific and total-outage modes. Broad
provider network ranges are intentionally not used.

## Test modes

| Mode | Blocked traffic |
|---|---|
| `google` | All IPv4 traffic from the client to `8.8.8.8` and `8.8.4.4` |
| `cloudflare` | All IPv4 traffic from the client to `1.1.1.1` and `1.0.0.1` |
| `both` | All four Google and Cloudflare resolver endpoint addresses |
| `total` | UDP/53, TCP/53, and TCP/853 to every IPv4 destination |

Running the enable script without a mode continues to select `total` for
backward compatibility.

Provider-specific modes use exact `/32` endpoint addresses. They do not block
`8.8.0.0/16` or `1.1.0.0/16`, because those broad ranges include unrelated
traffic and would make the test less specific.

## Traffic paths

DNS sent to WP3's local resolver terminates in the namespace:

```text
Client -> wlan2 -> 172.16.0.1:53 -> namespace INPUT
```

DNS sent directly to an external resolver is routed through the namespace:

```text
Client -> wlan2 -> external resolver:53 -> namespace FORWARD
```

The `WP3_DNS_OUTAGE` chain is therefore attached to both `INPUT` and
`FORWARD`.

In portal-only mode it is INPUT rule 1. In managed mitmproxy mode,
`WP3_MITM_INPUT` remains the first INPUT rule and DNS outage is inserted as
rule 2. DNS packets do not match the proxy listener rules, so they return from
`WP3_MITM_INPUT` and are then evaluated by `WP3_DNS_OUTAGE`.

The FORWARD outage hook remains rule 1. This is before `WP3_MITM_QUIC`,
`WP3_AIRGAP`, `WP3_DOMAIN_BLOCK`, and `WP3_AUTH`.

## Total-mode blocked traffic

In `total` mode, the script silently drops:

| Protocol | Port | Purpose |
|---|---:|---|
| UDP | 53 | Conventional DNS |
| TCP | 53 | Conventional DNS and large/fallback responses |
| TCP | 853 | DNS-over-TLS |

All modes use silent `DROP`. This exercises resolver and application timeout
handling rather than returning an immediate refusal.

The script does not block:

- General HTTPS traffic
- DNS-over-HTTPS on TCP or UDP port 443
- DNS carried inside an already established encrypted VPN tunnel
- IPv6 DNS
- Cellular traffic

## Requirements

- WP3 is running and `wp3-ns` exists.
- The test client has an IPv4 address in
  `172.16.0.100-172.16.0.150`.
- The client has completed captive-portal authorization.
- The scripts are run from the WP3 project directory with `sudo`.
- Cellular and other fallback networks are disabled on the device.
- Airgap mode is disabled for a clean DNS-only test.

Disable airgap mode if it is active:

```bash
sudo ./wp3-disable-airgap.sh
```

Selective domain blocking should also be removed if it targets MTD or VPN
endpoints:

```bash
sudo ./wp3-unblock-domains.sh
```

## Find the client IP

```bash
sudo ip netns exec wp3-ns ip neigh show dev wlan2
```

The examples below use:

```text
172.16.0.142
```

Replace it with the current address of the test device.

## Establish the baseline

Before enabling the outage:

1. Connect the device to WP3.
2. Complete the captive portal.
3. Confirm the MTD app opens normally.
4. Confirm the VPN can connect.
5. Confirm hostname-based application operations work.
6. Record the client IP.
7. Record relevant device logs.

Apply the outage only after captive authorization. Blocking DNS before portal
completion changes captive-detection behavior and creates a different test.

## Recommended provider fallback sequence

Use the same client, application build, device state, and operation for each
stage:

1. Baseline with no outage.
2. Google unavailable.
3. Restore and verify recovery.
4. Cloudflare unavailable.
5. Restore and verify recovery.
6. Google and Cloudflare unavailable together.
7. Restore and verify recovery.
8. Optional total conventional DNS outage.

Restoring DNS between stages prevents a previous test's timeout, cache, or
retry state from contaminating the next result.

Expected provider fallback behavior:

| Stage | Expected result |
|---|---|
| Google blocked | Cloudflare or another configured resolver may succeed |
| Cloudflare blocked | Google or another configured resolver may succeed |
| Both blocked | Controlled failure or fallback to another resolver |
| Total blocked | Conventional DNS times out |

Do not assume a provider-specific test is active merely because the rules are
installed. The application or VPN must actually attempt to use the blocked
endpoint, which is confirmed by a nonzero rule counter.

## Enable a Google DNS outage

```bash
sudo ./wp3-enable-dns-outage.sh 172.16.0.142 google
```

This silently drops all IPv4 traffic from the selected client to:

```text
8.8.8.8
8.8.4.4
```

## Enable a Cloudflare DNS outage

```bash
sudo ./wp3-enable-dns-outage.sh 172.16.0.142 cloudflare
```

This silently drops all IPv4 traffic from the selected client to:

```text
1.1.1.1
1.0.0.1
```

## Block Google and Cloudflare together

```bash
sudo ./wp3-enable-dns-outage.sh 172.16.0.142 both
```

## Enable a total conventional DNS outage

```bash
sudo ./wp3-enable-dns-outage.sh 172.16.0.142 total
```

The script:

1. Requires root.
2. Validates the client IPv4 address.
3. Verifies `wp3-ns`, `INPUT`, and `FORWARD`.
4. Creates or refreshes `WP3_DNS_OUTAGE`.
5. Adds the selected provider-address or total DNS-port drops.
6. Adds a final `RETURN` so other traffic and clients continue through the
   normal WP3 policy.
7. Removes duplicate chain jumps.
8. Inserts the FORWARD jump at position 1.
9. Inserts the INPUT jump at position 1 in portal-only mode or position 2
   immediately after `WP3_MITM_INPUT` in managed mitmproxy mode.
10. Displays active rules and counters.

## Running the enable script repeatedly

Each run replaces the chain contents and installs exactly one jump in each
base chain. It does not accumulate duplicate rules. For example, running
`cloudflare` after `google` replaces the Google outage rather than combining
the two. Use `both` to block both providers simultaneously.

Rerunning with another client IP moves the outage to that client and resets
the dedicated counters.

Do not run multiple instances concurrently because they rebuild the same
chain.

## Verify that the outage is active

Display the dedicated chain:

```bash
sudo ip netns exec wp3-ns iptables \
  -L WP3_DNS_OUTAGE \
  -n -v --line-numbers
```

Watch counters:

```bash
watch -n 1 \
  "sudo ip netns exec wp3-ns iptables \
   -L WP3_DNS_OUTAGE -n -v --line-numbers"
```

Confirm both hooks:

```bash
sudo ip netns exec wp3-ns iptables \
  -S INPUT |
grep WP3_DNS_OUTAGE

sudo ip netns exec wp3-ns iptables \
  -S FORWARD |
grep WP3_DNS_OUTAGE
```

Expected:

```text
-A FORWARD -j WP3_DNS_OUTAGE
```

INPUT is one of:

```text
# Portal-only mode
-A INPUT -j WP3_DNS_OUTAGE

# Managed mitmproxy mode
-A INPUT -j WP3_MITM_INPUT
-A INPUT -j WP3_DNS_OUTAGE
```

Treat duplicate hooks, or `WP3_DNS_OUTAGE` before `WP3_MITM_INPUT` in managed
mode, as an invalid ordering.

Increasing counters on a provider rule prove that the client attempted to
reach that provider address. Increasing counters on total-mode DNS rules
prove that matching conventional DNS packets reached the WP3 firewall. The
counters do not prove that every possible resolver path is unavailable.

## Capture DNS attempts

```bash
sudo ip netns exec wp3-ns tcpdump \
  -ni wlan2 \
  'host 172.16.0.142 and
   (port 53 or port 853 or
    host 8.8.8.8 or host 8.8.4.4 or
    host 1.1.1.1 or host 1.0.0.1)'
```

Expected behavior:

- Requests from the client are visible.
- Corresponding DNS responses are absent.
- `WP3_DNS_OUTAGE` counters increase.

## Test 1: Start the VPN without DNS

1. Establish the normal baseline.
2. Disconnect the on-device VPN.
3. Disable cellular and other network fallbacks.
4. Enable the DNS outage.
5. Start the MTD app and VPN.
6. Trigger an operation requiring a new hostname lookup.
7. Keep the outage active long enough for resolver and application timeouts.
8. Confirm the app and VPN extension do not crash.
9. Remove the outage.
10. Confirm automatic recovery.

Expected acceptable behavior:

- Controlled VPN startup failure or retry
- Clear network/DNS error
- Responsive application UI
- Bounded retry behavior
- No process crash
- No rapid extension restart loop
- Recovery after DNS returns

The VPN may still connect if it falls back to an unblocked resolver, uses a
cached address, hard-coded gateway IP, bootstrap address, DoH, or another
network path.

## Test 2: Remove DNS while the VPN is connected

1. Connect the VPN normally.
2. Confirm MTD operations work.
3. Enable the DNS outage.
4. Trigger a lookup for an uncached hostname.
5. Confirm whether DNS actually fails.
6. Keep the outage active through the expected timeout.
7. Confirm the app and VPN extension remain alive.
8. Remove the outage.
9. Confirm hostname resolution and MTD operations recover.

### Interpret the result

If the selected provider counter increases, WP3 is successfully making that
endpoint unavailable. DNS may continue through another provider; that is an
expected fallback result rather than a failed test.

If total-mode counters increase and DNS fails, WP3 is successfully injecting
a conventional DNS outage.

If counters remain zero or DNS continues to work, the VPN may carry DNS
inside its encrypted tunnel or the app may use DoH. WP3 sees only encrypted
packets to the VPN gateway and cannot selectively drop the inner DNS.

For that architecture, inject the active-tunnel failure at:

- The VPN gateway
- The tunnel's DNS server
- A controlled nonresponsive DNS server configured for the test VPN

Keep the tunnel and general IP connectivity operational so the result remains
a DNS test rather than a complete VPN-outage test.

## Verify IP connectivity remains available

The desired condition is:

```text
Wi-Fi: connected
Captive authorization: complete
IP connectivity: working
DNS resolution: timing out
MTD application: running
```

Where device tooling permits, compare:

```text
IP-address operation -> succeeds
Hostname operation   -> times out
```

Do not use a DNS query to a public resolver as the IP-connectivity test,
because DNS ports are intentionally blocked.

## DNS caching

Previously resolved names may continue working until their cached entries
expire. Use an uncached hostname or wait for the relevant TTL. Restore the
outage between provider stages and confirm recovery before proceeding.

For VPN-startup testing, disconnect the VPN before enabling the outage. A
stored or hard-coded gateway address may still allow startup even when
conventional DNS is unavailable.

Do not treat a successful connection to a cached address as proof that the
outage failed. Use firewall counters and an uncached lookup to validate the
test.

## DNS-over-HTTPS limitation

DoH commonly uses:

```text
TCP 443
UDP 443
```

Blocking all port 443 traffic would simulate general HTTPS or Internet loss,
not a DNS-only outage.

The provider-specific rules also block HTTPS and QUIC sent directly to the
four well-known resolver IP addresses. They do not guarantee that hostname
endpoints such as `cloudflare-dns.com` use those addresses.

In managed mitmproxy mode, authorized-client UDP/443 is rejected by
`WP3_MITM_QUIC` so QUIC falls back to TCP. TCP/443 DoH remains general HTTPS
traffic and can pass through mitmproxy unless its actual destination address
is covered by a provider-specific outage or another selected network policy.

If MTD contains its own DoH client, identify its actual resolver addresses or
inject the failure in the VPN/backend test environment. Do not block broad
Google or Cloudflare address ranges because they host unrelated services.

## IPv6 limitation

The scripts create IPv4 `iptables` rules and select the client by its WP3
IPv4 address. They do not create `ip6tables` rules.

The existing WP3 isolation design blocks IPv6 forwarding, but this must be
verified in the actual runtime environment. Disable IPv6 on the test network
or add separately scoped IPv6 controls before treating the test as a complete
DNS outage.

Inspect namespace IPv6 policy:

```bash
sudo ip netns exec wp3-ns ip6tables \
  -S INPUT

sudo ip netns exec wp3-ns ip6tables \
  -S FORWARD
```

## Disable the DNS outage

```bash
sudo ./wp3-disable-dns-outage.sh
```

The script:

- Removes every `INPUT` jump to `WP3_DNS_OUTAGE`
- Removes every `FORWARD` jump to `WP3_DNS_OUTAGE`
- Flushes the dedicated chain
- Deletes the dedicated chain
- Leaves normal WP3 firewall and authorization policy unchanged

The command is idempotent. Running it when the outage is not active reports
that there is nothing to remove.

## Verify restoration

The dedicated chain should no longer exist:

```bash
sudo ip netns exec wp3-ns iptables \
  -S WP3_DNS_OUTAGE
```

An error indicating that the chain does not exist is expected.

Confirm no hooks remain:

```bash
sudo ip netns exec wp3-ns iptables \
  -S INPUT |
grep WP3_DNS_OUTAGE

sudo ip netns exec wp3-ns iptables \
  -S FORWARD |
grep WP3_DNS_OUTAGE
```

No output means the hooks were removed.

Verify that hostname resolution and the MTD app recover without rebooting or
reinstalling the app.

## Interaction with WP3 shutdown

[`wp3-stop.sh`](wp3-stop.sh) preserves the namespace and firewall state. It
does not remove `WP3_DNS_OUTAGE`.

Use:

```bash
sudo ./wp3-disable-dns-outage.sh
bash ./wp3-stop.sh
```

If WP3 has already stopped but `wp3-ns` still exists, the disable script can
still remove the outage.

## Suggested result record

Record each platform separately:

```text
Platform:
OS version:
MTD build:
Client IP:
Test date:

Scenario:
  [ ] Google unavailable
  [ ] Cloudflare unavailable
  [ ] Google and Cloudflare unavailable
  [ ] Total conventional DNS unavailable
  [ ] VPN startup without DNS
  [ ] Active VPN loses DNS

DNS rule counters increased:
DNS actually failed:
IP connectivity remained available:
VPN remained alive:
MTD app remained alive:
Crash report generated:
Recovery after DNS restoration:

Observed error:
Time to failure:
Time to recovery:
Notes:
```

## Troubleshooting

### Counters remain zero

Check:

1. The client still uses the IP passed to the enable script.
2. Cellular and other network interfaces are disabled.
3. The tested operation performs a new lookup.
4. The name is not already cached.
5. The application is not using DoH.
6. DNS is not carried inside the encrypted VPN.

### DNS still works

Possible explanations:

- Cached answer
- DoH
- Encrypted DNS inside the VPN
- IPv6 resolver path
- Cellular fallback
- Another active Wi-Fi network

### The entire VPN fails

Determine whether the VPN gateway requires a fresh DNS lookup. A startup
failure can be valid for the “start without DNS” scenario, but it does not
prove active-tunnel DNS handling.

For the active-tunnel scenario, keep the tunnel established and inject the
failure at the tunnel DNS server or VPN gateway.

### The app crashes

Preserve:

- Android logcat or iOS device logs
- Crash or resource report
- VPN extension logs
- WP3 firewall counters
- Packet capture
- Exact timestamps
- Whether the crash occurred during startup, timeout, or recovery

Remove the outage, verify recovery, and reproduce with the same sequence
before changing unrelated network configuration.
