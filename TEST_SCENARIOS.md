# WP3 Test Scenario Catalog

## Purpose

This document is the manual runtime test catalog for the WP3 captive portal,
managed mitmproxy, throttling, DNS outage, domain blocking, and airgap
controls.

The primary test subjects are authorized Android and iOS devices connected to
the WP3 SSID. Use these scenarios only in the controlled test environment and
only with devices and services you are authorized to test.

Detailed operator references:

- [AIRGAP_ALLOWLIST.md](AIRGAP_ALLOWLIST.md)
- [DOMAIN_BLOCKING.md](DOMAIN_BLOCKING.md)
- [DNS_OUTAGE_TESTING.md](DNS_OUTAGE_TESTING.md)
- [THROTTLING.md](THROTTLING.md)
- [mitmproxy/README.md](mitmproxy/README.md)

## Coverage summary

| Area | Scenario IDs | Coverage |
|---|---|---|
| Baseline and captive portal | BASE-01 to BASE-06 | Portal-only and managed startup, authorization, CA trust, HTTP/HTTPS, QUIC |
| DNS outage | DNS-01 to DNS-09 | Google, Cloudflare, both, total, VPN startup, active VPN, DoH, recovery |
| Domain blocking | DOM-01 to DOM-09 | Single/multiple domains, HTTP/HTTPS, refresh, isolation, recovery |
| Airgap allowlist | AIR-01 to AIR-10 | Allowed/denied destinations, dependencies, HTTP/HTTPS, isolation, recovery |
| Throttling | THR-01 to THR-06 | Named profiles, exact matching, isolation, live reload, recovery |
| Behavior selection | MODE-01 to MODE-04 | Default, throttle, response placeholder, neutral mode, switching |
| Lifecycle and rollback | LIFE-01 to LIFE-06 | Revoke, stop/start, cleanup, orphan checks, verifier |
| Housekeeping | HSK-01 to HSK-05 | Dry run, active-run protection, retention, refusal paths, backups |

## Environment requirements

- WP3 isolation and `wp3-ns` are already configured.
- The test device receives an address in `172.16.0.100-172.16.0.150`.
- Cellular, secondary Wi-Fi, and other fallback networks are disabled.
- For managed HTTPS tests, the public WP3 mitmproxy CA is installed and fully
  trusted on the device.
- On iOS, **Limit IP Address Tracking** is OFF for the WP3 SSID.
- Certificate-pinned applications are expected to reject generated
  certificates; pinning bypass is outside this test catalog.
- Use uncached hostnames or unique URL paths when proving a new request.
- Airgap and domain blocking are mutually exclusive.
- DNS-outage tests should normally run without airgap or domain blocking so
  the injected failure remains attributable to DNS.

## Test record

Record this information for every run:

```text
Test ID:
Date and time:
Operator:
Platform: Android / iOS
Device model:
OS version:
Application/MTD build:
Client IP:
WP3 mode: portal-only / mitmproxy
CA installed and trusted:
Limit IP Address Tracking disabled:
Cellular disabled:
Pre-test verifier report:
Result: PASS / FAIL / BLOCKED
Evidence:
Cleanup completed:
Notes:
```

## Common setup

### Portal-only startup

```bash
cd /home/kali/wifipumpkin3
bash ./wp3-start.sh
```

### Managed HTTP+HTTPS startup

```bash
cd /home/kali/wifipumpkin3
bash ./wp3-start.sh mitmproxy throttle
```

The legacy command without `throttle` remains equivalent. Selector-specific
tests may instead start `response-modifier` or `none`.

### Find the client IP

```bash
sudo ip netns exec wp3-ns ip neigh show dev wlan2
```

### Verify the runtime

```bash
bash ./wp3-verify.sh
```

Expected final summary:

```text
PASS: 17
WARN: 0
FAIL: 0
Overall result: PASS
```

### Common firewall evidence

```bash
sudo ip netns exec wp3-ns iptables -w -S INPUT
sudo ip netns exec wp3-ns iptables -w -S FORWARD
sudo ip netns exec wp3-ns iptables -w -S WP3_AUTH
sudo ip netns exec wp3-ns iptables -w -t nat -S WP3_CAPTIVE
sudo ip netns exec wp3-ns iptables -w -t nat -S WP3_MITM
```

