# WP3 Wi-Fi Speed Troubleshooting

## Purpose

This document records the investigation into low Internet speed for clients
connected to the WP3 captive portal. It preserves the findings, validated
configuration changes, verification steps, and rollback procedure.

The validated configuration change is also captured independently in:

```text
wp3-config-80211n-20261129.patch
```

This is a configuration-only patch. It does not replace or modify the
historical `wp3-core-20261120.patch`.

## Current status

The proposed WiFi-Pumpkin3 application configuration change has been applied.
WP3 restarted successfully, the generated `hostapd.conf` contains the intended
802.11n and WMM settings, and the user reported a large throughput
improvement. Exact before-and-after measurements and a final startup-log
review have not yet been recorded.

Current checklist:

- [x] Confirmed PumpkinProxy is disabled in the effective Kali configuration.
- [x] Confirmed Sniffkin3 is disabled in the effective Kali configuration.
- [x] Confirmed `noproxy=true`.
- [x] Confirmed no active PumpkinProxy or Sniffkin3 process.
- [x] Checked wireless client signal.
- [x] Tested `wlan2` with MTU 1500.
- [x] Restored `wlan2` to the WP3 default MTU 1400.
- [x] Confirmed changing MTU did not improve speed.
- [x] Identified missing 802.11n and WMM settings in generated `hostapd.conf`.
- [ ] Back up the effective WP3 `config.ini`.
- [x] Enable custom hostapd configuration.
- [x] Add `wmm_enabled=1`.
- [x] Restart WP3.
- [x] Verify the generated hostapd configuration.
- [ ] Check hostapd startup logs.
- [x] Repeat the same speed test.
- [ ] Record the before-and-after speed results.

Settings verified after the change:

```ini
enable_hostapd_config=true
wmm_enabled=1
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

The backup step remains unchecked because backup creation has not yet been
confirmed in this work log.

Settings verified in the regenerated `hostapd.conf` after restart:

```ini
interface=wlan2
channel=11
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
wmm_enabled=1
```

This confirms that WP3 copied the custom `[hostapd_config]` settings into the
active generated configuration. Runtime log review and the controlled speed
values remain pending.

## Checklist verification procedures

Use the procedures below to reproduce the evidence for each checklist item.
Run commands from the WP3 host unless a step explicitly refers to the client
device.

### Confirm PumpkinProxy, Sniffkin3, and no-proxy settings

Read the settings by section so that similarly named UI color entries are not
mistaken for module status:

```bash
sudo python3 - <<'PY'
import configparser

path = "/home/kali/.config/wifipumpkin3/config/app/config.ini"
config = configparser.ConfigParser(
    inline_comment_prefixes=("#", ";"),
    interpolation=None,
)

with open(path, encoding="utf-8") as config_file:
    config.read_file(config_file)

for section, key in (
    ("mitm_modules", "sniffkin3"),
    ("proxy_plugins", "pumpkinproxy"),
    ("proxy_plugins", "noproxy"),
):
    print(f"{section}.{key}={config.get(section, key)}")
PY
```

Expected:

```text
mitm_modules.sniffkin3=false
proxy_plugins.pumpkinproxy=false
proxy_plugins.noproxy=true
```

This command verifies these checklist items:

- PumpkinProxy is disabled.
- Sniffkin3 is disabled.
- `noproxy=true`.

The file under `/home/kali` is authoritative because `wp3-start.sh` launches
WP3 with `HOME=/home/kali`.

### Confirm no proxy or sniffer process is active

```bash
sudo ip netns exec wp3-ns pgrep -af \
  '[p]umpkinproxy|[m]itmproxy|[s]niffkin3|[t]cpdump|[t]shark' ||
echo "No proxy or sniffer process found"
```

Expected:

```text
No proxy or sniffer process found
```

The bracketed process-name patterns prevent `pgrep` from matching its own
command line.

### Check wireless client signal

```bash
sudo ip netns exec wp3-ns iw dev wlan2 station dump
```

Record the `signal` value for the test client. During this investigation, the
observed values were `-42 dBm` and `-54 dBm`, both of which indicate good
signal strength.

Also record interface counters:

```bash
sudo ip netns exec wp3-ns ip -s link show wlan2
```

Compare RX/TX errors and dropped packets before and after a speed test rather
than relying only on lifetime totals.

### Test MTU 1500

Record a baseline speed while `wlan2` uses its WP3 default:

```bash
sudo ip netns exec wp3-ns ip link show dev wlan2 |
grep -o 'mtu [0-9]*'
```

Expected baseline:

```text
mtu 1400
```

Temporarily change only the AP interface:

```bash
sudo ip netns exec wp3-ns \
  ip link set dev wlan2 mtu 1500
