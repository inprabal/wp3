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
| Captive portal | Stopped after the Step 4 integrated shutdown |
| Mitmproxy process | Stopped |
| Mitmproxy redirect | Absent |
| Authorized clients | `172.16.0.124` authorization preserved |
| DNS outage | Disabled |
| Completed integration phase | Step 4 |
| Next integration phase | Step 5 |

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

## Step 5: DNS-outage regression with managed proxy mode

**Status:** Planned — operator approved testing all four outage modes; no
Step 5 Raspberry Pi mutation has occurred.

### Objective

Confirm that the existing per-client DNS-outage firewall control remains
deterministic and reversible while the same authorized client's HTTP traffic
is routed through managed transparent mitmproxy.

Modes in approved scope:

1. `total`: silently drop the client's UDP/53, TCP/53 and TCP/853 traffic.
2. `google`: drop the client's traffic to `8.8.8.8` and `8.8.4.4`.
3. `cloudflare`: drop the client's traffic to `1.1.1.1` and `1.0.0.1`.
4. `both`: drop the client's traffic to all four Google and Cloudflare
   resolver addresses.

### Planned Raspberry Pi mutations

1. The operator starts the stopped stack interactively with
   `bash ./wp3-start.sh mitmproxy`.
2. Client `172.16.0.124` completes captive-portal authorization, which adds
   its normal forwarding/captive-bypass rules and managed HTTP proxy rules.
3. For each approved mode, run:
   `sudo ./wp3-enable-dns-outage.sh 172.16.0.124 <mode>`.
   This recreates `WP3_DNS_OUTAGE`, adds only that mode's client-scoped drop
   rules, and inserts the chain at line 1 of both `INPUT` and `FORWARD`.
4. After each mode's tests, run:
   `sudo ./wp3-disable-dns-outage.sh`.
   This removes both hooks and deletes `WP3_DNS_OUTAGE` before the next mode.
5. After all modes and recovery checks pass, the operator runs
   `bash ./wp3-stop.sh` to drain proxy routing before stopping WP3 services.

No airgap or domain-block rules will be changed in Step 5.

### Planned validation

1. Before applying an outage, run `wp3-verify.sh` and confirm managed mode,
   client authorization, client HTTP redirect and mitmproxy listener are
   consistent.
2. Establish a client baseline:
   - normal DNS resolution succeeds;
   - `http://example.com/` loads through mitmproxy;
   - the request appears in the current mitmproxy log.
3. In every mode, verify the exact `WP3_DNS_OUTAGE` rules and both base-chain
   hooks before testing client behavior.
4. In `total` mode, verify fresh DNS lookups time out while the captive portal
   remains reachable and managed proxy state remains consistent.
5. In `google`, `cloudflare` and `both` modes, test direct queries to every
   blocked provider address and an unblocked resolver path where applicable.
   Provider-specific modes are considered correct based on the targeted
   resolver traffic, not browser cache behavior.
6. After disabling each mode:
   - confirm `WP3_DNS_OUTAGE` and both hooks are absent;
   - confirm DNS resolution recovers;
   - confirm a fresh HTTP page loads through mitmproxy;
   - confirm managed-mode verification still passes.
7. Run `wp3-verify.sh` after final recovery and preserve its report path.
8. Stop with `wp3-stop.sh` and confirm the Step 4 stopped state: no listener,
   mode marker, client redirect, INPUT guard or DNS-outage chain; empty
   `WP3_MITM` remains.

### Failure and rollback procedure

At the first failed behavior or consistency gate:

1. Run `sudo ./wp3-disable-dns-outage.sh`.
2. Confirm `WP3_DNS_OUTAGE` is absent from `INPUT`, `FORWARD` and the chain
   list.
3. Confirm DNS recovery from the client.
4. If managed mode is inconsistent, run `bash ./wp3-stop.sh`; its
   redirect-first shutdown must remove client proxy routing before stopping
   mitmproxy and WP3 services.
5. Do not proceed to the next outage mode until recovery is verified and the
   failure evidence is recorded here.

### Completion gates

- All four outage modes enforce only their documented client-scoped targets.
- Disabling every mode restores DNS without leaving firewall hooks or chains.
- Portal reachability and managed-mode consistency survive each outage.
- HTTP through mitmproxy works before the first outage and after every
  recovery.
- Final integrated shutdown restores the documented stopped state.

### Execution record

Step 5 baseline startup substep was approved.

Pre-authorization managed-mode verification:

- Report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-112828.txt`.
- `PASS: 16`, `WARN: 1`, `FAIL: 0`.
- The expected warning occurred because no client was connected or authorized.
- Client `172.16.0.124` had not yet completed portal authorization.
- No client HTTP or mitmproxy flow test had been performed.

The approved baseline substep remains paused for client authorization, a clean
authorized-client verifier report, successful DNS resolution and a captured
`http://example.com/` flow. No DNS-outage mode has been enabled.

Authorized-client managed-mode verification:

- Report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-113124.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- `http://example.com/` loaded successfully on the authorized client.
- The current mitmproxy log did not contain `example.com`, so that page load is
  not used as captured-flow evidence.
- The active capture grew to approximately 101 KiB and the active log to
  approximately 11 KiB during client traffic.
- The client opened `http://example.org/?wp3=1135`.
- The client resolved that hostname to `172.66.147.243`; mitmproxy captured
  successful `GET`, `HEAD` and supporting HTTP requests from `172.16.0.124`
  to that address, including HTTP `200` responses.
- The exact query tag correlates the browser action with the captured
  transparent HTTP flow. This proves HTTP proxying for the tagged request.
- Successful access through the resolved address strongly indicates working
  client DNS, but an explicit client-side DNS query remains pending.
- No DNS-outage mode has been enabled.

**Step 5 baseline result:** Proxy baseline passed; explicit client-side DNS
baseline remains pending before outage injection.

Explicit iPhone DNS and proxy baseline:

- The operator opened the previously unused tagged URL
  `http://example.net/?wp3=dnsbaseline1138` in Safari.
- Safari loaded the page successfully.
- The current mitmproxy log captured the matching request from
  `172.16.0.124` as:
  `HEAD http://104.20.21.8/?wp3=dnsbaseline1138`.
- The fresh hostname, resolved address, unique tag and matching captured
  request prove client DNS resolution and transparent HTTP proxy routing.

**Step 5 baseline result:** Pass. Managed mode, authorization, fresh DNS
resolution, successful HTTP and mitmproxy capture are healthy. DNS outage
remains disabled.

### Total DNS-outage test

The operator approved total-mode mutation for client `172.16.0.124`.

Applied state:

- `WP3_DNS_OUTAGE` was recreated with client-scoped silent drops for UDP/53,
  TCP/53 and TCP/853, followed by `RETURN`.
- The chain had two references and was rule 1 in both `INPUT` and `FORWARD`.
- `WP3_MITM_INPUT` remained immediately after it in `INPUT`.

Observed behavior:

- Safari requested the fresh hostname
  `104-20-21-8.nip.io` with tag `total1145`.
- Instead of a DNS timeout, Safari displayed Cloudflare Error 1016, proving
  that the request reached Cloudflare through another resolution/request path.
- Firewall counters proved enforcement on the documented protocols:
  - UDP/53: 126 packets, 8,639 bytes dropped.
  - TCP/53: 0 packets.
  - TCP/853: 34 packets, 2,144 bytes dropped.
- The current mitmproxy log contained no `total1145` flow.

**Total-mode result:** Failed behavior gate. The current total-mode rules
enforce conventional DNS and DNS-over-TLS ports, but the iPhone Safari test
still reached Cloudflare through a path not captured by transparent HTTP
mitmproxy. DNS-over-HTTPS, Safari privacy behavior, HTTPS upgrade or a device
profile remain possible causes. No cause is asserted until device and traffic
evidence are collected.

Per the approved failure procedure, the outage must now be disabled and DNS,
HTTP and managed-mode recovery verified before further diagnosis or another
mode.

Total-mode rollback:

- `wp3-disable-dns-outage.sh` reported successful removal.
- No `WP3_DNS_OUTAGE` hook remains in `INPUT`.
- No `WP3_DNS_OUTAGE` hook remains in `FORWARD`.
- The `WP3_DNS_OUTAGE` chain is absent.
- Safari successfully opened
  `http://example.edu/?wp3=totalrecovery1153`.
- The current mitmproxy log captured the matching request from
  `172.16.0.124` as:
  `HEAD http://104.20.35.130/?wp3=totalrecovery1153`.
- Post-rollback verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-115458.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Rollback result:** Pass. DNS, HTTP proxying and managed-mode consistency
fully recovered.

iPhone configuration observed without changes:

- Wi-Fi DNS: Automatic.
- Limit IP Address Tracking: On.
- iCloud Private Relay: reported unavailable.
- VPN: none.

The enabled per-network tracking protection is the leading test variable, but
no root cause has been declared. A controlled retry with that setting disabled
is pending operator approval. No outage mode is currently active.

Controlled retry:

- The operator disabled Limit IP Address Tracking for the WP3 network.
- The iPhone retained address `172.16.0.124`.
- Total DNS outage was re-enabled before the requested pre-outage verifier.
- Verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-120514.txt`.
- `PASS: 16`, `WARN: 0`, `FAIL: 1`.
- Managed-mode verification failed because `WP3_DNS_OUTAGE` was inserted as
  INPUT rule 1 and displaced the required first-position
  `WP3_MITM_INPUT` guard.

**Integration defect:** `wp3-enable-dns-outage.sh` always inserts its INPUT
hook at position 1. In managed proxy mode, that violates the proxy firewall
ownership invariant that `WP3_MITM_INPUT` must remain first. The retry must be
rolled back before any client behavior test. A rule-order correction requires
separate review, implementation, deployment approval and clean baseline
verification.

Retry rollback:

- `wp3-disable-dns-outage.sh` reported successful removal.
- `WP3_DNS_OUTAGE` is absent from `INPUT`, `FORWARD` and the chain list.
- Limit IP Address Tracking was restored to its original enabled state.
- Managed-mode verification returned `PASS: 17`, `WARN: 0`, `FAIL: 0`.

Local rule-order correction:

- `wp3-enable-dns-outage.sh` now detects the exact
  `WP3_MITM_INPUT` INPUT hook before changing outage state.
- With no managed proxy hook, `WP3_DNS_OUTAGE` remains INPUT rule 1.
- With one valid managed proxy hook, `WP3_MITM_INPUT` remains rule 1 and
  `WP3_DNS_OUTAGE` is inserted as rule 2.
- Duplicate proxy hooks or a displaced first non-outage proxy hook fail before
  DNS-outage rules are changed.
- `WP3_DNS_OUTAGE` remains FORWARD rule 1 in every mode.
- Namespace checks in both DNS-outage helpers now accept either namespace
  metadata or end-of-line, matching the portal-context correction used by the
  proxy helpers.
- Targeted Bash syntax and Git whitespace validation passed.
- ShellCheck was unavailable and was not installed.

Planned deployment:

1. Copy only `wp3-enable-dns-outage.sh` and
   `wp3-disable-dns-outage.sh` to the Raspberry Pi.
2. Confirm local and remote checksums and executable modes.
3. Run remote Bash syntax checks without changing firewall state.
4. Re-run managed-mode verification before enabling outage.
5. Apply total mode and verify `WP3_MITM_INPUT` is INPUT rule 1,
   `WP3_DNS_OUTAGE` is INPUT rule 2 and FORWARD rule 1.
6. Run `wp3-verify.sh`; it must remain `PASS: 17`, `WARN: 0`, `FAIL: 0`
   before any Safari behavior test.

Deployment rollback:

1. Disable any active outage with `wp3-disable-dns-outage.sh`.
2. Restore the current Raspberry Pi copies of both DNS-outage helpers from
   timestamped backups.
3. Confirm no outage hooks or chain remain.
4. Re-run managed-mode verification and require a clean `17/0/0` result.

The correction is local only and awaits deployment approval. No outage mode is
active.

Approved deployment completed:

- Backed up the previous Pi helpers as:
  - `wp3-enable-dns-outage.sh.bak-20261203-121045`
  - `wp3-disable-dns-outage.sh.bak-20261203-121045`
- Deployed only the two corrected DNS-outage helpers.
- Confirmed both deployed files are executable mode `0755`.
- Remote Bash syntax validation passed.
- Local and Pi SHA256 matched:
  - enable:
    `8705d047001bbbda1da5e7c1743288102aad9063ff39f58c87f1000a2150425a`
  - disable:
    `713fe5c04a0f8245da0ae0a2e5ab54231953ca89349b343e890eec81599f05d9`
- Deployment did not run either helper or change firewall/runtime state.

The clean pre-retry verifier remains pending. No outage mode is active.

Clean pre-retry verification:

- Report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-121122.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- The operator approved a corrected total-mode retry with Limit IP Address
  Tracking disabled.
- No outage mode was active when approval was granted.

Corrected total-mode ordering verification:

- Limit IP Address Tracking was disabled for the controlled retry.
- Total mode was enabled for `172.16.0.124`.
- `WP3_MITM_INPUT` remained INPUT rule 1.
- `WP3_DNS_OUTAGE` was INPUT rule 2.
- `WP3_DNS_OUTAGE` was FORWARD rule 1.
- Its UDP/53, TCP/53 and TCP/853 drop rules were present with zero counters
  before client behavior testing.
- Managed-mode verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-121323.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Rule-order correction result:** Pass. The corrected total outage and managed
proxy firewall invariants coexist consistently. Total outage remains active
for the controlled Safari behavior test.

Corrected total-mode Safari behavior:

- Safari attempted the fresh URL
  `http://104-20-22-8.nip.io/?wp3=totalretry1214`.
