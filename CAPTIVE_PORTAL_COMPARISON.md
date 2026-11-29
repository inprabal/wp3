# Captive Portal Implementation Comparison

## Purpose

This document compares the captive portal behavior observed for:

- `Zimperium-WP3-Lab`, captured in [`logs/rasppi.log`](logs/rasppi.log)
- `Starbucks_free_wifi`, captured in [`logs/hak5.log`](logs/hak5.log)

It explains which implementation is technically stronger and why the
Zimperium application may detect `Starbucks_free_wifi` reliably while
frequently missing `Zimperium-WP3-Lab`.

## Executive summary

Android successfully detects both Wi-Fi networks as captive portals and opens
its captive portal login activity for both.

`Zimperium-WP3-Lab` has the better captive portal implementation because it:

- Returns an explicit HTTP `302` redirect to the portal.
- Uses the documented WP3 client subnet and gateway.
- Keeps DNS resolution working during portal detection.
- Changes connectivity probes from redirects to `204 No Content` after
  authorization.
- Reaches a clean Android `VALIDATED` state.

`Starbucks_free_wifi` is nevertheless detected more reliably by the current
Zimperium application. The likely reason is not that Starbucks has a better
portal. Its captive state remains observable for approximately 20 seconds,
whereas WP3 captive intervals of approximately 2.8 and 5.3 seconds were
observed. The shorter 2.8-second interval occurred when the user immediately
submitted WP3's one-click portal. By contrast, the Starbucks/Hak5 portal
requires text entry, which naturally keeps the network captive longer. The
Zimperium VPN is also established during the short WP3 interval, which may
cause the application to inspect the VPN or default network instead of the
underlying Wi-Fi network.

A controlled dwell-time test confirmed the timing dependency: the application
missed WP3 when login was completed quickly but detected it when the user
remained on the portal page longer before authorizing. Text entry does not make
Hak5's captive implementation better; it only extends the application's
opportunity to observe the captive state.

The most likely remediation is therefore application-side:

1. Monitor the underlying non-VPN Wi-Fi network continuously.
2. Process `onCapabilitiesChanged()` events.
3. Record `NET_CAPABILITY_CAPTIVE_PORTAL` as soon as it appears.
4. Preserve that observation for the connection episode.
5. Track the underlying Wi-Fi independently from the VPN/default network.
6. Bind fallback probes to the specific Wi-Fi `Network`.
7. Delay VPN establishment until captive portal evaluation is complete when
   possible.

## Evidence sources and limitations

The comparison uses Android system logs and a controlled WP3 packet capture.
Together they establish:

- Wi-Fi association
- DHCP configuration
- Android connectivity probes
- Android captive portal classification
- Captive portal activity launch
- VPN establishment
- Transition to or loss of Android validation
- DNS and HTTP probe timing
- Portal page and static-asset timing
- Portal form submission and authorization response timing
- The transition from captive `302` responses to successful `200` and `204`
  responses

The evidence does not expose the Zimperium application's captive portal
detection implementation. Conclusions about the exact callback, polling, or
network-selection defect are therefore inferred from timing and Android
network state, not a source-code audit.

The packet capture correlates the login `POST` with the transition to
successful Internet probes, but it does not contain a complete server-side
audit trail identifying the exact firewall-rule insertion timestamp.

## Network-level comparison

| Property | `Zimperium-WP3-Lab` | `Starbucks_free_wifi` |
|---|---|---|
| Captured log | `logs/rasppi.log` | `logs/hak5.log` |
| Security | Open network | Open network |
| AP BSSID | `bc:f6:85:03:36:5b` | `00:c0:0a:00:c0:0a` |
| Client randomized MAC | `16:46:10:6e:32:ad` | `9e:c7:a3:05:75:03` |
| Client IPv4 address | `172.16.0.142/24` | `172.16.42.141/24` |
| Gateway | `172.16.0.1` | `172.16.42.1` |
| DNS server | `172.16.0.1` | `172.16.42.1` |
| DHCP lease | 43,200 seconds | 43,200 seconds |
| Initial HTTP probe response | `302 FOUND` | `200 OK` with HTML |
| Explicit portal location | `http://172.16.0.1:8080/` | Not supplied as a conventional redirect |
| Observed portal server | Werkzeug/Python | nginx/PHP |
| Android detects captive portal | Yes | Yes |
| Android opens login activity | Yes | Yes |
| Post-authorization probe | `204 No Content` | Temporarily `204 No Content` |
| Final state in captured log | `VALIDATED` | Validation later removed |
| Approximate captive interval | 5.3 seconds | 20 seconds |
| Current application detection | Frequently missed | Reliably detected |

