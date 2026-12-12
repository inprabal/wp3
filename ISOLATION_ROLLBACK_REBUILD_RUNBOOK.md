# WP3 Isolation Rollback and Captive Portal Rebuild Runbook

## Purpose

This runbook provides an operator procedure to:

1. Stop the WP3 runtime safely.
2. Review and apply the Stage 1 isolation rollback.
3. Verify that rollback completed cleanly.
4. Recreate the Stage 1 isolation infrastructure.
5. Move the wireless interface into `wp3-ns`.
6. Restart the WP3 captive portal stack.
7. Verify captive portal, DHCP, DNS, firewall, authorization, and Wi-Fi
   performance settings.

Use isolation rollback only when the namespace infrastructure must be
removed. For an ordinary WP3 restart, use:

```bash
bash ./wp3-stop.sh
bash ./wp3-start.sh
```

Do not use isolation rollback as a routine stop operation.

## Scope and safety boundary

The procedure assumes:

- Repository directory: `/home/kali/wifipumpkin3`
- Namespace: `wp3-ns`
- AP interface: `wlan2`
- Uplink: `eth0`
- AP subnet: `172.16.0.0/24`
- Host veth: `veth-wp3-host`
- Namespace veth: `veth-wp3-ns`
- State file: `/var/lib/wp3-isolation/setup.state`

Confirm these values against
[`wp3-isolation.conf`](wp3-isolation.conf) before proceeding.

The rollback script supports only a completed Stage 1 setup represented by a
valid state file. It does not recover an interrupted setup that never wrote a
completed state file.

## Operator rules

- Run `wp3-stop.sh` and `wp3-start.sh` as the normal `kali` user.
- Run isolation, firewall, interface, and namespace commands with `sudo`.
- Run rollback in dry-run mode before using `--apply`.
- Do not continue after an unexpected error.
- Do not manually delete the state file to bypass validation.
- Do not flush entire firewall tables.
- Do not delete the namespace while WP3 processes remain inside it.
- Record command output and exact timestamps.
- Keep host console access available in case network connectivity changes.

## Automation and manual-action boundary

### Preconditions before rollback

1. Use console or management access independent of `wlan2`.
2. Run `wp3-stop.sh` as `kali` and confirm no WP3 processes remain.
3. Remove optional airgap, domain-block and DNS-outage policies.
4. Return `wlan2` with `wp3-interface-handoff.sh detach --apply`.
5. Run rollback in dry-run mode and review every resource.

### Manual confirmations

- approve isolation rollback with the exact rollback confirmation;
- approve namespace recreation with `CREATE-WP3-NAMESPACE`;
- approve wireless movement with `MOVE-WP3-INTERFACE`;
- start WP3 manually in tmux by entering `start`.

### Postconditions after rebuild

1. `setup.state` and `interface.state` exist with mode `0600`.
2. `wlan2` exists only inside `wp3-ns`.
3. The active profile contains SSID `Zimperium-WP3-Lab`, static AP mode,
   external dnsmasq mode and non-proxy defaults.
4. WP3 assigns `172.16.0.1/24` to `wlan2`.
5. dnsmasq, portal, firewall and authorization checks pass.
6. A real client completes DHCP, captive redirect and authorization.

Script success alone is not completion; the real-client checks remain manual.

## Hard stop conditions

Stop the procedure and investigate if any of these occur:

- `wp3-stop.sh` reports a failed baseline snapshot.
- `sudo ip netns pids wp3-ns` still lists process IDs after shutdown.
- The rollback state file is missing, malformed, or not mode `0600`.
- Rollback dry-run shows an unexpected interface, route, subnet, or uplink.
- Rollback finishes with `ROLLBACK INCOMPLETE`.
- `wlan2` does not return to the host after namespace deletion.
- Isolation preflight reports an unresolved `FAIL`.
- Setup finishes without creating a valid completed state file.
- A required runtime script is missing.
- `wlan2` cannot be verified inside `wp3-ns`.
- WP3 startup cannot find `172.16.0.1/24` on `wlan2`.

## Phase 0: Prepare and record the current state

### 0.1 Open a host console

