# WP3 Operator Cheat Sheet

Run WP3 commands from:

```bash
cd ~/wifipumpkin3
```

Default topology:

| Item | Value |
|---|---|
| WP3 namespace | `wp3-ns` |
| AP interface | `wlan2` |
| AP gateway | `172.16.0.1` |
| Portal | `http://172.16.0.1:8080/` |
| DHCP pool | `172.16.0.100-172.16.0.150` |
| Bettercap client namespace | `bcap-attacker-ns` |
| Bettercap client interface | `wlan1` |

Replace example client IPs with the current address shown by
`wp3-arp-table.sh`.

## Routine lifecycle

### Start portal-only mode

Run as `kali`, not root:

```bash
bash ~/wifipumpkin3/wp3-start.sh
```

In the WP3 console, enter `start`. Detach from tmux with `Ctrl+B`, then `D`.

### Start managed mitmproxy mode

```bash
bash ~/wifipumpkin3/wp3-start.sh mitmproxy throttle
```

Other rule modes:

```bash
bash ~/wifipumpkin3/wp3-start.sh mitmproxy response-modifier
bash ~/wifipumpkin3/wp3-start.sh mitmproxy none
```

### Stop services

Run as `kali`, not root:

```bash
bash ~/wifipumpkin3/wp3-stop.sh
```

This preserves the namespace, interfaces, routes, firewall infrastructure and
authorization state.

### Change the AP BSSID

Stop WP3 first, then preview and apply a locally administered unicast BSSID:

```bash
bash ~/wifipumpkin3/wp3-stop.sh
sudo ./wp3-change-bssid.sh 02:11:22:33:44:55
sudo ./wp3-change-bssid.sh 02:11:22:33:44:55 --apply
```

Restart WP3 and verify the generated and runtime values:

```bash
bash ~/wifipumpkin3/wp3-start.sh

grep '^bssid=' \
  ~/.config/wifipumpkin3/config/hostapd/hostapd.conf

sudo ip netns exec wp3-ns iw dev wlan2 info
```

Confirm the advertised BSSID from a separate Wi-Fi client. The change is not
fully verified until the generated hostapd value, runtime address and externally
observed BSSID all match.

### Use separate AP and gateway identities

See `SPLIT_IDENTITY.md` for the complete architecture, validation, Android
comparison and rollback procedure.

Keep the impersonated device powered off and use only in the isolated lab.
Stop WP3, preview the exact requested identities, then apply:

```bash
bash ~/wifipumpkin3/wp3-stop.sh
cd ~/wifipumpkin3

./wp3-configure-split-identity.sh enable --allow-global-macs
sudo ./wp3-configure-split-identity.sh enable \
  --allow-global-macs --apply

bash ./wp3-start.sh
sudo ./wp3-identity-topology.sh status
bash ./wp3-verify.sh
```

This advertises BSSID `00:1a:2b:3c:4d:5e` on `wlan2` and uses
`00:13:37:aa:b1:80` on `br-wp3` as the gateway MAC.

To restore the original single-interface topology:

```bash
bash ~/wifipumpkin3/wp3-stop.sh
sudo ~/wifipumpkin3/wp3-configure-split-identity.sh disable --apply
```

## Client inventory

### Combined client report

```bash
sudo ./wp3-arp-table.sh
```

This combines neighbor/ARP entries, associated Wi-Fi stations, DHCP leases
and authorized client IPs. In split mode, it reads neighbors from `br-wp3`
and associated stations from `wlan2`.

### Associated Wi-Fi stations

```bash
sudo ip netns exec wp3-ns iw dev wlan2 station dump
```

### Neighbor/ARP table

```bash
sudo ip netns exec wp3-ns ip -4 neigh show dev wlan2
```

### DHCP leases

```bash
sudo cat /var/lib/misc/dnsmasq.leases
```

### Authorized clients

```bash
sudo ip netns exec wp3-ns \
  iptables -L WP3_AUTH -n -v --line-numbers
```

## Bettercap test client

Run these commands from the Bettercap project containing `bcap-wlan.sh`.

### Associate `wlan1`

```bash
sudo ./bcap-wlan.sh --connect \
  bcap-attacker-ns \
  wlan1 \
  Zimperium-WP3-Lab
```

### Obtain DHCP and authorize through the portal

```bash
sudo ./bcap-wlan.sh --authorize \
  bcap-attacker-ns \
  wlan1 \
  http://172.16.0.1:8080/
```

### Show the client address and route

```bash
sudo ip netns exec bcap-attacker-ns \
  ip -4 -brief address show dev wlan1

sudo ip netns exec bcap-attacker-ns ip route
```

### Forget and disconnect

```bash
sudo ./bcap-wlan.sh --forget \
  bcap-attacker-ns \
  wlan1
```

## Client authorization

Normal authorization occurs through the captive portal.

### Revoke one client

```bash
sudo ./wp3-revoke.sh 172.16.0.150
```

### Clear all authorizations