The different client MAC addresses are consistent with Android per-network
MAC randomization. A single device can use a different randomized MAC address
for each SSID.

## `Zimperium-WP3-Lab` behavior

### Association and DHCP

The device associates with:

```text
SSID: Zimperium-WP3-Lab
BSSID: bc:f6:85:03:36:5b
```

DHCP supplies:

```text
Address: 172.16.0.142/24
Gateway: 172.16.0.1
DNS:     172.16.0.1
Lease:   43200 seconds
```

This matches the WP3 subnet and gateway documented in the repository.

### Captive portal detection

Android connectivity-check DNS requests resolve successfully. An HTTP probe
then receives:

```http
HTTP/1.1 302 FOUND
Location: http://172.16.0.1:8080/
Server: Werkzeug/3.1.8 Python/3.13.14
```

Android consequently:

1. Marks the network as `CAPTIVE_PORTAL`.
2. Records the explicit portal redirect URI.
3. Opens `CaptivePortalLoginActivity`.

This is conventional and deterministic captive portal behavior.

### Authorization and validation

Before authorization, connectivity probes receive `302` redirects to the
portal. After authorization, the same HTTP and HTTPS connectivity probes
receive:

```http
HTTP/1.1 204 No Content
```

Android then changes the network capabilities from:

```text
CAPTIVE_PORTAL
```

to:

```text
VALIDATED
```

and closes the captive portal activity.

### WP3 portal implementation

The portal behavior is implemented in [`wp3-portal.py`](wp3-portal.py):

- `GET /` renders the login page.
- `POST /` validates the CSRF token and invokes the authorization service.
- Probe paths return an explicit `302` redirect to
  `http://172.16.0.1:8080/`.
- A client is not authorized merely by requesting the login page.

The firewall design also denies forwarding by default and permits clients
only after an authorization rule is inserted.

## `Starbucks_free_wifi` behavior

### Association and DHCP

The device associates with:

```text
SSID: Starbucks_free_wifi
BSSID: 00:c0:0a:00:c0:0a
```

DHCP supplies:

```text
Address: 172.16.42.141/24
Gateway: 172.16.42.1
DNS:     172.16.42.1
Lease:   43200 seconds
```

This does not match the repository's documented WP3 `172.16.0.0/24`
configuration and therefore represents a separate runtime implementation.

### Captive portal detection

An HTTP connectivity probe expecting `204 No Content` instead receives:

```http
HTTP/1.1 200 OK
Content-Type: text/html; charset=UTF-8
Server: nginx/1.19.6
X-Powered-By: PHP/7.4.33
```

Android treats an unexpected HTML `200` response as evidence of a captive
portal. It marks the network as `CAPTIVE_PORTAL` and opens
`CaptivePortalLoginActivity`.

This works, but it is less explicit than returning a `302` with a portal
`Location` header.

### HTTPS and DNS behavior

The Starbucks flow produces an HTTPS probe failure:

```text
SSLException: Unable to parse TLS packet header
```

This indicates that the HTTPS request received data that was not a valid TLS
response. Captive portals should not attempt to provide plaintext portal
content on an HTTPS connection.

The network later returns a valid `204` for a Google HTTP connectivity probe
and is temporarily marked `VALIDATED`. Shortly afterward, DNS resolution for
vendor connectivity-check hostnames fails. Android removes validation and
reports lost internet connectivity.

## Which implementation is better?

`Zimperium-WP3-Lab` is the better implementation.

### Reasons

1. **Explicit redirect**

   WP3 returns `302 FOUND` with an unambiguous portal URL. Starbucks relies on
   Android recognizing an unexpected HTML `200`.

2. **Predictable Android behavior**

   WP3 gives Android the exact portal destination. This avoids depending on
   device-specific handling of intercepted success-check pages.