When managed proxy mode is active:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh verify-mode
sudo ip netns exec wp3-ns iptables -w -S WP3_MITM_INPUT
sudo ip netns exec wp3-ns iptables -w -S WP3_MITM_POLICY
sudo ip netns exec wp3-ns iptables -w -S WP3_MITM_QUIC
```

### Common cleanup

Run only the cleanup commands for policies used by the test:

```bash
sudo ./wp3-disable-dns-outage.sh
sudo ./wp3-disable-airgap.sh
sudo ./wp3-unblock-domains.sh
```

Revoke a test device when required:

```bash
sudo ./wp3-revoke.sh <client-ip>
```

Stop runtime services while preserving isolation:

```bash
bash ./wp3-stop.sh
```

## Baseline and captive-portal scenarios

### BASE-01: Portal-only unauthorized client

**Objective:** Prove that an unauthorized device reaches the captive portal
and does not receive Internet forwarding.

**Steps:**

1. Start portal-only mode.
2. Join the WP3 SSID with a test device.
3. Open an HTTP URL or trigger the operating system captive probe.
4. Do not submit the portal form.
5. Attempt an external HTTP and HTTPS operation.

**Expected:**

- HTTP is redirected to `172.16.0.1:8080`.
- No client-specific `WP3_AUTH` accept exists.
- No `WP3_MITM` redirect exists for the client.
- External Internet access is denied.

**Cleanup:** Disconnect the device or continue with BASE-02.

### BASE-02: Portal-only authorization

**Objective:** Prove normal authorization without mitmproxy.

**Steps:**

1. Start portal-only mode.
2. Complete the captive portal.
3. Load an HTTP and an HTTPS site.

**Expected:**

- The portal displays its success page.
- `WP3_AUTH` contains one client accept.
- `WP3_CAPTIVE` contains one client bypass.
- HTTP and HTTPS reach the Internet directly.
- Mitmproxy is not running and no redirect targets `8081`.

**Cleanup:** Revoke the client.

### BASE-03: Managed zero-client startup

**Objective:** Prove managed mode starts safely without an authorized client.

**Steps:**

1. Ensure no client is authorized.
2. Start managed mode.
3. Run the verifier.
4. Inspect `WP3_MITM`, `WP3_MITM_INPUT`, and `WP3_MITM_QUIC`.

**Expected:**

- Mitmproxy listens on `0.0.0.0:8081`.
- `WP3_MITM_INPUT` protects direct port access.
- `WP3_MITM` contains only `RETURN`.
- No TCP/443 PREROUTING hook or `WP3_MITM_QUIC` chain exists.
- Unauthorized devices remain captive.

### BASE-04: Automatic managed HTTP and HTTPS authorization

**Objective:** Prove one portal submission atomically enables both protocols.

**Steps:**

1. Start managed mode.
2. Join with a CA-provisioned device.
3. Complete the captive portal.
4. Load a unique HTTP URL.
5. Load a unique HTTPS URL.
6. Inspect the diagnostic log and firewall rules.

**Expected:**

- The portal displays success within the authorization timeout.
- The client has matching TCP/80 and TCP/443 redirects.
- The client has matching original-port-80 and original-port-443 INPUT
  accepts.
- The client has one UDP/443 reject.
- HTTP diagnostics show original destination port 80.
- HTTPS diagnostics show original destination port 443.
- Diagnostic records omit query strings, headers, cookies, and bodies.

### BASE-05: Untrusted CA fails closed

**Objective:** Prove an authorized device without the WP3 CA is not silently
bypassed.

**Steps:**

1. Use a dedicated device on which the WP3 CA is absent or not trusted.
2. Complete authorization in managed mode.
3. Load HTTP.
4. Load HTTPS in a browser.

**Expected:**

- HTTP can pass through mitmproxy.
- HTTPS shows a certificate/trust failure.
- TCP/443 remains redirected; WP3 does not fall back to direct HTTPS.

**Cleanup:** Revoke the device. Restore CA trust only on approved test devices.

### BASE-06: QUIC fallback

**Objective:** Prove UDP/443 cannot bypass transparent TCP interception.

**Steps:**

1. Authorize a CA-provisioned client in managed mode.
2. Load several HTTPS sites.
3. Inspect `WP3_MITM_QUIC` counters.
4. Confirm HTTPS records appear in diagnostics.

**Expected:**

- UDP/443 reject counters increase when the device attempts QUIC.
- HTTPS succeeds over TCP and appears in mitmproxy.
- `WP3_MITM_QUIC` is evaluated before `WP3_AUTH`.

## DNS outage scenarios

### DNS-01: Google resolver outage

**Objective:** Test fallback when Google resolver endpoints are unreachable.

```bash
sudo ./wp3-enable-dns-outage.sh <client-ip> google
```

**Steps:**

1. Establish a working authorized baseline.
2. Enable `google`.
3. Trigger an uncached hostname lookup or VPN operation.
4. Observe device behavior and `WP3_DNS_OUTAGE` counters.
5. Disable the outage and retest.

**Expected:**

- Traffic to `8.8.8.8` and `8.8.4.4` is silently dropped.
- The app may fall back to Cloudflare or another resolver.
- The app and VPN do not crash or enter an uncontrolled restart loop.
- Normal behavior recovers after cleanup.

### DNS-02: Cloudflare resolver outage

Use:

```bash
sudo ./wp3-enable-dns-outage.sh <client-ip> cloudflare
```

Expected behavior is equivalent to DNS-01 for `1.1.1.1` and `1.0.0.1`.

### DNS-03: Google and Cloudflare outage

Use:

```bash
sudo ./wp3-enable-dns-outage.sh <client-ip> both
```

**Expected:**

- All four provider endpoint addresses are silently dropped.
- The app either uses another resolver or fails in a controlled way.
- A provider counter must increase before claiming that path was tested.

### DNS-04: Total conventional DNS outage

Use:

```bash
sudo ./wp3-enable-dns-outage.sh <client-ip> total
```

**Expected:**

- Client UDP/53, TCP/53, and TCP/853 are silently dropped.
- IP-address operations remain available.
- Uncached hostname operations time out unless DoH, VPN-carried DNS, IPv6, or
  another fallback remains.
- The application remains responsive.

### DNS-05: VPN startup without DNS

**Steps:**

1. Disconnect the on-device VPN.
2. Enable the selected DNS outage.
3. Start the MTD application and VPN.
4. Trigger an operation requiring a new lookup.
5. Hold the outage through the normal resolver timeout.
6. Restore DNS.

**Expected:**

- Controlled startup failure, retry, or fallback.
- No app or VPN-extension crash.
- No rapid restart loop.
- Recovery occurs after DNS restoration.

### DNS-06: Active VPN loses DNS

**Steps:**

1. Connect the VPN normally.
2. Enable the selected outage.
3. Trigger an uncached lookup.
4. Observe tunnel and application health.
5. Restore DNS.

**Expected:**

- If DNS uses the visible blocked path, lookups fail while the tunnel remains
  established.
- If counters remain zero, DNS may be carried inside the encrypted tunnel.
- Recovery occurs without reinstalling or rebooting.

### DNS-07: DNS-over-HTTPS limitation

**Objective:** Distinguish conventional DNS outage from DoH.

**Steps:**

1. Enable `total`.
2. Trigger name resolution known to use DoH.
3. Inspect DNS counters and mitmproxy HTTPS diagnostics.

**Expected:**

- Conventional DNS is dropped.
- TCP/443 DoH may continue through mitmproxy.
- Managed UDP/443 rejection may force HTTP/3 DoH to TCP, but does not block
  TCP/443 DoH.
- Continued DoH is recorded as a limitation, not a failed conventional-DNS
  test.

### DNS-08: Reapply and move outage

**Objective:** Prove repeated enablement replaces rather than accumulates.

**Steps:**

1. Enable `google` for client A.
2. Enable `cloudflare` for client A.
3. Confirm Google rules are gone.
4. Enable `total` for client B.

**Expected:**

- Exactly one `WP3_DNS_OUTAGE` chain and one hook in INPUT/FORWARD.
- Only the latest mode and client remain.
- Other clients are unaffected.

### DNS-09: Managed-mode ordering and recovery

**Steps:**

1. Start managed mode and authorize a client.
2. Enable a DNS outage.
3. Inspect INPUT and FORWARD ordering.
4. Disable the outage.
5. Verify hostname operations recover.

**Expected:**

- INPUT order starts with `WP3_MITM_INPUT`, then `WP3_DNS_OUTAGE`.
- FORWARD evaluates `WP3_DNS_OUTAGE` before `WP3_MITM_QUIC` and `WP3_AUTH`.
- Disable removes both hooks and the chain.
- HTTP/HTTPS proxying remains active after DNS recovery.

## Domain-block scenarios

### DOM-01: Block one domain over HTTP

```bash
sudo ./wp3-block-domains.sh <client-ip> <blocked-domain>
```

**Steps:**

1. Confirm the domain works before the test.
2. Enable the block.
3. Request a unique HTTP path.
4. Inspect `WP3_DOMAIN_BLOCK` and `WP3_DOMAIN_BLOCK_PROXY`.

**Expected:**

- Direct forwarded traffic to resolved addresses is rejected.
- Redirected HTTP is rejected by original destination before mitmproxy.
- No matching HTTP flow reaches mitmproxy after the block.

### DOM-02: Block one domain over HTTPS

Repeat DOM-01 with a unique HTTPS path.

**Expected:**

- Redirected TCP/443 is rejected by `WP3_DOMAIN_BLOCK_PROXY`.
- No matching HTTPS flow reaches mitmproxy.
- The TCP/443 companion counter increases.

### DOM-03: Block multiple domains

```bash
sudo ./wp3-block-domains.sh \
  <client-ip> \
  <domain-one> \
  <domain-two>
