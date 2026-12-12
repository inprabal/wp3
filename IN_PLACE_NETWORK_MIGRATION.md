# In-Place WP3 Network Migration

## Purpose and safety boundary

This procedure changes the WP3 client network without rebuilding the
isolation infrastructure. The example migrates:

- subnet: `172.16.0.0/24` to `172.16.42.0/24`;
- gateway: `172.16.0.1` to `172.16.42.1`;
- DHCP pool: `172.16.0.100-172.16.0.150` to
  `172.16.42.100-172.16.42.150`.

The migration preserves:

- namespace `wp3-ns`;
- AP interface `wlan2` inside that namespace;
- `veth-wp3-host` and `veth-wp3-ns`;
- the `169.254.250.0/30` transit network;
- host and namespace isolation infrastructure.

It does **not** call isolation setup, isolation rollback, isolation rebuild,
or interface handoff. Do not use
`ISOLATION_ROLLBACK_REBUILD_RUNBOOK.md` for a subnet-only change.

## Preconditions

1. Use a local console or management path that does not depend on `wlan2`.
2. Keep the repository at `/home/kali/wifipumpkin3`.
3. Confirm that the current deployment works before changing it.
4. Confirm that no host, LAN, VPN, Docker, or namespace route uses or
   overlaps the proposed subnet.
5. Keep `wp3-isolation.conf` unchanged until the migration is applied.
6. Create a separate proposed configuration as described below.
7. Run the dry run before stopping the captive portal.
8. Before `--apply`, stop WP3, hostapd, dnsmasq, the captive portal, and
   mitmproxy with `wp3-stop.sh`.

The migration script refuses to apply while those namespace application
services are running. It also refuses proposed changes to the namespace,
interface, veth names, or transit network.

## Step 1: Create a proposed profile

Run as `kali`:

```bash
cd /home/kali/wifipumpkin3
cp -a wp3-isolation.conf wp3-network-172.16.42.conf
```

Edit only these values in `wp3-network-172.16.42.conf`:

```bash
WP3_SUBNET="172.16.42.0/24"
WP3_GATEWAY="172.16.42.1"
WP3_NETMASK="255.255.255.0"
WP3_BROADCAST="172.16.42.255"
WP3_DHCP_START="172.16.42.100"
WP3_DHCP_END="172.16.42.150"
```

Do not change `WP3_NETNS`, `WP3_INTERFACE`, `VETH_HOST`, `VETH_NS`, or any
`TRANSIT_*` value for this operation.

Validate the proposed values:

```bash
WP3_CONFIG_FILE="$PWD/wp3-network-172.16.42.conf" \
  ./wp3-network-config.sh
```

Expected output includes:

```text
Subnet:     172.16.42.0/24
Gateway:    172.16.42.1/24
DHCP range: 172.16.42.100-172.16.42.150
```

## Step 2: Run the complete dry run

The captive portal may remain running for this step:

```bash
sudo ./wp3-migrate-network.sh \
  --network-config ./wp3-network-172.16.42.conf
```

The dry run:

1. validates the active and proposed profiles;
2. verifies that topology-identifying values are unchanged;
3. verifies the namespace, AP interface and veth pair;
4. rejects overlap with existing host or namespace routes;
5. previews WP3 active/default configuration changes;
6. previews the generated dnsmasq configuration;
7. previews synchronization of the privileged portal authorizer;
8. verifies whether the configurable WP3 DHCP UI patch must be applied;
9. changes nothing.

Do not proceed if any check fails.

## Step 3: Stop application services

Run as `kali`, not root:

```bash
bash ./wp3-stop.sh
```

This stops application services only. It must not delete `wp3-ns`, detach
`wlan2`, remove the veth pair, or run isolation rollback.

Confirm the preserved topology:

```bash
sudo ip netns list
sudo ip link show veth-wp3-host
sudo ip netns exec wp3-ns ip link show veth-wp3-ns
sudo ip netns exec wp3-ns ip link show wlan2
```

## Step 4: Apply the migration

```bash
sudo ./wp3-migrate-network.sh \
  --network-config ./wp3-network-172.16.42.conf \
  --apply \
  --confirm MIGRATE-WP3-NETWORK
```

The apply operation:

1. revalidates the proposed configuration and live topology;
2. refuses to continue if WP3 application services are still running;
3. creates a timestamped snapshot under
   `/var/lib/wp3-isolation/network-migrations/`;
4. snapshots active/default WP3 configuration, dnsmasq configuration,
   routes, addresses, namespace firewall rules, leases and authorizations;
