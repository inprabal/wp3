# Captive portal and mitmproxy integration approach

## Purpose

This document defines the intended WP3 captive portal and mitmproxy design,
operator interface, traffic flow, implementation phases, safety properties and
restart point.

The captive portal remains a standalone feature. Mitmproxy is an optional mode
that can be enabled without replacing the portal or making normal portal
operation depend on the proxy.

## Goals

- Preserve the existing captive portal behavior.
- Keep portal-only startup as the default.
- Allow one startup argument to enable mitmproxy mode.
- Proxy only authorized client traffic.
- Keep unauthorized clients on the captive portal.
- Preserve DNS outage, airgap and network firewall enforcement.
- Make proxy enable and disable operations deterministic and reversible.
- Keep all mitmproxy-specific scripts, rules, documentation and runtime state
  under `mitmproxy/`.

## Non-goals for the initial integration

- HTTPS interception.
- Certificate installation on clients.
- Certificate-pinning bypass.
- QUIC interception.
- Automatic request modification.
- Mitmproxy domain-block or timeout addons.
- Replacement of iptables isolation with proxy rules.

These features are deferred until transparent HTTP routing is proven.

## Operator interface

### Captive portal only

```bash
bash ./wp3-start.sh
```

This starts WP3, hostapd, DHCP/DNS, the captive and authorization firewalls,
and the Flask portal. It does not start mitmproxy or install a proxy redirect.

### Captive portal with mitmproxy

```bash
bash ./wp3-start.sh mitmproxy
```

This completes normal portal startup, starts and verifies mitmproxy, and then
enables authorized-client proxy routing.

### Stop

```bash
bash ./wp3-stop.sh
```

The stop script accepts no mode argument. It disables proxy routing and stops
mitmproxy when present, then stops the portal, WP3, hostapd and dnsmasq.

### Argument validation

`wp3-start.sh` accepts only:

```text
wp3-start.sh
wp3-start.sh mitmproxy
```

Any other argument must fail with:

```text
Usage: wp3-start.sh [mitmproxy]
```

## Component ownership

| Component | Responsibility |
|---|---|
| `wp3-start.sh` | Select portal-only or portal-plus-mitmproxy mode |
| `wp3-stop.sh` | Safely disable and stop all active runtime components |
| `wp3-captive-firewall.sh` | Redirect unauthorized HTTP traffic to the portal |
| `wp3-authorize.sh` | Add client forwarding authorization and captive bypass |
| `mitmproxy/wp3-mitmproxy-control.sh` | Start, verify, report and stop mitmdump inside `wp3-ns` |
| `mitmproxy/wp3-mitmproxy-firewall.sh` | Create, enable, disable and verify per-client `WP3_MITM` routing |
| `mitmproxy/wp3-mitmproxy-mode.sh` | Serialize managed proxy-mode startup, synchronization and shutdown |
| `mitmproxy/addons/wp3_diagnostic.py` | Write privacy-limited structured HTTP diagnostics |
| iptables controls | Enforce authorization, DNS outage, airgap and network isolation |
| mitmproxy addons | Apply HTTP/HTTPS request behavior after network isolation allows traffic |

The standalone proxy controller remains available for diagnostics, but normal
operators should use `wp3-start.sh` and `wp3-stop.sh`.

## Operating modes

| Portal | Mitmproxy process | Proxy routing | Result |
|---|---|---|---|
| Running | Stopped | Disabled | Normal captive portal and direct authorized Internet |
| Running | Running | Disabled | Normal portal with an idle proxy; current Step 1 state |
| Running | Running | Enabled | Authorized traffic passes through mitmproxy |
| Stopped | Running | Any | Not a supported normal operating mode |
| Stopped | Stopped | Disabled | WP3 application services are stopped |

## Portal-only traffic flow

### Unauthorized HTTP

```text
client TCP/80
    -> nat PREROUTING
    -> WP3_CAPTIVE
    -> REDIRECT 8080
    -> Flask portal
```

### Authorized traffic

```text
client
    -> WP3_CAPTIVE RETURN for TCP/80
    -> WP3_AUTH ACCEPT
    -> Internet directly
```

Mitmproxy is not required in this mode.

## Portal-plus-mitmproxy traffic flow

The initial integration covers HTTP only.

### Unauthorized HTTP

```text
client TCP/80
    -> WP3_CAPTIVE
    -> REDIRECT 8080
    -> Flask portal
```

### Authorized HTTP