3. **Correct post-authorization transition**

   WP3 changes from `302` before authorization to `204` after authorization.
   This is the expected captive portal lifecycle.

4. **Working DNS**

   WP3 resolves the Android and vendor connectivity-check domains needed for
   validation. Starbucks later fails to resolve some of those domains.

5. **Stable validation**

   WP3 reaches `VALIDATED` in the captured log. Starbucks reaches validation
   only temporarily and then loses it.

6. **Configuration alignment**

   WP3 uses the documented `172.16.0.0/24` network. Starbucks uses a different
   runtime subnet.

### Why Starbucks is easier for the application to detect

Detection reliability and implementation quality are separate concerns.

Starbucks is easier for the current application to detect because its captive
state lasts much longer. A slow poller or delayed check has more opportunity
to observe it. This does not make the Starbucks implementation technically
better.

## Detection timeline comparison

### `Zimperium-WP3-Lab`

```text
16:49:28.816  Wi-Fi network becomes available
16:49:28.911  Android adds CAPTIVE_PORTAL
16:49:30.442  Zimperium VPN establishes tun0
16:49:30.467  Zimperium VPN establishes tun1
16:49:34.231  Android removes CAPTIVE_PORTAL and adds VALIDATED
```

Approximate observable captive interval: **5.3 seconds**.

### `Starbucks_free_wifi`

```text
16:46:28.921  Wi-Fi network becomes available
16:46:29.243  Android adds CAPTIVE_PORTAL
16:46:30.625  Zimperium VPN is established
16:46:49.5    Connectivity probe begins returning 204
```

Approximate observable captive interval: **20 seconds**.

The Starbucks interval is approximately four times longer than this earlier
WP3 Android-log interval.

### Controlled WP3 packet-capture run

A later controlled capture measured a shorter WP3 lifecycle:

```text
18:47:39.136  DHCP request
18:47:39.138  DHCP reply assigning 172.16.0.142
18:47:39.339  First captive HTTP probe
18:47:39.343  WP3 returns 302 FOUND
18:47:39.369  Portal GET /
18:47:39.374  Portal returns 200 OK
18:47:41.769  User submits portal POST /
18:47:42.016  Portal returns authorization response
18:47:42.100  First successful non-captive HTTP response
18:47:42.165  First successful 204 validation response
```

Measured results:

- DHCP response: approximately **1.8 ms**
- Initial captive redirect: approximately **3.6 ms**
- Portal HTML response: approximately **5 ms**
- Portal authorization response: approximately **247 ms**
- Captive-to-validated interval: approximately **2.82 seconds**
- First successful `204`: approximately **150 ms** after the portal response

The captive state in this run was therefore about seven times shorter than the
approximately 20-second Starbucks/Hak5 interval.

## Controlled portal dwell-time experiment

WP3 does not require text entry, so a user can press Login immediately.
Starbucks/Hak5 requires text entry, including opening the keyboard and entering
data, which naturally delays authorization.

A controlled A/B test confirmed the effect:

```text
Immediate WP3 login:          MTD may miss the captive portal
Remain on WP3 portal longer:  MTD detects the captive portal
```

The text field itself does not improve captive detection. It only increases
the time between the first captive result and successful authorization.

This confirms the application-level symptom:

> MTD detection currently depends on how long the user remains on the portal
> before authorization. A fast one-click portal can be missed even though
> Android detects and displays it correctly.

Fast one-click portals are valid real-world implementations. Adding text
fields or artificial delay to WP3 can help reproduce the race, but it is not a
production remediation.

## Confirmed MTD issue

**Issue:** MTD misses short-lived captive portals.

**Expected behavior:** MTD records a captive portal as soon as Android reports
it, regardless of how quickly the user completes authorization.

**Observed behavior:** MTD frequently misses WP3 when the user immediately
presses Login, but detects WP3 when the user remains on the portal page longer.
Starbucks/Hak5 is detected consistently because its text-entry workflow keeps
the connection captive longer.

The dwell-time experiment confirms a timing or state-observation defect. The
available evidence does not by itself determine whether the implementation
uses slow polling, misses `onCapabilitiesChanged()`, inspects the VPN/default
network, or discards captive history after validation.

