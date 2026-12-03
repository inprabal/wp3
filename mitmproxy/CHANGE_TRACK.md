# Mitmproxy integration change track

This document records planned and completed WP3 mitmproxy integration changes.
Update it before and after every Raspberry Pi mutation.

## Change-control rules

1. Explain the exact Raspberry Pi changes to the operator before applying them.
2. Record the planned commands, affected resources and rollback procedure here.
3. Do not apply a Raspberry Pi change until the operator approves it.
4. Record verification evidence after execution.
5. Mark a step complete only after its rollback and behavior gates pass.

## Current state

| Item | State |
|---|---|
| Captive portal | Running independently |
| Mitmproxy process | Stopped |
| Mitmproxy redirect | Absent |
| Authorized clients | None at the Step 1 pause |
| DNS outage | Disabled at the Step 1 pause |
| Completed integration phase | Step 2 |
| Next integration phase | Step 3 |

## Step 0: Baseline reconciliation

**Status:** Complete

Completed work:

- Reconciled the repository and Raspberry Pi project files.
- Verified the WiFi-Pumpkin core patch against active files and preserved
  backups.
- Added reproducible installation of `/usr/local/sbin/wp3-authorize` and its
  sudoers rule.
- Disabled the active DNS-outage test.
- Cleared existing client authorizations.
- Verified portal login, authorization and revocation.
- Captured a neutral baseline.

Raspberry Pi resources affected:

- `/usr/local/sbin/wp3-authorize`
- `/etc/sudoers.d/wp3-authorize`
- `WP3_AUTH`
- `WP3_CAPTIVE`
- `WP3_DNS_OUTAGE`

Final verification:

- Installed authorizer matched the repository source.
- Sudoers validation passed.
- No client authorization or captive bypass remained.
- DNS outage was absent.
- Captive HTTP redirection remained active.

## Step 1: Isolated mitmproxy startup

**Status:** Complete

Completed work:

- Added `mitmproxy/wp3-mitmproxy-control.sh`.
- Deployed the `mitmproxy/` directory to the Raspberry Pi.
- Started mitmproxy in transparent mode inside `wp3-ns`.
- Bound the listener to `127.0.0.1:8081`.
- Kept configuration, CA material, PID, logs and captures under
  `mitmproxy/.state/`.
- Verified no iptables rule redirected traffic to port `8081`.
- Verified the captive portal remained responsive.
- Verified a complete proxy stop/restart cycle.
- Stopped mitmproxy at the end of the phase.

Raspberry Pi resources affected:

- `/home/kali/wifipumpkin3/mitmproxy/`
- A temporary mitmdump process inside `wp3-ns`
- A temporary `127.0.0.1:8081` listener

Firewall impact:

- None.

Rollback performed:

- Stopped mitmproxy through its recorded PID.
- Confirmed the port `8081` listener was absent.
- Confirmed no NAT redirect targeted port `8081`.
- Confirmed the portal remained responsive.

Repository checkpoint:

```text
8735e7557ca902adbf6a65c229798b9adcba42b9
```

## Step 2: Empty `WP3_MITM` chain

**Status:** Complete

### Purpose

Introduce a dedicated, reversible NAT chain for future authorized HTTP proxy
routing without redirecting any traffic to mitmproxy.

### Planned repository changes

- Added `mitmproxy/wp3-mitmproxy-firewall.sh`.
- Added `apply`, `remove` and `status` operations.
- Kept dry-run behavior as the default for mutating operations.
- Updated `mitmproxy/README.md`.

Local validation:

- Shell syntax passed.
- Git whitespace validation passed.
- `shellcheck` was unavailable and was not installed.
- No Raspberry Pi command was executed during local implementation.

### Planned Raspberry Pi changes

The apply operation will:

1. Verify that `wp3-ns`, `wlan2`, `WP3_CAPTIVE` and its TCP/80
   `PREROUTING` hook exist.
2. Create the NAT chain `WP3_MITM`.
3. Initialize `WP3_MITM` with only:

   ```text
   -A WP3_MITM -j RETURN
   ```

4. Add this hook immediately after the existing `WP3_CAPTIVE` hook:

   ```text
   -A PREROUTING -i wlan2 -p tcp --dport 80 -j WP3_MITM
   ```

### Explicitly excluded from Step 2