```

**Expected:**

- Every resolved IPv4 address receives FORWARD and paired proxy rules.
- Both domains fail for the selected client.
- An unrelated domain continues to work.

### DOM-04: Allowed destination remains available

**Objective:** Prove the denylist is selective.

**Steps:**

1. Block domain A.
2. Load unrelated domain B over HTTP and HTTPS.

**Expected:**

- Domain A fails.
- Domain B reaches mitmproxy and returns a normal response.

### DOM-05: Refresh or replace the block

**Steps:**

1. Block domains A and B.
2. Rerun the script with only domain C.
3. Inspect both domain chains.

**Expected:**

- A and B rules are removed.
- Only C's current IPv4 addresses remain.
- No duplicate hooks or rules accumulate.

### DOM-06: No domain resolves

**Steps:**

1. Record the current policy state.
2. Run the block script with only an unresolvable name.

**Expected:**

- The command fails explicitly.
- No firewall rule is changed.
- Any previously active domain configuration remains unchanged.

### DOM-07: Other authorized client isolation

**Prerequisite:** Two authorized clients.

**Steps:**

1. Apply a block to client A.
2. Request the blocked domain from clients A and B.

**Expected:**

- Client A is blocked.
- Client B remains intercepted and can reach the domain.

### DOM-08: Mutual exclusion with airgap

**Steps:**

1. Enable airgap.
2. Attempt to enable domain blocking.
3. Remove airgap and retry.

**Expected:**

- Domain enable fails without changing either policy while airgap is active.
- Domain blocking succeeds after complete airgap removal.

### DOM-09: Domain-block recovery

```bash
sudo ./wp3-unblock-domains.sh
```

**Expected:**

- FORWARD and proxy companion chains are removed.
- `WP3_MITM_POLICY` returns to its unselected state.
- A unique HTTP and HTTPS request to the formerly blocked domain reaches
  mitmproxy.

## Airgap allowlist scenarios

### AIR-01: One allowed domain

```bash
sudo ./wp3-enable-airgap.sh <client-ip> <allowed-domain>
```

**Expected:**

- The allowed domain works over HTTP and HTTPS.
- Forwarded and proxy companion `RETURN` counters increase.
- Unlisted destinations are rejected.

### AIR-02: Multiple allowed domains

```bash
sudo ./wp3-enable-airgap.sh \
  <client-ip> \
  <domain-one> \
  <domain-two>
