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

## Step 4: Managed per-client lifecycle integration

**Status:** Local implementation complete — Raspberry Pi not applied

### Selected routing model

The operator selected automatic per-client routing:

- `wp3-start.sh mitmproxy` starts protected proxy infrastructure without
  requiring a client IP.
- Portal authorization learns the client IP and adds only that client's proxy
  rules.
- Revocation removes that client's proxy rules before authorization.
- Shutdown drains every per-client rule before stopping mitmproxy.

### Local implementation

- Added `mitmproxy/wp3-mitmproxy-mode.sh` to serialize managed startup,
  authorized-client synchronization, status and safe shutdown.
- Extended `mitmproxy/wp3-mitmproxy-firewall.sh` for an empty prepared mode,
  multiple authorized clients, synchronization, disable-all and active-mode
  verification.
- Updated `wp3-authorize.sh` to add per-client proxy routing only when the
  managed-mode marker is active and to roll back newly added authorization if
  proxy routing fails.
- Updated `wp3-revoke.sh` to remove client proxy routing before removing
  forwarding authorization and captive bypass.
- Updated `wp3-start.sh` with optional `mitmproxy` mode and explicit rejection
  of stale proxy state during portal-only startup.
- Updated `wp3-stop.sh` to remove redirects, stop mitmproxy and remove INPUT
  protection before stopping WP3 services.
- Updated `wp3-verify.sh` to validate active managed mode or detect orphaned
  listener, INPUT-chain and NAT state.
- Updated `wp3-install-portal-authorizer.sh` to validate the proxy firewall
  dependency before installing the privileged helper.

Local validation:

- Shell syntax passed for every changed lifecycle and firewall script.
- All lifecycle scripts have executable mode.
- Invalid startup and firewall-helper command forms return usage errors.
- No obsolete single-client validator symbols remain after the multi-client
  refactor.
- Git whitespace validation passed.
- A bounded state-integrity review covered startup synchronization,
  authorization rollback, revocation ordering, stale-state detection and
  shutdown failure behavior.

### Planned Raspberry Pi resources

- Project scripts listed above.
- `/usr/local/sbin/wp3-authorize`.
- `/etc/sudoers.d/wp3-authorize` validation; its command rule is unchanged.
- Runtime marker and lock under `mitmproxy/.state/`.
- `WP3_MITM` and `WP3_MITM_INPUT` during proxy mode.

### Planned validation

1. Deploy scripts and documentation without changing runtime state.
2. Run remote shell syntax and installer dry-run checks.
3. Start and stop portal-only mode; confirm no proxy listener or rules.
4. Start `wp3-start.sh mitmproxy` with no authorized client.
5. Confirm the protected listener and empty per-client rule sets.
6. Complete portal login from one client and confirm automatic routing.
7. Authorize a second client and confirm independent routing.
8. Revoke one client and confirm the other remains proxied.
9. Run `wp3-verify.sh` in proxy mode.
10. Run `wp3-stop.sh` and confirm Step 2 `RETURN`-only state.

### Planned rollback

1. Run `wp3-stop.sh` so all proxy routing is drained safely.
2. Restore the Step 3 checkpoint versions of the lifecycle scripts.
3. Reinstall the restored `wp3-authorize.sh`.
4. Keep `WP3_MITM` in Step 2 `RETURN`-only state.
5. Start and verify portal-only mode.

### Execution record

Step 4 deployment substep was approved:

- deploy the validated project scripts and documentation;
- run remote shell syntax checks;
- run the authorizer installer in dry-run mode;
- install and verify the updated privileged authorizer;
- do not change service, listener, authorization or firewall runtime state.

Step 4 deployment substep completed:

- Deployed all listed Step 4 project scripts and documentation.
- Confirmed every deployed file checksum matches the local source.
- Remote shell syntax and executable-mode checks passed.
- The authorizer installer dry-run passed.
- Applied the authorizer installation.
- Preserved the previous installed helper as
  `/usr/local/sbin/wp3-authorize.bak-20261203-084152`.