- With Limit IP Address Tracking disabled, the URL timed out as expected.
- The portal remained reachable directly at `172.16.0.1:8080`.
- `WP3_DNS_OUTAGE` counters increased to:
  - UDP/53: 102 packets, 7,014 bytes dropped.
  - TCP/53: 0 packets.
  - TCP/853: 20 packets, 1,280 bytes dropped.
- The current mitmproxy log contained no `totalretry1214` flow.

**Controlled total-mode behavior result:** Pass with Limit IP Address Tracking
disabled. The earlier enabled-setting test bypassed the documented DNS and DoT
controls, while this disabled-setting test timed out. This isolates that
setting as the changed variable but does not establish the exact Apple
resolution or request mechanism.

An active-outage verifier remains pending before total-mode rollback.

Active total-mode verifier:

- Report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-123417.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Corrected total-mode result:** Pass under the controlled condition that
Limit IP Address Tracking is disabled. Firewall enforcement, portal
availability, proxy invariants and active-state verification all passed.
Rollback and recovery remain pending.

Total-mode rollback and recovery:

- The outage helper was disabled.
- `WP3_DNS_OUTAGE` is absent from `INPUT`, `FORWARD` and the chain list.
- With Limit IP Address Tracking still disabled, Safari successfully opened
  `http://www.example.com/?wp3=totalrecovery1235`.
- Mitmproxy captured matching `GET` and `HEAD` requests from
  `172.16.0.124` to `172.66.147.243`.
- Limit IP Address Tracking was restored to its original enabled state.
- Recovery verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-123728.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Total-mode rollback result:** Pass. The system is back at a healthy managed
baseline with no DNS outage active.

### Google-provider DNS-outage test

Controlled baseline:

- Limit IP Address Tracking was disabled.
- The iPhone was configured with only `8.8.8.8` and `8.8.4.4` as manual DNS
  servers.
- Safari successfully opened
  `http://www.example.org/?wp3=googlebaseline1240`.
- Mitmproxy captured matching `GET` and `HEAD` requests from
  `172.16.0.124` to `104.20.26.136`.
- Baseline verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-133734.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Google baseline result:** Pass. Direct Google DNS configuration, fresh HTTP
resolution/proxying and managed mode are healthy before provider blocking.
Google outage mode has not yet been enabled.

Google-mode pre-behavior verification:

- Google mode was enabled for `172.16.0.124`.
- `WP3_MITM_INPUT` remained INPUT rule 1.
- `WP3_DNS_OUTAGE` was INPUT rule 2 and FORWARD rule 1.
- Client-scoped DROP rules were present for `8.8.8.8` and `8.8.4.4`.
- Both provider counters were zero before client behavior testing.
- Verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-133912.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

Google mode remains active for the controlled Safari behavior test.

Google-mode behavior:

- Safari attempted
  `http://104-20-25-136.nip.io/?wp3=googleblock1340`.
- The fresh hostname timed out as expected.
- The portal remained reachable at `172.16.0.1:8080`.
- Provider DROP counters increased to:
  - `8.8.8.8`: 161 packets, 10,930 bytes.
  - `8.8.4.4`: 143 packets, 9,237 bytes.
- The current mitmproxy log contained no `googleblock1340` flow.
- Active-mode verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-134210.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Google-mode behavior result:** Pass. Both configured Google resolver
addresses were blocked, fresh resolution timed out, portal access survived and
managed proxy state remained consistent. Rollback and recovery remain pending.

Google-mode recovery:

- Safari successfully opened
  `http://www.example.net/?wp3=googlerecovery1343`.
- Mitmproxy captured the matching request from `172.16.0.124` to
  `104.20.21.8`.
- The iPhone was restored to Automatic DNS with Limit IP Address Tracking
  enabled.
- Recovery verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-134405.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- Explicit hook and chain absence evidence remains pending because the
  operator did not confirm those checks.

Cloudflare mode must not start until Google-mode firewall removal is explicitly
verified.

Google-mode firewall removal verification:

- `WP3_DNS_OUTAGE` is absent from `INPUT`.
- `WP3_DNS_OUTAGE` is absent from `FORWARD`.
- The `WP3_DNS_OUTAGE` chain is absent.

**Google-mode rollback result:** Pass. Provider blocking was removed, direct
Google DNS recovered before iPhone settings were restored, managed mode is
clean and no outage state remains.

### Remaining provider-mode scope decision

The operator chose to skip both:

- Cloudflare-only mode (`1.1.1.1`, `1.0.0.1`);
- combined Google and Cloudflare mode.

These modes are not recorded as passing tests. They were intentionally not
executed because the shared client-scoped destination-blocking mechanism,
managed-mode rule ordering, timeout behavior and rollback were already proven
with Google mode. No Cloudflare or combined-mode firewall mutation occurred.

Step 5 now requires only final managed shutdown and stopped-state verification.
The total-mode Limit IP Address Tracking bypass remains a documented
limitation: with the setting enabled, Safari reached Cloudflare despite
documented UDP/53 and TCP/853 drops; with it disabled, total mode timed out as
designed.

### Final integrated shutdown

The operator approved and ran `wp3-stop.sh`.

- Before-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-140209`.
- Every owned per-client proxy redirect and INPUT accept was removed first.
- The exact managed mitmproxy process stopped.
- `WP3_MITM_INPUT` and its INPUT hook were removed.
- The Step 2 NAT base chain was intentionally retained.
- WP3 received Ctrl+C through its tmux session.
- After-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-140229`.
- The stop operation completed without errors.
- Network-isolation infrastructure was not modified.

Final stopped-state firewall, listener and namespace verification remains
pending.

Final stopped-state verification:

- Managed-mode marker is absent.
- Mitmdump PID file is absent.
- Port `8081` has no listener.
- `WP3_MITM_INPUT` and its INPUT hook are absent.
- `WP3_MITM` exists and contains only `RETURN`.
- `WP3_DNS_OUTAGE` is absent.
- `wp3-ns` exists.
- `wlan2` exists inside `wp3-ns`; its stopped state is `NO-CARRIER`,
  administratively up and operationally down.

**Step 5 result:** Complete with documented scope and limitation.

- Managed proxy mode and DNS-outage firewall controls coexist after the
  INPUT-rule ordering correction.
- Total outage passed with Limit IP Address Tracking disabled.
- With Limit IP Address Tracking enabled, Safari bypassed conventional DNS and
  DoT blocking; the exact Apple resolution/request mechanism was not
  established.
- Google-provider mode passed, including baseline, enforcement, portal
  availability, managed consistency, rollback and recovery.
- Cloudflare-only and combined-provider modes were intentionally skipped by
  operator decision and are not recorded as passing tests.
- Final redirect-first shutdown restored the stopped Step 2 base state.

**Step 5 status:** Complete. Step 6 airgap and domain-policy adaptation must
account for transparent proxy traffic becoming local INPUT plus
proxy-originated OUTPUT traffic.

## Step 6: Airgap and domain-policy adaptation

**Status:** Local implementation complete; not deployed.

### Approved design

The operator approved firewall-based enforcement using conntrack original
destination before redirected HTTP is accepted. Proxy-originated OUTPUT
filtering is not the isolation boundary because the shared mitmproxy process
does not retain a firewall-visible per-client source identity.

Enforcement layers:

1. Existing `WP3_AIRGAP` or `WP3_DOMAIN_BLOCK` continues to filter
   non-proxied traffic in `FORWARD`.
2. Managed mode creates `WP3_MITM_POLICY`.
3. `WP3_MITM_INPUT` dispatches redirected original TCP/80 to that policy chain
   before any per-client ACCEPT.
4. The active companion chain matches client source plus conntrack original
   destination and rejects prohibited HTTP before mitmproxy receives it.

### Local implementation

- Added managed `WP3_MITM_POLICY` lifecycle and strict structure validation.
- Added startup synchronization with one existing policy companion.
- Added `WP3_AIRGAP_PROXY` original-destination allowlist enforcement.
- Added `WP3_DOMAIN_BLOCK_PROXY` original-destination denylist enforcement.
- Kept airgap and domain-block modes mutually exclusive.
- Updated disable helpers to remove dispatcher hooks before deleting companion
  chains.
- Updated inactive-mode verification to detect an orphaned
  `WP3_MITM_POLICY`.
- Updated architecture and operator documentation.

Local validation:

- Bash syntax passed for the proxy firewall helper, four policy helpers and
  verifier.
- Every changed executable retained executable mode.
- Invalid proxy-firewall actions still return usage status 2.
- Git whitespace validation passed.
- `.DS_Store` has an unrelated worktree modification and is excluded from
  Step 6.

### Planned Raspberry Pi deployment

1. Back up and deploy the proxy firewall helper, four policy helpers, verifier
   and documentation.
2. Verify checksums, executable modes and remote Bash syntax.
3. Confirm stopped Step 2 base state remains unchanged.
4. Confirm the Pi iptables conntrack matcher supports `--ctorigdst`.
5. Start managed mode without an active policy and verify an empty
   `WP3_MITM_POLICY -> RETURN` dispatcher.
6. Authorize `172.16.0.124` and establish allowed/blocked HTTP baselines.

### Planned airgap test

1. Enable an allowlist containing one controlled HTTP destination.
2. Confirm both FORWARD and proxy companion chains and dispatcher hook.
3. Confirm the allowed destination reaches mitmproxy and loads.
4. Confirm a non-allowed destination is rejected before mitmproxy and does not
   appear in its log.
5. Confirm HTTPS/non-proxied traffic remains governed by `WP3_AIRGAP`.
6. Disable airgap and prove full HTTP recovery and clean chain removal.

### Planned domain-block test

1. Block one controlled HTTP destination by resolved IPv4 address.
2. Confirm both FORWARD and proxy companion chains and dispatcher hook.
3. Confirm the blocked destination is rejected before mitmproxy and does not
   appear in its log.
4. Confirm an unblocked destination still reaches mitmproxy and loads.
5. Disable domain blocking and prove full recovery and clean chain removal.

### Planned rollback

1. Disable any active airgap or domain-block policy.
2. Stop managed proxy mode with `wp3-stop.sh`.
3. Restore timestamped backups of all deployed Step 6 files.
4. Confirm `WP3_MITM_POLICY`, both companion chains, all proxy redirects and
   the listener are absent.
5. Confirm `WP3_MITM` contains only `RETURN`, with `wp3-ns` and `wlan2`
   preserved.

No Step 6 Raspberry Pi mutation has occurred.

### Deployment reconciliation

The first approved deployment command stopped before copying any file because
`wp3-enable-airgap.sh` does not exist in the Pi project root and therefore
could not be backed up. No project file or runtime state changed.

Read-only remote discovery confirmed:

- present:
  - `wp3-block-domains.sh`
  - `wp3-unblock-domains.sh`
  - `wp3-verify.sh`
  - `mitmproxy/wp3-mitmproxy-firewall.sh`
- absent:
  - `wp3-enable-airgap.sh`
  - `wp3-disable-airgap.sh`

The corrected deployment must add the two airgap helpers as new `0755` project
files and create timestamped backups only for files that already exist.

### Deployment completed

- Added new Pi project files:
  - `wp3-enable-airgap.sh`
  - `wp3-disable-airgap.sh`
- Backed up existing Step 6 targets with suffix
  `20261203-174025`.
- Deployed the proxy firewall helper, four policy helpers, verifier and three
  documentation files.
- Confirmed all six executable files are mode `0755`.
- Remote Bash syntax validation passed.
- Local and Pi SHA256 matched for all nine deployed files.
- No service or firewall runtime command was executed.

Interactive read-only conntrack capability and stopped-state checks remain
pending.

Read-only Pi validation:

- Conntrack supports `--ctorigdst address[/mask]`.
- Conntrack supports `--ctorigdstport port`.
- `wp3-mitmproxy-firewall.sh verify-base` passed.
- The following chains were all absent:
  - `WP3_MITM_POLICY`
  - `WP3_AIRGAP`
  - `WP3_AIRGAP_PROXY`
  - `WP3_DOMAIN_BLOCK`
  - `WP3_DOMAIN_BLOCK_PROXY`

The Pi remains stopped at a consistent Step 2 base state. Managed-mode startup
with an empty policy dispatcher is pending approval.

### Empty-dispatcher managed startup

The operator approved and completed interactive managed-mode startup.

- `WP3_MITM_INPUT` contains, in order:
  1. redirected original TCP/80 dispatch to `WP3_MITM_POLICY`;
  2. direct port `8081` rejection;
  3. final `RETURN`.
- `WP3_MITM_POLICY` contains only `RETURN`.
- No airgap or domain-block companion is dispatched.
- Pre-authorization verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-175353.txt`.
- `PASS: 16`, `WARN: 1`, `FAIL: 0`.
- The warning is the expected absence of an authorized client.

Empty-dispatcher startup passed. Client authorization and HTTP baseline remain
pending.

### Authorized unrestricted baseline

- Client `172.16.0.124` completed portal authorization.
- `WP3_MITM_INPUT` order is:
  1. policy dispatcher;
  2. client original-TCP/80 ACCEPT;
  3. direct-port rejection;
  4. final `RETURN`.
- Safari successfully opened
  `http://www.example.net/?wp3=step6baseline`.