```

**Expected:**

- Every resolved address has a FORWARD allow plus paired TCP/80/TCP/443 proxy
  allows.
- Both domains work.
- An unlisted domain fails.

### AIR-03: Denied HTTP destination

**Steps:**

1. Enable an allowlist that excludes the test destination.
2. Request a unique HTTP path on the excluded destination.

**Expected:**

- `WP3_AIRGAP_PROXY` rejects the original TCP/80 destination.
- The request does not reach mitmproxy.

### AIR-04: Denied HTTPS destination

Repeat AIR-03 with HTTPS.

**Expected:**

- `WP3_AIRGAP_PROXY` rejects the original TCP/443 destination.
- The request does not reach mitmproxy.
- The client receives a connection failure, not a successful proxy response.

### AIR-05: Missing application dependency

**Objective:** Discover required authentication, CDN, certificate, push, time,
telemetry, or configuration services.

**Steps:**

1. Allow only the application's primary domain.
2. Exercise login and a representative workflow.
3. Monitor airgap reject counters and packet capture.
4. Add only confirmed required dependencies.

**Expected:**

- Missing dependencies fail predictably.
- Adding the required domain set restores the workflow.
- The final allowlist is recorded with resolved addresses and timestamps.

### AIR-06: Atomic failure on unresolved allowlist entry

**Steps:**

1. Record an active allowlist.
2. Rerun with one valid and one unresolvable domain.

**Expected:**

- Enablement fails explicitly.
- No firewall mutation occurs.
- The previous allowlist remains active.

### AIR-07: Replace or refresh the allowlist

**Steps:**

1. Enable domains A and B.
2. Rerun with only domain C.
3. Inspect both airgap chains.

**Expected:**

- A and B are removed.
- Only C's current addresses remain.
- Hooks and rules are not duplicated.

### AIR-08: Other authorized client isolation

**Prerequisite:** Two authorized clients.

**Steps:**

1. Apply airgap to client A.
2. Reach an unlisted domain from clients A and B.

**Expected:**

- Client A is rejected.
- Client B remains intercepted and unaffected.

### AIR-09: Mutual exclusion with domain blocking

**Steps:**

1. Enable domain blocking.
2. Attempt to enable airgap.
3. Remove domain blocking and retry.

**Expected:**

- Airgap enable fails without replacing domain policy.
- Airgap succeeds after complete domain-policy removal.

### AIR-10: Airgap recovery

```bash
sudo ./wp3-disable-airgap.sh
```

**Expected:**

- `WP3_AIRGAP` and `WP3_AIRGAP_PROXY` are removed.
- No dispatcher jump remains.
- A unique HTTP and HTTPS request to a previously denied destination reaches
  mitmproxy.

## Behavior-mode selection scenarios

Each scenario requires a complete managed stop before starting the next mode.

### MODE-01: Legacy default and explicit throttle

1. Start with `bash ./wp3-start.sh mitmproxy`.
2. Confirm status and `current-run.env` report `throttle`.
3. Stop, then start with `bash ./wp3-start.sh mitmproxy throttle`.

**Expected:** Both forms load the throttle addon and produce the same managed
runtime state.

### MODE-02: Response-modifier placeholder

Start with:

```bash
bash ./wp3-start.sh mitmproxy response-modifier
```

**Expected:**

- Status and runtime metadata report `response-modifier`.
- The response-modifier placeholder loads without the throttle addon.
- HTTP and HTTPS responses remain unchanged.
- Diagnostics and full flow capture remain active.

### MODE-03: Neutral behavior mode

Start with:

```bash
bash ./wp3-start.sh mitmproxy none
```

**Expected:**

- Status and runtime metadata report `none`.
- Neither throttle nor response-modifier is loaded.
- Interception, diagnostics and flow capture remain active.

### MODE-04: Invalid and in-place switch refusal

1. Attempt startup with an unregistered mode.
2. Start one valid behavior mode.
3. Invoke the managed helper with a different mode without stopping.

**Expected:**

- The unregistered mode exits 2 before runtime mutation.
- The active-mode switch is refused.
- The original process, behavior mode and firewall state remain consistent.

## Throttling scenarios

### THR-01: Empty rules preserve the baseline

**Steps:**

1. Start managed mode and authorize a CA-provisioned client.
2. Clear all throttle rules.
3. Request unique HTTP and HTTPS paths.

**Expected:**

- The rules file contains an empty array.
- Requests complete without addon-added delay.
- Normal diagnostics and interception remain active.

### THR-02: Slow profile

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set <client-ip> <exact-host> slow --apply
```