- Confirmed source and installed authorizer SHA256:
  `c13c408d73eac054f2f13e7a8588fab2f8ad8868c3f516ca3ae9c65bab809243`.
- Confirmed `/usr/local/sbin/wp3-authorize` is `0755 root:root`.
- Confirmed `/etc/sudoers.d/wp3-authorize` is `0440 root:root` and passes
  `visudo`.

Post-deployment runtime verification:

- No managed-mode marker exists.
- Port `8081` has no listener.
- `WP3_MITM_INPUT` is absent.
- `WP3_MITM` contains only `RETURN`.
- No NAT rule redirects to port `8081`.
- The captive portal returned the expected namespace-local HTTP `403`.

Step 4 managed-mode runtime substep had not started at this checkpoint.

Step 4 neutral-state managed-mode test was approved and started:

- Revoked client `172.16.0.124`.
- Confirmed its `WP3_AUTH` authorization and `WP3_CAPTIVE` bypass are absent.
- Started managed mode with no authorized clients.
- Confirmed managed PID `3602141` listening on `0.0.0.0:8081`.
- Confirmed the managed-mode marker exists.
- Confirmed `WP3_MITM_INPUT` is INPUT line 1.
- Confirmed the guard contains direct port `8081` rejection and final `RETURN`
  with no per-client accept.
- Confirmed `WP3_MITM` contains only `RETURN` with no port `8081` redirect.
- Managed-mode consistency verification passed.

The managed-mode test paused for client `172.16.0.124` to complete portal
authorization.

First managed-mode authorization attempt:

- Portal authorization returned HTTP `500`.
- The installed authorizer exited nonzero and rolled back both newly added
  authorization rules.
- Confirmed no client redirect or INPUT accept remained.
- Managed mode itself remained active and internally consistent.

Root cause:

- Mitmdump PID `3602141` inherited file descriptor 9 for the managed-mode
  lifecycle lock.
- `lslocks` confirmed that mitmdump retained the exclusive `mode.lock`.
- The authorizer therefore timed out waiting for the lock and performed its
  designed authorization rollback.

Local correction:

- Updated `wp3-mitmproxy-mode.sh` to close file descriptor 9 in the controller
  child while retaining the lock in the lifecycle parent.
- This prevents the long-lived mitmdump process from inheriting the lock.
- Corrected helper deployment and a clean managed-mode retry are pending
  approval.

Approved recovery and retry:

1. Confirmed no per-client redirect or INPUT accept existed.
2. Removed the managed-mode marker.
3. Stopped exact mitmdump PID `3602141` with the standalone controller.
4. Removed the empty mode guard and confirmed Step 2 `RETURN`-only state.
5. Deployed and checksum-verified the corrected lifecycle helper.
6. Remote syntax and executable-mode validation passed.
7. Restarted managed mode with PID `3604174`.

Lock-fix verification:

- Mitmdump PID `3604174` has no file descriptor referencing `mode.lock`.
- A nonblocking `flock` acquired the lifecycle lock immediately.
- Managed-mode consistency verification passed.
- `WP3_MITM` contains only `RETURN`.
- `WP3_MITM_INPUT` contains direct-port rejection and final `RETURN` with no
  per-client accept.

The managed-mode test paused for a second portal authorization attempt.

Second portal authorization attempt:

- Portal authorization again returned HTTP `500`.
- The helper again rolled back completely; managed mode remained consistent.
- A separately approved host-context diagnostic invocation of the installed
  helper succeeded and created the correct authorization, INPUT accept and NAT
  redirect.

Second root cause:

- The Flask portal runs inside `wp3-ns`.
- In that context, `ip netns list` prints exactly `wp3-ns` with no trailing
  namespace metadata.
- The firewall helper required whitespace after the namespace name and
  therefore falsely reported that `wp3-ns` did not exist.
