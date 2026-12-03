# WP3 mitmproxy integration

This directory contains WP3-specific mitmproxy controls and rules.

The complete design, lifecycle contract and phased implementation plan are in
[`APPROACH.md`](APPROACH.md).

Planned and completed Raspberry Pi changes, verification evidence and rollback
records are maintained in [`CHANGE_TRACK.md`](CHANGE_TRACK.md).

## Step 1: isolated transparent proxy startup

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
adds that client's INPUT accept and TCP/80 redirect while managed proxy mode is
active. If proxy routing fails, newly added authorization rules are rolled
back. `wp3-revoke.sh` removes proxy routing before removing authorization.

Normal shutdown is:

```bash
bash ./wp3-stop.sh
```

When proxy state is present, shutdown:

1. blocks new proxy-mode authorization work with the lifecycle lock;
2. removes the active-mode marker;
3. removes every per-client redirect and INPUT accept;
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
- rejects prohibited redirected TCP/80 before mitmproxy accepts it.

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

## Runtime files

The ignored `mitmproxy/.state/` directory contains:

- the managed-mode marker and lifecycle lock;
- the active PID file;
- current-run metadata;
- the isolated mitmproxy configuration and generated CA material;
- timestamped mitmdump logs;
- timestamped flow captures.
- timestamped privacy-limited HTTP diagnostic JSONL logs.