```

Verify:

```bash
sudo ip netns exec wp3-ns ip link show dev wlan2 |
grep -o 'mtu [0-9]*'
```

Expected:

```text
mtu 1500
```

Reconnect the same client and repeat the same speed test using the same
server, physical location, and test method.

### Restore MTU 1400

```bash
sudo ip netns exec wp3-ns \
  ip link set dev wlan2 mtu 1400
```

Verify:

```bash
sudo ip netns exec wp3-ns ip link show dev wlan2 |
grep -o 'mtu [0-9]*'
```

Expected:

```text
mtu 1400
```

Mark “changing MTU did not improve speed” complete only when the 1400 and 1500
tests use comparable conditions and show no material difference. That result
was observed during this investigation.

### Verify the original generated hostapd limitation

Before the configuration change, this command:

```bash
sudo grep -E \
  '^(interface|hw_mode|channel|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/hostapd/hostapd.conf
```

returned only:

```ini
interface=wlan2
channel=11
```

The absence of `hw_mode`, `ieee80211n`, and `wmm_enabled` was the evidence for
the original generated-configuration limitation. The active file now contains
the corrected settings, so this historical state should be verified from this
work log rather than recreated on a working AP.

### Verify the configuration backup

```bash
sudo test -f \
  /home/kali/.config/wifipumpkin3/config/app/config.ini.before-80211n &&
echo "Backup exists" ||
echo "Backup is missing"
```

To inspect its relevant original values:

```bash
sudo grep -nE \
  '^(enable_hostapd_config|hw_mode|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini.before-80211n
```

Do not mark the backup item complete unless the file exists and contains the
pre-change configuration. Creating a backup now would capture the modified
state and would not satisfy this item.

### Verify custom hostapd configuration and WMM

```bash
sudo grep -nE \
  '^(enable_hostapd_config|hw_mode|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

Expected relevant values:

```ini
enable_hostapd_config=true
wmm_enabled=1
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

This verifies both “enable custom hostapd configuration” and “add
`wmm_enabled=1`.”

### Verify WP3 restarted

Check the running AP process:

```bash
sudo ip netns exec wp3-ns pgrep -af hostapd
```

Check the active AP:

```bash
sudo ip netns exec wp3-ns iw dev wlan2 info
```

Expected evidence includes:

```text
type AP
ssid Zimperium-WP3-Lab
channel 11
```

The client should also reconnect and complete the captive-portal flow.

### Verify the regenerated hostapd configuration

```bash
sudo grep -E \
  '^(interface|hw_mode|channel|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/hostapd/hostapd.conf
```

Expected:

```ini
interface=wlan2
channel=11
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
wmm_enabled=1
```

### Check hostapd startup logs

```bash
sudo grep -iE \
  '802\.11n|HT|WMM|failed|disabled|error' \
  /var/log/wp3/hostapd-debug.log |
tail -100
```

If that file has no relevant entries:

```bash
sudo grep -iE \
  '802\.11n|HT|WMM|failed|disabled|error' \
  /var/log/wp3/wifipumpkin3.log |
tail -100
```

Mark this item complete after confirming there is no hostapd error that
disabled HT/WMM or caused fallback to legacy operation. This item remains
unchecked because the log output has not yet been recorded.

### Repeat and record the speed test

Use the same:

- Client device
- Physical location
- Speed-test service and server
- Uplink
- Approximate test duration

Record the result in the Results log near the end of this document. The
post-change test has been completed and was reported as “very high,” which
confirms a material improvement. Exact download, upload, and latency values
remain unrecorded, so the final checklist item remains unchecked.

## Effective WP3 configuration

WP3 is launched with:

```text
HOME=/home/kali
```

Therefore, the effective application configuration is:

```text
/home/kali/.config/wifipumpkin3/config/app/config.ini
```

The configuration under `/root/.config/wifipumpkin3` is not the effective
configuration for the current launch procedure.

The effective module settings were confirmed as:

```ini
sniffkin3=false
noproxy=true
pumpkinproxy=false
```

Entries such as the following are UI color settings and are not module status:

```ini
pumpkinproxy=light-red, #000000
sniffkin3=light-yellow, #000000
```

## Wireless observations

Two stations were visible on `wlan2`:

```text
b2:16:44:31:49:dd  signal -42 dBm
88:17:a8:68:e8:47  signal -54 dBm
```

These signal levels are good and do not indicate weak reception.

Interface counters at the time of inspection were:

```text
RX packets: 3,895,826
RX errors:  0
RX dropped: 0