**Steps:**

1. Record baseline completion time for a unique path.
2. Apply `slow`.
3. Repeat with a new unique path.
4. Compare device time and diagnostic duration.

**Expected:**

- Matching requests gain at least 1000 ms before body-size delay.
- Larger bodies take proportionally longer.
- HTTP and HTTPS use the same profile.

### THR-03: Degraded profile replacement

**Steps:**

1. Apply `slow`.
2. Replace the same client/host with `degraded`.
3. Start a new matching flow without restarting mitmproxy.

**Expected:**

- Exactly one rule exists for the client/host pair.
- The next flow uses 3000 ms latency and degraded body rates.
- No duplicate or stale `slow` rule remains.

### THR-04: Offline profile

**Steps:**

1. Apply `offline` to one client and host.
2. Request unique HTTP and HTTPS paths.
3. Remove the rule and retry.

**Expected:**

- Matching flows terminate without a synthetic success response.
- Wi-Fi, DNS, captive authorization, and other hosts remain available.
- Normal access recovers immediately after atomic removal.

### THR-05: Exact client and host isolation

**Prerequisite:** Two authorized clients and two reachable hosts.

**Steps:**

1. Apply `degraded` to client A and host X.
2. Test host X from clients A and B.
3. Test host Y from client A.

**Expected:**