```text
client TCP/80
    -> WP3_CAPTIVE
    -> authorized-client RETURN
    -> WP3_MITM
    -> REDIRECT 8081
    -> mitmproxy
    -> Internet
```

Placing `WP3_MITM` after `WP3_CAPTIVE` ensures that unauthorized HTTP reaches
the portal first. An unauthorized connection is consumed by the portal
redirect and does not continue to the proxy chain.

## NAT chain design

Expected `PREROUTING` order:

```text
1. wlan2 TCP/80 -> WP3_CAPTIVE
2. wlan2 TCP/80 -> WP3_MITM
```

### Proxy routing disabled

```text
WP3_MITM
    -> RETURN
```

### HTTP proxy routing enabled

```text
WP3_MITM
    -> REDIRECT 8081
```

The chain must not contain a redirect unless mitmproxy has passed PID and
listener readiness checks.

HTTPS will require a separate authorization-aware design because unauthorized
TCP/443 does not pass through the HTTP captive chain. It must not be added by
copying the HTTP rule.

## Listener design

### Step 1

Mitmproxy listens on:

```text
127.0.0.1:8081 inside wp3-ns
```

This proves coexistence while preventing AP clients from connecting directly.

### Redirect-enabled phase

Before enabling NAT routing, the listener must bind an address that receives
redirected connections. The final bind address and corresponding INPUT
restriction must be validated together. Direct client connections to port
`8081` must not bypass the intended routing path.

Port `8080` remains reserved for the Flask portal.

## Startup sequence

### Portal-only mode

1. Validate the namespace and `wlan2`.
2. Start WiFi-Pumpkin3 and hostapd.
3. Start DHCP/DNS.
4. Install captive and authorization firewall rules.
5. Start the Flask portal.
6. Verify the portal and report portal-only mode.

Mitmproxy may be absent from the system.

### Mitmproxy mode

1. Complete normal captive portal startup.
2. Verify mitmdump and the proxy controller.
3. Prepare mode-level INPUT protection with no client accepts.
4. Start mitmproxy inside `wp3-ns`.
5. Verify the recorded PID, process identity and listener.
6. Mark managed proxy mode active.
7. Synchronize per-client rules for existing authorized clients.
8. Add later clients when portal authorization reveals their IP address.
9. Verify that `WP3_CAPTIVE` precedes `WP3_MITM`.
10. Verify that unauthorized HTTP still reaches the portal.
11. Verify that authorized HTTP appears in the mitmproxy flow capture.
12. Report portal-plus-mitmproxy mode.

## Stop sequence

The order is mandatory:

1. Remove the managed-mode marker while holding the lifecycle lock.
2. Disable every per-client `WP3_MITM` redirect and INPUT accept.
3. Verify that port `8081` is no longer a NAT target.
4. Stop mitmproxy using its recorded and validated PID.
5. Remove mode-level INPUT protection.
6. Stop the Flask portal.
7. Stop WP3 and hostapd.
8. Stop dnsmasq.

Routing must be disabled before stopping mitmproxy so clients are not sent to
a dead listener.

## Failure behavior

If `wp3-start.sh mitmproxy` cannot start or verify mitmproxy:

1. No proxy redirect may remain.
2. Any partially started proxy process must be stopped.
3. The command must return a nonzero result.
4. The captive portal may remain operational in portal-only mode.
5. The operator must receive an explicit error stating that proxy mode failed
   and the portal remains in portal-only mode.

There must be no silent fallback reported as a successful mitmproxy startup.

If mitmproxy exits after routing has been enabled, redirected traffic currently
fails closed. Automatic runtime failover is deferred until its security impact
is explicitly designed and tested.

## Network-control interaction

### DNS outage

DNS outage remains an iptables function. Its existing `INPUT` and `FORWARD`
hooks are independent of HTTP proxy request processing.

### Airgap

The existing `WP3_AIRGAP` chain remains responsible for forwarded traffic.
Transparent HTTP first enters a companion `WP3_AIRGAP_PROXY` chain through
`WP3_MITM_POLICY`. The companion matches the client and conntrack original
destination before `WP3_MITM_INPUT` accepts the redirected connection.
Disallowed HTTP therefore never reaches mitmproxy.

### IP-based domain blocking

The existing `WP3_DOMAIN_BLOCK` chain remains responsible for forwarded
traffic. `WP3_DOMAIN_BLOCK_PROXY` applies the same resolved-address policy to
redirected HTTP by matching conntrack original destination before proxy
acceptance. HTTP hostname rules may later be implemented as mitmproxy addons,
but they do not replace this network isolation.

