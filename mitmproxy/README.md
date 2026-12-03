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

## Runtime files

The ignored `mitmproxy/.state/` directory contains:

- the active PID file;
- current-run metadata;
- the isolated mitmproxy configuration and generated CA material;
- timestamped mitmdump logs;
- timestamped flow captures.
