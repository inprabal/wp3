# Fresh Kali Installation — Fixed WP3 Deployment

## Purpose

This procedure builds the established fixed `172.16.0.0/24` WP3 deployment
on a fresh Kali installation. It is separate from
`ISOLATION_ROLLBACK_REBUILD_RUNBOOK.md`, which operates on a machine that
already has the deployment.

The bootstrap uses Kali APT to install WiFi-Pumpkin3. This repository must
already be present at:

```text
/home/kali/wifipumpkin3
```

## Safety boundary

Use a local console or a management connection that does not depend on the
dedicated WP3 adapter. The complete workflow can:

- install operating-system packages;
- disable host-level `hostapd.service` and `dnsmasq.service`;
- enable host IPv4 forwarding;
- patch installed WP3 package files;
- write WP3 and dnsmasq configuration;
- install a privileged portal authorizer and sudoers rule;
- create a network namespace, routes and firewall rules;
- move the dedicated wireless interface into the namespace.

No command starts WP3 automatically. Wireless-interface movement retains a
separate exact confirmation.

## Prerequisites

1. Kali Linux with working APT sources and internet access.
2. The normal `kali` user.
3. This repository copied to `/home/kali/wifipumpkin3`.
4. The intended interfaces connected:
   - AP interface: `wlan2`;
   - uplink: `eth0`;
   - protected management interface: `wlan0`, when used.
5. Local or independent management access.
6. No WP3, hostapd, dnsmasq, portal or mitmproxy process from an earlier
   attempt is running.
7. Acceptance that the reproduced profile is an open lab AP:
   `enable_security=false`. No wireless credential is installed.

Review `wp3-isolation.conf` before proceeding:

```bash
cd /home/kali/wifipumpkin3
grep -E \
  '^(WP3_INTERFACE|UPLINK_INTERFACE|PROTECTED_INTERFACES|WP3_NETNS|WP3_SUBNET|WP3_GATEWAY|TRANSIT_SUBNET|TRANSIT_HOST_IP|TRANSIT_NS_IP)=' \
  wp3-isolation.conf
```

Do not continue if these settings do not describe the new host.

Expected fixed identity:

```text
SSID: Zimperium-WP3-Lab
AP interface: wlan2
Channel: 11
AP network: 172.16.0.0/24
```

## Automation and manual-action boundary

### Automated by the scripts

- Kali package and dependency installation;
- host-level hostapd/dnsmasq service disablement;
- persistent IPv4 forwarding;
- patch verification and application;
- active and packaged WP3 profile synchronization;
- dnsmasq configuration generation and syntax validation;
- portal authorizer and sudoers installation;
- isolation creation and interface movement when explicitly requested.

### Manual before running

1. Install Kali and establish APT connectivity.
2. Copy this repository to `/home/kali/wifipumpkin3`.
3. Connect and identify `eth0`, `wlan0` and `wlan2`.
4. Maintain console or management access independent of `wlan2`.
5. Review `wp3-isolation.conf`.
6. Run every dry-run command before its corresponding `--apply` command.

### Manual confirmations during execution

- confirm namespace creation when Stage 1 isolation is requested;
- confirm movement of `wlan2` when interface attachment is requested.

### Manual after scripts finish

1. Start `wp3-start.sh` as `kali`, not root.
2. Press ENTER to attach to the WP3 tmux console.
3. Type `start` in the WP3 console.
4. Wait for successful AP startup and detach with `Ctrl+B`, then `D`.
5. Connect a real client to `Zimperium-WP3-Lab`.
6. Verify DHCP, captive redirect, authorization and internet access.
7. Review the generated verification report.

## Step 1: Verify repository files

```bash
cd /home/kali/wifipumpkin3

test -x ./wp3-bootstrap-kali.sh
test -x ./wp3-install-fixed-deployment.sh
test -x ./wp3-provision-fixed-network.sh
test -x ./wp3-interface-handoff.sh

sha256sum -c wp3-core-20261120.patch.sha256
sha256sum -c wp3-config-80211n-20261129.patch.sha256
sha256sum -c wp3-dhcp-ui-configurable.patch.sha256
```

## Step 2: Run the complete dry run

```bash
sudo ./wp3-bootstrap-kali.sh
```

The dry run must identify Kali, show the package plan, describe the service
and forwarding changes, and show that the deployment installer will run
after package installation.

No package, file, service, firewall, namespace or interface is modified.

## Step 3: Install packages and prepare WP3

```bash
sudo ./wp3-bootstrap-kali.sh --apply
```

This stage:

1. runs `apt-get update`;
2. installs the Kali `wifipumpkin3` package and dependencies;
3. disables host-level hostapd and dnsmasq services;
4. writes `/etc/sysctl.d/90-wp3-forwarding.conf`;
5. enables host IPv4 forwarding;
6. verifies and applies the WP3 core and configurable DHCP UI patches;
7. initializes the Kali-user WP3 configuration when absent;
8. applies the 802.11n configuration patch;
9. provisions the complete fixed WP3 application profile and dnsmasq network;
10. installs and validates the portal authorizer;
11. runs isolation preflight.