- Mitmproxy captured the matching request from `172.16.0.124` to
  `104.20.21.8`.
- Verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-175853.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

The unrestricted baseline passed. No airgap or domain-block policy is active.

### Airgap pre-behavior verification

- Enabled airgap for `172.16.0.124` with `www.example.net` as the sole allowed
  domain.
- Resolved and allowed:
  - `104.20.21.8`
  - `172.66.175.59`
- `WP3_AIRGAP` contains both allows, a client-wide reject and final RETURN.
- `WP3_AIRGAP_PROXY` contains equivalent original-destination allows, a
  redirected-HTTP reject and final RETURN.
- `WP3_MITM_POLICY` dispatches first to `WP3_AIRGAP_PROXY`, then returns.
- `WP3_AIRGAP` is FORWARD rule 1.
- Active verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-180428.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

The airgap structure gate passed. Allowed and rejected traffic behavior remains
pending.

Airgap HTTP behavior:

- Safari successfully opened the allowed
  `http://www.example.net/?wp3=airgapallowed1806`.
- Mitmproxy captured the matching request to allowed original destination
  `104.20.21.8`.
- The first proxy allow rule counted 12 packets / 1,420 bytes.
- Safari could not connect to non-allowed
  `http://www.example.org/?wp3=airgapblocked1806`.
- The mitmproxy log contained no blocked tag.
- The proxy reject rule counted 4 packets / 256 bytes.
- The FORWARD client-wide reject counted 69 packets / 25,630 bytes, confirming
  non-proxied traffic remains isolated.

The core allowed/blocked HTTP gate passed. HTTPS, portal availability and final
active verification remain pending.

Final active airgap gates:

- Non-allowed `https://www.example.org/` failed as expected.
- The FORWARD reject increased from 69 to 215 packets.
- The portal remained reachable at `172.16.0.1:8080`.
- Active verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-181215.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Airgap result:** Pass. Allowed proxied HTTP succeeded; prohibited proxied
HTTP was rejected before mitmproxy; non-proxied HTTPS remained blocked in
FORWARD; portal and managed-mode consistency survived. Rollback and recovery
remain pending.

Airgap rollback and recovery:

- `wp3-disable-airgap.sh` removed the allowlist and proxy policy.
- `WP3_MITM_POLICY` returned to `RETURN` only.
- `WP3_AIRGAP` is absent.
- `WP3_AIRGAP_PROXY` is absent.
- The FORWARD airgap hook is absent.
- Safari recovered unrestricted HTTP access.
- Mitmproxy captured the fresh recovery request tagged
  `airgaprecovery1890` from `172.16.0.124` to `104.20.26.136`.
- Recovery verifier report remained:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-181341.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Airgap rollback result:** Pass. No airgap state remains and unrestricted
proxied HTTP recovered.

### Domain-block pre-behavior verification

- Enabled domain blocking for `172.16.0.124` and `www.example.org`.
- Resolved and blocked:
  - `104.20.26.136`
  - `172.66.157.237`
- `WP3_DOMAIN_BLOCK` contains both forwarded-address rejects and final RETURN.
- `WP3_DOMAIN_BLOCK_PROXY` contains equivalent original-destination rejects
  and final RETURN.
- `WP3_MITM_POLICY` dispatches first to `WP3_DOMAIN_BLOCK_PROXY`, then returns.
- `WP3_DOMAIN_BLOCK` is FORWARD rule 1.
- Active verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-182309.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

The domain-block structure gate passed. Blocked and unblocked traffic behavior
remains pending.

Domain-block behavior:

- Blocked `http://www.example.org/?wp3=domainblocked1825` failed.
- The mitmproxy log contained no blocked tag.
- Both proxy reject rules counted 11 packets / 704 bytes.
- Unblocked `http://www.example.net/?wp3=domainallowed1825` opened.
- Mitmproxy captured the matching allowed request to `104.20.21.8`.
- Blocked `https://www.example.org/` failed.
- FORWARD block counters increased for both resolved addresses.
- The portal remained reachable at `172.16.0.1:8080`.
- Active verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-192325.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.

**Domain-block result:** Pass. Prohibited proxied HTTP was rejected before
mitmproxy, non-proxied HTTPS remained blocked in FORWARD, unblocked HTTP still
used mitmproxy, and portal/managed consistency survived. Rollback and recovery
remain pending.

Domain-block rollback and recovery:

- `wp3-unblock-domains.sh` removed domain blocking and proxy policy.
- `WP3_MITM_POLICY` returned to `RETURN` only.
- `WP3_DOMAIN_BLOCK` is absent.
- `WP3_DOMAIN_BLOCK_PROXY` is absent.
- The FORWARD domain-block hook is absent.
- Safari successfully reopened the formerly blocked
  `http://www.example.org/?wp3=domainrecovery1925`.
- Mitmproxy captured the matching recovery request to `104.20.26.136`.
- Recovery verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-192517.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- Limit IP Address Tracking was restored to its original enabled state.

**Domain-block rollback result:** Pass. No domain-block state remains and
unrestricted proxied HTTP recovered.

Step 6 policy behavior is complete. Final integrated shutdown and stopped-state
verification remain pending.

### Final integrated shutdown

- Before-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-192906`.
- Every client redirect and INPUT accept was removed first.
- Mitmproxy stopped.
- `WP3_MITM_INPUT` and `WP3_MITM_POLICY` were flushed and deleted.
- WP3 was stopped through its tmux session.
- After-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-192926`.
- The stop operation completed without errors.
- Network-isolation infrastructure was not modified.

Final stopped-state verification remains pending.

Final stopped-state verification:

- Managed-mode marker is absent.
- Mitmdump PID file is absent.
- Port `8081` has no listener.
- `WP3_MITM_INPUT` is absent.
- `WP3_MITM_POLICY` is absent.
- `WP3_AIRGAP` and `WP3_AIRGAP_PROXY` are absent.
- `WP3_DOMAIN_BLOCK` and `WP3_DOMAIN_BLOCK_PROXY` are absent.
- `WP3_MITM` exists and contains only `RETURN`.
- `wlan2` remains inside `wp3-ns` in the expected stopped state.

**Step 6 result:** Complete.

- Transparent proxied HTTP now passes through per-client,
  original-destination firewall policy before mitmproxy acceptance.
- Airgap allowed destinations reach mitmproxy; prohibited HTTP is rejected
  before mitmproxy; prohibited HTTPS remains rejected in FORWARD.
- Domain-blocked HTTP is rejected before mitmproxy; blocked HTTPS remains
  rejected in FORWARD; unblocked HTTP continues through mitmproxy.
- Both controls preserve portal access and clean managed-mode verification.
- Both controls remove their FORWARD and proxy companion state cleanly.
- Managed startup synchronizes an active companion; managed shutdown removes
  only the dispatcher and leaves the policy lifecycle independently owned.
- Final integrated shutdown restored the stopped Step 2 base state.

**Step 6 status:** Complete. Step 7 may add HTTP-layer addons; Step 8 must
extend original-destination enforcement to redirected TCP/443 before enabling
HTTPS interception and must explicitly handle QUIC/UDP443.

Final documentation sync:

- Backed up the Pi documentation with suffix `20261203-194402`.
- Synced final `APPROACH.md` and `CHANGE_TRACK.md`.
- Initial local/Pi SHA256 matched:
  - `APPROACH.md`:
    `ffffcf38e74c9f133f42af2540c14d5a8657a1294a7a873132dfed7739f70b11`
  - `CHANGE_TRACK.md` before this audit entry:
    `47665b10a11799542b5ade819028ff63009c5d5b5ba043a5eb75e39327915e95`
- This audit entry is included in the final tracker re-sync.
- Documentation sync did not alter service or firewall runtime state.

## Step 7: HTTP diagnostic addon

**Status:** Local implementation complete; not deployed.

The operator selected diagnostic logging as the first HTTP addon. Blocking,
timeout and throttling behavior remain deferred.

### Local implementation

- Added `mitmproxy/addons/wp3_diagnostic.py`.
- Extended the controller to:
  - require the addon file;
  - create a timestamped `0640` JSONL diagnostic file;
  - load the addon during managed startup;
  - pass its absolute output path as a mitmproxy option;
  - expose `DIAGNOSTIC_LOG` in `current-run.env`;
  - print the diagnostic path at startup.
- Each response or failed flow records:
  - UTC timestamp and flow ID;
  - client IP;
  - method, scheme, hostname, port and path;
  - original destination;
  - status or flow error;
  - elapsed milliseconds.
- Headers, cookies, bodies and query strings are intentionally excluded.
- Runtime write failures are logged explicitly and raised.

### Local validation

- Addon Python syntax passed.
- Controller Bash syntax passed.
- Mitmproxy 12.2.3 API inspection confirmed `OptionsError`,
  `flow.Error.msg` and HTTP flow field availability.
- An isolated fake-flow test confirmed:
  - valid JSONL output;
  - client, request, destination, status and duration fields;
  - removal of query parameters;
  - absence of headers, cookies, body and query fields;
  - rejection of a relative diagnostic path.
- Git whitespace validation passed for the addon and controller.

### Planned Raspberry Pi deployment

1. Back up and deploy the controller and documentation.
2. Add the new `mitmproxy/addons/wp3_diagnostic.py` as a readable project file.
3. Verify local/Pi hashes and remote Python/Bash syntax.
4. Keep the stopped Step 2 runtime unchanged.

### Planned runtime validation

1. Start managed mode without an authorized client.
2. Confirm the diagnostic file is `0640`, owned by the runtime user and listed
   in `current-run.env`.
3. Authorize `172.16.0.124`.
4. Load one tagged HTTP URL.
5. Confirm exactly one JSON object for the completed flow.
6. Confirm hostname/path correlation, original destination, status and
   duration.
7. Confirm the query marker is absent from the diagnostic record.
8. Confirm normal mitmdump log and flow capture still work.
9. Run `wp3-verify.sh` and require `PASS: 17`, `WARN: 0`, `FAIL: 0`.
10. Stop with `wp3-stop.sh` and confirm diagnostic persistence plus clean
    runtime shutdown.

### Planned rollback

1. Stop managed mode with `wp3-stop.sh`.
2. Restore the previous controller from its timestamped backup.
3. Remove the deployed addon file.
4. Leave timestamped diagnostic evidence intact unless the operator explicitly
   requests its removal.
5. Confirm stopped Step 2 base state.

No Step 7 Raspberry Pi mutation has occurred.

### Deployment completed

- Backed up existing Pi targets with suffix `20261203-200244`.
- Created `mitmproxy/addons/` as mode `0755`.
- Added `wp3_diagnostic.py` as mode `0644`.
- Deployed the updated controller and documentation.
- Confirmed the controller remains mode `0755`.
- Remote Python and Bash syntax validation passed.
- Local and Pi SHA256 matched for all five deployed files.
- No service or firewall runtime command was executed.

Managed startup and diagnostic runtime validation remain pending.

### Empty diagnostic runtime

- Managed mode started successfully with no authorized client.
- Diagnostic path:
  `/home/******/wifipumpkin3/mitmproxy/.state/diagnostic-20261203-211200.jsonl`.
- The file is mode `0640`, owned by the runtime user/group and initially zero
  bytes with zero lines.
- The mitmdump log contained no addon error or traceback.
- Pre-authorization verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-222140.txt`.
- `PASS: 16`, `WARN: 1`, `FAIL: 0`.
- The warning is the expected absence of an authorized client.

Empty-file startup passed. Client authorization and diagnostic flow validation
remain pending.

### Diagnostic flow validation

- Client `172.16.0.124` completed authorization.
- Safari loaded
  `http://www.example.net/wp3-diagnostic-2223?token=must-not-appear`.
- Normal mitmdump logging captured the tagged request.
- The diagnostic log contained exactly one matching response record:
  - client `172.16.0.124`;
  - host `www.example.net`;
  - path `/wp3-diagnostic-2223`;
  - original destination `104.20.21.8:80`;
  - status `404`;
  - duration `520.875` milliseconds.
- The query value `must-not-appear` was absent from the diagnostic file.
- The normal flow capture remained non-empty at 28,277 bytes.
- Authorized verification returned `PASS: 17`, `WARN: 0`, `FAIL: 0`.

Verifier report-path issue:

- The report was written to
  `/root/wifipumpkin3/reports/wp3-verify-20261203-222646.txt`.
- Read-only inspection confirmed the deployed verifier itself is
  `/home/******/wifipumpkin3/wp3-verify.sh`; there is no separate root project
  involved.
- Root cause: `REPORT_DIR` used `$HOME`, which changes to `/root` when the
  verifier is invoked through sudo.
- Local correction: resolve reports from the verifier's script root as
  `$ROOT/reports`.
- Backed up the Pi verifier and tracker with suffix `20261203-222844`.
- Deployed the corrected verifier and tracker.
- Confirmed verifier mode `0755`, remote Bash syntax and matching local/Pi
  SHA256.
- Corrected verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-223018.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- The report now remains under the verifier's project-root `reports/`
  directory regardless of sudo environment.

Successful-response diagnostic validation is complete. Failed-flow diagnostic
validation remains pending.

Failed-flow validation:

- Safari attempts to `192.0.2.1` and `8.8.8.8` failed without producing a
  TCP/80 flow in mitmproxy.