5. updates both WP3 configuration files and dnsmasq configuration;
6. synchronizes the privileged portal authorizer and its sudoers rule;
7. applies the configurable WP3 DHCP UI patch when it is not already present;
8. replaces the AP gateway address and host route;
9. clears stale leases, authorization entries, captive rules and
   mitmproxy rules;
10. installs the proposed profile as the new `wp3-isolation.conf`;
11. verifies that the namespace, interface and veth topology still exist.

If an apply command fails, the script automatically restores its snapshot.
Application services remain stopped after either successful migration or
automatic restoration.

## Step 5: Review the postcondition before restart

```bash
grep -E \
  '^(WP3_SUBNET|WP3_GATEWAY|WP3_NETMASK|WP3_BROADCAST|WP3_DHCP_START|WP3_DHCP_END)=' \
  wp3-isolation.conf

sudo ip netns exec wp3-ns ip -4 addr show dev wlan2
sudo ip route show 172.16.42.0/24
sudo ip netns exec wp3-ns ip link show veth-wp3-ns
sudo ip link show veth-wp3-host
sha256sum wp3-authorize.sh
sudo sha256sum /usr/local/sbin/wp3-authorize
sudo visudo -cf /etc/sudoers.d/wp3-authorize
```

Required state:

- `wlan2` has `172.16.42.1/24`;
- the host route reaches `172.16.42.0/24` through `169.254.250.2` and
  `veth-wp3-host`;
- the old `172.16.0.0/24` AP address and host route are absent;
- `wp3-ns` and both veth interfaces still exist;
- the repository and installed authorizer checksums match;
- the authorizer sudoers rule parses successfully;
- application services are still stopped.

## Step 6: Restart and perform manual runtime validation

Run as `kali`:

```bash
bash ./wp3-start.sh
```

Manual actions remain required:

1. press ENTER when prompted to attach to the WP3 tmux console;
2. type `start` in the WP3 console;
3. wait for successful AP startup;
4. detach with `Ctrl+B`, then `D`;
5. reconnect a real client to `Zimperium-WP3-Lab`;
6. discard its old `172.16.0.x` lease and obtain a new lease;
7. verify an address in `172.16.42.100-172.16.42.150`;
8. verify gateway and DNS are `172.16.42.1`;
9. verify captive redirect, authorization and internet access;
10. run:

```bash
bash ./wp3-verify.sh
```

## Reversing a completed migration

Do not use isolation rollback. Perform another in-place migration with a
separate proposed profile containing the previous network values. Run its
dry run, stop application services, and apply it with the same exact
confirmation. This preserves the same namespace and interface topology.

Keep the timestamped migration snapshot until real-client validation has
passed.

## Captive portal authorization troubleshooting

If the portal loads but form submission returns an authorization failure:

1. identify the client address in `/var/lib/misc/dnsmasq.leases`;
2. inspect `/var/log/wp3/portal.log` for a failed
   `/usr/local/sbin/wp3-authorize` command;
3. compare the repository and installed authorizer checksums:

```bash
cd /home/kali/wifipumpkin3
sha256sum wp3-authorize.sh
sudo sha256sum /usr/local/sbin/wp3-authorize
```

The checksums must match. The migration script now snapshots and synchronizes
the installed helper and `/etc/sudoers.d/wp3-authorize` transactionally.
For a deployment migrated with an earlier script revision, repair it with:

```bash
sudo ./wp3-install-portal-authorizer.sh --apply
sudo visudo -cf /etc/sudoers.d/wp3-authorize
```

No WP3 restart is required after replacing only the authorizer. Reload
`http://172.16.42.1:8080/` and submit the portal form again.

If portal-only authorization works but authorization fails in mitmproxy mode,
inspect the managed mode and firewall validator:

```bash
sudo ./mitmproxy/wp3-mitmproxy-mode.sh status
sudo ip netns exec wp3-ns iptables -t nat -S WP3_MITM
sudo ip netns exec wp3-ns iptables -S WP3_MITM_INPUT
sudo ip netns exec wp3-ns iptables -S WP3_MITM_QUIC
```

The firewall helper must recognize per-client rules from the configured DHCP
range; it must not assume `172.16.0.x`. After correcting the helper, remove
partial state and verify a complete authorization/revocation cycle:

```bash
client_ip="172.16.42.142"
sudo ./mitmproxy/wp3-mitmproxy-firewall.sh \
  disable-client "$client_ip" --apply
sudo /usr/local/sbin/wp3-authorize "$client_ip"
sudo ./mitmproxy/wp3-mitmproxy-mode.sh status
sudo ./wp3-revoke.sh "$client_ip"
sudo ./mitmproxy/wp3-mitmproxy-mode.sh status
```

Replace the example address with the current address from the dnsmasq lease
file. Both status checks must report that firewall mode is active and
consistent.