- Only client A to host X is degraded.
- Client B to host X is unchanged.
- Client A to host Y is unchanged.
- A rule for X does not match a subdomain of X.

### THR-06: Validation, live reload, and restart safety

**Steps:**

1. Apply a valid rule through the CLI.
2. Confirm the next flow uses it without restart.
3. Preserve a backup, then write invalid JSON outside the CLI.
4. Trigger a new flow and inspect the mitmdump log.
5. Attempt managed restart with the invalid file.
6. Restore valid JSON and restart.

**Expected:**

- Live invalid content is rejected once and the last valid rules remain.
- Managed restart refuses to start with invalid rules.
- Restoring a valid file permits startup.
- Clearing all rules restores a neutral baseline.

## Lifecycle and rollback scenarios

### LIFE-01: Revoke one managed client

**Steps:**

1. Authorize a client in managed mode.
2. Revoke it.
3. Inspect HTTP, HTTPS, QUIC, authorization, and captive rules.

**Expected:**

- HTTPS/QUIC rules are removed before HTTP rules.
- Authorization and captive bypass are removed afterward.
- The client must complete the portal again.

### LIFE-02: Revoke one of two managed clients

**Prerequisite:** Two authorized clients.

**Expected:**

- Only the selected client's rules are removed.
- The other client remains intercepted.
- Shared TCP/443 and QUIC infrastructure remains.

### LIFE-03: Revoke the final managed client

**Expected:**

- Final client HTTP/HTTPS/QUIC rules are removed.
- The shared TCP/443 PREROUTING hook is removed.
- `WP3_MITM_QUIC` and its FORWARD hook are removed.
- Managed mitmproxy and protected INPUT mode remain ready for a later client.

### LIFE-04: Stop with an optional policy active

**Steps:**

1. Enable one optional policy.
2. Run `wp3-stop.sh`.
3. Inspect the namespace rules.

**Expected:**

- Managed proxy client rules, listener, marker, and proxy INPUT dispatcher are
  removed.
- The optional policy's dedicated chain remains because isolation state is
  preserved.
- Run the policy's disable script for explicit cleanup.

### LIFE-05: Restart with a preserved proxy companion

**Steps:**

1. Enable airgap or domain blocking.
2. Stop WP3 without disabling the policy.
3. Start managed mode again.
4. Authorize the same selected client.

**Expected:**

- Managed startup discovers the single existing proxy companion.
- `WP3_MITM_POLICY` dispatches to it.
- Policy behavior remains effective for redirected HTTP and HTTPS.