- Neither attempt is claimed as runtime error-hook evidence.
- Further destination guessing was stopped to avoid an unproductive loop.
- An isolated fake failed-flow test confirmed:
  - one `event: error` JSON record;
  - explicit `connection timed out` error text;
  - null response status;
  - non-negative duration;
  - path `/wp3-diagnostic-error`;
  - omission of the `must-not-appear` query value.

The response hook is proven in live managed traffic. The error hook is proven
with isolated addon behavior but not with a live Safari flow.

### Final integrated shutdown

- Before-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-224058`.
- Every client redirect and INPUT accept was removed first.
- Mitmproxy stopped.
- `WP3_MITM_INPUT` and `WP3_MITM_POLICY` were removed.
- WP3 stopped through its tmux session.
- After-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-224119`.
- Shutdown completed without errors.
- Network-isolation infrastructure was not modified.

Final stopped-state and diagnostic persistence checks remain pending.

Final stopped-state and persistence verification:

- Managed-mode marker, PID and current-run metadata are absent.
- Port `8081` has no listener.
- `WP3_MITM_INPUT` and `WP3_MITM_POLICY` are absent.
- `WP3_MITM` contains only `RETURN`.
- `wlan2` remains inside `wp3-ns` in the expected stopped state.
- Diagnostic file
  `diagnostic-20261203-211200.jsonl` remains mode `0640`, owned by the runtime
  user/group and is 4,081 bytes.
- The file contains 12 structured flow records, including the validated tagged
  response record.

**Step 7 result:** Complete with one documented validation limitation.

- Managed startup creates and reports a protected timestamped diagnostic file.
- Live HTTP response traffic produces structured JSONL with the expected
  client, request, original destination, status and duration fields.
- Query strings, headers, cookies and bodies are excluded.
- Existing mitmdump logs and flow captures continue working.
- Verifier reports are now anchored to the script-root `reports/` directory.
- Shutdown preserves timestamped diagnostic evidence and restores the stopped
  Step 2 base state.
- The addon error hook passed isolated behavior validation, but Safari attempts
  did not reach mitmproxy and therefore did not provide live error-hook
  evidence.

**Step 7 status:** Complete. Blocking, timeout and throttling addons remain
deferred. Step 8 HTTPS work must extend policy enforcement to TCP/443 and
handle QUIC/UDP443 before enabling interception.

Final Step 7 documentation sync:

- Backed up Pi documentation with suffix `20261203-224925`.
- Synced final `APPROACH.md` and `CHANGE_TRACK.md`.
- Initial local/Pi SHA256 matched:
  - `APPROACH.md`:
    `f1f2813c430a320d881415b2dc4ceee0c89444cf78a5a4d967a5b9cdc42f8646`
  - `CHANGE_TRACK.md` before this audit entry:
    `d2b3c139a3c4d559b02c783eb216427f458b0fd49882e21b751077fd390eb9ea`
- This audit entry is included in the final tracker re-sync.
- Documentation sync did not alter service or firewall runtime state.

## Step 8: isolated one-iPhone HTTPS pilot design

**Status:** Local implementation and static validation complete; not deployed.
No Raspberry Pi mutation has occurred.

### Selected scope

The operator selected:

- one dedicated, already authorized iPhone;
- manual transfer of the public mitmproxy CA certificate;
- Safari HTTPS validation only;
- no certificate-pinned application testing in this pilot.

Normal managed startup and portal authorization remain HTTP-only. HTTPS is an
explicit operator action after HTTP authorization succeeds. HTTPS pilot state
is ephemeral and is not restored after managed restart.

### Security boundaries

1. At most one HTTPS pilot client may be active. Enabling another client must
   fail without changing rules.
2. The helper must require existing `WP3_AUTH` authorization and
   `WP3_CAPTIVE` bypass for the selected client.
3. The verified mitmproxy listener on `0.0.0.0:8081` must exist before a
   TCP/443 redirect is added.
4. Redirected original TCP/443 must traverse `WP3_MITM_POLICY` before its
   per-client INPUT accept.
5. Active airgap or domain-block companions must enforce original destination
   TCP/443 as well as TCP/80 before HTTPS is enabled.
6. The selected client's UDP/443 must be rejected before `WP3_AUTH` in an
   owned FORWARD chain so QUIC cannot bypass TCP interception.
7. Existing namespace and host IPv6 default-deny controls must be verified;
   the pilot must not add an IPv6 route, redirect or allow rule.
8. Direct connections from `wlan2` to local port `8081` remain rejected.
9. Revoke, startup rollback and managed shutdown must remove all owned HTTPS
   and QUIC rules before authorization or the proxy process is removed.
10. No pinning bypass, TLS downgrade, CA private-key transfer or CA trust on a
    non-test device is permitted.

### Planned operator interface

Extend `mitmproxy/wp3-mitmproxy-firewall.sh` with dry-run-by-default actions:

```text
enable-https <client-ip> [--apply]
disable-https <client-ip> [--apply]
disable-all-https [--apply]
```

`enable-https` will fail unless:

- managed proxy mode is prepared and active;
- the client is within the WP3 DHCP pool and is currently authorized;
- no different HTTPS pilot client is active;
- the proxy listener is ready;
- TCP/443 policy dispatch and active policy companions are structurally
  valid;
- the owned QUIC chain can be installed before `WP3_AUTH`.

The planned owned rules are:

- a TCP/443 `PREROUTING` hook to `WP3_MITM`;
- one selected-client TCP/443 redirect to port `8081`;
- TCP/443 policy dispatch in `WP3_MITM_INPUT`;
- one selected-client INPUT accept matching conntrack original port `443`;
- `WP3_MITM_QUIC` in `FORWARD`, with one selected-client UDP/443 reject and a
  final `RETURN`.

The existing TCP/80 hook, redirects and accepts remain unchanged.

`disable-https` removes the selected client's TCP/443 redirect, INPUT accept
and UDP/443 reject. When no HTTPS client remains, it also removes the owned
TCP/443 `PREROUTING` hook and `WP3_MITM_QUIC` FORWARD hook/chain. It leaves
managed HTTP routing active.

`disable-all-https` removes every recognized HTTPS pilot rule and is
idempotent. It is required in:

- `wp3-revoke.sh`, before normal authorization removal;
- managed-mode startup rollback;
- managed-mode shutdown, before mitmproxy stops;
- orphan-state verification and recovery guidance.

`sync-http` and `wp3-authorize.sh` must not enable HTTPS. A managed restart
therefore returns to HTTP-only mode and requires a fresh explicit
`enable-https` action.

### Planned policy companion changes

`WP3_AIRGAP_PROXY` will gain original-destination TCP/443 allow entries for
each allowed address and a final original-port-443 reject.

`WP3_DOMAIN_BLOCK_PROXY` will gain original-destination TCP/443 rejects for
each blocked address.

The policy scripts must continue to be valid when managed proxy mode is
stopped. Managed startup must synchronize the companion into
`WP3_MITM_POLICY`, while HTTPS remains disabled until explicitly selected.

### CA handling plan

1. Start managed HTTP mode once so mitmproxy creates or reuses its stable CA
   under `mitmproxy/.state/conf/`.
2. Verify the public CA certificate's subject, validity and SHA-256
   fingerprint.
3. Copy only the public certificate to the operator workstation and transfer
   it manually to the dedicated iPhone.
4. Never transfer `mitmproxy-ca.pem`, a PKCS#12 bundle or any file containing
   the CA private key.
5. On the iPhone, install the downloaded profile and explicitly enable full
   trust under Certificate Trust Settings.
6. Record the displayed certificate fingerprint used for the pilot.
7. After HTTPS rollback, disable trust and remove the profile from the iPhone.
8. Confirm direct HTTPS still works after profile removal.

No certificate file will be exposed through the captive portal or a new web
server for this pilot.

### Planned implementation sequence

Local implementation, with no Raspberry Pi mutation:

1. Extend strict firewall parsing and validation for the optional TCP/443 and
   UDP/443 structures.
2. Add the three HTTPS actions and one-client invariant.
3. Extend airgap and domain-block proxy companions to TCP/443.
4. Add HTTPS cleanup to revoke, startup rollback and managed shutdown.
5. Extend `wp3-verify.sh` with inactive-state orphan detection and active-pilot
   structural checks.
6. Update operator documentation.
7. Run Bash syntax, existing local checks and focused rule-shape tests.

Raspberry Pi deployment requires a separate approval:

1. Capture a fresh stopped-state baseline.
2. Back up every target file with one timestamp suffix.
3. Deploy files only; do not start WP3 or change firewall rules.
4. Verify modes, local/Pi hashes and remote Bash syntax.
5. Confirm the stopped Step 2 runtime remains unchanged.

Runtime mutation requires another separate approval:

1. Start normal managed HTTP mode.
2. Authorize only `172.16.0.124`.
3. Confirm HTTP diagnostics and full verifier baseline.
4. Generate/reuse and manually transfer only the public CA certificate.
5. Install the profile and enable full trust on the dedicated iPhone.
6. Preview `enable-https 172.16.0.124`.
7. Apply the HTTPS pilot rules.
8. Verify exact counters and structure before browsing.

### Planned runtime validation

1. Load a tagged non-pinned HTTPS URL in Safari and require:
   - a successful trusted page load;
   - a mitmdump TCP/443 flow for client `172.16.0.124`;
   - one diagnostic record with scheme `https`, original destination port
     `443`, expected hostname/path and no query value.
2. Exercise a known HTTP/3-capable Safari destination and require:
   - the selected-client UDP/443 reject counter to increase;
   - the TCP/443 redirect counter to increase;
   - the page to succeed through mitmproxy after TCP fallback.
3. With airgap active, require an allowed HTTPS destination to reach
   mitmproxy and a prohibited HTTPS destination to be rejected before proxy
   acceptance.
4. After airgap rollback, enable domain blocking and require blocked HTTPS to
   be rejected before proxy acceptance while an unblocked HTTPS destination
   still reaches mitmproxy.
5. Verify the namespace has no usable client IPv6 egress and that host and
   namespace IPv6 default-deny rules remain intact. An IPv6-literal Safari
   attempt must fail without appearing in mitmproxy.
6. Run the extended verifier and require zero failures.
7. Apply `disable-https 172.16.0.124` and require:
   - no TCP/443 redirect or INPUT accept;
   - no selected-client UDP/443 reject;
   - no orphan TCP/443 or QUIC hooks;
   - direct Safari HTTPS recovery;
   - HTTP proxy routing remains active.
8. Disable CA trust and remove the CA profile from the iPhone, then confirm
   direct HTTPS still succeeds.
9. Revoke the client and confirm no HTTPS/QUIC rule survives.
10. Run final integrated shutdown and require the stopped Step 2 base state.

Safari is the only application-level TLS validation in this pilot. Pinned-app
failure behavior remains a future, separately approved test; no pinning bypass
will be attempted.

### Rollback order

1. Remove all HTTPS TCP/443 redirects.
2. Remove all HTTPS INPUT accepts.
3. Remove all selected-client UDP/443 rejects and the owned QUIC chain/hook.
4. Verify no TCP/443 or UDP/443 pilot rule remains.
5. Keep managed HTTP running if only the HTTPS pilot is being rolled back.
6. For full shutdown, remove HTTP routing, stop mitmproxy and unprepare mode in
   the existing safe order.
7. Disable full trust and remove the CA profile from the iPhone.
8. If deployment itself must be reverted, restore the timestamped script
   backups only after runtime rules are clean, then re-run syntax and stopped
   base-state verification.

### Approval gates

No Raspberry Pi action is authorized by this design entry.

Local repository implementation was approved separately and is recorded
below. Deployment and runtime testing remain separate mutation plans and each
requires explicit operator approval.

### Local implementation completed

The approved local-only implementation changed:

- `mitmproxy/wp3-mitmproxy-firewall.sh`
  - added dry-run-by-default `enable-https`, `disable-https` and
    `disable-all-https`;
  - added one-client TCP/443 redirect and conntrack-original-port INPUT
    acceptance;
  - added a second policy dispatch for original TCP/443 before all client
    accepts;
  - added strict matching of the TCP/443 redirect, INPUT accept and UDP/443
    reject to one authorized client;
  - added `WP3_MITM_QUIC` ahead of `WP3_AUTH`;
  - rejects pilot-client UDP/443 with `icmp-port-unreachable`;
  - requires the managed-mode marker and ready listener before HTTPS enable;
  - requires active airgap/domain proxy rules to have paired TCP/80 and
    TCP/443 original-destination entries;
  - removes optional HTTPS and QUIC infrastructure when no pilot remains;
  - keeps `sync-http` HTTP-only.
- `wp3-enable-airgap.sh`
  - added TCP/443 twins for every allowed original destination and for the
    final proxy reject.
- `wp3-block-domains.sh`
  - added TCP/443 twins for every blocked original destination.
- `mitmproxy/wp3-mitmproxy-mode.sh`
  - removes all HTTPS pilot state during startup rollback and before managed
    stop removes HTTP routing or stops mitmproxy.
- `wp3-revoke.sh`
  - detects and removes client HTTPS/QUIC state before HTTP and authorization
    removal.
- `wp3-start.sh` and `wp3-stop.sh`
  - recognize orphaned `WP3_MITM_QUIC` and TCP/443 hook state.
- `wp3-verify.sh`
  - reports inactive-mode QUIC chains and TCP/443 hooks as failures.
