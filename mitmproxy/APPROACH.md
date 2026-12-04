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

Current managed mode automatically covers HTTP and HTTPS for every authorized
client. The phased HTTP-only and one-client HTTPS designs later in this
document are retained as implementation history.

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

### Authorized HTTPS

```text
client TCP/443
    -> WP3_MITM
    -> REDIRECT 8081
    -> WP3_MITM_INPUT original-port-443 policy
    -> authorized-client ACCEPT
    -> mitmproxy
    -> Internet
```

Selected-client UDP/443 is rejected in `WP3_MITM_QUIC` before `WP3_AUTH` so
QUIC falls back to intercepted TCP. Unauthorized TCP/443 is not redirected.

Placing `WP3_MITM` after `WP3_CAPTIVE` ensures that unauthorized HTTP reaches
the portal first. An unauthorized connection is consumed by the portal
redirect and does not continue to the proxy chain.

## NAT chain design

Expected `PREROUTING` order:

```text
1. wlan2 TCP/80 -> WP3_CAPTIVE
2. wlan2 TCP/80 -> WP3_MITM
3. wlan2 TCP/443 -> WP3_MITM, only while at least one client is enabled
```

### Proxy routing disabled

```text
WP3_MITM
    -> RETURN
```

### HTTP and HTTPS proxy routing enabled

```text
WP3_MITM
    -> selected-client TCP/80 REDIRECT 8081
    -> selected-client TCP/443 REDIRECT 8081
    -> RETURN
```

The chain must not contain a redirect unless mitmproxy has passed PID and
listener readiness checks.

HTTPS uses a separate shared TCP/443 PREROUTING hook because unauthorized
TCP/443 does not pass through the HTTP captive chain. Only authorized client
addresses receive TCP/443 redirect rules.

## Listener design

### Step 1

Mitmproxy listens on:

```text
127.0.0.1:8081 inside wp3-ns
```

This proves coexistence while preventing AP clients from connecting directly.

### Redirect-enabled phase

Managed mitmproxy listens on `0.0.0.0:8081` inside `wp3-ns`.
`WP3_MITM_INPUT` accepts only redirected connections whose conntrack original
port is 80 or 443 for an enabled client. Direct AP-client connections to
`8081` are rejected.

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
7. Synchronize HTTP, HTTPS and QUIC rules for existing authorized clients.
8. Atomically add both protocols when portal authorization reveals a later
   client IP address.
9. Verify that `WP3_CAPTIVE` precedes `WP3_MITM`.
10. Verify that unauthorized HTTP still reaches the portal.
11. Verify that authorized HTTP and HTTPS appear in the mitmproxy flow
    capture.
12. Report portal-plus-mitmproxy mode.

## Stop sequence

The order is mandatory:

1. Remove the managed-mode marker while holding the lifecycle lock.
2. Disable every per-client HTTPS/QUIC rule, then every HTTP redirect and
   INPUT accept.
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
hooks are independent of HTTP proxy request processing. In managed mode,
`WP3_MITM_INPUT` remains INPUT rule 1 and `WP3_DNS_OUTAGE` is inserted as rule
2; DNS traffic returns from the proxy chain and is then evaluated by the
outage chain.

### Airgap

The existing `WP3_AIRGAP` chain remains responsible for forwarded traffic.
Transparent HTTP and HTTPS first enter a companion
`WP3_AIRGAP_PROXY` chain through `WP3_MITM_POLICY`. The companion matches the
client and conntrack original destination before `WP3_MITM_INPUT` accepts the
redirected connection. Disallowed HTTP or HTTPS therefore never reaches
mitmproxy.

### IP-based domain blocking

The existing `WP3_DOMAIN_BLOCK` chain remains responsible for forwarded
traffic. `WP3_DOMAIN_BLOCK_PROXY` applies the same resolved-address policy to
redirected HTTP and HTTPS by matching conntrack original
destination before proxy acceptance. HTTP hostname rules may later be
implemented as mitmproxy addons, but they do not replace this network
isolation.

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

### Step 8: HTTPS — complete with retained iPhone CA trust exception

- Keep normal managed startup and portal authorization HTTP-only.
- Add an explicit, ephemeral one-authorized-client HTTPS pilot action.
- Redirect only that client's TCP/443 traffic after authorization, listener
  readiness and original-destination policy checks pass.
- Reject that client's UDP/443 traffic in an owned FORWARD chain so QUIC
  cannot bypass transparent TCP interception.
- Extend airgap and domain-block proxy companions to original TCP/443 before
  any HTTPS redirect is enabled.
- Transfer only the public mitmproxy CA certificate to the dedicated test
  iPhone, enable full trust manually, and remove the profile and trust after
  the pilot. The CA private key remains in the protected proxy confdir.
- Require revoke, startup rollback and managed shutdown to remove all HTTPS
  redirect, INPUT-accept and QUIC-reject state before authorization or the
  proxy process is removed.
- Verify Safari HTTPS, diagnostic privacy, policy enforcement, QUIC fallback,
  IPv6 non-bypass, direct-HTTPS recovery and final stopped state.
- Defer certificate-pinned application testing and any pinning bypass.

### Step 9: automatic authorized-client HTTP and HTTPS — implemented locally

- Make `wp3-start.sh mitmproxy` synchronize both HTTP and HTTPS for every
  currently authorized client.
- Atomically enable TCP/80, TCP/443 and UDP/443 fallback enforcement after
  each future captive-portal authorization.
- Maintain exact equality among authorized-client, HTTP redirect/accept,
  HTTPS redirect/accept and QUIC-reject client sets.
- Share one TCP/443 PREROUTING hook and one pre-authorization QUIC chain across
  all intercepted clients, creating them for the first client and removing
  them after the final client.
- Remove HTTPS/QUIC state before HTTP state during revoke, startup rollback and
  managed shutdown.
- Keep unauthorized devices captive and outside HTTPS interception.
- Require manual public-CA installation and full trust on every test phone;
  never silently bypass interception for an unprovisioned device.
- Continue applying airgap or domain blocking to one selected client at a
  time, covering both redirected HTTP and HTTPS for that client.
- Retain protocol-specific firewall actions for diagnostics and targeted
  recovery.

### Step 10: exact-client/exact-host throttle profiles — implemented locally

- Add strict JSON rules with a single versioned schema.
- Match one WP3 client IPv4 address and one exact normalized host.
- Provide fixed `regular`, `slow`, `degraded`, and `offline` profiles.
- Add latency before upstream requests and body-size-derived upload/download
  completion delays without blocking unrelated flows.
- Terminate only matching flows for the `offline` profile.
- Refuse managed startup when the initial rules file is invalid.
- Reload valid atomic CLI updates on the next flow.
- Retain the last valid rules when an external live replacement is invalid.
- Keep all throttling inactive when the rules array is empty.
- Preserve firewall policy as the earlier isolation boundary.
- Defer bounded content capture, the operator dashboard, and response
  modification to separately approved phases.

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