Airgap and domain-block modes are mutually exclusive. Their proxy companion
chains can remain while proxy mode is stopped; managed startup discovers the
active companion and synchronizes the policy dispatcher.

### IPv6 and QUIC

IPv6 and UDP/443 must be tested explicitly. They must not become bypass paths
around HTTP/HTTPS policy.

## Implementation phases

### Step 0: Baseline reconciliation — complete

- Repository and Pi working files reconciled.
- Core patch checked against active files and backups.
- Portal authorizer made reproducibly installable.
- DNS outage disabled.
- Existing authorizations cleared.
- Portal login and revocation lifecycle verified.
- Neutral baseline captured.

### Step 1: Isolated proxy startup — complete

- Added `mitmproxy/wp3-mitmproxy-control.sh`.
- Started mitmproxy inside `wp3-ns`.
- Bound `127.0.0.1:8081`.
- Kept all proxy runtime files under ignored `mitmproxy/.state/`.
- Verified no NAT redirect targets `8081`.
- Verified the portal remains responsive.
- Verified a clean stop/restart cycle.

### Step 2: Empty proxy chain — complete

- Add a WP3-specific mitmproxy firewall helper under `mitmproxy/`.
- Create `WP3_MITM`.
- Add its TCP/80 `PREROUTING` hook after `WP3_CAPTIVE`.
- Keep the chain as `RETURN` only.
- Verify captive behavior is unchanged.
- Verify rollback removes only WP3 mitmproxy-owned rules.

### Step 3: One-client HTTP routing — complete

- Change the proxy listener to the validated redirect-capable bind address.
- Manually enable HTTP redirect routing.
- Test one authorized client.
- Confirm unauthorized HTTP remains captive.
- Confirm authorized HTTP appears in mitmproxy.
- Confirm disabling proxy routing restores direct Internet access.

### Step 4: Lifecycle integration — complete

- Add `[mitmproxy]` argument handling to `wp3-start.sh`.
- Start and verify the proxy before enabling routing.
- Update `wp3-stop.sh` to disable routing before stopping the proxy.
- Add proxy mode checks to `wp3-verify.sh`.
- Validate portal-only and proxy-enabled start/stop cycles.

### Step 5: DNS outage regression — complete with documented limitation

- Re-run total and provider-specific DNS outage tests.
- Confirm timeouts and recovery with proxy mode enabled.

### Step 6: Airgap and domain policy adaptation — complete

- Add original-destination proxy policy dispatch before client accepts.
- Extend airgap and domain scripts with symmetric proxy companion chains.
- Prove mitmproxy cannot become an isolation escape path.

### Step 7: HTTP addons — diagnostic logging complete

- Add privacy-limited structured HTTP diagnostics under `mitmproxy/addons/`.
- Keep headers, cookies, bodies and query strings out of the diagnostic log.
- Validate lifecycle and successful response records.
- Validate the failed-flow hook in isolation; retain live failed-flow coverage
  as a documented limitation.
- Defer behavior-changing blocking, timeout and throttling addons.

### Step 8: HTTPS

- Add CA installation guidance.
- Add authorization-aware TCP/443 routing.
- Define QUIC behavior.
- Test certificate pinning and failure behavior.

## Verification gates

Every phase must demonstrate:

- portal-only mode still works;
- unauthorized clients remain captive;
- no unintended firewall rules remain after rollback;
- proxy enablement occurs only after listener readiness;
- proxy disablement occurs before process shutdown;
- existing network isolation is not bypassed;
- changes are documented and committed before the next phase.

## Pause state

At the end of Step 2:

- the captive portal remains running;
- no client is authorized;
- DNS outage is disabled;
- no NAT rule redirects traffic to port `8081`;
- `WP3_MITM` follows `WP3_CAPTIVE` in `PREROUTING`;
- `WP3_MITM` contains only `RETURN`;
- the proxy controller, firewall helper and documentation are deployed;
- mitmproxy is stopped and no traffic depends on it.

## Next-session restart point

1. Confirm the repository worktree and commit Step 2 if needed.
2. Confirm the portal-only baseline on the Pi.
3. Start mitmproxy with the standalone controller.
4. Re-run the listener and empty-chain checks.
5. Design and approve the redirect-capable listener and direct-access
   protection before implementing Step 3.