TX packets: 1,105,990
TX errors:  0
TX dropped: 4,707
```

The TX drop ratio was approximately 0.43 percent. It should be monitored, but
it did not by itself establish the cause of very low speed.

The active radio configuration was:

```text
SSID:       Zimperium-WP3-Lab
Mode:       AP
Channel:    11
Frequency:  2462 MHz
Width:      20 MHz
TX power:   20 dBm
```

The adapter reports VHT capability with one spatial stream and a highest
reported PHY rate of 434 Mbps. The current AP is on 2.4 GHz, so VHT/802.11ac
is not active.

## MTU investigation

Observed interface MTUs:

```text
wlan2:          1400
veth-wp3-ns:   1500
veth-wp3-host: 1500
eth0:           1500
```

WiFi-Pumpkin3 deliberately sets the AP MTU to 1400 in several wireless-mode
implementations, including:

```text
/usr/lib/python3/dist-packages/wifipumpkin3/core/controllers/wirelessmodecontroller.py
/usr/lib/python3/dist-packages/wifipumpkin3/core/wirelessmode/static.py
/usr/lib/python3/dist-packages/wifipumpkin3/core/wirelessmode/karma.py
/usr/lib/python3/dist-packages/wifipumpkin3/core/wirelessmode/restapi.py
/usr/lib/python3/dist-packages/wifipumpkin3/core/wirelessmode/docker.py
```

A temporary test changed `wlan2` to MTU 1500. Speed remained the same.
`wlan2` was then restored to MTU 1400:

```bash
sudo ip netns exec wp3-ns \
  ip link set dev wlan2 mtu 1400
```

Conclusion: the MTU mismatch is not the primary speed bottleneck observed in
this test.

## Hostapd findings

The generated hostapd file is:

```text
/home/kali/.config/wifipumpkin3/config/hostapd/hostapd.conf
```

The relevant generated contents currently include only:

```ini
interface=wlan2
channel=11
```

The generated file does not contain:

```ini
hw_mode=g
ieee80211n=1
wmm_enabled=1
ctrl_interface=/var/run/hostapd
```

The missing control interface explains why this command fails:

```bash
sudo ip netns exec wp3-ns \
  hostapd_cli -i wlan2 all_sta
```

Expected error:

```text
Failed to connect to hostapd - wpa_ctrl_open: No such file or directory
```

This control-socket error does not indicate that the AP failed and is not
itself a speed problem.

## Configuration-generation finding

The effective WP3 application configuration contains:

```ini
enable_hostapd_config=false
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

The relevant source is:

```text
/usr/lib/python3/dist-packages/wifipumpkin3/core/wirelessmode/static.py
```

Its `Initialize()` method:

1. Calls `addExtraHostapdSettings()`.
2. Reads `enable_hostapd_config`.
3. Copies keys from `[hostapd_config]` only when that value is true.
4. Writes the resulting list to the generated `hostapd.conf`.

Because `enable_hostapd_config=false`, the stored `hw_mode` and
`ieee80211n` values are not currently copied into the generated hostapd file.

No `wmm_enabled` implementation was found in the WP3 source. The generic
configuration-copy loop should copy it if it is added under
`[hostapd_config]` and is not present in WP3's hostapd ignore list.

## Working hypothesis

The AP may be operating at legacy 2.4 GHz rates because the generated
hostapd configuration does not explicitly enable 802.11n/HT or WMM.

802.11n normally requires WMM. The proposed test is to enable WP3's custom
hostapd settings and add:

```ini
hw_mode=g
ieee80211n=1
wmm_enabled=1
```

The modified AP started successfully, generated the intended settings, and
produced a large qualitative throughput improvement. This confirms that the
missing 802.11n/WMM configuration was the material bottleneck in this test.
Exact before-and-after speed values have not yet been recorded.