## Probable causes of missed WP3 detection

### 1. One-time detection in `onAvailable()`

Android reports that the Wi-Fi network is available before it finishes
evaluating captive portal capabilities.

For WP3:

```text
Network available:  16:49:28.816
CAPTIVE_PORTAL:     16:49:28.911
```

An application that checks only during `onAvailable()` can observe neither
`CAPTIVE_PORTAL` nor `VALIDATED` and incorrectly classify the network.

The application should continue processing `onCapabilitiesChanged()`.

### 2. Polling interval is longer than the captive interval

If the application polls every 3, 5, 10, or 15 seconds, it can miss the
complete 2.82-second WP3 captive interval. Starbucks remains captive long
enough for the same poller to detect it.

### 3. VPN becomes the active network

The Zimperium VPN is established while WP3 is still captive. Calls such as
`ConnectivityManager.getActiveNetwork()` may then return the VPN network
instead of the underlying Wi-Fi network.

The VPN network may not expose the Wi-Fi network's
`NET_CAPABILITY_CAPTIVE_PORTAL` capability.

### 4. HTTP probes use the default route

An application HTTP client normally uses the default network. After VPN
establishment, its captive portal probe may travel through the VPN rather than
through WP3.

The result then describes VPN connectivity, not the underlying Wi-Fi portal.

### 5. Captive history is not retained

WP3 quickly transitions from `CAPTIVE_PORTAL` to `VALIDATED`. If the
application reports only the current state, evidence that the connection
encountered a portal disappears after authorization.

The application should retain a per-connection observation such as:

```text
encounteredCaptivePortal = true
```

until that Wi-Fi connection ends.

### 6. Pending validation is treated as not captive

Immediately after Wi-Fi connection, a network may have neither
`CAPTIVE_PORTAL` nor `VALIDATED`. This is an evaluation-pending state, not
proof that no portal exists.

### 7. Detection depends on a specific HTTP response

If the application recognizes only an unexpected HTML `200`, it will detect
the Starbucks behavior but may fail to recognize WP3's standards-oriented
`302` response.

A detector should recognize both:

- `30x` with a portal `Location`
- Unexpected `200` HTML when `204` was expected

### 8. Detection depends on SSID or network-specific history

SSID should identify the connection, not determine whether it is captive.
Saved-network state, per-SSID caching, or allowlist logic can produce
different results for otherwise equivalent portal behavior.

## Recommended Android detection design

### Priority 0: Monitor the underlying non-VPN Wi-Fi network

Use a network request equivalent to:

```kotlin
val request = NetworkRequest.Builder()
    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
    .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
    .build()
```

This reduces the risk of examining the application's own VPN network.
Do not require `NET_CAPABILITY_VALIDATED` in this request because a captive
network is not yet validated.

### Priority 0: Use an event-driven state machine

Process capability changes for each Wi-Fi `Network`:

```kotlin
override fun onCapabilitiesChanged(
    network: Network,
    capabilities: NetworkCapabilities
) {
    when {
        capabilities.hasCapability(
            NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL
        ) -> recordCaptivePortal(network)

        capabilities.hasCapability(
            NetworkCapabilities.NET_CAPABILITY_VALIDATED
        ) -> recordValidated(network)

        else -> recordEvaluationPending(network)
    }
}
```

Do not make the final decision solely from `onAvailable()`.

### Priority 0: Preserve the connection episode

Track state by Android `Network` and Wi-Fi identity:

```text
available
  -> evaluation pending
  -> captive observed
  -> validated after portal
  -> lost
```

Once `captive observed` occurs, retain it until `onLost()` for that network.
Do not clear the observation when `NET_CAPABILITY_VALIDATED` subsequently
appears. The application should be able to report:

```text
Current state: VALIDATED
Wi-Fi security: OPEN
Captive portal encountered during this association: YES
```

### Priority 0: Keep VPN and Wi-Fi state separate

Do not rely only on `ConnectivityManager.getActiveNetwork()`. Once the MTD VPN
starts, the active network may represent the VPN instead of the underlying
Wi-Fi. Maintain capability and connection-episode state independently for each
Android `Network`.

### Priority 1: Sequence VPN establishment after portal evaluation

