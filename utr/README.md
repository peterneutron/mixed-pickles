# UniFi Travel Router Helpers

Small runtime helpers for the UniFi Travel Router (UTR). These scripts were
written for BusyBox-style shells on UniFi Network Application firmware and avoid
persisting changes unless you deliberately copy them somewhere persistent.

Tested against a UTR running firmware `6.5.250`. Other versions may differ.

## Scripts

- [`scripts/utr-wg-split-routes.sh`](scripts/utr-wg-split-routes.sh) fixes the
  built-in WireGuard client split-tunnel routing behavior after the tunnel is
  connected.
- [`scripts/utr-display.sh`](scripts/utr-display.sh) turns the LCD backlight
  on, off, or toggles it at runtime.

## WireGuard Split Tunnel

### The Problem

The UTR `wireguard-client` daemon is built around a full-tunnel policy-routing
model:

- LAN traffic is marked with firewall mark `0x1000`.
- Marked traffic is sent to routing table `100`.
- The daemon adds `default dev wg0` to table `100` even when the WireGuard
  peer `AllowedIPs` is split-tunnel and does not contain `0.0.0.0/0`.
- The daemon does not add the non-default `AllowedIPs` ranges to table `100`.

That combination breaks split tunnel configs. Marked LAN traffic gets looked up
in table `100`; non-VPN destinations can be pushed toward `wg0` and dropped by
WireGuard because they are outside the peer `AllowedIPs`, while the intended
remote private ranges may not have explicit table-100 routes.

### What The Script Does

`utr-wg-split-routes.sh` reads `AllowedIPs` from live `wg`, then from the UTR
WireGuard config files as fallback. For split-tunnel configs it:

- removes daemon-added `default dev wg0` routes from table `100` when
  `AllowedIPs` does not include a default route;
- adds each non-default, non-local `AllowedIPs` CIDR to table `100` via `wg0`;
- keeps or adds the fwmark rules needed for table `100`;
- optionally preserves fallback to the main table when the UTR killswitch is
  disabled.

### Use It

Run a dry run first:

```sh
ssh <UTR_USER>@<UTR_HOST> 'sh -s -- --dry-run' < scripts/utr-wg-split-routes.sh
```

Apply after the UTR WireGuard client is connected:

```sh
ssh <UTR_USER>@<UTR_HOST> 'sh -s --' < scripts/utr-wg-split-routes.sh
```

Check the policy table:

```sh
ssh <UTR_USER>@<UTR_HOST> 'ip route show table 100; ip rule show'
```

For manual reuse on the device:

```sh
scp scripts/utr-wg-split-routes.sh <UTR_USER>@<UTR_HOST>:/tmp/
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-wg-split-routes.sh --dry-run'
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-wg-split-routes.sh'
```

### Caveats

- Run it after the UTR WireGuard client connects. Re-run it after reconnects.
- Keep address ranges distinct. Your UTR LAN, the WireGuard tunnel subnet, and
  the remote LAN should not overlap. Overlapping CIDRs make routing ambiguous
  and can fail in ways this script should not try to hide.
- If an exact main-table route already exists for an `AllowedIPs` CIDR on a
  different interface, the script skips it by default. Use `--force` only when
  you understand why that route should be overridden in table `100`.
- Full-tunnel configs are left full-tunnel. If `AllowedIPs` contains
  `0.0.0.0/0` or `::/0`, the corresponding default route is kept.
- Killswitch behavior matters. If the UTR killswitch is enabled, non-VPN
  traffic may intentionally not fall back to the main table.
- DNS behavior is still controlled by the UTR WireGuard client and its dnsmasq
  integration. This script fixes policy routes; it is not a DNS manager.
- The script is runtime-only. It does not make a persistent boot hook.

## Display Backlight

`utr-display.sh` controls the kernel backlight sysfs value. On the inspected
UTR this is a binary backlight: `0` is off, max brightness is on. It does not
change the `ulcmd`/LCM display content and does not persist across reboot.

### Use It

```sh
scp scripts/utr-display.sh <UTR_USER>@<UTR_HOST>:/tmp/
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-display.sh status'
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-display.sh off'
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-display.sh on'
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-display.sh toggle'
```

Dry run:

```sh
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-display.sh --dry-run off'
```

Override the backlight path if auto-detection fails:

```sh
ssh <UTR_USER>@<UTR_HOST> 'sh /tmp/utr-display.sh --path /sys/class/backlight/soc:backlight@bl0 status'
```

### Caveats

- This only controls the backlight. The UTR display daemon can still render
  stale or incorrect content when the backlight is on.
- This is not a dimmer on observed hardware; it is effectively on/off.
- This is runtime-only. It does not configure boot-time display state.

## Persistence

These helpers are designed to be safe to test from `/tmp`. If you decide to
store one under `/etc/persistent`, treat that as a separate decision:

```sh
ssh <UTR_USER>@<UTR_HOST> 'mkdir -p /etc/persistent/bin'
scp scripts/utr-wg-split-routes.sh <UTR_USER>@<UTR_HOST>:/etc/persistent/bin/
ssh <UTR_USER>@<UTR_HOST> 'chmod +x /etc/persistent/bin/utr-wg-split-routes.sh'
```

Saving `/etc/persistent` to flash is not automatic. Do not run
`syswrapper.sh save-config` until you have tested the runtime behavior and have
a rollback plan.