## Proposed change procedure

### 1. Record the baseline speed

Before changing configuration, record:

```text
Test device:
Test service or server:
Date and time:
Download speed:
Upload speed:
Latency:
```

Use the same device, server, test method, and approximate physical position
for the post-change test.

### 2. Back up the effective configuration

```bash
sudo cp \
  /home/kali/.config/wifipumpkin3/config/app/config.ini \
  /home/kali/.config/wifipumpkin3/config/app/config.ini.before-80211n
```

Verify the backup:

```bash
sudo test -f \
  /home/kali/.config/wifipumpkin3/config/app/config.ini.before-80211n &&
echo "Backup exists"
```

### 3. Enable custom hostapd settings

```bash
sudo sed -i \
  's/^enable_hostapd_config=false$/enable_hostapd_config=true/' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

### 4. Add WMM

First check whether the setting already exists:

```bash
sudo grep -n '^wmm_enabled=' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

Only if the command returns no output, add it to `[hostapd_config]`:

```bash
sudo sed -i \
  '/^\[hostapd_config\]$/a wmm_enabled=1' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

### 5. Verify the stored settings

```bash
sudo grep -nE \
  '^(enable_hostapd_config|hw_mode|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

Expected relevant values:

```ini
enable_hostapd_config=true
wmm_enabled=1
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

### 6. Restart WP3

Use the existing WP3 stop/start procedure. The configuration change does not
affect the currently running hostapd process until WP3 regenerates the file
and starts the AP again.

Do not change the namespace, isolation infrastructure, firewall, captive
portal, domain block, or airgap configuration as part of this test.

### 7. Verify generated hostapd settings

After restart:

```bash
sudo grep -E \
  '^(interface|hw_mode|channel|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/hostapd/hostapd.conf
```

Expected relevant output:

```ini
interface=wlan2
channel=11
wmm_enabled=1
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

### 8. Check startup logs

```bash
sudo grep -iE \
  '802\.11n|HT|WMM|failed|disabled|error' \
  /var/log/wp3/hostapd-debug.log |
tail -100
```

If that file is unavailable or has no relevant output:

```bash
sudo grep -iE \
  '802\.11n|HT|WMM|failed|disabled|error' \
  /var/log/wp3/wifipumpkin3.log |
tail -100
```

### 9. Repeat the speed test

Reconnect the same device and repeat the baseline test using the same server,
method, and physical location.

Record:

```text
Download speed:
Upload speed:
Latency:
Observed errors:
```

## Success criteria

The test supports the working hypothesis when all of the following are true:

1. Hostapd starts successfully.
2. The generated file contains `ieee80211n=1`.
3. The generated file contains `wmm_enabled=1`.
4. The client reconnects and completes the captive-portal flow.
5. Throughput improves materially under the same test conditions.

If hostapd starts but speed does not materially improve, restore or retain the
configuration based on stability requirements and continue investigating:

- Adapter driver behavior in AP mode
- USB bus speed
- CPU saturation
- Channel congestion
- Host uplink performance
- Wireless retransmissions not exposed by the current driver

## Rollback

If hostapd fails, clients cannot connect, captive behavior changes, or the
test must be abandoned, restore the backup:

```bash
sudo cp \
  /home/kali/.config/wifipumpkin3/config/app/config.ini.before-80211n \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

Restart WP3 using the existing stop/start procedure.

Verify rollback:

```bash
sudo grep -nE \
  '^(enable_hostapd_config|hw_mode|ieee80211n|wmm_enabled)=' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

The original relevant state should include:

```ini
enable_hostapd_config=false
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

The restored configuration should not contain the newly added
`wmm_enabled=1` entry unless it existed before this investigation.

## Results log

### Baseline

```text
Status: Completed before the configuration change; exact values not recorded
Download:
Upload:
Latency:
Notes: Throughput was reported as very low.
```

### 802.11n and WMM test

```text
Status: Successful
Hostapd startup: Successful; clients can connect and transfer traffic
Generated settings: hw_mode=g, ieee80211n=1, wmm_enabled=1
Download:
Upload:
Latency:
Notes: User reported that speed is now very high.
```

### Final disposition

```text
Status: Successful
Configuration retained or rolled back: Retained
Reason: Enabling 802.11n and WMM materially improved client throughput.
Follow-up: Optionally record exact speed values and review hostapd logs.
```