Use a local console or a management connection that does not depend on
`wlan2`, `wp3-ns`, or `veth-wp3-host`.

Rollback removes those resources.

### 0.2 Enter the project directory

```bash
cd /home/kali/wifipumpkin3
```

### 0.3 Confirm central configuration

```bash
grep -E \
  '^(WP3_INTERFACE|UPLINK_INTERFACE|WP3_NETNS|VETH_HOST|VETH_NS|WP3_SUBNET|TRANSIT_HOST_IP|TRANSIT_NS_IP|WP3_STATE_DIR)=' \
  ./wp3-isolation.conf
```

Expected values include:

```text
WP3_INTERFACE="wlan2"
UPLINK_INTERFACE="eth0"
WP3_NETNS="wp3-ns"
VETH_HOST="veth-wp3-host"
VETH_NS="veth-wp3-ns"
WP3_SUBNET="172.16.0.0/24"
TRANSIT_HOST_IP="169.254.250.1"
TRANSIT_NS_IP="169.254.250.2"
WP3_STATE_DIR="/var/lib/wp3-isolation"
```

Do not continue if these values do not describe the current installation.

### 0.4 Confirm required files

```bash
for file in \
  wp3-isolation.conf \
  wp3-isolation-preflight.sh \
  wp3-isolation-setup.sh \
  wp3-isolation-rollback.sh \
  wp3-start.sh \
  wp3-stop.sh \
  wp3-verify.sh \
  wp3-capture-baseline.sh \
  wp3-dnsmasq-start.sh \
  wp3-ap-services-firewall.sh \
  wp3-captive-firewall.sh \
  wp3-portal-firewall.sh \
  wp3-internet-firewall.sh \
  wp3-authorize.sh \
  wp3-install-portal-authorizer.sh \
  wp3-portal.py
do
  test -r "$file" &&
    echo "[PASS] $file" ||
    echo "[MISSING] $file"
done
```

Do not start rollback until every required file is present on the WP3 host.
In particular, `wp3-start.sh` calls `wp3-captive-firewall.sh`.

### 0.5 Capture a baseline

Run as `kali`:

```bash
bash ./wp3-capture-baseline.sh
```

Preserve the resulting baseline directory under:

```text
/home/kali/wifipumpkin3/baseline/
```

### 0.6 Inspect the setup state file

```bash
sudo stat \
  -c 'path=%n mode=%a owner=%U group=%G size=%s' \
  /var/lib/wp3-isolation/setup.state
```

Expected mode:

```text
600
```

Inspect recorded values:

```bash
sudo sed -n '1,120p' \
  /var/lib/wp3-isolation/setup.state
```

Expected first entry:

```text
WP3_SETUP_STAGE1=complete
```

Do not edit the state file.

### 0.7 Record current topology

```bash
sudo ip netns list
sudo ip netns exec wp3-ns ip -br link
sudo ip netns exec wp3-ns ip -4 route
ip -br link show veth-wp3-host
ip -4 route show 172.16.0.0/24
sudo iptables -S WP3_ISO_IN
sudo iptables -S WP3_ISO_FWD
sudo iptables -t nat -S |
grep WP3_ISOLATION
```

Save this output with the test record.

## Phase 1: Remove optional test policies

Remove standalone test policies before stopping WP3. These policies would
disappear when the namespace is deleted, but explicit cleanup makes the
rollback state easier to inspect.

```bash
sudo ./wp3-disable-dns-outage.sh
sudo ./wp3-disable-airgap.sh
sudo ./wp3-unblock-domains.sh
```

It is acceptable for a command to report that its chain is not active.

## Phase 2: Stop WP3 runtime services

### 2.1 Stop WP3

Run as `kali`:

```bash
bash ./wp3-stop.sh
```

The script stops:

- WiFi-Pumpkin3
- WP3 tmux session
- hostapd
- Flask captive portal
- dnsmasq

It intentionally preserves the namespace and isolation infrastructure.

### 2.2 Verify no namespace processes remain

```bash
sudo ip netns pids wp3-ns
```

Expected: no output.

Also inspect matching host processes:

```bash
sudo pgrep -af \
  'wifipumpkin3|hostapd|dnsmasq|wp3-portal.py'
```

Review every result. Do not delete the namespace while a WP3 process remains.

### 2.3 Confirm the namespace still exists

```bash
sudo ip netns list |
grep '^wp3-ns'
```

The namespace should still exist at this stage.

## Phase 3: Review rollback in dry-run mode

Run:

```bash
sudo bash ./wp3-isolation-rollback.sh
```

Expected final status:

```text
DRY RUN COMPLETE — no changes were made.
```

Review that the proposed actions target only:

- `WP3_ISO_IN`
- `WP3_ISO_FWD`
- WP3 veth-specific IPv6 rules
- Four `WP3_ISOLATION_*` NAT rules
- `172.16.0.0/24 via 169.254.250.2 dev veth-wp3-host`
- `wp3-ns`
- `veth-wp3-host`
- `/var/lib/wp3-isolation/setup.state`

Do not apply rollback if the output targets an unexpected interface, subnet,
route, uplink, chain, or state file.

## Phase 4: Apply isolation rollback

```bash
sudo bash ./wp3-isolation-rollback.sh --apply
```

Required final status:

```text
ROLLBACK COMPLETE.
```

If the script reports:

```text
ROLLBACK INCOMPLETE
```

stop. Do not rerun setup. Preserve the output and inspect the actual network,
firewall, namespace, and state-file condition.

## Phase 5: Verify rollback

### 5.1 Namespace must be absent

```bash
sudo ip netns list |
grep '^wp3-ns'
```

Expected: no output.

### 5.2 Host veth must be absent

```bash
ip link show veth-wp3-host
```

Expected: interface-not-found error.

### 5.3 WP3 host route must be absent

```bash
ip -4 route show 172.16.0.0/24
```

Expected: no WP3 route.

### 5.4 Dedicated host chains must be absent

```bash
sudo iptables -S WP3_ISO_IN
sudo iptables -S WP3_ISO_FWD
```

Expected: chain-not-found errors.

### 5.5 Tagged NAT rules must be absent

```bash
sudo iptables -t nat -S |
grep WP3_ISOLATION
```

Expected: no output.

### 5.6 State file must be absent

```bash
sudo test ! -e /var/lib/wp3-isolation/setup.state &&
echo "[PASS] setup.state removed"
```

### 5.7 `wlan2` must be back on the host

```bash
ip link show wlan2
iw dev wlan2 info
```

Both commands must find the interface.

If `wlan2` is absent, check again for a residual namespace or process:

```bash
sudo ip netns list
sudo pgrep -af \
  'wifipumpkin3|hostapd|dnsmasq|wp3-portal.py'
```

Do not proceed until the interface location is understood.

### 5.8 Confirm protected connectivity

```bash
ip link show eth0
ip link show wlan0
ip -4 route show default
ping -c 3 -W 2 1.1.1.1
```

Confirm the host management and uplink paths still work.

## Phase 6: Preflight before rebuilding

### 6.1 Confirm host forwarding

```bash
sysctl net.ipv4.ip_forward
```

Required:

```text
net.ipv4.ip_forward = 1
```

The setup script refuses to change this host-wide setting.

### 6.2 Confirm reserved resources are absent

```bash
sudo ip netns list |
grep '^wp3-ns'

ip link show veth-wp3-host
sudo iptables -S WP3_ISO_IN
sudo iptables -S WP3_ISO_FWD
ip -4 route show 172.16.0.0/24
```

The namespace, veth, dedicated chains, and WP3 route must be absent.

### 6.3 Run isolation preflight

```bash
sudo bash ./wp3-isolation-preflight.sh
```

Read the complete summary. Do not rely only on the command exit code; the
README documents that final FAIL exit behavior still requires verification.

Resolve every `FAIL`. Review every `WARN` before continuing.

## Phase 7: Recreate Stage 1 isolation

### 7.1 Run setup dry-run

```bash
sudo bash ./wp3-isolation-setup.sh
```

Review the namespace, veth, addresses, AP subnet, uplink, route, chains, and
NAT operations.

### 7.2 Apply setup