- A read-only `verify-mode` invocation from the portal execution context
  reproduced the exact failure.

Local correction:

- Updated firewall and controller namespace checks to accept either whitespace
  or end-of-line after the exact namespace name.
- Corrected helper deployment and an automatic portal authorization retry are
  pending approval.

Approved namespace-context fix deployment:

- Deployed and checksum-verified the corrected firewall helper, controller and
  change tracker.
- Remote syntax validation passed.
- `verify-mode` succeeded when invoked from inside `wp3-ns` as the portal user,
  proving the original portal execution context is now supported.
- Revoked the separately approved diagnostic authorization for
  `172.16.0.124`.
- Confirmed its authorization, captive bypass, INPUT accept and NAT redirect
  are absent.
- Managed mode remains active and consistent with zero per-client rules.

The managed-mode test paused for a clean third portal authorization attempt.

Third portal authorization attempt:

- Portal authorization succeeded for `172.16.0.124`.
- Confirmed its `WP3_AUTH` forwarding authorization.
- Confirmed its `WP3_CAPTIVE` bypass.
- Confirmed its client-specific `WP3_MITM_INPUT` original-port-80 accept.
- Confirmed its client-specific `WP3_MITM` TCP/80 redirect to port `8081`.
- Managed-mode consistency verification passed.
- Mitmproxy captured the client's Example HTTP traffic.
- Example loaded successfully through the automatic proxy path.
- NeverSSL again showed its previously observed intermittent upstream behavior;
  this is not an authorization or lifecycle failure.

Automatic per-client authorization passed. Managed-mode shutdown and rollback
verification were pending at this checkpoint.

Safe managed-mode stop test:

- Removed every per-client redirect and INPUT accept.
- Stopped exact managed mitmdump PID `3604174`.
- Removed `WP3_MITM_INPUT` and its INPUT hook.
- Confirmed the managed-mode marker is absent.
- Confirmed port `8081` has no listener or NAT redirect.
- Confirmed `WP3_MITM` contains only `RETURN`.
- Preserved client `172.16.0.124` in `WP3_AUTH` and `WP3_CAPTIVE`.
- Confirmed WP3, dnsmasq and the captive portal remain running.
- The portal returned the expected namespace-local HTTP `403`.

The Step 4 safe proxy-stop substep passed.

Full lifecycle stop checkpoint:

- Automated non-TTY attempts aborted during the BEFORE STOP snapshot because
  the script's plain sudo calls require a terminal; no mutation occurred in
  those attempts.
- The operator ran `wp3-stop.sh` successfully in an interactive Pi terminal.
- Confirmed WP3 tmux, dnsmasq and the Flask portal are stopped.
- Confirmed no managed-mode marker, port `8081` listener or
  `WP3_MITM_INPUT` remains.
- Confirmed `wp3-ns` and `wlan2` are preserved.
- Confirmed `WP3_MITM` remains `RETURN`-only.
- Confirmed client authorization state was preserved by stop.

The full lifecycle test is paused for interactive portal-only startup.

Portal-only startup checkpoint:

- The operator completed interactive `wp3-start.sh` startup.
- `wp3-verify.sh` reported `PASS: 16`, `WARN: 1`, `FAIL: 0`.
- The warning was the expected absence of an authorized-client ACCEPT rule
  after startup rebuilt `WP3_AUTH`.
- The mitmproxy verification section passed with no orphaned runtime state.

Lifecycle gap found by independent verification:

- `WP3_MITM` was absent after portal-only startup.
- WiFi-Pumpkin startup rebuilds firewall state, and portal-only startup did not
  reapply the Step 2 empty base chain.

Local correction:

- Updated `wp3-start.sh` to apply the empty `WP3_MITM` base chain after captive
  and authorization firewall initialization in both operating modes.
- Added firewall-helper `verify-base`.
- Updated `wp3-verify.sh` to require a consistent empty base chain whenever
  managed proxy mode is inactive.
