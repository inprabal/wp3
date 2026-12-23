# WP3 Split AP and Gateway Identity

## Purpose

This workflow gives the controlled WP3 access point separate Layer-2
identities:

- AP BSSID on `wlan2`: `00:1a:2b:3c:4d:5e`
- Client gateway MAC on `br-wp3`: `00:13:37:aa:b1:80`
- IPv4 gateway on `br-wp3`: `172.16.42.1/24`

The existing namespace transit veth remains routed and is not attached to the
bridge. Legacy single-interface mode remains available.

Use these globally administered vendor MAC addresses only in an authorized,
isolated lab while the device being represented is powered off.

## Managed files and helpers

| File | Responsibility |
|---|---|
| `wp3-isolation.conf` | Central BSSID, gateway interface, gateway MAC and network profile |
| `wp3-network-config.sh` | Validates split-mode consistency and derives the client-facing interface |
| `wp3-configure-split-identity.sh` | Dry-run-first persistent enable/disable workflow |
| `wp3-identity-topology.sh` | Prepares, reconciles, reports and restores the runtime bridge |
| `wp3-provision-fixed-network.sh` | Renders hostapd bridge and dnsmasq interface settings |
| `wp3-start.sh` | Prepares the topology before WP3 and reconciles the gateway afterward |
| `wp3-verify.sh` | Verifies the radio, bridge, MACs, gateway and firewall hooks |
| `wp3-android-network-snapshot.sh` | Captures processed Android/ADB network evidence |

## Resulting topology

```text
Android client
    |
    |  BSSID 00:1a:2b:3c:4d:5e
    v
wlan2
    |
    |  bridge member
    v
br-wp3
    MAC 00:13:37:aa:b1:80
    IPv4 172.16.42.1/24
    |
    |  existing routed namespace path
    v
veth-wp3-ns
```

DHCP, DNS, portal, forwarding and mitmproxy client-ingress rules use
`br-wp3`. Hostapd continues to use the physical AP interface `wlan2`.
`wp3-arp-table.sh` also separates these roles: neighbor records come from
`br-wp3`, while associated-station records come from `wlan2`.

## Prerequisites

1. Stop WP3 and hostapd.
2. Power off the Hak5 or any device already using either requested MAC.
3. Keep `wlan2` inside `wp3-ns`.
4. Confirm the central network is `172.16.42.0/24`.
5. Run the workflow from `/home/kali/wifipumpkin3`.

The adapter, driver, bridge and hostapd preflight for these exact MAC addresses
was completed successfully before enabling the persistent workflow.

## Enable

Preview first:

```bash
cd ~/wifipumpkin3
bash ./wp3-stop.sh

./wp3-configure-split-identity.sh enable --allow-global-macs
```

Review the proposed central profile, active/default WP3 profiles and dnsmasq
configuration. Apply only if the preview retains `172.16.42.0/24`:

```bash
sudo ./wp3-configure-split-identity.sh enable \
  --allow-global-macs \
  --apply
```

Type `ENABLE-SPLIT-IDENTITY` when prompted.

The workflow creates timestamped backups before changing persistent files. It
does not start WP3.

### Defaults versus configured runtime values

`wp3-configure-split-identity.sh` provides these convenience defaults:

```text
BSSID:             00:1a:2b:3c:4d:5e
Gateway interface: br-wp3
Gateway MAC:       00:13:37:aa:b1:80
```

The runtime topology does not hardcode them. The enable workflow persists the
selected values as `WP3_BSSID`, `WP3_GATEWAY_INTERFACE` and
`WP3_GATEWAY_MAC` in `wp3-isolation.conf`. Provisioning, topology, firewall,
dnsmasq and verification helpers consume the validated central profile.

Override the defaults when enabling:

```bash
sudo ./wp3-configure-split-identity.sh enable \
  --bssid 02:11:22:33:44:55 \
  --gateway-interface br-wp3 \
  --gateway-mac 02:aa:bb:cc:dd:ee \
  --apply
```

Locally administered unicast MACs, such as addresses beginning with `02`, do
not require `--allow-global-macs`. Globally administered MACs require that
explicit option.

Do not change configured identities underneath an existing managed bridge.
To replace active split identities, stop WP3, restore single-interface mode,
then enable the new values:

```bash
bash ./wp3-stop.sh
sudo ./wp3-configure-split-identity.sh disable --apply

sudo ./wp3-configure-split-identity.sh enable \
  --bssid NEW_BSSID \
  --gateway-interface br-wp3 \
  --gateway-mac NEW_GATEWAY_MAC \
  --allow-global-macs \
  --apply
```

## Start

```bash
bash ./wp3-start.sh
```

At the WiFi-Pumpkin console:

1. Type `start`.
2. Wait for hostapd to report that it is running.
3. Detach with `Ctrl+B`, then `D`.

Startup performs these operations:

1. Creates `br-wp3` inside `wp3-ns`.
2. Applies the configured BSSID to `wlan2`.
3. Attaches `wlan2` to `br-wp3`.
4. Applies the gateway MAC to `br-wp3`.
5. Starts WiFi-Pumpkin/hostapd.
6. Moves or confirms `172.16.42.1/24` on `br-wp3`.
7. Starts dnsmasq, portal and client-facing firewall rules.

Normal `wp3-stop.sh` preserves this managed topology. Use the disable workflow
when the bridge must be removed.

### Restart compatibility