```bash
sudo bash ./wp3-isolation-setup.sh --apply
```

At the prompt, type exactly:

```text
CREATE-WP3-NAMESPACE
```

Required final status:

```text
STAGE 1 COMPLETE.
```

### 7.3 Verify completed Stage 1 state

```bash
sudo stat \
  -c 'mode=%a owner=%U group=%G' \
  /var/lib/wp3-isolation/setup.state

sudo grep '^WP3_SETUP_STAGE1=complete$' \
  /var/lib/wp3-isolation/setup.state
```

Required:

```text
mode=600
WP3_SETUP_STAGE1=complete
```

### 7.4 Verify Stage 1 topology

```bash
sudo ip netns list
ip -br link show veth-wp3-host
sudo ip netns exec wp3-ns ip -br link show veth-wp3-ns
ip -4 route show 172.16.0.0/24
sudo iptables -S WP3_ISO_IN
sudo iptables -S WP3_ISO_FWD
sudo iptables -t nat -S |
grep WP3_ISOLATION
```

At this point, `wlan2` remains on the host by design.

## Phase 8: Move `wlan2` into `wp3-ns`

`wp3-isolation-setup.sh` deliberately does not move `wlan2`, while
`wp3-start.sh` requires it inside `wp3-ns`. The separately confirmed
`wp3-interface-handoff.sh` owns this transition and records whether
NetworkManager previously managed the interface.

Before a later isolation rollback, return the interface first:

```bash
sudo ./wp3-interface-handoff.sh detach
sudo ./wp3-interface-handoff.sh detach --apply
```

Isolation rollback refuses to continue while the recorded interface handoff
is active.

### 8.1 Confirm `wlan2` is not an active host uplink

```bash
nmcli -f DEVICE,TYPE,STATE,CONNECTION device status |
awk 'NR == 1 || $1 == "wlan2"'

ip -4 route show default
```

Do not move `wlan2` if it carries host management or default-route traffic.

### 8.2 Release `wlan2` from NetworkManager if necessary

Inspect:

```bash
nmcli -f GENERAL.DEVICE,GENERAL.STATE,GENERAL.CONNECTION \
  device show wlan2
```

Preview the complete transition:

```bash
sudo ./wp3-interface-handoff.sh attach
```

The helper refuses to move the configured uplink, any protected interface or
an interface carrying a default route.

### 8.3 Move the interface

```bash
sudo ./wp3-interface-handoff.sh attach --apply
```

Type the exact confirmation displayed by the helper. It releases `wlan2`
from NetworkManager when available, moves it into `wp3-ns`, verifies it with
`iw`, and writes `/var/lib/wp3-isolation/interface.state`.

### 8.4 Verify interface ownership

The host lookup should fail:

```bash
ip link show wlan2
```

The namespace lookup must succeed:

```bash
sudo ip netns exec wp3-ns ip link show wlan2
sudo ip netns exec wp3-ns iw dev wlan2 info
```

Do not run `wp3-start.sh` until both namespace commands succeed.

## Phase 9: Verify persistent WP3 configuration

WP3 is launched with `HOME=/home/kali`, so verify the effective configuration:

```bash
sudo grep -nE \
  '^(enable_hostapd_config|hw_mode|ieee80211n|wmm_enabled|sniffkin3|noproxy|pumpkinproxy)=' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini
```

Required Wi-Fi performance settings:

```ini
enable_hostapd_config=true
wmm_enabled=1
hw_mode=g
ieee80211n=1 #Whether IEEE 802.11n (HT) is enabled
```

Required access-point settings:

```ini
ssid=Zimperium-WP3-Lab
interface=wlan2
channel=11
enable_security=false
pydhcp_server=false
pydns_server=false
dhcpd_server=false
enable_hostapd_config=true
status_ap=false
```

Expected non-proxy test settings:

```ini
sniffkin3=false
noproxy=true
pumpkinproxy=false
```

Do not use similarly named UI color entries as module-state evidence.

### 9.1 Install the captive portal authorizer

The WiFi-Pumpkin core patch must already be applied before this step. The
authorizer is a separate operational component and is not installed by
`wp3-core-20261120.patch`.

