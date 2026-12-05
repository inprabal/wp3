# WP3 mitmproxy integration

This directory contains WP3-specific mitmproxy controls and rules.

The complete design, lifecycle contract and phased implementation plan are in
[`APPROACH.md`](APPROACH.md).

Planned and completed Raspberry Pi changes, verification evidence and rollback
records are maintained in [`CHANGE_TRACK.md`](CHANGE_TRACK.md).

The complete manual runtime catalog and release acceptance subset are in
[`../TEST_SCENARIOS.md`](../TEST_SCENARIOS.md).

## Current managed operation

The normal managed command is:

```bash
bash ./wp3-start.sh mitmproxy throttle
```

The behavior mode is mutually exclusive:

```bash
bash ./wp3-start.sh mitmproxy throttle
bash ./wp3-start.sh mitmproxy response-modifier
bash ./wp3-start.sh mitmproxy none
```

- `throttle` loads `wp3_throttle.py` and the validated throttle rules.
- `response-modifier` loads the registered response-modifier placeholder.
  The placeholder intentionally leaves responses unchanged until its
  exact-host rule contract is implemented.
- `none` loads no behavior-changing addon.

The privacy-limited diagnostic addon and normal flow capture remain active in
all three modes. The legacy `bash ./wp3-start.sh mitmproxy` command defaults to
`throttle`. Stop the managed stack before switching behavior modes.

Mitmproxy listens on `0.0.0.0:8081` behind `WP3_MITM_INPUT`. Each successful
portal authorization automatically enables transparent TCP/80 and TCP/443
interception and rejects that client's UDP/443 so QUIC falls back to TCP.
Unauthorized devices remain captive. Every authorized phone must manually
trust the WP3 mitmproxy CA for HTTPS.

Airgap and domain blocking cover both forwarded traffic and redirected
HTTP/HTTPS through original-destination companion chains. DNS outage remains
an INPUT/FORWARD policy and is ordered after `WP3_MITM_INPUT` in managed mode.

The sections below preserve the phased implementation and rollback history.
Current operators should use the managed lifecycle described in Step 9.

## Step 1: isolated transparent proxy startup (historical)

Step 1 starts mitmproxy inside `wp3-ns` without redirecting client traffic.
It verifies that the proxy can run alongside the existing captive portal
before any NAT integration is added.

Defaults:

| Setting | Value |
|---|---|
| Namespace | `wp3-ns` |
| Runtime user | `kali` |
| Mode | `transparent` |
| Listener | `127.0.0.1:8081` |
| Runtime state | `mitmproxy/.state/` |

Port `8080` remains reserved for the Flask captive portal. Binding the Step 1
listener to loopback prevents AP clients from connecting to it directly. No
iptables rules are created or removed by the controller.

### Start

```bash
sudo ./mitmproxy/wp3-mitmproxy-control.sh start
```

Required output includes:

```text
Mode:      transparent
Listener:  127.0.0.1:8081
Redirect:  not configured
```

### Verify

```bash
sudo ./mitmproxy/wp3-mitmproxy-control.sh status

sudo ip netns exec wp3-ns \
  ss -lntp 'sport = :8081'

sudo ip netns exec wp3-ns \
  ps -ef | grep '[m]itmdump'

sudo ip netns exec wp3-ns \
  iptables -t nat -S
```

The listener must be `127.0.0.1:8081`. The NAT output must not contain a
mitmproxy redirect.

Verify that the existing captive portal remains available:

```bash
sudo ip netns exec wp3-ns \
  curl -sS -o /dev/null -w 'HTTP %{http_code}\n' \
  http://172.16.0.1:8080/
```

An HTTP `403` from this namespace-local request is expected because the portal
rejects the gateway address. It still proves that the portal listener remains
responsive.

### Stop

```bash
sudo ./mitmproxy/wp3-mitmproxy-control.sh stop
```

The controller sends `SIGTERM` to the exact PID it started and refuses to stop
an unrelated process.

## Step 2: empty proxy firewall chain

Step 2 introduces `WP3_MITM` without redirecting traffic to mitmproxy.
Mutating commands are dry runs unless `--apply` is supplied.

Preview:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh apply
```

Apply:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh apply --apply
```

Status:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh status
```

Preview rollback:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh remove
```

Apply rollback:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh remove --apply
```

The applied chain must contain only:

```text
-A WP3_MITM -j RETURN
```

Its TCP/80 `PREROUTING` hook must appear immediately after `WP3_CAPTIVE`.
Step 2 never creates a redirect to port `8081`.

## Step 3: one-client transparent HTTP

Step 3 requires one client that has completed captive-portal authorization.
Replace `<client-ip>` with its address.

Preview and install the INPUT guard:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  prepare-http <client-ip>

sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  prepare-http <client-ip> --apply
```

Start the redirect-capable listener only after the guard is installed:

```bash
sudo env WP3_MITMPROXY_HOST=0.0.0.0 \
  ./mitmproxy/wp3-mitmproxy-control.sh start
```