- No redirect to port `8081`.
- No change to `WP3_CAPTIVE`.
- No change to `WP3_AUTH`.
- No mitmproxy process start.
- No HTTPS rule.
- No DNS, airgap or domain-block change.
- No change to `wp3-start.sh` or `wp3-stop.sh`.

### Planned verification

- `WP3_CAPTIVE` remains before `WP3_MITM` in `PREROUTING`.
- `WP3_MITM` contains only `RETURN`.
- No NAT rule redirects, DNATs or TPROXYs traffic to port `8081`.
- Unauthorized HTTP still reaches portal port `8080`.
- No authorized-client or captive-bypass rules are introduced.
- Existing DHCP, DNS and portal listeners remain healthy.

### Planned rollback

The remove operation will:

1. Remove every `PREROUTING` jump to `WP3_MITM`.
2. Flush `WP3_MITM`.
3. Delete `WP3_MITM`.
4. Leave `WP3_CAPTIVE`, `WP3_AUTH` and all unrelated rules unchanged.

Rollback verification:

- `WP3_MITM` does not exist.
- No `PREROUTING` reference to `WP3_MITM` exists.
- Captive portal HTTP redirection remains active.

### Execution record

Execution date:

```text
2026-12-03
```

Approved sequence:

1. Copied the helper and tracking documentation to the Raspberry Pi.
2. Ran the apply operation in dry-run mode.
3. Applied the empty chain.
4. Verified the applied state.
5. Removed the chain to test rollback.
6. Verified complete removal and portal health.
7. Reapplied the empty chain as the final Step 2 state.

Applied rules:

```text
-A PREROUTING -i wlan2 -p tcp -m tcp --dport 80 -j WP3_CAPTIVE
-A PREROUTING -i wlan2 -p tcp -m tcp --dport 80 -j WP3_MITM
-A WP3_MITM -j RETURN
```

Verification evidence:

- `WP3_CAPTIVE` was `PREROUTING` line 1.
- `WP3_MITM` was `PREROUTING` line 2.
- `WP3_MITM` contained only `RETURN`.
- No NAT rule targeted port `8081`.
- No mitmproxy listener was running.
- No authorized-client or captive-bypass rules existed.
- The portal returned HTTP `403` to the expected namespace-local gateway
  request before and after rollback.

Rollback evidence:

- The `WP3_MITM` hook was removed.
- The `WP3_MITM` chain was deleted.
- The `WP3_CAPTIVE` hook remained intact.
- The captive portal remained responsive.

Final Raspberry Pi state:

- `WP3_MITM` is installed with only `RETURN`.
- Its hook is immediately after `WP3_CAPTIVE`.
- Mitmproxy is stopped.
- No traffic is redirected to port `8081`.
- The captive portal remains in portal-only behavior.

## Step 3: One-client transparent HTTP routing

**Status:** Raspberry Pi execution and rollback complete

### Purpose

Route plain HTTP from one explicitly selected authorized client through
mitmproxy while preserving the captive portal for unauthorized clients and
blocking direct access to the proxy listener.

### Required operator input

- One test-client IPv4 address in `172.16.0.100-172.16.0.150`.
- Confirmation that the client has completed portal authorization.

The enable operation must verify matching client rules exist in both
`WP3_AUTH` and `WP3_CAPTIVE` before adding proxy routing.

### Planned repository changes

- Extended `mitmproxy/wp3-mitmproxy-firewall.sh` with dry-run-first operations:
  - `prepare-http <client-ip>`
  - `enable-http <client-ip>`
  - `disable-http <client-ip>`
  - `unprepare-http <client-ip>`
- Added ownership and safety validation for `WP3_MITM_INPUT`.
- Added authorization and captive-bypass prerequisites.
- Added listener readiness validation for `0.0.0.0:8081`.
- Updated `mitmproxy/README.md`.

Local validation:

- Shell syntax passed.
- Git whitespace validation passed.
- Invalid and incomplete command forms were rejected.
- The Step 2 `apply`, `remove` and `status` interfaces were preserved.
- No Raspberry Pi command was executed during local implementation.

### Planned listener

Mitmproxy will be started inside `wp3-ns` with:

```text
mode: transparent
host: 0.0.0.0
port: 8081
```

The listener will not start until the INPUT protection chain is installed.

### Planned INPUT protection

The helper will insert `WP3_MITM_INPUT` before existing broad `wlan2` INPUT
acceptance.