Preview the installation:

```bash
sudo ./wp3-install-portal-authorizer.sh
```

Confirm that the dry run targets:

```text
/usr/local/sbin/wp3-authorize
/etc/sudoers.d/wp3-authorize
```

Apply the installation:

```bash
sudo ./wp3-install-portal-authorizer.sh --apply
```

Verify that the installed helper exactly matches the project source and that
the sudoers rule is valid:

```bash
test "$(sha256sum wp3-authorize.sh | awk '{print $1}')" = \
     "$(sudo sha256sum /usr/local/sbin/wp3-authorize | awk '{print $1}')"

sudo stat -c '%a %U:%G %n' \
  /usr/local/sbin/wp3-authorize \
  /etc/sudoers.d/wp3-authorize

sudo visudo -cf /etc/sudoers.d/wp3-authorize
```

Required modes and ownership:

```text
755 root:root /usr/local/sbin/wp3-authorize
440 root:root /etc/sudoers.d/wp3-authorize
```

Do not start the captive portal if the hashes differ, `visudo` reports an
error, or the ownership and modes are incorrect.

## Phase 10: Start the captive portal stack

Run as `kali`:

```bash
bash ./wp3-start.sh
```

Follow the interactive sequence:

1. Wait for the before-start baseline capture.
2. Press Enter when prompted to attach to WP3.
3. At the WP3 console, type:

   ```text
   start
   ```

4. Wait for the AP to start successfully.
5. Detach from tmux with Ctrl+B followed by D.
6. Allow `wp3-start.sh` to continue.
7. Wait for DHCP/DNS, firewall, portal, and final snapshot steps.

Required final message:

```text
WP3 startup and firewall initialization completed.
```

## Phase 11: Verify captive portal operation

### 11.1 Run the verification script

```bash
bash ./wp3-verify.sh
```

Review every `FAIL` and `WARN`.

The report is written under:

```text
/home/kali/wifipumpkin3/reports/
```

### 11.2 Verify processes

```bash
sudo tmux has-session -t wp3
sudo ip netns exec wp3-ns pgrep -af \
  'wifipumpkin3|hostapd|dnsmasq'
pgrep -af 'wp3-portal.py'
```

### 11.3 Verify AP address and listeners

```bash
sudo ip netns exec wp3-ns ip -4 addr show wlan2
sudo ip netns exec wp3-ns ss -lunp |
grep ':53'
sudo ip netns exec wp3-ns ss -lntp |
grep '172.16.0.1:8080'
```

Required:

- `172.16.0.1/24` on `wlan2`
- DNS listening on port 53
- Portal listening on `172.16.0.1:8080`

### 11.4 Verify captive and authorization firewalls

```bash
sudo ip netns exec wp3-ns iptables -S INPUT
sudo ip netns exec wp3-ns iptables -S FORWARD
sudo ip netns exec wp3-ns iptables -S WP3_AUTH
sudo ip netns exec wp3-ns iptables -t nat -S WP3_CAPTIVE
```

Confirm:

- AP traffic enters `WP3_AUTH`.
- `WP3_AUTH` ends with a default deny.
- HTTP traffic enters `WP3_CAPTIVE`.
- Unauthorized HTTP is redirected to port 8080.
- An authorized client has matching `WP3_AUTH ACCEPT` and
  `WP3_CAPTIVE RETURN` rules.

### 11.5 Verify generated 802.11n/WMM settings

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

### 11.6 Verify namespace Internet connectivity

```bash
sudo ip netns exec wp3-ns \
  ping -c 3 -W 2 1.1.1.1
```

### 11.7 Perform a client captive-portal test

On one test device:

1. Disable cellular and other Wi-Fi fallback paths.
2. Forget the WP3 SSID if a clean first-join test is required.
3. Connect to `Zimperium-WP3-Lab`.
4. Confirm a DHCP address in `172.16.0.100-172.16.0.150`.
5. Confirm the captive portal opens.
6. Submit authorization.
7. Confirm the device becomes validated.
8. Confirm hostname resolution.
9. Confirm Internet access.
10. Run a speed comparison.

Check the lease and neighbor table:

```bash
sudo ip netns exec wp3-ns ip neigh show dev wlan2
sudo cat /var/lib/misc/dnsmasq.leases
```

### 11.8 Capture a final baseline

```bash
bash ./wp3-capture-baseline.sh
```

Preserve the report with the rollback/rebuild record.

## Phase 12: Completion criteria

The rebuild is complete only when all are true:

- [ ] Rollback dry-run was reviewed.
- [ ] Rollback finished with `ROLLBACK COMPLETE`.
- [ ] Namespace, veth, route, chains, NAT rules, and state file were absent
      after rollback.
- [ ] `wlan2` returned to the host.
- [ ] Isolation preflight had no unresolved failure.
- [ ] Stage 1 setup finished successfully.
- [ ] The completed state file exists with mode `0600`.
- [ ] `wlan2` was moved into `wp3-ns`.
- [ ] The installed portal authorizer matches `wp3-authorize.sh`.
- [ ] The portal authorizer sudoers rule passes `visudo`.
- [ ] WP3 startup completed.
- [ ] `wp3-verify.sh` has no unresolved failure.
- [ ] Captive portal opened on the test device.
- [ ] Authorization changed the client from captive to validated.
- [ ] DNS and Internet access worked after authorization.
- [ ] 802.11n and WMM settings were generated.
- [ ] Final baseline and operator notes were preserved.

## Failure recovery

### Rollback incomplete

Do not delete `setup.state` and do not run setup again.

Collect:

```bash
sudo ip netns list
sudo ip netns pids wp3-ns
ip -br link
ip -4 route
sudo iptables -S
sudo iptables -t nat -S
sudo ip6tables -S
sudo cat /var/lib/wp3-isolation/setup.state
```

Compare actual resources with the state file and rollback output.

### Setup fails before completion

The setup script attempts to remove resources created by that invocation.
Do not assume cleanup succeeded completely.

Inspect:

```bash
sudo ip netns list
ip link show veth-wp3-host
ip -4 route show 172.16.0.0/24
sudo iptables -S WP3_ISO_IN
sudo iptables -S WP3_ISO_FWD
sudo iptables -t nat -S |
grep WP3_ISOLATION
sudo ls -l /var/lib/wp3-isolation/
```

Do not invoke normal rollback unless a valid completed state file exists.

### `wlan2` fails to move

Check:

```bash
rfkill list
nmcli -f DEVICE,TYPE,STATE,CONNECTION device status
ip link show wlan2
sudo ip netns exec wp3-ns ip link show wlan2
sudo pgrep -af 'hostapd|wpa_supplicant|NetworkManager'
```

Do not modify protected interfaces `eth0` or `wlan0`.

### WP3 start fails

Preserve:

```bash
sudo tail -n 200 /var/log/wp3/wifipumpkin3.log
sudo tail -n 200 /var/log/wp3/hostapd-debug.log
sudo tail -n 200 /var/log/wp3/portal.log
sudo ip netns exec wp3-ns ip -br link
sudo ip netns exec wp3-ns ip -4 route
sudo ip netns exec wp3-ns iptables -S
sudo ip netns exec wp3-ns iptables -t nat -S
```

Do not rerun setup while the Stage 1 infrastructure already exists.

## Operator record

```text
Operator:
Date:
Host:
Reason for rollback:

Pre-rollback baseline:
Rollback dry-run reviewed:
Rollback result:
Post-rollback verification:

Isolation preflight result:
Setup dry-run reviewed:
Setup result:
wlan2 namespace transition:

WP3 startup result:
wp3-verify report:
Client captive test:
Speed test:

Warnings:
Failures:
Follow-up:
```

## Known limitations

- The rollback script is safe only for a completed setup matching its state
  file.
- Namespace deletion does not prove every prior process terminated cleanly.
- A partial rollback can leave an ambiguous state.
- The rollback chain helper can retain an empty chain after an earlier
  unrelated cleanup error.
- Isolation preflight output requires manual review.
- The current workflow has no dedicated script for moving `wlan2` into
  `wp3-ns`.
- Live rollback and rebuild should first be performed in a controlled lab
  session with console access.