- `mitmproxy/APPROACH.md` and `mitmproxy/README.md`
  - document local implementation status, commands and trust boundaries.

Local validation:

- Bash syntax passed for all changed shell scripts.
- Git whitespace validation passed.
- Focused static rule-shape assertions passed for:
  - HTTPS command registration;
  - TCP/443 original-destination matching;
  - owned QUIC chain registration;
  - managed cleanup integration;
  - airgap/domain TCP/443 twins;
  - revoke cleanup;
  - inactive-state verifier coverage.
- ShellCheck was not available locally, so no ShellCheck result is claimed.

No SSH connection, Raspberry Pi file deployment, firewall mutation, service
start, CA transfer or client trust change occurred during local
implementation.

**Next gate:** Present the exact Raspberry Pi file-deployment plan and obtain
separate approval before copying any file to the Pi.

### Raspberry Pi file deployment completed

The operator approved file deployment only. Service startup, firewall
mutation, CA transfer and iPhone trust changes were not authorized.

Pre-deployment evidence:

- The operator captured the stopped-state baseline:
  `/home/******/wifipumpkin3/baseline/current-20261203-232203`.
- Automated remote baseline capture could not obtain sudo because the Pi has
  no remote askpass helper. No authentication bypass was attempted.
- The operator ran the baseline interactively and confirmed success.

Deployment evidence:

- Deployment suffix: `20261203-232255`.
- Created timestamped `cp -p` backups for all 11 target files.
- Staged the 11 files under private directory
  `mitmproxy/.state/deploy-step8-20261203-232255`.
- Local and staged SHA-256 hashes matched before replacement.
- Installed documentation as mode `0644`.
- Installed shell scripts as mode `0755`.
- Remote Bash syntax validation passed for all deployed shell scripts.
- Staged and installed files matched byte-for-byte.
- Local and final Pi SHA-256 hashes matched for all 11 files.
- Managed-mode marker, PID file and current-run metadata were absent.

The operator completed the sudo-only stopped-state firewall check:

- `WP3_MITM` contains only:
  - `-N WP3_MITM`
  - `-A WP3_MITM -j RETURN`
- `WP3_MITM_INPUT` is absent.
- `WP3_MITM_POLICY` is absent.
- `WP3_MITM_QUIC` is absent.
- The TCP/443 `PREROUTING` hook to `WP3_MITM` is absent.
- Port `8081` has no listener.

An initially supplied nested-quote verification command failed in the shell
parser and performed no check or mutation. It was replaced with four simple,
read-only commands whose output established the state above.

**Step 8 deployment result:** Passed. Files are deployed while the Raspberry
Pi remains in the stopped Step 2 base state. Timestamped backups remain
available. No runtime HTTPS rule has been enabled.

**Next gate:** Present the runtime mutation and rollback commands and obtain
separate approval before starting WP3 or mitmproxy, transferring the public CA
certificate, trusting it on the iPhone or enabling any HTTPS/QUIC rule.

### Runtime preparation Stage A completed

The operator separately approved HTTP-only runtime preparation. This approval
did not include CA transfer/trust or HTTPS/QUIC rule enablement.

Runtime preparation evidence:

- `wp3-start.sh mitmproxy` completed successfully.
- WP3 reported managed `mitmproxy` mode.
- Host isolation infrastructure was not modified.
- Dedicated iPhone `172.16.0.124` completed captive-portal authorization.
- HTTP browsing succeeded.
- Current managed-run files:
  - mitmdump log: `mitmdump-20261203-232927.log`;
  - flow capture: `mitmdump-20261203-232927.flows`;
  - diagnostic log: `diagnostic-20261203-232927.jsonl`.

Public CA metadata inspection:

- Inspected only `mitmproxy-ca-cert.pem`; no private-key file was read or
  copied.
- File mode: `0644`; owner/group: runtime user/group; size: 1,172 bytes.
- Subject and issuer: `CN=mitmproxy, O=mitmproxy`.
- Valid from `Nov 30 22:56:45 2026 GMT`.
- Valid until `Nov 27 22:56:45 2036 GMT`.
- SHA-256 fingerprint:
  `63:B7:AD:EC:20:0B:4C:1F:50:89:04:29:AC:C3:D8:A9:6B:6B:4A:81:CD:6A:6B:C5:F8:7A:32:2A:4A:ED:59:CD`.

HTTP-only verification:

- Verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-233204.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- `WP3_MITM` contains only the authorized client's TCP/80 redirect and final
  `RETURN`.
- `WP3_MITM_INPUT` contains:
  1. TCP/80 original-destination policy dispatch;
  2. TCP/443 original-destination policy dispatch;
  3. the authorized client's TCP/80 accept;
  4. direct port `8081` rejection;
  5. final `RETURN`.
- No client TCP/443 INPUT accept exists.
- No TCP/443 `PREROUTING` hook or redirect exists.
- `WP3_MITM_QUIC` is absent.

**Stage A result:** Passed. Managed HTTP remains active for client
`172.16.0.124`; HTTPS remains disabled.

**Next gate:** Obtain separate approval to copy only the public CA certificate
to the operator workstation for manual transfer to the dedicated iPhone.
Installing/enabling trust on the iPhone and enabling HTTPS rules remain
separate actions.

### Public CA copy completed

The operator separately approved copying only the public CA certificate to the
operator workstation.

Pre-copy verification:

- Source: `mitmproxy/.state/conf/mitmproxy-ca-cert.cer`.
- The source is a PEM X.509 public certificate.
- Subject: `CN=mitmproxy, O=mitmproxy`.
- Source X.509 SHA-256 fingerprint matched the previously inspected public
  PEM:
  `63:B7:AD:EC:20:0B:4C:1F:50:89:04:29:AC:C3:D8:A9:6B:6B:4A:81:CD:6A:6B:C5:F8:7A:32:2A:4A:ED:59:CD`.

Copy evidence:

- Copied only `mitmproxy-ca-cert.cer`.
- Destination:
  `/Users/prabalbiswas/.copilot/session-state/52a6c22f-3585-4538-b0b3-b3e2870e84ca/files/mitmproxy-ca-cert.cer`.
- Destination mode: `0644`.
- Destination size: 1,172 bytes.
- Source and destination file SHA-256 matched:
  `ac7d9a5c70aee3992a84cb5588e4142ebede290e6aa79cbc168b6f689ac844c0`.
- Destination X.509 metadata and fingerprint matched the source.
- No `mitmproxy-ca.pem`, private key or PKCS#12 file was read or copied.
- The verified public certificate was registered as a session artifact.

Managed HTTP remains active. No CA profile has been installed or trusted on the
iPhone, and no HTTPS or QUIC firewall rule has been enabled.

**Next gate:** Obtain explicit approval for the operator to manually transfer,
install and fully trust this public CA profile on the dedicated iPhone. HTTPS
routing remains a later, separate approval.

### Trusted Safari HTTPS pilot enabled and validated

The operator separately approved:

1. manual installation and full trust of the verified public CA on the
   dedicated test iPhone;
2. an HTTPS enable dry-run;
3. the exact one-client HTTPS/QUIC firewall mutation for `172.16.0.124`.

CA trust:

- The operator transferred `mitmproxy-ca-cert.cer` to the dedicated iPhone.
- The CA profile was installed.
- Full trust was enabled for `CN=mitmproxy, O=mitmproxy`.
- No other client was authorized for CA trust.

Firewall dry-run:

- `enable-https 172.16.0.124` passed.
- It planned only:
  - selected-client TCP/443 redirect to `8081`;
  - original-destination policy before acceptance;
  - selected-client UDP/443 rejection before `WP3_AUTH`.
- The dry-run changed no rules.

Applied firewall structure:

- `enable-https 172.16.0.124 --apply` completed.
- `verify-mode` passed.
- NAT `PREROUTING` order is:
  1. `wlan2` TCP/80 to `WP3_CAPTIVE`;
  2. `wlan2` TCP/80 to `WP3_MITM`;
  3. `wlan2` TCP/443 to `WP3_MITM`.
- `WP3_MITM` contains:
  - selected-client TCP/443 redirect to `8081`;
  - selected-client TCP/80 redirect to `8081`;
  - final `RETURN`.
- `WP3_MITM_INPUT` contains both policy dispatches before both selected-client
  accepts, followed by direct-port rejection and final `RETURN`.
- `WP3_MITM_QUIC` contains:
  - selected-client UDP/443 reject with `icmp-port-unreachable`;
  - final `RETURN`.
- The QUIC hook is FORWARD line 2, before `WP3_AUTH` at line 3.

Live Safari HTTPS validation:

- Safari loaded
  `https://www.example.net/wp3-https-2340?token=must-not-appear`.
- The page loaded without a certificate warning.
- Normal mitmdump logging recorded an HTTP/2 HTTPS request.
- Exactly one diagnostic response record matched:
  - client `172.16.0.124`;
  - host `www.example.net`;
  - scheme `https`;
  - path `/wp3-https-2340`;
  - original destination `104.20.21.8:443`;
  - status `404`;
  - duration `24.302` milliseconds.
- The query value `must-not-appear` was absent from every diagnostic record.
- The full flow capture remained non-empty at 4,489,890 bytes.

Post-enable verification and counters:

- Verifier report:
  `/home/******/wifipumpkin3/reports/wp3-verify-20261203-235322.txt`.
- `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- Selected-client TCP/443 redirect: 243 packets / 15,552 bytes.
- Original-port-443 policy and accept: 3,221 packets / 377 KiB.
- Selected-client UDP/443 reject: 306 packets / 404 KiB.
- Safari succeeded while UDP/443 was rejected, proving QUIC-to-TCP fallback.

IPv6 non-bypass:

- `wlan2` has only a link-local IPv6 address.
- The namespace has no IPv6 default route.
- Namespace IPv6 INPUT, FORWARD and OUTPUT policies are `DROP`.
- Existing veth IPv6 drop rules remain present.
- Safari attempt to
  `https://[2606:4700:4700::1111]/wp3-ipv6-2355` failed with the iPhone
  reporting no Internet connection.
- The IPv6 marker was absent from both mitmdump and diagnostic logs.

**Base HTTPS pilot result:** Passed. HTTPS interception is active only for
authorized client `172.16.0.124`; QUIC and IPv6 do not bypass it.

**Next gate:** Obtain separate approval for an airgap-over-HTTPS regression.
The rollback is `wp3-disable-airgap.sh`; HTTPS pilot routing remains active.

### Airgap-over-HTTPS regression completed

The operator separately approved temporary airgap enablement, allowed/blocked
HTTPS tests, rollback and recovery verification.

Airgap enablement:

- Client: `172.16.0.124`.
- Allowed domain: `www.example.net`.
- Resolved allowed addresses:
  - `104.20.21.8`;
  - `172.66.175.59`.
- `WP3_AIRGAP_PROXY` contained paired TCP/80 and TCP/443 original-destination
  returns for both addresses.
- It contained paired final original-port-80 and original-port-443 rejects.
- `WP3_MITM_POLICY` dispatched first to `WP3_AIRGAP_PROXY`, then returned.
- Managed firewall verification passed.

Airgap behavior:

- Allowed URL:
  `https://www.example.net/wp3-airgap-allowed-0001`.
- Safari loaded it without a certificate warning.
- Exactly one diagnostic record showed:
  - host `www.example.net`;
  - scheme `https`;
  - original destination `104.20.21.8:443`;
  - status `404`.
- Prohibited URL:
  `https://www.example.org/wp3-airgap-blocked-0001`.
- Safari reported that the server stopped responding.
- The prohibited marker was absent from both mitmdump and diagnostic logs,
  proving rejection before proxy acceptance.

Airgap rollback:

- `wp3-disable-airgap.sh` completed.
- `WP3_AIRGAP` and `WP3_AIRGAP_PROXY` are absent.
- `WP3_MITM_POLICY` returned to `RETURN` only.
- Managed firewall verification passed.

Recovery investigation:

- Immediate `example.org` displays were not fresh network evidence; tagged
  markers were absent from both proxy logs.
- After Wi-Fi reconnect, HTTPS initially timed out while HTTP and portal
  access remained healthy.
- Verifier remained `PASS: 17`, `WARN: 0`, `FAIL: 0`.
- Authorization, captive bypass and managed firewall verification remained
  correct.
- Mitmdump showed iOS rejecting generated certificates and repeated
  `mask-h2.icloud.com` failures.
- The iPhone's per-network “Limit IP Address Tracking” setting had become
  enabled. Disabling it restored HTTPS.
- A new, uncached recovery URL was used:
  `https://www.iana.org/wp3-airgap-recovery-0008?nonce=0008`.
- Safari loaded it without a certificate warning.
- Mitmdump recorded the HTTP/2 HTTPS request.
- Exactly one diagnostic record showed:
  - host `www.iana.org`;
  - path `/wp3-airgap-recovery-0008`;
  - original destination `104.18.24.232:443`;
  - status `404`;
  - query omitted.

**Airgap HTTPS result:** Passed. Allowed HTTPS reaches mitmproxy, prohibited
HTTPS is rejected before mitmproxy, and rollback restores uncached HTTPS
access. “Limit IP Address Tracking” must remain off for repeatable iPhone
testing.

**Next gate:** Obtain separate approval for a domain-block-over-HTTPS
regression. Rollback is `wp3-unblock-domains.sh`; HTTPS pilot routing remains
active.

