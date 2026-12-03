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