Preferred sequence:

```text
Wi-Fi connected
  -> wait for CAPTIVE_PORTAL or VALIDATED
  -> complete captive login when required
  -> wait for VALIDATED
  -> start VPN
```

If the VPN must start immediately, all Wi-Fi inspection and fallback probes
must explicitly use the underlying non-VPN Wi-Fi `Network`.

### Priority 1: Bind fallback probes to the Wi-Fi network

Use the selected Android `Network` rather than the process default route:

```kotlin
val connection =
    network.openConnection(probeUrl) as HttpURLConnection

connection.instanceFollowRedirects = false
```

Interpret results conservatively:

| Result | Interpretation |
|---|---|
| Expected `204` | Validated internet |
| `30x` with `Location` | Captive portal |
| Unexpected HTML `200` | Probable captive portal |
| DNS failure | Inconclusive |
| Timeout | Inconclusive |
| TLS failure | Inconclusive; possible captive interference |

DNS, timeout, and TLS errors can also result from ordinary connectivity
failures and should not independently prove that a portal exists.

### Priority 1: Recognize all expected captive response patterns

The detector must handle:

- Expected `204`, received `30x` with a portal `Location`
- Expected `204`, received `200` portal HTML
- Expected known response body, received different content
- Redirect to a local portal address
- Android reporting `NET_CAPABILITY_CAPTIVE_PORTAL`

Detection must not depend only on `status == 302` or only on unexpected HTML.

### Priority 2: Add timestamped detection telemetry

Record timestamps for:

- Wi-Fi callback registration
- `onAvailable()`
- Every `onCapabilitiesChanged()`
- First captive capability
- VPN startup
- Portal authorization
- First validated capability
- `onLost()`

Include the Android `Network` identifier, transports, capabilities, SSID when
available, and whether the event describes Wi-Fi or VPN.

### Priority 2: Add short-lived captive regression tests

Test captive intervals of:

- Less than 1 second
- 3 seconds
- 5 seconds
- 10 seconds
- 20 seconds

For each duration, verify that MTD records the captive observation even if the
network is already validated when the result is displayed. Include portals
with one-click acceptance, text entry, unexpected `200` HTML, and explicit
`302` redirects.

## Remaining WP3 gaps

WP3 is the better portal implementation, but it still has areas to improve.

### Hard-coded network values

The portal currently hard-codes:

- `172.16.0.0/24`
- `172.16.0.1`
- `172.16.0.1:8080`

These values should come from the same authoritative configuration used by
DHCP, firewall, and startup scripts.

### IP-based authorization

Authorization is primarily tied to the client IPv4 address. A stronger design
should validate that the address belongs to a current DHCP lease and, where
reliable, correlate it with the client MAC.

### Platform coverage

Automated portal checks should cover:

- Android connectivity probes
- Apple captive network assistant probes
- Microsoft NCSI probes
- Firefox captive portal probes

### Server-side auditability

Portal and authorization logs should correlate:

- Client IP
- Current DHCP lease
- Client MAC when available
- Portal form submission
- Authorization command result
- Firewall rule insertion
- First successful post-authorization `204`
- Revocation or lease expiration

## Final assessment

| Question | Assessment |
|---|---|
| Which portal is implemented better? | `Zimperium-WP3-Lab` |
| Which portal does Android detect correctly? | Both |
| Which portal does the current application detect reliably? | `Starbucks_free_wifi` |
| Which portal is frequently missed? | `Zimperium-WP3-Lab` |
| Does the missed result prove WP3 is not captive? | No |
| Controlled WP3 captive interval | Approximately 2.82 seconds |
| Controlled dwell-time result | MTD detects WP3 when authorization is delayed |
| Most probable cause | Short captive interval plus callback/polling or VPN/default-network race |
| Primary remediation area | Application network monitoring |

The key conclusion is:

> `Zimperium-WP3-Lab` follows a cleaner captive portal lifecycle, but its
> short-lived captive state exposes weaknesses in the application's detection
> timing and network selection. The application should monitor capability
> changes on the underlying non-VPN Wi-Fi network and preserve any observed
> captive state for the duration of the connection. Portal form complexity and
> user typing time must not determine whether MTD records the event.