### Domain-block-over-HTTPS regression completed

The operator separately approved temporary domain blocking, blocked/allowed
HTTPS tests, rollback and recovery verification.

The first command attempt ran from the wrong directory:

- `wp3-block-domains.sh` and the firewall helper were not found.
- `WP3_MITM_POLICY` remained `RETURN` only.
- No mutation occurred from that failed attempt.
- The retry used absolute paths.

Domain-block enablement:

- Client: `172.16.0.124`.
- Blocked domain: `www.example.org`.
- Resolved blocked addresses:
  - `104.20.26.136`;
  - `172.66.157.237`.
- `WP3_DOMAIN_BLOCK_PROXY` contained paired TCP/80 and TCP/443
  original-destination rejects for both addresses.
- `WP3_MITM_POLICY` dispatched first to `WP3_DOMAIN_BLOCK_PROXY`, then
  returned.
- Managed firewall verification passed.

Domain-block behavior:

- Blocked URL: `https://www.example.org/b9`.
- Safari failed as expected.
- The blocked path was absent from both mitmdump and diagnostic logs.
- Allowed URL: `https://www.iana.org/a9`.
- Safari loaded it without a certificate warning.
- Exactly one diagnostic record showed:
  - host `www.iana.org`;
  - path `/a9`;
  - original destination `104.18.24.232:443`;
  - status `404`.

Domain-block rollback:

- `wp3-unblock-domains.sh` completed.
- `WP3_DOMAIN_BLOCK` and `WP3_DOMAIN_BLOCK_PROXY` are absent.
- `WP3_MITM_POLICY` returned to `RETURN` only.
- Managed firewall verification passed.
- Recovery URL: `https://www.example.org/r9`.
- Safari loaded it without a certificate warning.
- Exactly one diagnostic record showed:
  - host `www.example.org`;
  - path `/r9`;
  - original destination `172.66.157.237:443`;
  - status `404`.

**Domain-block HTTPS result:** Passed. Blocked HTTPS is rejected before
mitmproxy, unrelated HTTPS remains intercepted, and unblock restores the
blocked domain.

**Next gate:** Obtain separate approval to disable the one-client HTTPS pilot.
This removes TCP/443 redirect/accept and UDP/443 rejection while leaving
managed HTTP active.

### HTTPS pilot firewall rollback completed

The operator separately approved HTTPS/QUIC rule removal and direct-HTTPS
recovery validation.

Firewall rollback:

- `disable-https 172.16.0.124 --apply` completed.
- Managed firewall verification passed.
- `WP3_MITM` retained only the selected-client TCP/80 redirect and final
  `RETURN`.
- The selected-client original-port-443 INPUT accept was removed.
- The TCP/443 `PREROUTING` hook was removed.
- `WP3_MITM_QUIC` was removed.
- Managed HTTP remained active.

Direct HTTPS recovery:

- Safari loaded `https://www.iana.org/d10`.
- The `/d10` marker was absent from both mitmdump and diagnostic logs,
  confirming that HTTPS no longer traversed mitmproxy.

### CA rollback exception

The operator approved disabling full trust and removing the iPhone profile,
but then explicitly chose not to remove it.

Final client trust state:

- The mitmproxy profile remains installed.
- Full trust remains enabled.
- Direct HTTPS remains functional because TCP/443 proxy routing is disabled.
- The verified public certificate artifact remains on the operator
  workstation.

This is an intentional rollback exception. The dedicated iPhone will continue
to trust certificates issued by this mitmproxy CA until the operator disables
full trust or removes the profile. No non-test device should install or trust
this CA.

**Next gate:** Obtain separate approval to revoke client `172.16.0.124` and
run integrated `wp3-stop.sh`. Final stopped-state checks must confirm no HTTP,
HTTPS, QUIC or policy runtime state remains.

### Final revocation and integrated shutdown completed

The operator separately approved client revocation and integrated shutdown.