Preview and enable the selected-client redirect:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  enable-http <client-ip>

sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  enable-http <client-ip> --apply
```

The enable operation requires:

- matching authorization in `WP3_AUTH`;
- matching captive bypass in `WP3_CAPTIVE`;
- `WP3_MITM_INPUT` protection for the same client;
- a listener on `0.0.0.0:8081`.

Rollback order:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  disable-http <client-ip>

sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  disable-http <client-ip> --apply

sudo ./mitmproxy/wp3-mitmproxy-control.sh stop

sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  unprepare-http <client-ip>

sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  unprepare-http <client-ip> --apply
```

The redirect must be removed before stopping mitmproxy. INPUT protection must
remain until the listener has stopped.

## Step 4: managed per-client lifecycle

Normal startup now has two explicit modes:

```bash
bash ./wp3-start.sh
bash ./wp3-start.sh mitmproxy
```

The first command is portal-only and refuses to start if managed or orphaned
proxy state exists. The second starts the normal portal, prepares
`WP3_MITM_INPUT`, starts mitmproxy on `0.0.0.0:8081`, creates the managed-mode
marker, and synchronizes clients that were already authorized.

No client IP is required at startup. When a client completes portal login,
`wp3-authorize.sh` adds its normal forwarding and captive-bypass rules, then
atomically adds that client's TCP/80 and TCP/443 redirects, matching INPUT
accepts, and UDP/443 rejection while managed proxy mode is active. If either
protocol cannot be enabled, newly added proxy and authorization rules are
rolled back. `wp3-revoke.sh` removes both protocols before removing
authorization.

Normal shutdown is:

```bash
bash ./wp3-stop.sh
```

When proxy state is present, shutdown:

1. blocks new proxy-mode authorization work with the lifecycle lock;
2. removes the active-mode marker;
3. removes every per-client HTTPS/QUIC rule, then every HTTP rule;
4. stops the validated mitmdump PID;
5. removes `WP3_MITM_INPUT`;
6. continues with normal portal, WP3, hostapd and dnsmasq shutdown.

The managed lifecycle helper is also available for diagnostics:

```bash
sudo ./mitmproxy/wp3-mitmproxy-mode.sh status
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh verify-mode
```

Do not use the standalone controller for normal proxy-mode startup. It remains
available for isolated diagnostics.

## Step 6: transparent-proxy network policy

The existing airgap and domain-block controls continue to enforce non-proxied
traffic in `FORWARD`. Managed proxy mode adds `WP3_MITM_POLICY` ahead of every
per-client accept in `WP3_MITM_INPUT`.

When airgap or domain blocking is active, its companion chain:

- matches the original client address;
- matches conntrack's original destination address and port;
- rejects prohibited redirected TCP/80 and TCP/443 before mitmproxy
  accepts it.

The companion chains are:

- `WP3_AIRGAP_PROXY`;
- `WP3_DOMAIN_BLOCK_PROXY`.

Only one policy can be active. Enabling one while the other is active fails
without intentionally replacing it. Disabling a policy removes its FORWARD
hook, dispatcher hook and both owned chains. If a policy is enabled while
managed proxy mode is stopped, the companion remains unhooked until managed
startup creates `WP3_MITM_POLICY` and synchronizes it.

This preserves per-client enforcement. Filtering only mitmproxy's outbound
connections would identify the shared proxy process, not the originating
client, and is therefore not used as the isolation boundary.

## Step 7: HTTP diagnostic addon

Managed startup loads `mitmproxy/addons/wp3_diagnostic.py` and creates a
timestamped `diagnostic-YYYYMMDD-HHMMSS.jsonl` file under
`mitmproxy/.state/`. The current path is exported as `DIAGNOSTIC_LOG` in
`current-run.env`.

Each completed or failed HTTP flow writes one JSON object containing:

- UTC timestamp and flow ID;
- client IP;
- method, scheme, hostname, port and path;
- original destination IP and port;
- response status or explicit flow error;
- elapsed milliseconds.

The addon deliberately excludes request and response bodies, headers, cookies
and query strings. Diagnostic files are created as mode `0640` and owned by the
mitmproxy runtime user.

To inspect the current run:

```bash
source mitmproxy/.state/current-run.env
tail -n 20 "$DIAGNOSTIC_LOG"
```

Diagnostic logging does not replace the full mitmdump log or flow capture.
Behavior-changing HTTP blocking, timeout and throttling addons remain deferred.

## Step 8: isolated HTTPS pilot design

Step 8 is deployed and validated as a manual, one-authorized-iPhone pilot.
Normal `wp3-start.sh mitmproxy` startup and portal authorization remain
HTTP-only; HTTPS always requires the explicit action below.

This section records the Step 8 behavior and is superseded operationally by
Step 9 automatic authorized-client HTTP+HTTPS interception.

The HTTPS action:

- require the selected client to be authorized already;
- fail if another HTTPS pilot client is active;
- require the verified `0.0.0.0:8081` listener;
- extend original-destination policy dispatch to TCP/443;
- redirect only the selected client's TCP/443 traffic;
- reject only the selected client's UDP/443 traffic in an owned FORWARD chain
  so QUIC falls back to TCP;