WiFi-Pumpkin 1.1.7 uses the legacy command `route add` during static-mode
startup. When the preserved split bridge already owns the connected client
route, an unpatched restart exits with:

```text
SIOCADDRT: File exists
```

`wp3-route-exists-idempotent.patch` treats only that exact duplicate-route
result as an already-satisfied restart condition. Other interface or route
errors remain fatal. `wp3-install-fixed-deployment.sh` verifies and applies
this compatibility patch for fresh installations.

For an existing deployment, stop WP3 and apply the verified incremental patch:

```bash
cd ~/wifipumpkin3
bash ./wp3-stop.sh

sha256sum -c wp3-route-exists-idempotent.patch.sha256
patch --dry-run --forward --batch -p1 -d / \
  < wp3-route-exists-idempotent.patch
sudo patch --forward --batch --backup --version-control=numbered \
  -p1 -d / < wp3-route-exists-idempotent.patch
```

The dry-run must succeed before the privileged patch command is run.

## Verify on the Pi

```bash
sudo ./wp3-identity-topology.sh status
bash ./wp3-verify.sh
```

Expected identity status:

```text
Runtime AP MAC:     00:1a:2b:3c:4d:5e
Runtime AP master:  br-wp3
Runtime client MAC: 00:13:37:aa:b1:80
Gateway address:    172.16.42.1/24 on br-wp3
```

An authorization warning is expected until a captive client receives an
explicit `WP3_AUTH` ACCEPT rule. It does not mean the client failed to
associate.

TLS bytes logged as an HTTP 400 response by the Flask portal indicate that a
client sent HTTPS to the plain HTTP portal listener. They are not a hostapd,
bridge or mitmproxy startup failure.

## Verify from Android

Confirm the advertised BSSID:

```bash
adb shell cmd wifi start-scan
sleep 5
adb shell cmd wifi list-scan-results |
  grep -Ei 'Zimperium-WP3-Lab|00:1a:2b:3c:4d:5e'
```

After connecting, confirm the gateway neighbor:

```bash
adb shell ping -c 1 172.16.42.1
adb shell ip neigh show 172.16.42.1
```

Expected neighbor:

```text
172.16.42.1 dev wlan0 lladdr 00:13:37:aa:b1:80
```

`STALE`, `DELAY` and `REACHABLE` are normal neighbor-cache states.

## Capture comparable Android snapshots

Run the helper on the Mac or other ADB host, not inside the Pi namespace.

WP3:

```bash
./wp3-android-network-snapshot.sh \
  --label wp3 \
  --ssid Zimperium-WP3-Lab \
  --gateway 172.16.42.1
```

Hak5:

```bash
./wp3-android-network-snapshot.sh \
  --label hak5 \
  --ssid Zimperium_free_wifi \
  --gateway 172.16.42.1
```

Reports are saved under `reports/`. Compare selected reports with:

```bash
diff -u reports/android-network-hak5-*.txt \
  reports/android-network-wp3-*.txt
```

The helper records Android-processed Wi-Fi identity, scan data, IPv4/IPv6,
routes, gateway neighbor, DNS, connectivity validation, captive-portal state
and VPN state. It does not expose raw beacon information elements.

## Disable and restore

Stop application services, then preview and apply the disable workflow:

```bash
bash ./wp3-stop.sh
./wp3-configure-split-identity.sh disable
sudo ./wp3-configure-split-identity.sh disable --apply
```

Type `DISABLE-SPLIT-IDENTITY` when prompted.

The workflow:

1. Removes the gateway address from `br-wp3`.
2. Detaches `wlan2`.
3. Deletes the managed bridge.
4. Restores the original radio type, MAC, link state and gateway placement.
5. Removes stale hostapd `bridge` configuration.
6. Returns dnsmasq and firewall consumers to `wlan2`.

The restoration helper compares the current radio type with the recorded type
before invoking `iw`. For a required AP-mode transition, it uses the `__ap`
setter accepted by `iw` while continuing to verify the reported runtime type
as `AP`.

Do not use `wp3-interface-handoff.sh detach` while split identity state exists.
The handoff helper refuses this unsafe transition and directs the operator to
restore the topology first.

## State and backups

Runtime restoration state:

```text
/var/lib/wp3-isolation/split-identity.state
```

Persistent workflows create timestamped backups of:

- `wp3-isolation.conf`
- Active Kali-user WP3 `config.ini`
- Installed default WP3 `config.ini`
- `/etc/wp3/dnsmasq.conf`

Do not delete the runtime state file manually. Use the supported disable
workflow.

## Current validation result

The implementation was verified at four layers:

1. Configuration and provisioning tests passed.
2. Pi runtime verification passed with zero failures.
3. Android observed BSSID `00:1a:2b:3c:4d:5e`.
4. Android resolved gateway `172.16.42.1` to
   `00:13:37:aa:b1:80`.

The MTD product still did not raise the Hak5 rogue-AP alert. Therefore the
BSSID, gateway MAC, open security, channel, IPv4 topology, DNS and Android
validated state were not sufficient under the tested conditions.

Remaining controlled comparison areas include:

- Exact SSID and alert deduplication/cooldown
- DHCP lease and option fingerprint
- IPv6 ULA, routes and DNS
- Raw beacon/probe-response information elements
- PineAP-specific management-frame behavior

Raw beacon and probe-response analysis requires monitor-mode packet capture;
the ADB helper cannot provide those frames.