- `wp3-revoke.sh 172.16.0.124` completed successfully.
- `wp3-stop.sh` completed successfully.
- Before-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261204-091632`.
- After-stop baseline:
  `/home/******/wifipumpkin3/baseline/current-20261204-091653`.

Final stopped-state verification:

- Managed-mode marker is absent.
- Mitmdump PID file is absent.
- Current-run metadata is absent.
- Port `8081` has no listener.
- `WP3_MITM_INPUT` is absent.
- `WP3_MITM_POLICY` is absent.
- `WP3_MITM_QUIC` is absent.
- `WP3_AIRGAP` and `WP3_AIRGAP_PROXY` are absent.
- `WP3_DOMAIN_BLOCK` and `WP3_DOMAIN_BLOCK_PROXY` are absent.
- `WP3_MITM` contains only `RETURN`.
- Client `172.16.0.124` authorization is absent.
- Client `172.16.0.124` captive bypass is absent.
- `wlan2` remains inside `wp3-ns`, `NO-CARRIER`, operationally down.
- Network isolation infrastructure remains preserved.

**Step 8 result:** Complete with one explicit client-trust exception.

- One-client Safari HTTPS interception passed.
- Diagnostic privacy and full flow capture passed.
- QUIC-to-TCP fallback and IPv6 non-bypass passed.
- Airgap and domain-block original-destination enforcement passed for
  redirected HTTPS.
- HTTPS-only rollback restored direct HTTPS.
- Revocation and integrated shutdown restored the stopped Step 2 base state.
- Certificate-pinned application testing and pinning bypass remain deferred.
- The dedicated iPhone still has the mitmproxy profile installed with full
  trust enabled by explicit operator choice. This trust must be disabled or
  the profile removed when the operator is ready to close that exception.

Final documentation sync:

- The first post-shutdown SSH sync attempt timed out before deployment.
- Read-only hash comparison proved all three Pi documents still had their
  previous hashes, so no partial sync was assumed.
- Connectivity recovered without modifying runtime state.
- Backed up `APPROACH.md`, `README.md` and `CHANGE_TRACK.md` with suffix
  `20261204-092209`.
- Staged documentation hashes matched local files.
- Installed documentation as mode `0644`.
- Final local/Pi SHA-256 matched:
  - `APPROACH.md`:
    `27f4bc9f1263c4b23075ba418997c5944f1d3e79a1a342b00652800fe10ab514`;
  - `README.md`:
    `6bcf70dd31c4d60ad2b371faca84bd320b265f58d2f045cb5bf36a85caa392b1`;
  - `CHANGE_TRACK.md` before this final audit entry:
    `a72138919d1d83ec53db92575e62182ceade252c1cb64b01869f1e4e0fa8acb7`.
- The private final-document staging directory was removed.

## Step 9: automatic multi-client HTTP and HTTPS

**Status:** Local implementation and validation complete. No Step 9 Raspberry
Pi mutation has occurred.

### Selected behavior

The operator selected:

- `wp3-start.sh mitmproxy` prepares both HTTP and HTTPS interception;
- every device receives both redirects automatically after successful captive
  portal authorization;
- unauthorized devices remain captive and are not HTTPS-intercepted;
- the same public WP3 mitmproxy CA is installed and fully trusted manually on
  every test phone;
- airgap and domain-block controls remain limited to one selected client at a
  time.

Any authorized phone that does not trust the WP3 CA will have working HTTP but
will reject intercepted HTTPS certificates. Automatic interception therefore
requires CA provisioning to be an operator prerequisite for every test phone.

### Planned firewall model

Replace the one-client HTTPS invariant with a set-based multi-client invariant.
For every HTTPS-enabled authorized client, the following three rules must
exist for the same address:

1. TCP/443 redirect in `WP3_MITM`;
2. conntrack-original-port-443 accept in `WP3_MITM_INPUT`;
3. UDP/443 reject in `WP3_MITM_QUIC`.

The set of client addresses in all three rule groups must be identical. Every
address must also have matching `WP3_AUTH` authorization and
`WP3_CAPTIVE` bypass.

Shared infrastructure remains singular:

- one TCP/443 `PREROUTING` hook to `WP3_MITM`;
- one `WP3_MITM_QUIC` chain;
- one FORWARD hook to `WP3_MITM_QUIC` before `WP3_AUTH`;
- one final `RETURN` in `WP3_MITM_QUIC`.

The shared TCP/443 and QUIC infrastructure is created when the first client is
enabled and removed after the final client is disabled.

### Planned operator and lifecycle actions

Add composite dry-run-by-default firewall actions:

```text
enable-client <client-ip> [--apply]
disable-client <client-ip> [--apply]
sync-clients [--apply]
disable-all-clients [--apply]
```

`enable-client`:

1. validates authorization, captive bypass, listener readiness and policy
   structure;
2. enables HTTP;
3. enables HTTPS and UDP/443 rejection;
4. verifies both protocols;
5. removes any rules added by this invocation if either protocol fails.

`disable-client` removes HTTPS/QUIC state first, then HTTP state.

`sync-clients`:

1. removes proxy rules for clients no longer authorized;
2. enables HTTP and HTTPS for every currently authorized client;
3. verifies exact equality among authorized, HTTP redirect/accept and HTTPS
   redirect/accept/QUIC client sets;
4. fails and reports the inconsistent client if synchronization cannot
   complete.

`disable-all-clients` removes HTTPS/QUIC state first, then every HTTP client
rule.

Existing protocol-specific actions remain available for diagnostics and
targeted recovery.

### Planned integration changes

- `wp3-authorize.sh`
  - after normal authorization, call `enable-client`;
  - if either HTTP or HTTPS setup fails, remove all proxy rules added for the
    client and roll back its authorization/captive bypass.
- `wp3-revoke.sh`
  - use `disable-client` before removing authorization.
- `mitmproxy/wp3-mitmproxy-mode.sh`
  - call `sync-clients` during managed startup;
  - call `disable-all-clients` during startup rollback and stop.
- `wp3-start.sh`
  - retain the same `mitmproxy` argument;
  - report that authorized clients receive HTTP+HTTPS interception.
- `wp3-verify.sh`
  - verify multi-client set equality and shared hook ordering through the
    firewall helper;
  - retain inactive-state orphan checks.

### Policy behavior

Airgap and domain blocking remain mutually exclusive and target one selected
client at a time.

For that selected client:

- forwarded HTTP and HTTPS remain governed by the existing policy chain;
- redirected HTTP and HTTPS continue through the paired original-destination
  proxy companion before acceptance;
- all other authorized clients remain intercepted but are not subject to the
  selected client's airgap/domain policy.

### Failure and rollback behavior

- A missing or untrusted client CA is a client provisioning failure, not a
  reason to bypass HTTPS interception silently.
- Authorization must not report success if automatic proxy rule setup fails.
- Managed startup must fail explicitly if an existing authorized client
  cannot receive a consistent HTTP+HTTPS rule set.
- Startup rollback removes all client HTTPS/QUIC rules before HTTP rules,
  stops mitmproxy and unprepares mode.
- Integrated stop removes all client rules before stopping mitmproxy.
- Portal-only startup continues to reject orphaned proxy state.

### Planned validation

Local validation:

1. Bash syntax and Git whitespace.
2. Focused rule-shape assertions.
3. Multi-client set comparison tests for:
   - zero clients;
   - one client;
   - two authorized clients;
   - mismatched redirect/accept/QUIC sets;
   - revoke one of two clients;
   - remove final client and shared hooks.

Raspberry Pi deployment requires separate approval and will occur while WP3 is
stopped.

Runtime validation requires another separate approval:

1. start `wp3-start.sh mitmproxy`;
2. authorize a first CA-provisioned phone and verify automatic HTTP+HTTPS;
3. authorize a second CA-provisioned phone and verify automatic HTTP+HTTPS;
4. confirm unauthorized devices remain captive;
5. apply one selected-client policy and prove the second client is unaffected;
6. revoke one phone and prove the other remains intercepted;
7. revoke the final phone and verify shared HTTPS/QUIC hooks are removed;
8. perform integrated shutdown and verify the stopped Step 2 base state.

### Approval gates

No Raspberry Pi action is authorized by this design.

The next approval covers local repository implementation only. File
deployment and runtime testing each require separate explicit approval.

### Local implementation completed

The approved local Step 9 implementation is complete. No Raspberry Pi command,
file deployment or runtime mutation was performed.

Implemented changes:

- `mitmproxy/wp3-mitmproxy-firewall.sh`
  - replaced the one-client HTTPS restriction with exact multi-client set
    validation;
  - rejects duplicate rules even when unique client-address sets match;
  - creates shared TCP/443 and QUIC infrastructure for the first client and
    removes it after the final client;
  - added dry-run-by-default `enable-client`, `disable-client`,
    `sync-clients` and `disable-all-clients` actions;
  - keeps protocol-specific actions for diagnostics and recovery;
  - verifies equality among authorized, HTTP redirect/accept, HTTPS
    redirect/accept and QUIC-reject client sets.
- `wp3-authorize.sh`
  - atomically enables HTTP and HTTPS while managed mode is active;
  - rolls back newly added authorization state when proxy enablement fails;
  - preserves portal-only authorization messaging and behavior.
- `wp3-revoke.sh`
  - uses composite client disable before authorization removal.
- `mitmproxy/wp3-mitmproxy-mode.sh`
  - synchronizes both protocols at startup;
  - removes all HTTPS/QUIC state before HTTP during rollback and stop.
- `wp3-start.sh`
  - reports protected per-client HTTP+HTTPS managed mode.
- `mitmproxy/README.md` and `mitmproxy/APPROACH.md`
  - document automatic authorized-client interception, manual per-phone CA
    trust, one-selected-client policy scope and lifecycle recovery actions.

Local validation:

- Bash syntax passed for every `mitmproxy/*.sh` and `wp3-*.sh` script.
- `git diff --check` passed.
- ShellCheck was not installed and therefore was not run.
- Focused synthetic assertions passed for:
  - zero HTTPS clients;
  - one HTTPS client;
  - two HTTPS clients;
  - mismatched redirect/accept/QUIC sets;
  - duplicate HTTPS rules;
  - removal of one of two clients while retaining shared hooks;
  - removal of the final client and shared TCP/443/QUIC infrastructure;
  - exact authorized/HTTP/HTTPS/QUIC active-mode set equality;
  - equal duplicate rules across every active-mode rule group;
  - authorization, revocation, startup, rollback and stop composite-action
    integration;
  - HTTP-before-HTTPS enable ordering and HTTPS-before-HTTP removal ordering.

**Local Step 9 result:** Passed.

**Next gate:** Obtain separate approval before deploying Step 9 files to the
Raspberry Pi. Runtime multi-phone validation remains a later, separately
approved gate.

### Step 9 deployment and one-phone runtime validation

The operator approved Step 9 deployment and phone validation.

Pre-deployment evidence:

- stopped-state check reported the managed mode marker and PID file absent;
- read-only baseline:
  `/home/******/wifipumpkin3/baseline/current-20261204-102522`;
- staged files matched the locally validated SHA-256 hashes;
- previous targets were preserved under:
  `/home/******/wifipumpkin3/.step9-backup-20261204-102522`.

Deployment:

- installed and Pi-side syntax-checked:
  - `mitmproxy/wp3-mitmproxy-firewall.sh`;
  - `mitmproxy/wp3-mitmproxy-mode.sh`;
  - `wp3-authorize.sh`;
  - `wp3-revoke.sh`;
  - `wp3-start.sh`;
  - `mitmproxy/README.md`;
  - `mitmproxy/APPROACH.md`;
  - `mitmproxy/CHANGE_TRACK.md`;
- refreshed `/usr/local/sbin/wp3-authorize`;
- installed authorizer SHA-256:
  `6b3117e1e7fcd024a5a83f2210a5438894f668429b94676f57415d50cec177b9`;
- managed zero-client startup passed;
- startup baselines:
  - before the first start:
    `/home/******/wifipumpkin3/baseline/current-20261204-102722`;
  - after the first start:
    `/home/******/wifipumpkin3/baseline/current-20261204-102754`.

The first portal authorization exposed one tightly coupled Step 9 defect. The
portal retained a five-second subprocess deadline while composite HTTP+HTTPS
authorization took 6.08 seconds. The portal returned HTTP 500 even though the
root helper continued and completed authorization.

Focused correction:

- added `AUTH_TIMEOUT_SECONDS = 30` in `wp3-portal.py`;
- retained explicit failure reporting and the existing subprocess exception
  path;
- local Python syntax and Git whitespace checks passed;
- deployed `wp3-portal.py` SHA-256:
  `2c9b3bab9636d91aa1706458f9f042fe7644af0e4b257c2c751e04327c17725c`;
- performed integrated stop/start so the portal loaded the corrected code;
- after-restart baseline:
  `/home/******/wifipumpkin3/baseline/current-20261204-105324`.

One-phone runtime evidence for `172.16.0.124`:

- captive-portal authorization returned its success page;
- automatic composite authorization enabled HTTP and HTTPS;
- Safari and other device HTTPS traffic loaded with the mitmproxy-generated
  certificate rooted in the trusted WP3 mitmproxy CA;
- the current diagnostic log contained 22 HTTP and 204 HTTPS records;
- HTTP evidence included original destination port 80;
- HTTPS evidence included original destination port 443;
- diagnostic query-value check passed: `must-not-appear` was absent;
- flow capture was non-empty;
- `wp3-verify.sh` passed:
  - PASS: 17;
  - WARN: 0;
  - FAIL: 0;
  - report:
    `/home/******/wifipumpkin3/reports/wp3-verify-20261204-110344.txt`.

Firewall evidence:

- `WP3_MITM` contains one TCP/443 redirect and one TCP/80 redirect for
  `172.16.0.124`, followed by `RETURN`;
- `WP3_MITM_INPUT` contains paired original-port-80 and original-port-443
  policy dispatch, paired client accepts, direct-port rejection and final
  `RETURN`;
- `WP3_MITM_QUIC` contains one client UDP/443 rejection and final `RETURN`;
- NAT PREROUTING ordering is:
  1. `WP3_CAPTIVE` TCP/80;
  2. `WP3_MITM` TCP/80;
  3. `WP3_MITM` TCP/443;
- FORWARD evaluates `WP3_MITM_QUIC` before `WP3_AUTH`.

**One-phone Step 9 result:** Passed after the portal timeout correction.

Multi-phone simultaneous set equality and one-selected-client policy isolation
remain untested at runtime because only one phone participated in this
validation.

### Step 9 authorization latency optimization

The operator reported that portal authorization felt slow. Measurement showed:

- original composite authorization: 6.08 seconds;
- portal timeout before the focused fix: 5 seconds;
- corrected portal timeout ceiling: 30 seconds.

The 30-second value is a failure ceiling, not an intentional delay. Runtime
cost came from repeated full firewall scans in the separate HTTP and HTTPS
subcommands plus the final composite verification.

The approved optimization preserves atomic behavior:

1. perform one shared validation of client, captive, owned-rule, authorization,
   mode, policy, marker and listener state;
2. run HTTP and HTTPS mutation paths in isolated internal subshells while
   suppressing their redundant full scans;
3. run one complete active-mode equality and duplicate-rule verification;
4. retain the existing protocol rollback paths on any failure.

Validation and deployment:

- Bash syntax and Git whitespace checks passed;
- a focused call-trace assertion proved:
  - one shared preflight;
  - HTTP before HTTPS;
  - both protocol paths in composite mode;
  - one final active-mode verification;
- optimized firewall helper SHA-256:
  `bbe15e2d9d1ec9cbde0e4d4ce53bce5fe0f8629573ffdb0795a34753d24bc79d`;
- previous helper backup:
  `/home/******/wifipumpkin3/.step9-opt-backup-20261204-111500`.

Measured Pi results:

- warm/idempotent authorization: 3.87 seconds;
- true cold authorization after complete revoke: 4.49 seconds;
- cold output confirmed fresh HTTP and HTTPS enablement;
- the operator accepted the approximately 4.5-second cold path in preference
  to weakening integrity checks or undertaking a larger rule-cache redesign;
- final verifier:
  - PASS: 17;
  - WARN: 0;
  - FAIL: 0;
  - report:
    `/home/******/wifipumpkin3/reports/wp3-verify-20261204-112920.txt`.

Managed HTTP+HTTPS mode remains running by operator choice with
`172.16.0.124` authorized.

### Pre-release documentation reconciliation

Before the release commit, the operator requested a documentation audit with
emphasis on airgap, domain blocking and DNS outage behavior.

Updated current operator documentation:

- `AIRGAP_ALLOWLIST.md`
  - documents both `WP3_AIRGAP` and `WP3_AIRGAP_PROXY`;
  - covers forwarded and redirected TCP/80/TCP/443 enforcement;
  - includes dispatcher verification and complete companion cleanup.
- `DOMAIN_BLOCKING.md`
  - documents both `WP3_DOMAIN_BLOCK` and
    `WP3_DOMAIN_BLOCK_PROXY`;
  - covers original-destination HTTP/HTTPS rejection;
  - includes dispatcher verification and complete companion cleanup.
- `DNS_OUTAGE_TESTING.md`
  - documents portal-only INPUT position 1 and managed-mode position 2 after
    `WP3_MITM_INPUT`;
  - documents FORWARD ordering before QUIC, isolation and authorization;
  - clarifies DoH and managed UDP/443 behavior.
- top-level `README.md` and `WP3_CONFIG.md`
  - document automatic authorized-client HTTP+HTTPS interception;
  - include managed startup/stop and policy ownership;
  - link the three policy runbooks.
- `mitmproxy/README.md` and `mitmproxy/APPROACH.md`
  - present current Step 9 behavior before retaining phased Step 1-8 history;
  - replace current-flow HTTP-only and optional-pilot descriptions with the
    validated multi-client design.

Documentation validation:

- implementation-to-document policy assertions passed;
- relative Markdown links passed;
- `git diff --check` passed;
- historical Step 1 and Step 8 sections remain intentionally labeled as
  historical evidence rather than being rewritten as current behavior.

### Manual test scenario catalog

The pre-release documentation set now includes `TEST_SCENARIOS.md`, a
traceable manual catalog for:

- portal-only and managed mitmproxy baselines;
- automatic HTTP and HTTPS interception, CA trust and QUIC fallback;
- Google, Cloudflare, combined and total conventional DNS outages;
- VPN startup and active-VPN DNS failure behavior;
- forwarded and proxied domain blocking;
- forwarded and proxied airgap enforcement;
- client isolation, policy replacement and mutual exclusion;
- revoke, stop/start, optional-policy persistence and final cleanup.

Every scenario defines an objective, procedure, expected result and cleanup
condition. The catalog also defines evidence requirements, a reusable test
record, consistent verdicts and a minimum release-acceptance subset.

Cross-links were added to:

- `README.md`;
- `AIRGAP_ALLOWLIST.md`;
- `DOMAIN_BLOCKING.md`;
- `DNS_OUTAGE_TESTING.md`;
- `mitmproxy/README.md`.

This is a repository documentation change only. The catalog has not yet been
copied to the Raspberry Pi, and its manual runtime scenarios have not all been
executed.

## Step 10: live per-client and per-host throttle profiles

**Status:** Local implementation and validation complete. No Step 10
Raspberry Pi mutation has occurred.

### Selected behavior

The operator selected:

- named `regular`, `slow`, `degraded`, and `offline` profiles;
- exact client IPv4 plus exact host matching;
- live CLI updates without a mitmproxy restart;
- strict refusal of invalid initial configuration;
- packet termination for the `offline` profile;
- a later, separate operator dashboard;
- a later, separate bounded and redacted body-capture phase.

Profile values:

| Profile | Latency | Download | Upload |
|---|---:|---:|---:|
| `regular` | 0 ms | Unlimited | Unlimited |
| `slow` | 1000 ms | 512 Kbit/s | 256 Kbit/s |
| `degraded` | 3000 ms | 128 Kbit/s | 64 Kbit/s |
| `offline` | Terminate | N/A | N/A |

### Local implementation

- `mitmproxy/addons/wp3_profiles.py`
  - defines the strict versioned schema, profiles, normalization, matching,
    and body-size delay calculations;
  - rejects non-WP3 IPv4 clients, wildcard or malformed hosts, unknown fields,
    unsupported profiles, and duplicate client/host keys.
- `mitmproxy/addons/wp3_throttle.py`
  - uses asynchronous request/response hooks;
  - adds one profile latency before the upstream request;
  - adds buffered-body upload/download completion delay;
  - terminates matching `offline` flows;
  - reloads valid atomic updates and retains the last valid rules after an
    invalid external live replacement.
- `mitmproxy/wp3-mitmproxy-rules.py`
  - provides `profiles`, `list`, `validate`, `set`, `remove`, and `clear`;
  - keeps mutations dry-run by default;
  - serializes writers, flushes temporary files, and atomically replaces the
    rules file;
  - preserves mode and ownership when invoked through `sudo`.
- `mitmproxy/wp3-mitmproxy-control.sh`
  - creates an empty `0640` rules file for the runtime user;
  - validates it as that user before starting mitmproxy;
  - loads the throttle addon and exports `THROTTLE_RULES`.
- `THROTTLING.md` and `TEST_SCENARIOS.md`
  - document the operator contract and THR-01 through THR-06.

### Local validation

- 15 Python unit tests passed for:
  - strict parsing and normalization;
  - duplicate, wildcard, unknown-field, and client-network rejection;
  - exact client/host matching and isolation;
  - profile delay calculations;
  - asynchronous request, response, unmatched-client, and offline hooks.
- Atomic CLI set, validate, list, remove, and revalidate passed against a
  temporary rules file.
- Python and Bash syntax checks passed.

### Limitation

Bandwidth profiles delay buffered HTTP messages according to body size. They
emulate deterministic completion time but do not progressively pace packets,
change TCP behavior, or affect non-HTTP protocols. Packet-level shaping
requires a separately designed `tc` phase.

### Next gate

Deployment requires separate operator approval. Runtime validation should
start with an empty rules file, then execute THR-01 through THR-06 on one
CA-provisioned phone before any dashboard or bounded-capture implementation.

### Step 10 deployment and runtime validation

The operator approved Pi deployment and runtime validation.

Pre-deployment state and rollback evidence:

- managed mitmproxy mode was active with PID `4027044`;
- no throttle rules file existed;
- the deployed Git worktree was clean;
- pre-deployment baseline:
  `/home/kali/wifipumpkin3/baseline/current-20261204-142926`;
- timestamped file backup:
  `/home/kali/wifipumpkin3/.step10-backup-20261204-143014`;
- hash-verified staging directory:
  `/home/kali/wifipumpkin3/.step10-stage-20261204-143014`;
- all 13 staged file hashes matched the local validated files.

Deployment:

- integrated stop removed all managed client HTTP/HTTPS/QUIC state before
  stopping mitmproxy and WP3;
- before-stop baseline:
  `/home/kali/wifipumpkin3/baseline/current-20261204-143101`;
- after-stop baseline:
  `/home/kali/wifipumpkin3/baseline/current-20261204-143121`;
- Pi-side Bash and Python syntax checks passed;
- all 15 Python unit tests passed on the Pi;
- neutral managed startup created `throttle-rules.json` as mode `0640`,
  owned by the runtime user, with an empty rules array;
- mitmdump PID `4091596` loaded both `wp3_diagnostic.py` and
  `wp3_throttle.py`;
- the initial mitmdump log contained no addon error or traceback;
- neutral-start baseline:
  `/home/kali/wifipumpkin3/baseline/current-20261204-143344`;
- verifier before phone authorization reported 16 PASS, one expected
  no-authorized-client warning and zero failures:
  `/home/kali/wifipumpkin3/reports/wp3-verify-20261204-143438.txt`.

Runtime evidence:

- phone A: `172.16.0.124`;
- phone B: `172.16.0.148`;
- exact test host: `www.example.net`;
- phone A authorization produced 17 PASS, zero warnings and zero failures;
- THR-01:
  - empty rules preserved intercepted HTTP and HTTPS;
  - HTTP `/b1` completed in 21.853 ms;
  - HTTPS `/b1` completed successfully;
- THR-02:
  - live `slow` reload required no restart;
  - HTTP `/s1` completed in 1021.413 ms;
  - HTTPS `/s1` completed in 1026.505 ms;
- THR-03:
  - replacing `slow` with `degraded` left exactly one rule;
  - HTTPS `/d1` completed in 3028.162 ms;
- THR-04:
  - `offline` terminated matching HTTPS `/o1` flows with
    `Connection killed.`;
  - `www.iana.org` remained available;
  - the phone browser upgraded the typed HTTP URL to HTTPS, so a distinct
    original-port-80 offline kill remains unverified;
  - removing the rule restored HTTPS `/r1`;
- THR-05:
  - phone A HTTPS `/a5` completed in 3021.858 ms under `degraded`;
  - phone B HTTPS `/b5` completed in 22.432 ms on the same host;
  - phone A access to another host remained unaffected;
- THR-06:
  - an invalid external live replacement was rejected once;
  - the addon retained the last valid rule and `/i6` completed in
    3026.368 ms;
  - managed restart refused the invalid JSON with exit 1;
  - startup rollback removed proxy-mode protection and left portal-only mode
    safe;
  - restoring the valid file permitted managed startup;
  - final cleanup atomically cleared all rules.

Final state:

- managed mitmproxy mode is running;
- `throttle-rules.json` is valid, mode `0640`, and contains zero rules;
- the temporary THR-06 valid-file backup was removed;
- the current mitmdump log contains no error or traceback;
- no client is currently authorized after the final restart;
- final verifier reported 16 PASS, the expected no-client warning, and zero
  failures:
  `/home/kali/wifipumpkin3/reports/wp3-verify-20261204-154513.txt`;
- final-start baseline:
  `/home/kali/wifipumpkin3/baseline/current-20261204-154333`.

**Step 10 result:** Deployment passed. THR-01, THR-02, THR-03, THR-05 and
THR-06 passed. THR-04 HTTPS termination, host isolation and recovery passed;
original-port-80 termination remains explicitly unverified because the phone
browser upgraded the HTTP request to HTTPS.

## Step 11: Storage housekeeping

**Status:** Local implementation complete; Raspberry Pi deployment and runtime
validation pending operator approval.

### Objective

Bound growth from full mitmproxy flow captures, normal logs, privacy-limited
diagnostics, verifier reports and baselines without risking the active proxy
run, CA material, runtime configuration or deployment backups.

### Repository changes

- Added `wp3-housekeeping.sh`:
  - dry-run by default and mutation only with `--apply`;
  - retains the active mitmproxy run plus five completed run timestamps;
  - treats each run's normal log, `.flows` capture and diagnostic JSONL as one
    timestamp group;
  - retains the twenty newest verifier reports;
  - delegates baseline policy to `wp3-baseline-cleanup.sh`;
  - reports top-level deployment backups but never deletes them;
  - rejects unsafe directories, symlinks, malformed runtime metadata and
    concurrent execution;
  - refuses cleanup when a live mitmdump PID lacks current-run metadata.
- Added focused temporary-directory tests in
  `mitmproxy/tests/test_wp3_housekeeping.py`.
- Added the operator policy and procedure in `HOUSEKEEPING.md`.
- Added HSK-01 through HSK-05 to `TEST_SCENARIOS.md`.

### Local validation

- `bash -n wp3-housekeeping.sh` passed.
- The complete Python suite passed: 20 tests, zero failures.
- Housekeeping tests proved:
  - dry run reports targets without deletion;
  - apply preserves the active run and five newest completed runs;
  - apply preserves the twenty newest verifier reports;
  - apply delegates baseline mutation explicitly;
  - malformed active metadata refuses cleanup;
  - a live proxy without active metadata refuses cleanup;
  - incomplete historical timestamp groups do not abort cleanup.
- `git diff --check` passed.

### Raspberry Pi deployment gate

Before applying housekeeping on the Pi:

1. Capture the normal pre-deployment baseline.
2. Back up the files changed by this step.
3. Deploy and checksum-verify the script and documentation.
4. Run remote Bash syntax and Python tests.
5. Run `wp3-housekeeping.sh` without `--apply`.
6. Review every selected path, selected byte count, active-run timestamp and
   deployment-backup count with the operator.
7. Request separate explicit approval before `--apply`.
8. After apply, run HSK-01 through HSK-05 and `wp3-verify.sh`.

### Deployment and dry-run validation

The operator approved Pi deployment and dry-run validation only.

- Existing documentation was backed up under:
  `/home/******/wifipumpkin3/.step11-backup-20261204-173438`.
- The housekeeping script, operator guide, tests and documentation were
  deployed.
- All deployed file hashes matched the locally validated files.
- Remote Bash syntax validation passed.
- The Pi-side Python suite passed: 20 tests, zero failures.
- The first dry run stopped safely without deleting anything when it
  encountered an incomplete historical timestamp group with no diagnostic
  JSONL file.
- The missing-file path was corrected to treat an absent member of a run group
  as already absent rather than as a fatal shell status.
- A regression test for incomplete historical runs was added locally and on
  the Pi.
- Corrected script and test hashes matched after redeployment.
- The corrected dry run passed with:
  - active timestamp `20261204-154325` protected;
  - five newest completed runs retained;
  - twenty newest verifier reports retained;
  - 40 old regular files selected;
  - 978,666 bytes selected;
  - baseline helper remaining in dry-run mode;
  - four deployment-backup directories reported and excluded.

At the end of the dry-run phase, no housekeeping `--apply` operation had
occurred and all candidate files remained unchanged.

### Approved apply and post-verification

The operator separately approved the reviewed housekeeping apply.

- `wp3-housekeeping.sh --apply` exited successfully.
- Deleted 40 old regular files totaling 978,666 bytes:
  - 18 files from completed proxy timestamp groups;
  - 22 old verifier reports.
- Retained active run timestamp `20261204-154325`.
- Retained the five newest completed proxy runs.
- Retained the twenty newest verifier reports.
- The baseline helper retained its three newest baselines and three protected
  reference baselines; no baseline was selected for deletion.
- All four deployment-backup directories remained present.
- Post-apply mitmdump PID `4116201` remained active.
- The active run log and `.flows` capture remained present.
- The housekeeping lock was removed.
- A post-apply dry run passed with zero files and zero bytes selected.
- Final filesystem state remained 59 GB total, 22 GB used, 35 GB available,
  39% utilization.

**Step 11 result:** Deployment, Pi-side tests, reviewed dry run, approved
apply and post-apply retention verification passed.

## Step 12: Mutually exclusive behavior-mode selector

**Status:** Local implementation complete; Raspberry Pi deployment and runtime
validation pending operator approval.

### Objective

Allow the operator to select exactly one managed mitmproxy behavior at startup:

```text
bash ./wp3-start.sh mitmproxy throttle
bash ./wp3-start.sh mitmproxy response-modifier
bash ./wp3-start.sh mitmproxy none
```

The legacy `mitmproxy` command remains backward compatible and defaults to
`throttle`.

### Repository changes

- `wp3-start.sh` validates and forwards the selected behavior mode.
- `wp3-mitmproxy-mode.sh`:
  - accepts one approved mode on start;
  - records it in `mode-active`;
  - refuses an in-place switch while managed mode is running;
  - reports the active mode during status.
- `wp3-mitmproxy-control.sh`:
  - validates a fixed allowlist of behavior modes;
  - loads only the selected behavior addon;
  - validates throttle assets only for throttle mode;
  - records `RULE_MODE` in `current-run.env`;
  - continues loading diagnostics and full flow capture in every mode.
- Added `addons/wp3_response_modifier.py` as an explicit no-op placeholder.
  It does not expose rules or modify responses yet.
- Updated current-operation, throttling and test documentation.

### Local validation

- Bash syntax passed for all three changed lifecycle scripts.
- Python syntax passed for the response-modifier placeholder.
- Invalid startup mode rejection returned exit 2 before runtime mutation.
- The complete Python suite passed: 20 tests, zero failures.
- Git whitespace validation passed.

### Deployment gate

Deployment requires an integrated stop because the current Pi process predates
mode metadata. After checksum-verified deployment, test each mode in a separate
stop/start cycle and require:

1. exact `RULE_MODE` agreement between marker and current-run metadata;
2. one behavior addon at most;
3. no throttle addon in `response-modifier` or `none`;
4. unchanged response behavior in the placeholder mode;
5. working diagnostics and HTTP/HTTPS interception in every mode;
6. clean refusal of an invalid mode and an in-place mode switch.

No Step 12 Raspberry Pi mutation has occurred.

### Deployment and two-client synchronization defect

The operator approved deployment and runtime validation.

- Pre-deployment state was the legacy throttle process with PID `4116201`;
  its marker and current-run metadata predated behavior-mode recording.
- Backup:
  `/home/******/wifipumpkin3/.step12-backup-20261205-003607`.
- All deployed hashes matched.
- Remote Bash and Python syntax checks passed.
- The Pi-side Python suite passed: 20 tests, zero failures.
- The legacy active process was correctly reported as `throttle`.
- The first switch to `response-modifier` stopped the legacy process and
  loaded the placeholder, but startup synchronization found two authorized
  clients and failed after enabling the first one.
- Root cause: `sync-clients` called the normal single-client operation, whose
  global equality check correctly expects every authorized client to already
  be enabled. During a batch rebuild, that invariant cannot hold until the
  final authorized client has been processed.
- Startup rollback removed the first client's new rules, all client proxy
  state, the new mitmdump process and mode protection. No partial managed mode
  remained.

Local correction:

- Batch synchronization now defers only the global equality check while each
  client receives its complete HTTP, HTTPS and QUIC rule set.
- One global equality check remains mandatory after the complete batch.
- A failed final check removes all client proxy rules rather than leaving
  partial synchronization.
- Normal portal-time single-client enablement retains its immediate global
  equality verification.

The correction requires redeployment before selector runtime validation can
resume.

### Corrected runtime validation

- The firewall correction was added to the existing Step 12 backup before
  deployment.
- Corrected helper and tracker hashes matched after deployment.
- Two-client synchronization succeeded for authorized clients
  `172.16.0.148` and `172.16.0.124`.
- `response-modifier` mode:
  - marker and current-run metadata both reported `response-modifier`;
  - the mitmdump command loaded `wp3_response_modifier.py`;
  - the mitmdump command did not load `wp3_throttle.py`;
  - diagnostics and full flow capture remained loaded;
  - mitmproxy did not emit the placeholder's info-level load message to its
    normal log, so the process command was used as authoritative addon-load
    evidence;
  - an in-place switch to `none` was refused without disturbing the active
    PID.
- `none` mode:
  - marker and metadata both reported `none`;
  - the command loaded diagnostics and capture;
  - neither throttle nor response-modifier was loaded;
  - two-client firewall equality verification passed.
- `throttle` mode:
  - marker and metadata both reported `throttle`;
  - throttle rules metadata was present;
  - the command loaded `wp3_throttle.py` and not the response modifier;
  - two-client firewall equality verification passed.
- An unregistered startup mode exited 2 before mutation and left the restored
  throttle process active.

Final active state:

- behavior mode: `throttle`;
- mitmdump PID: `69681`;
- throttle rules: valid and empty;
- authorized clients: `172.16.0.148` and `172.16.0.124`;
- HTTP, HTTPS and QUIC client sets: equal and consistent.

General verifier report:

- `/home/******/wifipumpkin3/reports/wp3-verify-20261205-005401.txt`;
- managed mitmproxy, firewall, AP, DHCP/DNS, portal, authorization, namespace
  connectivity and resources passed;
- summary: 16 PASS, zero warnings, one failure;
- the failure was the WP3 tmux-session check, although the root-owned tmux
  server process, WP3 process and hostapd process were all present;
- this tmux anomaly is recorded separately and is not treated as selector
  acceptance evidence.

**Step 12 selector result:** Deployment and MODE-01 command compatibility,
MODE-02 addon exclusivity, MODE-03 neutral mode and MODE-04 refusal behavior
passed. The exact-host response-modification contract remains intentionally
unimplemented.