For the selected client, the chain will:

1. Accept local port `8081` only when conntrack records original destination
   port `80`.
2. Reject other direct `wlan2` connections to local port `8081`.
3. Return unrelated traffic to the existing INPUT policy.

Conceptual rules:

```text
-A INPUT -j WP3_MITM_INPUT
-A WP3_MITM_INPUT -i wlan2 -s <client>/32 -p tcp --dport 8081 \
  -m conntrack --ctorigdstport 80 -j ACCEPT
-A WP3_MITM_INPUT -i wlan2 -p tcp --dport 8081 \
  -j REJECT --reject-with tcp-reset
-A WP3_MITM_INPUT -j RETURN
```

### Planned HTTP redirect

After the protected listener passes readiness checks:

```text
-I WP3_MITM 1 -s <client>/32 -p tcp --dport 80 \
  -j REDIRECT --to-ports 8081
```

`WP3_MITM` will retain its final `RETURN`.

### Planned Raspberry Pi execution order

1. Confirm Step 2 state and neutral optional policies.
2. Connect and authorize one test client through the portal.
3. Record the selected client IP.
4. Deploy the locally validated Step 3 helper and documentation.
5. Run `prepare-http <client-ip>` in dry-run mode.
6. Apply `prepare-http <client-ip>`.
7. Verify the INPUT guard and direct-port rejection.
8. Start mitmproxy on `0.0.0.0:8081`.
9. Verify the PID, process identity and listener.
10. Run `enable-http <client-ip>` in dry-run mode.
11. Apply `enable-http <client-ip>`.
12. Verify the selected client redirect and flow capture.
13. Verify a separate unauthorized client still reaches the portal.

### Explicitly excluded from Step 3

- No HTTPS or TCP/443 redirect.
- No UDP/443 or QUIC change.
- No global redirect for all clients.
- No mitmproxy addons.
- No airgap or domain-block adaptation.
- No `wp3-start.sh` or `wp3-stop.sh` integration.

### Planned behavior tests

- The selected authorized client can load a plain HTTP URL through mitmproxy.
- The mitmproxy log or flow capture records the request.
- Direct access to `172.16.0.1:8081` from `wlan2` is rejected.
- An unauthorized client remains captive.
- Portal port `8080` remains responsive.
- No HTTPS traffic is redirected.
- Disabling the selected client redirect restores direct HTTP access.

### Planned rollback order

The order is mandatory:

1. Run `disable-http <client-ip>` to remove the NAT redirect.
2. Verify no client rule redirects to port `8081`.
3. Stop mitmproxy using its recorded PID.
4. Run `unprepare-http <client-ip>` to remove the client accept rule and,
   when unused, the INPUT guard hook and chain.
5. Revoke the test client.
6. Confirm `WP3_MITM` has returned to its Step 2 `RETURN`-only state.
7. Confirm the captive portal remains responsive.

### Failure handling

- Listener startup failure: remove the INPUT preparation and leave Step 2
  unchanged.
- Redirect verification failure: remove the client redirect before stopping
  mitmproxy.
- Proxy failure after redirect: remove the redirect first, then stop and
  clean up the proxy.
- Unexpected pre-existing rules: stop without flushing or replacing rules not
  owned by the helper.

### Execution record

Selected client:

```text
172.16.0.124
```

Deployment and dry-run:

- Copied the Step 3 helper and documentation to the Raspberry Pi.
- Remote shell syntax validation passed.
- `prepare-http 172.16.0.124` dry-run passed without changing firewall rules.

First preparation attempt:

- `prepare-http 172.16.0.124 --apply` installed the proposed rules, but its
  post-apply hook-count check did not recognize the argument-free
  `-A INPUT -j WP3_MITM_INPUT` hook.
- The helper reported the verification failure and automatically rolled back.
- Read-only verification confirmed `WP3_MITM_INPUT` and its INPUT hook were
  absent after rollback.
- The Step 2 `WP3_MITM` chain remained installed with only `RETURN`.
- No proxy listener or NAT redirect was introduced.

Local correction:

- Updated the INPUT-reference matcher to recognize both argument-free and
  parameterized jumps to `WP3_MITM_INPUT`.
- Local syntax, exact matcher and Git whitespace validation passed.
- Redeployed the corrected helper and repeated the remote dry-run successfully.

Successful preparation:

- Applied `prepare-http 172.16.0.124 --apply`.
- Confirmed `WP3_MITM_INPUT` is the first INPUT rule.
- Confirmed the selected-client accept requires local TCP port `8081` and
  conntrack original destination port `80`.
- Confirmed direct `wlan2` access to TCP port `8081` is rejected with a TCP
  reset.
- Confirmed `WP3_MITM` remained `RETURN`-only with no redirect or listener
  during preparation.

Proxy startup:

- Started mitmproxy in `wp3-ns` with transparent mode on `0.0.0.0:8081`.
- Confirmed the control helper reported PID `3588458`.
- Confirmed `ss` reported that PID listening on `0.0.0.0:8081`.
- Confirmed the process command uses the isolated `.state/conf` directory and
  the expected flow-capture file.

HTTP routing:

- `enable-http 172.16.0.124` dry-run passed without changing firewall rules.
- Applied `enable-http 172.16.0.124 --apply`.
- Confirmed `WP3_CAPTIVE` remains PREROUTING line 1 and `WP3_MITM` line 2.
- Confirmed the selected-client TCP/80 REDIRECT to port `8081` is before the
  final `WP3_MITM RETURN`.
- Confirmed `WP3_MITM` contains no TCP/443 or UDP/443 routing.
- Confirmed mitmproxy remained healthy after enabling the redirect.
- Confirmed the portal returned the expected namespace-local HTTP `403`.

Current pause state:

- HTTP from authorized client `172.16.0.124` is routed through mitmproxy.
- The INPUT guard and direct-listener rejection are active.
- Direct access to `http://172.16.0.1:8081` failed as expected.
- Normal HTTPS access passed.
- Captive behavior for a separate unauthorized client passed.
- `http://neverssl.com/` did not open, but diagnosis showed its resolved server
  `34.223.124.45:80` also timed out when contacted directly from `wp3-ns`.
- Mitmproxy captured multiple HTTP requests from `172.16.0.124` and received
  HTTP `200` responses, confirming the redirect and upstream proxy path work.
- Namespace probes to `http://example.com/` and
  `http://httpforever.com/` both returned HTTP `200`.
- Subsequent selected-client tests loaded both `http://neverssl.com/` and
  `http://example.com/`, confirming end-to-end proxy routing, but both appeared
  slow in the browser.
- Detailed flow timestamps showed NeverSSL spent approximately 19.7 seconds
  establishing its upstream TCP connection. After connection, its HTTP
  request-to-first-byte time was approximately 0.41 seconds.
- The Example client connection had existed for approximately 18 seconds
  before the browser sent its HTTP request. Once sent, mitmproxy connected
  upstream in approximately 4 ms and completed the request in approximately
  27 ms. The 18-second interval was not proxy request-processing time.
- Three direct namespace probes showed NeverSSL was itself intermittent:
  successful totals of approximately 2.5 and 5.0 seconds plus one 25-second
  connect timeout.
- Direct namespace probes were consistently fast for Example (approximately
  15 ms total) and HTTP Forever (approximately 0.42-0.47 seconds total).
- Functional Step 3 routing passed. NeverSSL's intermittent upstream
  connectivity explains its delay; the perceived pre-request browser delay for
  Example remains a client-side observation to recheck during later testing.

Rollback execution:

1. Applied `disable-http 172.16.0.124 --apply`.
2. Confirmed `WP3_MITM` immediately returned to its Step 2 `RETURN`-only
   state.
3. Stopped mitmproxy using the control helper and confirmed port `8081` had no
   listener.
4. Applied `unprepare-http 172.16.0.124 --apply`.
5. Confirmed `WP3_MITM_INPUT` and its INPUT hook were absent.
6. Ran `wp3-revoke.sh 172.16.0.124`.
7. Confirmed the client had no `WP3_AUTH` authorization or `WP3_CAPTIVE`
   bypass.

Final Raspberry Pi state:

- `WP3_CAPTIVE` remains PREROUTING line 1.
- `WP3_MITM` remains PREROUTING line 2 and contains only `RETURN`.
- No NAT rule routes traffic to port `8081`.
- Mitmproxy is stopped and port `8081` has no listener.
- `WP3_MITM_INPUT` and its INPUT hook are absent.
- Client `172.16.0.124` is revoked and must use the captive portal again.
- The portal returned the expected namespace-local HTTP `403`.