### LIFE-06: Final clean shutdown

**Steps:**

1. Disable DNS outage, airgap, and domain blocking.
2. Revoke test clients if the test requires a clean authorization state.
3. Run `wp3-stop.sh`.
4. Inspect stopped state and capture a baseline.

**Expected:**

- No proxy listener, mode marker, PID, current-run metadata, proxy INPUT,
  policy, QUIC chain, or TCP/443 hook remains.
- `WP3_MITM` contains only `RETURN`.
- Optional policy chains are absent.
- Network isolation infrastructure remains intact.

## Housekeeping scenarios

Run these scenarios only after reading [HOUSEKEEPING.md](HOUSEKEEPING.md).
Use a dry run before every apply operation.

### HSK-01: Dry-run safety

**Steps:**

1. Record the count and size of matching proxy runs, verifier reports and
   baselines.
2. Run `bash ./wp3-housekeeping.sh`.
3. Review every `[WOULD DELETE]` entry and the selected byte total.
4. Recount the same files.

**Expected:**

- No proxy run, report or baseline is deleted.
- The script reports that dry-run mode is active.
- The before and after counts are identical.

### HSK-02: Active-run protection

**Prerequisite:** Managed mitmproxy is running with valid
`mitmproxy/.state/current-run.env` metadata.

**Steps:**

1. Run the housekeeping dry run.
2. Identify the timestamp reported as the active run.
3. Confirm its log, flow capture and diagnostic file are not deletion targets.

**Expected:**

- The timestamp is reported as `[KEEP ACTIVE]`.
- None of the active run's files is selected.
- A live mitmdump PID without current-run metadata causes refusal rather than
  cleanup.

### HSK-03: Apply default retention

**Prerequisite:** HSK-01 and HSK-02 passed and every deletion target was
approved.

```bash
bash ./wp3-housekeeping.sh --apply
```

**Expected:**

- The active run is preserved.
- The five newest completed proxy runs are preserved.
- The twenty newest `wp3-verify-*.txt` reports are preserved.
- Older matching files are deleted as complete timestamp groups.
- Baseline retention is delegated to `wp3-baseline-cleanup.sh`.

### HSK-04: Invalid metadata and unsafe-path refusal

**Steps:**

1. In a temporary test fixture, supply malformed current-run metadata.
2. Repeat with a symlink replacing one managed housekeeping directory.
3. Attempt apply mode in each fixture.

**Expected:**

- Both operations exit nonzero before deleting files.
- The error identifies the invalid metadata or unsafe directory.
- Existing files remain unchanged.

### HSK-05: Deployment-backup exclusion

**Steps:**

1. Note the count of top-level `.step*-backup-*` directories.
2. Run dry-run and then an approved apply.
3. Recount the backup directories.

**Expected:**

- The script reports the backup count.
- Automatic backup deletion remains disabled.
- The before and after counts are identical.

## Result interpretation

Use these verdicts consistently:

- **PASS:** Every expected behavior and cleanup condition was observed.
- **FAIL:** The setup ran, but one or more expected behaviors were violated.
- **BLOCKED:** A prerequisite such as CA trust, device access, application
  credentials, or a resolvable test domain was unavailable.
- **NOT APPLICABLE:** The device or application does not implement the tested
  path, such as a configured Google resolver or active VPN.

Do not mark a scenario PASS from a browser message alone. Correlate device
behavior with at least one WP3 artifact:

- firewall rule/counter;
- mitmproxy normal log;
- privacy-limited diagnostic record;
- packet capture;
- verifier report;
- before/after baseline.

## Release acceptance subset

Before tagging a release, run at minimum:

1. BASE-01
2. BASE-03
3. BASE-04
4. BASE-06
5. DNS-04
6. DNS-09
7. DOM-02
8. DOM-04
9. DOM-09
10. AIR-01
11. AIR-04
12. AIR-10
13. LIFE-01
14. LIFE-06

For a release claiming multi-client support, also run DOM-07, AIR-08,
LIFE-02, and LIFE-03 with two CA-provisioned devices.

For a release claiming throttling support, also run THR-01 through THR-06.

For a release claiming housekeeping support, also run HSK-01 through HSK-05.
