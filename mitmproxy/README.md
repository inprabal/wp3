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

## Runtime files

The ignored `mitmproxy/.state/` directory contains:

- the active PID file;
- current-run metadata;
- the isolated mitmproxy configuration and generated CA material;
- timestamped mitmdump logs;
- timestamped flow captures.