```bash
sudo ./wp3-clear-authorizations.sh
```

## Connectivity checks

### Portal listener

```bash
sudo ip netns exec wp3-ns \
  ss -lntp 'sport = :8080'
```

### Trusted HTTPS from the Bettercap client

When the public WP3 mitmproxy CA is installed in the test-bed trust store:

```bash
sudo ip netns exec bcap-attacker-ns \
  curl \
  --interface wlan1 \
  --ipv4 \
  --fail \
  --location \
  https://www.example.com/
```

### Route used by the Bettercap client

```bash
sudo ip netns exec bcap-attacker-ns \
  ip route get 1.1.1.1
```

## mitmproxy

### Managed mode status

```bash
sudo ./mitmproxy/wp3-mitmproxy-mode.sh status
```

### Low-level proxy status

```bash
sudo ./mitmproxy/wp3-mitmproxy-control.sh status
```

### Listener and process

```bash
sudo ip netns exec wp3-ns ss -lntp 'sport = :8081'
sudo ip netns exec wp3-ns ps -ef | grep '[m]itmdump'
```

### Recent proxy log

```bash
sudo tail -100 mitmproxy/.state/mitmdump-*.log
```

## Test policies

Use the current client IP in place of `172.16.0.150`.

### Airgap allowlist

Airgap and domain blocking are mutually exclusive.

```bash
sudo ./wp3-enable-airgap.sh \
  172.16.0.150 \
  edge-staging.zimperium.com \
  gw-staging.zimperium.com
```

Disable:

```bash
sudo ./wp3-disable-airgap.sh
```

### Domain blocking

```bash
sudo ./wp3-block-domains.sh \
  172.16.0.150 \
  edge-staging.zimperium.com
```

Disable:

```bash
sudo ./wp3-unblock-domains.sh
```

### DNS outage

Modes are `google`, `cloudflare`, `both` and `total`.

```bash
sudo ./wp3-enable-dns-outage.sh 172.16.0.150 total
```

Disable:

```bash
sudo ./wp3-disable-dns-outage.sh
```

## Verification and logs

### Full verification

```bash
sudo ./wp3-verify.sh
```

### Wi-Fi inventory

```bash
sudo ./wp3-wifi-inventory.sh \
  --interface wlan2 \
  --namespace wp3-ns
```

### Main processes

```bash
pgrep -a -f 'wifipumpkin3|hostapd|dnsmasq|wp3-portal.py|mitmdump'
```

### Logs

```bash
sudo tail -100 /var/log/wp3/portal.log
sudo tail -100 /var/log/wp3/dnsmasq.log
sudo tail -100 /var/log/wp3/wp3.log
```

## CA trust on a dedicated test bed

Install only the public CA certificate:

```bash
CA_CERT="$HOME/wifipumpkin3/mitmproxy/.state/conf/mitmproxy-ca-cert.cer"

if grep -q 'PRIVATE KEY' "$CA_CERT"; then
  echo "ERROR: Refusing to install private-key material" >&2
  exit 1
fi

sudo install \
  -o root \
  -g root \
  -m 0644 \
  "$CA_CERT" \
  /usr/local/share/ca-certificates/wp3-mitmproxy-ca.crt

sudo update-ca-certificates
```

Remove:

```bash
sudo rm -f /usr/local/share/ca-certificates/wp3-mitmproxy-ca.crt
sudo update-ca-certificates
```

Trust is host-wide, not namespace-specific.

## Isolation infrastructure

These are not routine start/stop commands.

### Preview setup, then apply

```bash
sudo ./wp3-isolation-setup.sh
sudo ./wp3-isolation-setup.sh --apply
```

### Preview rollback, then apply

```bash
sudo ./wp3-isolation-rollback.sh
sudo ./wp3-isolation-rollback.sh --apply
```

Review dry-run output before every `--apply`.

## Housekeeping

Preview:

```bash
bash ./wp3-housekeeping.sh
```

Apply only after reviewing the preview:

```bash
bash ./wp3-housekeeping.sh --apply
```

## Quick troubleshooting sequence

```bash
sudo ip netns list
sudo ip netns exec wp3-ns ip -brief address
sudo ip netns exec wp3-ns ip route
sudo ip netns exec wp3-ns iw dev wlan2 station dump
sudo ./wp3-arp-table.sh
sudo ./wp3-verify.sh
```

More detail:

- [README.md](README.md)
- [ISOLATION_ROLLBACK_REBUILD_RUNBOOK.md](ISOLATION_ROLLBACK_REBUILD_RUNBOOK.md)
- [mitmproxy/README.md](mitmproxy/README.md)
- [AIRGAP_ALLOWLIST.md](AIRGAP_ALLOWLIST.md)
- [DOMAIN_BLOCKING.md](DOMAIN_BLOCKING.md)
- [DNS_OUTAGE_TESTING.md](DNS_OUTAGE_TESTING.md)
- [HOUSEKEEPING.md](HOUSEKEEPING.md)