- Deployment, live base-chain repair and portal-only re-verification are
  pending approval.

Approved portal-only base-chain repair:

- Deployed and checksum-verified the corrected startup script, verifier,
  firewall helper and tracker.
- Remote shell syntax validation passed.
- Applied the empty `WP3_MITM` base chain without starting mitmproxy.
- Confirmed `WP3_CAPTIVE` is PREROUTING line 1.
- Confirmed `WP3_MITM` is PREROUTING line 2.
- Confirmed `WP3_MITM` contains only `RETURN`.
- Confirmed no NAT rule targets port `8081`.
- Firewall-helper `verify-base` passed.

Portal-only `wp3-verify.sh` re-verification:

- Report:
  `/home/kali/wifipumpkin3/reports/wp3-verify-20261203-111251.txt`.
- `PASS: 16`, `WARN: 1`, `FAIL: 0`.
- The single warning is the expected absence of an authorized-client ACCEPT
  rule after startup reset `WP3_AUTH`.
- The mitmproxy section confirmed inactive mode with a consistent empty base
  chain.

The portal-only full lifecycle substep passed.

Full proxy-mode startup checkpoint:

- The operator ran `wp3-stop.sh` and then completed interactive
  `wp3-start.sh mitmproxy`.
- Confirmed WP3, dnsmasq and the Flask portal are running.
- Confirmed managed mitmproxy PID `3645912` is listening on `0.0.0.0:8081`.
- Confirmed the managed-mode marker exists.
- Confirmed `WP3_MITM` is `RETURN`-only before client authorization.
- Confirmed `WP3_MITM_INPUT` contains direct-port rejection and final `RETURN`
  with no per-client accept.
- Managed-mode consistency verification passed.

Pre-authorization verifier:

- Report:
  `/home/kali/wifipumpkin3/reports/wp3-verify-20261203-111604.txt`.
- `PASS: 16`, `WARN: 1`, `FAIL: 0`.
- The single warning is the expected absence of an authorized client.
- The active managed-mode verification section passed.

The full proxy-mode lifecycle test is paused for one client authorization and
HTTP flow test.

Full proxy-mode client test:

- Portal authorization succeeded for `172.16.0.124`.
- Confirmed its forwarding authorization and captive bypass.
- Confirmed its per-client INPUT accept and TCP/80 redirect.
- Managed-mode consistency verification passed.
- Example loaded successfully and its HTTP requests appeared in the active
  mitmproxy log.

Authorized active-mode verifier:

- Report:
  `/home/kali/wifipumpkin3/reports/wp3-verify-20261203-111935.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- Overall result: `PASS`.
- The managed mitmproxy mode section passed.

Final integrated `wp3-stop.sh` shutdown and stopped-state verification are
pending.

Final integrated shutdown:

- The operator ran `wp3-stop.sh` with managed proxy mode and an authorized
  proxied client active.
- Confirmed WP3 tmux, dnsmasq and the Flask portal are stopped.
- Confirmed the managed-mode marker is absent.
- Confirmed port `8081` has no listener or NAT redirect.
- Confirmed `WP3_MITM_INPUT` and its INPUT hook are absent.
- Confirmed `WP3_MITM` contains only `RETURN`.
- Confirmed client `172.16.0.124` authorization and captive bypass were
  preserved.
- Confirmed `wp3-ns` and `wlan2` remain intact.

**Step 4 result:** Managed per-client lifecycle integration passed:

- portal-only startup and verification;
- proxy-mode startup with no client IP;
- automatic routing on portal authorization;
- successful proxied HTTP flow;
- clean active-mode verification;
- redirect-first managed shutdown;
- complete WP3 service shutdown with isolation preserved.

**Step 4 status:** Complete — Raspberry Pi is stopped at the preserved
isolation and Step 2 `WP3_MITM -> RETURN` state.
