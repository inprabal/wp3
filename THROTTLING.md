# WP3 Mitmproxy Throttling

Throttling is loaded only when managed mode starts with:

```bash
bash ./wp3-start.sh mitmproxy throttle
```

The legacy `bash ./wp3-start.sh mitmproxy` form is equivalent. Starting with
`response-modifier` or `none` does not load the throttle addon, and the
existing throttle rules remain stored for a later throttle-mode start.

## Purpose

WP3 throttling applies named HTTP/HTTPS network profiles to one exact client
IP and one exact host. Rules are evaluated inside mitmproxy after WP3
authorization, airgap, domain-block, DNS, and transparent-routing controls.

The feature is intended for controlled application resilience testing. It
does not modify Wi-Fi association, DHCP, DNS, or traffic from other clients.

See the traceable manual cases in
[`TEST_SCENARIOS.md`](TEST_SCENARIOS.md#throttling-scenarios).

## Profiles

| Profile | Added latency | Download | Upload | Behavior |
|---|---:|---:|---:|---|
| `regular` | 0 ms | Unlimited | Unlimited | No behavior change |
| `slow` | 1000 ms | 512 Kbit/s | 256 Kbit/s | Moderate degradation |
| `degraded` | 3000 ms | 128 Kbit/s | 64 Kbit/s | Severe degradation |
| `offline` | N/A | N/A | N/A | Terminates each matching flow |

Latency is added once before the matching request is sent upstream. Upload
and download delays are calculated from the buffered request and response
body sizes.

This produces deterministic HTTP-level completion delays. It is not
packet-level traffic shaping: clients do not receive a progressively paced
byte stream, TCP characteristics are unchanged, and non-HTTP traffic is not
affected. Use Linux `tc` in a separately designed network-control phase when
packet-level bandwidth, jitter, loss, or reordering is required.

## Rule scope

Every rule requires:

- one IPv4 client inside `172.16.0.0/24`;
- one exact normalized host;
- one named profile.

Host matching is case-insensitive and ignores one trailing dot. Wildcards,
schemes, ports, paths, and query strings are rejected. A rule for
`api.example.com` does not match `cdn.api.example.com`.

Rules do not authorize clients and do not bypass firewall policy. If airgap
or domain blocking rejects the original destination, the flow never reaches
the throttling addon.

## Runtime files

Managed startup loads:

- `mitmproxy/addons/wp3_profiles.py` for strict parsing and profile values;
- `mitmproxy/addons/wp3_throttle.py` for matching and flow behavior;
- `mitmproxy/.state/throttle-rules.json` for live rules.

On the first managed start, the controller creates an empty rules file as mode
`0640`, owned by the mitmproxy runtime user. The current path is exported as
`THROTTLE_RULES` in `mitmproxy/.state/current-run.env`.

Managed startup refuses to start mitmproxy when the initial file is missing,
unreadable, malformed, contains unknown fields, uses an unsupported profile,
or has duplicate client/host rules.

## Show profiles

Run from `/home/kali/wifipumpkin3`:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py profiles
```

## List or validate rules

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py list
python3 ./mitmproxy/wp3-mitmproxy-rules.py validate
```

The default rules file is
`mitmproxy/.state/throttle-rules.json`. Use `--file <path>` before the action
only for isolated testing or recovery.

## Set a rule

Commands are dry-run by default:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set 172.16.0.124 api.example.com slow
```

Review the complete planned JSON, then apply:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set 172.16.0.124 api.example.com slow --apply
```

Setting the same client and host again replaces its profile atomically:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set 172.16.0.124 api.example.com degraded --apply
```

The running addon detects a successful atomic replacement and uses it for the
next matching flow. Existing in-flight flows retain the profile selected when
their request began.

## Simulate offline HTTP/HTTPS

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  set 172.16.0.124 api.example.com offline --apply
```

The addon terminates matching HTTP and HTTPS flows. It does not disconnect
Wi-Fi, block DNS, or affect a different host or client.

## Remove a rule

Dry run:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  remove 172.16.0.124 api.example.com
```

Apply:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py \
  remove 172.16.0.124 api.example.com --apply
```

Removal fails explicitly when the exact rule does not exist.

## Clear all rules

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py clear
python3 ./mitmproxy/wp3-mitmproxy-rules.py clear --apply
```

Clearing rules does not stop mitmproxy or change client authorization.

## Live-update safety

The CLI:

- validates every client, host, profile, field, and duplicate;
- serializes changes under an advisory lock;
- writes a complete temporary file;
- flushes it to disk;
- atomically replaces the active file;
- preserves mode and ownership when invoked through `sudo`.

If another process writes an invalid live file, the addon logs one rejection
and retains the last valid in-memory rules. Restart remains fail-closed:
managed startup refuses the invalid file until it is repaired.

## Verification

Confirm the rule:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py list
```

Inspect current runtime paths:

```bash
source mitmproxy/.state/current-run.env
printf 'Rules: %s\nLog: %s\n' "$THROTTLE_RULES" "$LOG_FILE"
```

Use a unique path for each timing request and correlate:

- device-observed completion time;
- request/response body size;
- normal mitmdump log;
- privacy-limited diagnostic duration;
- absence of delay for an unmatched host or client.

The diagnostic duration starts before throttling and therefore includes the
configured latency and body-size delay.

## Cleanup

Remove the test rule or clear all rules:

```bash
python3 ./mitmproxy/wp3-mitmproxy-rules.py clear --apply
```

Then run one unique HTTP and HTTPS request and confirm normal completion time.

Rules persist across managed stop/start so an operator does not accidentally
lose a configured test. Clear them explicitly before a neutral baseline or
release test.

## Out of scope

This phase does not:

- capture request or response headers or bodies;
- provide an operator dashboard;
- inject or modify response content;
- shape DNS, raw TCP, UDP, QUIC, VPN tunnel, or other non-HTTP traffic;
- emulate packet loss, jitter, reordering, or progressive bandwidth.

Selective bounded capture and an operator dashboard are planned as a separate
opt-in phase with redaction, retention, access-control, and storage limits.
