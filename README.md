<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/logo/gatygo-horizontal-on-dark.svg">
  <img alt="gatygo" src="docs/logo/gatygo-horizontal.svg" height="64">
</picture>

**English** · [Русский](README.ru.md)

VPN client for OpenWrt 25.12. Takes a subscription or the key of one server, runs xray with the chosen
profile and routes the whole LAN through the tunnel (nftables tproxy).

> [!WARNING]
> Beta: expect bugs; behaviour and settings may change between releases.
> If the VPN stops by itself, by default the home network goes online directly, and sites see your
> real IP address. To block the internet instead, change **Internet when the VPN fails** (Advanced,
> the section "Advanced").
> Provided as is, without warranty. Report bugs in [Issues](https://github.com/id-filatov/gatygo/issues).

## Features

- Scheduled subscription updates, or only by hand. Every config is checked with `xray run -test`;
  a failed update keeps the working one.
- The VPN provider refuses to give servers (the device limit, a message in place of the servers, no
  device ID): the VPN turns off, the page shows the reason, and the internet works as set in
  **Internet when the VPN fails**. Automatic updates go on; once there are servers again, the VPN
  starts by itself with the country you chose, unless you stopped it.
- **Autostart** (Advanced → Subscription) decides only whether the VPN starts when the router boots.
- A server moved to a new IP under the same name: the next update reconnects xray (with updates
  only by hand, a check within the hour).
- LAN DNS goes through xray, the router's own traffic is untouched.
- Subscriptions: Xray JSON, or a list of `vless://`, `vmess://`, `trojan://`, `ss://` and
  `hysteria2://` links (every server is a profile). A single key goes in the same field.
- Routing from the provider (Xray JSON, or a routing header or line for Happ, INCY or v2RayTun) is
  shown in Advanced → Routing and cannot be changed there. A balancer comes only from Xray JSON.
- Without it everything but the local network goes through the VPN, until you choose ready lists in
  Advanced → Routing: [RoscomVPN](https://github.com/hydraponique/roscomvpn-routing),
  [allow-domains](https://github.com/itdoginfo/allow-domains) or
  [Loyalsoldier](https://github.com/Loyalsoldier/v2ray-rules-dat). Put their categories into
  Block, Through the VPN or Directly; Everything else goes through the VPN or directly.
- Loyalsoldier's lists take about 28 MB of RAM and are downloaded again after a reboot; the VPN
  starts after that (by default the home network goes online directly meanwhile). The provider's
  rules use the same lists when they need geo files and come without them.
- Shows what the VPN provider sends with the subscription: tile descriptions, announcements,
  links to its site and support, the expiry notice. Follows a moved subscription (`new-url`,
  `new-domain`); tries `fallback-url` when the link does not answer.
- Your own rules (through the VPN, direct or block) in Advanced → My rules: a domain, or an IPv4
  or IPv6 address or subnet. Through the VPN and direct apply after the VPN provider's rules or
  the lists you chose, block before any rule; the page shows what each one does in the current
  country. Block works while the VPN is on.
- An address rule works where no site name is seen (Telegram, calls, games); for sites, use the
  domain. gatygo does not take IPv6 or the local network; a rule's status says so.
- Devices that go direct (Advanced → Devices): chosen from the devices the router knows, or by
  MAC or IP. Their traffic and DNS go around the VPN, as without gatygo; My rules do not apply to
  them.
- Backup (Advanced → Backup, `gatygo backup`, `gatygo restore`): the subscription link, the
  settings, the routing you chose, the rules and the devices in one file. Restoring replaces the
  settings, on this router or another. The file contains the link: keep it private.
- Connection caps against OOM.

## Requirements

- OpenWrt 25.12 (apk, firewall4).
- ~40 MB free on overlay.
- 256 MB RAM.
- A subscription that returns Xray JSON or a list of `vless`/`vmess`/`trojan`/`ss`/`hysteria2`
  links, or one such key.

## Install

```sh
wget -qO- https://raw.githubusercontent.com/id-filatov/gatygo/main/install.sh | sh
```

The script checks the router (OpenWrt version, conflicting proxy packages, dependencies in the
feeds, free space, dnsmasq, an xray build for the architecture) and installs nothing if a check
fails. Then it installs the latest release and the xray core.

Then: LuCI → **Services → gatygo**, paste the link, **Connect**.

New releases install from the page: **Update** next to the version number. The router is checked
first; if the new version does not start, the previous one is put back. A version without the
button: run the install command above once.

- Drop the subscription: **Delete** in Advanced → Subscription or `gatygo forget`.
- Remove: `apk del luci-app-gatygo gatygo`; `/etc/gatygo` and `/etc/config/gatygo` stay.

## The xray core

Not the feed's `xray-core`. Each gatygo release pins an
[Xray-core](https://github.com/XTLS/Xray-core) release, or gatygo's own build of one (the XTLS
release plus the patches in `core/patches/`, released by CI under a `core-v*` tag), and the
SHA256 of its archives (`gatygo/files/lib/core.pin`). The router downloads the archive for its
architecture, checks the hash, and only then unpacks and runs it. The core is updated only with
gatygo. The patches are under the MPL-2.0, as Xray-core.

## Command line

```
gatygo start|stop|restart        service control
gatygo connect <url|key>         store the link or the key, turn autostart on and start
gatygo forget                    delete the subscription; settings and rules stay
gatygo update                    update the subscription
gatygo select <profile>          switch profile
gatygo apply [wait]              rebuild the config from the cached subscription
gatygo status                    JSON: state, profile, subscription, last result
gatygo check [fresh]             JSON: services reachable through the tunnel
gatygo ping [kept]               JSON: profile response times
gatygo nodes                     JSON: outbounds, balancer choice, traffic
gatygo rules                     JSON: your rules and what each does now
gatygo route <domain|address>    JSON: where the domain or address goes now
gatygo routing                   JSON: the routing, the provider's or yours
gatygo routing lists <source>    JSON: categories of roscomvpn, allow-domains or loyalsoldier;
                                 state "downloading": ask again later
gatygo routing find <source> <domain|address>
                                 JSON: which of them hold the domain or address
gatygo devices                   JSON: the devices the router knows
gatygo log [N]                   last N lines of the xray and gatygo log
```

Settings in `/etc/config/gatygo`, state in `/etc/gatygo`, logs via `logread -e gatygo`,
`logread -e xray`.

## Ports

- 12345 tproxy, 5353 DNS: LAN traffic.
- 10085 xray API, 10808 SOCKS for the services check: `127.0.0.1` only.

## Development

```sh
tests/run.sh                      # unit tests in Docker (busybox ash, jq, the pinned xray)
tests/run.sh test_core.sh         # one file
tools/build-apk.sh                # build both .apk with the OpenWrt SDK
tests/vm/run.sh [gatygo.apk]      # e2e on an OpenWrt VM
tools/pin-core.sh v26.9.9         # pin another xray version
tools/pin-core.sh core-v26.11.9-1 # pin gatygo's own build of xray
tools/release.sh                  # release from main; CI builds the packages
tools/release.sh --pre            # a pre-release from the current branch
```

## License

[MIT](LICENSE)