It does not create isolation or move `wlan2`.

## Step 4: Review the prepared installation

```bash
dpkg-query -W -f='${Status} ${Version}\n' wifipumpkin3
command -v wifipumpkin3
sysctl net.ipv4.ip_forward

sudo grep -A9 '^\[dhcp\]' \
  /home/kali/.config/wifipumpkin3/config/app/config.ini

sudo cat /etc/wp3/dnsmasq.conf
sudo dnsmasq --test --conf-file=/etc/wp3/dnsmasq.conf
sudo visudo -cf /etc/sudoers.d/wp3-authorize
```

Required network values:

```text
subnet=172.16.0.0
netmask=255.255.255.0
broadcast=172.16.0.255
router=172.16.0.1
range=172.16.0.100/172.16.0.150
```

Required application profile:

```ini
[accesspoint]
ssid=Zimperium-WP3-Lab
bssid=BC:F6:85:03:36:5B
interface=wlan2
channel=11
enable_security=false
pydhcp_server=false
pydns_server=false
dhcpd_server=false
enable_hostapd_config=true
status_ap=false

[ap_mode]
static=true
docker=false
karma=false
restapi=false

[mitm_modules]
responder=false
sniffkin3=false

[proxy_plugins]
noproxy=true
pumpkinproxy=false

[hostapd_config]
hw_mode=g
ieee80211n=1
wmm_enabled=1
```

## Step 5: Preview isolation creation

```bash
sudo ./wp3-install-fixed-deployment.sh --with-isolation
```

Review the namespace, veth, route, firewall and NAT plan.

## Step 6: Create isolation

```bash
sudo ./wp3-install-fixed-deployment.sh \
  --apply \
  --with-isolation
```

Type the exact namespace-creation confirmation when satisfied with the plan.

## Step 7: Preview wireless handoff

```bash
sudo ./wp3-interface-handoff.sh attach
```

The helper must refuse the operation if `wlan2` is protected, configured as
the uplink or carries a default route.

## Step 8: Move the AP interface

```bash
sudo ./wp3-interface-handoff.sh attach --apply
```

Type the exact confirmation displayed by the helper.

Verify:

```bash
! ip link show wlan2
sudo ip netns exec wp3-ns ip link show wlan2
sudo ip netns exec wp3-ns iw dev wlan2 info
```

## Step 9: Start WP3 as the Kali user

Do not run the startup script as root:

```bash
cd /home/kali/wifipumpkin3
bash ./wp3-start.sh
```

Follow its tmux instructions, enter `start` in the WP3 console and detach
only after the AP reports successful startup.

## Step 10: Validate the running deployment

```bash
sudo ./wp3-verify.sh
sudo ./wp3-arp-table.sh

sudo ip netns exec wp3-ns ip -4 addr show dev wlan2
sudo ip netns exec wp3-ns pgrep -a dnsmasq
sudo ip netns exec wp3-ns iptables -S
sudo ip netns exec wp3-ns iptables -t nat -S
```

The AP interface must contain:

```text
172.16.0.1/24
```

Connect one test client and verify:

1. DHCP address between `172.16.0.100` and `172.16.0.150`;
2. gateway and DNS `172.16.0.1`;
3. HTTP redirect to the captive portal;
4. successful authorization;
5. permitted internet access after authorization.

## Bootstrap evidence

After a successful bootstrap:

```bash
sudo cat /var/lib/wp3-isolation/bootstrap.state
```

The state records:

- Kali version;
- installed WP3 package version;
- repository path;
- repository commit when available.

It does not contain credentials.

## Required postconditions

The fresh installation is complete only when all conditions below pass:

1. `bootstrap.state`, `setup.state` and `interface.state` exist with mode
   `0600`.
2. `wlan2` is absent from the host and visible inside `wp3-ns`.
3. `wlan2` has `172.16.0.1/24` after WP3 starts.
4. dnsmasq and the Flask portal are running in the expected topology.
5. Host-level hostapd and dnsmasq system services remain disabled.
6. `wp3-verify.sh` reports no unresolved failures.
7. A real client receives the expected lease and completes portal
   authorization.

If any postcondition fails, stop and investigate. Do not describe the
installation as complete based only on a successful script exit.

## Stopping and removing isolation

Stop application services as `kali`:

```bash
bash ./wp3-stop.sh
```

Return the wireless interface before isolation rollback:

```bash
sudo ./wp3-interface-handoff.sh detach
sudo ./wp3-interface-handoff.sh detach --apply
```

Then follow `ISOLATION_ROLLBACK_REBUILD_RUNBOOK.md` for isolation rollback.