- be removed by client revocation, startup rollback and managed shutdown;
- never be restored automatically after a restart.

Preview enablement for the already authorized pilot client:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  enable-https <client-ip>
```

Apply enablement only after reviewing the preview:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  enable-https <client-ip> --apply
```

Preview and apply HTTPS-only rollback:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  disable-https <client-ip>

sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  disable-https <client-ip> --apply
```

The managed stop path and client revocation remove HTTPS pilot state before
stopping the proxy or removing authorization. `disable-all-https --apply` is
also available for explicit recovery and leaves managed HTTP routing active.

The dedicated test iPhone will receive only the public mitmproxy CA
certificate by manual transfer. The CA private key remains under the protected
`mitmproxy/.state/conf/` directory. After installing the profile, the operator
must enable full trust in iOS Certificate Trust Settings. Pilot rollback
includes disabling trust and removing the profile from the iPhone.

Safari is the only HTTPS client in the initial pilot. Certificate-pinned
application testing and pinning bypass are explicitly deferred.

The completed pilot proved trusted Safari HTTPS interception, privacy-limited
diagnostics, UDP/443 rejection with TCP fallback, IPv6 non-bypass, paired
airgap/domain enforcement, HTTPS-only rollback, client revocation and clean
integrated shutdown.

The test iPhone's mitmproxy profile and full-trust toggle remain enabled by
operator choice after the pilot. Disable full trust or remove that profile
before using the device outside controlled testing.

## Step 9: automatic HTTP and HTTPS for authorized phones

Step 9 supersedes the manual one-client pilot as the normal managed behavior.
Start the portal and managed proxy with:

```bash
bash ./wp3-start.sh mitmproxy
```

No client address is supplied at startup. Every client that successfully
completes captive-portal authorization is automatically configured for:

- transparent TCP/80 interception;
- transparent TCP/443 interception;
- UDP/443 rejection so QUIC falls back to intercepted TCP;
- original-destination airgap or domain policy when that client is the
  currently selected policy target.

Unauthorized clients remain captive and are not HTTPS-intercepted. Existing
authorized clients are synchronized during managed startup. Revocation removes
the selected client's HTTPS/QUIC rules before its HTTP and authorization rules.
Shared TCP/443 and QUIC hooks are created for the first authorized client and
removed after the last client is revoked.

Each test phone must have the public WP3 mitmproxy CA installed and fully
trusted manually before HTTPS testing. A phone without that trust will reject
the generated HTTPS certificates; WP3 does not silently bypass interception.
Certificate-pinned applications may still reject generated certificates.

Airgap and domain blocking remain mutually exclusive and operate on one
selected client at a time, but both controls cover that client's redirected
HTTP and HTTPS traffic. Other authorized phones remain intercepted without
being included in the selected client's policy.

The composite firewall actions used by the lifecycle are:

```bash
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  enable-client <client-ip> [--apply]
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  disable-client <client-ip> [--apply]
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh sync-clients [--apply]
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh disable-all-clients [--apply]
```

Protocol-specific actions remain available for diagnostics and targeted
recovery.

## Step 10: live per-client and per-host throttle profiles

Managed startup loads `addons/wp3_throttle.py` beside the privacy-limited
diagnostic addon when `throttle` behavior mode is selected. An empty
configuration changes no traffic.

Rules match one exact WP3 client IPv4 address and one exact host. Four fixed
profiles are available:

- `regular`: no added delay or bandwidth ceiling;
- `slow`: 1000 ms latency, 512 Kbit/s download, 256 Kbit/s upload;
- `degraded`: 3000 ms latency, 128 Kbit/s download, 64 Kbit/s upload;
- `offline`: terminate matching flows.

The operator CLI is dry-run by default and atomically replaces the active
JSON file:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py profiles
python3 ./mitmproxy/wp3-mitmproxy-rules.py list
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set 172.16.0.124 api.example.com slow
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set 172.16.0.124 api.example.com slow --apply
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  remove 172.16.0.124 api.example.com --apply
python3 ./mitmproxy/wp3-mitmproxy-rules.py clear --apply
```

Valid changes apply to the next matching flow without restarting mitmproxy.
Startup refuses an invalid initial file. An invalid external live replacement
is rejected while the addon retains its last valid in-memory rules.

Bandwidth is emulated as deterministic body-size delay on buffered HTTP
messages, not packet-level progressive shaping. See
[`../THROTTLING.md`](../THROTTLING.md) for the complete contract, verification,
limitations, and cleanup.

## Runtime files

The ignored `mitmproxy/.state/` directory contains:

- the managed-mode marker and lifecycle lock;
- the active PID file;
- current-run metadata;
- the isolated mitmproxy configuration and generated CA material;
- timestamped mitmdump logs;
- timestamped flow captures.
- timestamped privacy-limited HTTP diagnostic JSONL logs.
- persistent live throttle rules in `throttle-rules.json`.
