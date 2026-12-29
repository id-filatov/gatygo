#!/bin/sh
# Transparent proxy rules: own nftables table `inet gatygo` (fw4's table is never
# touched) and the policy route that delivers tproxy-marked packets locally. Everything applied
# by gatygo_fw_apply is removed by gatygo_fw_remove.
#
# `redirect` is only valid in a nat chain, so the DNS hijack lives in its own nat-hook chain and
# port 53 is excluded from the tproxy chain. tproxy hands the packets to xray's inbound on
# 127.0.0.1: nothing on the LAN can connect to that port by itself. `redirect` rewrites the
# destination to the router's LAN address, so the DNS inbound listens on every address.
#
# Every connection xray holds costs it 50-70 KB of memory, and a router that runs out of it kills
# xray, the whole home's VPN with it. So new connections over the caps are refused before tproxy:
# over conn_per_device of one device (a torrent client stays within its own share), or over
# conn_total of the whole LAN. TCP gets a reset, so the app gives up at once; UDP is dropped.
# The count is of live connections (nft ct count, kmod-nft-connlimit); the ones already open stay.
#
# tproxy finds no socket when xray is not there (it stopped by itself and on_crash=block keeps the
# rules, or it waits for its geo files after a reboot): the packet would go on to the regular
# internet around the VPN. Such a packet is refused instead, as one over the caps. IPv4 only:
# tproxy takes no IPv6 (ipv6_block, forward6), and DHCPv6 to the router's multicast must pass.
#
# gatygo_nft_ruleset closed: the VPN waits for its geo files, or the provider refuses to give servers,
# with on_crash=block, and the router's DNS is the regular one for the download: the home network's
# DNS is refused as well (the router's own lookups do not pass prerouting).
#
# The devices that go direct (devices.sh) live as if gatygo were not there, whether xray runs, waits
# for its geo files or quit with on_crash=block: they leave prerouting before everything above
# (tproxy, the caps, the closed DNS), and their IPv6 is not blocked. Their DNS cannot go through
# dnsmasq, which asks xray: a query to the router's address on port 53 goes to the direct resolver
# (dns.sh's gatygo_direct_dns) instead, one over IPv6 is refused at once (there is no direct IPv6
# resolver) so the device asks over IPv4 without waiting. A direct resolver in the home network
# itself (a Pi-hole) would answer the device straight, from an address it never asked: such a
# query is masqueraded, its answer comes back through the router. A device by its address is
# matched over IPv4 only. Without devices the ruleset is as before.
#
# One MAC in the settings may be a device with two: a NAS whose ports are bonded (Linux's balance-alb
# and balance-tlb) sends a part of its packets with the second port's MAC, and moves connections
# from port to port every 10 s. So the addresses a listed MAC sends from are remembered (direct_seen,
# direct_seen6), and what comes from them goes direct whatever its MAC. The address, not the other
# MAC: behind a repeater that MAC may be the whole home's. An address the listed MAC is silent on
# for 10 minutes is forgotten: it may be another device's by then. The same for a device with the
# gatygo app (below; app_seen, app_seen6), for the packets the app marked.
#
# The devices allowed for the gatygo app (apps.sh) go direct with the packets the app marked only
# (DSCP $GATYGO_APP_DSCP): those leave prerouting right after the devices going direct as a whole,
# and pass the IPv6 block; the rest of such a device goes as any other. A DNS query the app marked
# goes as one of a device going direct as a whole: to the router's address, to the direct resolver
# (in every state of the VPN); to another resolver, left alone; to the router over IPv6, refused at
# once. An unmarked one goes as any other. The mark is the app's word to the router, not the WAN's
# business: it is cleared on the way out (chain app_dscp). Without such devices the ruleset is as
# before.
#
# A connection that came from outside to a device at home (a port forward, UPnP) is the WAN's: the
# device's answers cannot go through the tunnel (xray would reset them), so they leave prerouting
# before everything above, whatever the VPN does. Over IPv6 (no NAT there) they pass the IPv6
# block. The peer already knows the WAN's address: it came to it.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/devices.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/apps.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/dns.sh"

# a newline, for the blocks of the ruleset that may be left out
GATYGO_NL='
'

# _gatygo_nft_seen NAME — the sets NAME and NAME6: the addresses the listed MACs send from
_gatygo_nft_seen() {
    printf '\tset %s {\n\t\ttype %s\n\t\tsize 1024\n\t\tflags dynamic,timeout\n\t\ttimeout 10m\n\t}\n' "$1" ipv4_addr "${1}6" ipv6_addr
}

gatygo_nft_ruleset() {
    _gatygo_dns53=''
    if [ "${1:-}" = closed ]; then
        _gatygo_dns53=$(printf '\t\tmeta l4proto { tcp, udp } th dport 53 counter jump conn_refuse\n_')
        _gatygo_dns53=${_gatygo_dns53%_}
    fi
    _gatygo_ifs=$(printf '%s' "$GATYGO_LAN_IFACES" | tr -s ' ' | sed 's/ /, /g')
    _gatygo_res=$(printf '%s' "$GATYGO_RESERVED4" | sed 's/ /, /g')
    _gatygo_res6=$(printf '%s' "$GATYGO_LOCAL6" | sed 's/ /, /g')
    _gatygo_dev=$(gatygo_devices_direct)
    _gatygo_dmac=$(printf '%s\n' "$_gatygo_dev" | awk '$1 == "mac" { printf "%s%s", (n++ ? ", " : ""), $2 }')
    _gatygo_dip=$(printf '%s\n' "$_gatygo_dev" | awk '$1 == "ip" { printf "%s%s", (n++ ? ", " : ""), $2 }')
    _gatygo_app=$(gatygo_apps_direct)
    _gatygo_amac=$(printf '%s\n' "$_gatygo_app" | awk '$1 == "mac" { printf "%s%s", (n++ ? ", " : ""), $2 }')
    _gatygo_aip=$(printf '%s\n' "$_gatygo_app" | awk '$1 == "ip" { printf "%s%s", (n++ ? ", " : ""), $2 }')
    _gatygo_sets='' _gatygo_pre='' _gatygo_dnsd='' _gatygo_f6='' _gatygo_hairpin=''
    if [ -n "$_gatygo_dmac$_gatygo_dip$_gatygo_amac$_gatygo_aip" ]; then
        _gatygo_ddns=$(gatygo_direct_dns)
        _gatygo_d53="fib daddr type local meta l4proto { tcp, udp } th dport 53 counter dnat ip to $_gatygo_ddns"
        _gatygo_hairpin=$(printf '\tchain dns_hairpin {\n\t\ttype nat hook postrouting priority srcnat - 1; policy accept;\n\t\tiifname @lan_ifaces oifname @lan_ifaces ct status dnat ip daddr %s meta l4proto { tcp, udp } th dport 53 counter masquerade\n\t}' "$_gatygo_ddns")
    fi
    if [ -n "$_gatygo_dmac" ]; then
        _gatygo_sets=$(printf '\tset direct_mac {\n\t\ttype ether_addr\n\t\telements = { %s }\n\t}' "$_gatygo_dmac")
        _gatygo_sets="$_gatygo_sets$GATYGO_NL$(_gatygo_nft_seen direct_seen)"
        _gatygo_pre=$(printf '\t\tether saddr @direct_mac meta nfproto ipv6 fib daddr type local meta l4proto { tcp, udp } th dport 53 counter reject\n\t\tether saddr @direct_mac update @direct_seen { ip saddr }\n\t\tether saddr @direct_mac update @direct_seen6 { ip6 saddr }\n\t\tether saddr @direct_mac counter return')
        _gatygo_pre="$_gatygo_pre$GATYGO_NL$(printf '\t\tip6 saddr @direct_seen6 fib daddr type local meta l4proto { tcp, udp } th dport 53 counter reject\n\t\tip saddr @direct_seen counter return\n\t\tip6 saddr @direct_seen6 counter return')"
        _gatygo_dnsd=$(printf '\t\tether saddr @direct_mac meta nfproto ipv4 %s\n\t\tether saddr @direct_mac return' "$_gatygo_d53")
        _gatygo_dnsd="$_gatygo_dnsd$GATYGO_NL$(printf '\t\tip saddr @direct_seen %s\n\t\tip saddr @direct_seen return\n\t\tip6 saddr @direct_seen6 return' "$_gatygo_d53")"
        _gatygo_f6=$(printf '\t\tiifname @lan_ifaces ether saddr @direct_mac counter return\n\t\tiifname @lan_ifaces ip6 saddr @direct_seen6 counter return')
    fi
    if [ -n "$_gatygo_dip" ]; then
        _gatygo_sets="${_gatygo_sets:+$_gatygo_sets$GATYGO_NL}$(printf '\tset direct_ip {\n\t\ttype ipv4_addr\n\t\telements = { %s }\n\t}' "$_gatygo_dip")"
        _gatygo_pre="${_gatygo_pre:+$_gatygo_pre$GATYGO_NL}$(printf '\t\tip saddr @direct_ip counter return')"
        _gatygo_dnsd="${_gatygo_dnsd:+$_gatygo_dnsd$GATYGO_NL}$(printf '\t\tip saddr @direct_ip %s\n\t\tip saddr @direct_ip return' "$_gatygo_d53")"
    fi
    _gatygo_adscp=''
    if [ -n "$_gatygo_amac" ]; then
        _gatygo_sets="${_gatygo_sets:+$_gatygo_sets$GATYGO_NL}$(printf '\tset app_mac {\n\t\ttype ether_addr\n\t\telements = { %s }\n\t}' "$_gatygo_amac")$GATYGO_NL$(_gatygo_nft_seen app_seen)"
        _gatygo_pre="${_gatygo_pre:+$_gatygo_pre$GATYGO_NL}$(printf '\t\tether saddr @app_mac ip6 dscp %s fib daddr type local meta l4proto { tcp, udp } th dport 53 counter reject\n\t\tether saddr @app_mac update @app_seen { ip saddr }\n\t\tether saddr @app_mac update @app_seen6 { ip6 saddr }\n\t\tether saddr @app_mac ip6 dscp %s counter return\n\t\tether saddr @app_mac ip dscp %s counter return' "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP")"
        _gatygo_pre="$_gatygo_pre$GATYGO_NL$(printf '\t\tip6 saddr @app_seen6 ip6 dscp %s fib daddr type local meta l4proto { tcp, udp } th dport 53 counter reject\n\t\tip6 saddr @app_seen6 ip6 dscp %s counter return\n\t\tip saddr @app_seen ip dscp %s counter return' "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP")"
        _gatygo_dnsd="${_gatygo_dnsd:+$_gatygo_dnsd$GATYGO_NL}$(printf '\t\tether saddr @app_mac ip dscp %s %s\n\t\tether saddr @app_mac ip dscp %s return\n\t\tether saddr @app_mac ip6 dscp %s return' "$GATYGO_APP_DSCP" "$_gatygo_d53" "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP")"
        _gatygo_dnsd="$_gatygo_dnsd$GATYGO_NL$(printf '\t\tip saddr @app_seen ip dscp %s %s\n\t\tip saddr @app_seen ip dscp %s return\n\t\tip6 saddr @app_seen6 ip6 dscp %s return' "$GATYGO_APP_DSCP" "$_gatygo_d53" "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP")"
        _gatygo_f6="${_gatygo_f6:+$_gatygo_f6$GATYGO_NL}$(printf '\t\tiifname @lan_ifaces ether saddr @app_mac ip6 dscp %s counter return\n\t\tiifname @lan_ifaces ip6 saddr @app_seen6 ip6 dscp %s counter return' "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP")"
    fi
    if [ -n "$_gatygo_aip" ]; then
        _gatygo_sets="${_gatygo_sets:+$_gatygo_sets$GATYGO_NL}$(printf '\tset app_ip {\n\t\ttype ipv4_addr\n\t\telements = { %s }\n\t}' "$_gatygo_aip")"
        _gatygo_pre="${_gatygo_pre:+$_gatygo_pre$GATYGO_NL}$(printf '\t\tip saddr @app_ip ip dscp %s counter return' "$GATYGO_APP_DSCP")"
        _gatygo_dnsd="${_gatygo_dnsd:+$_gatygo_dnsd$GATYGO_NL}$(printf '\t\tip saddr @app_ip ip dscp %s %s\n\t\tip saddr @app_ip ip dscp %s return' "$GATYGO_APP_DSCP" "$_gatygo_d53" "$GATYGO_APP_DSCP")"
    fi
    if [ -n "$_gatygo_amac$_gatygo_aip" ]; then
        _gatygo_adscp=$(printf '\tchain app_dscp {\n\t\ttype filter hook postrouting priority mangle; policy accept;\n\t\tiifname @lan_ifaces ip dscp %s counter ip dscp set cs0\n\t\tiifname @lan_ifaces ip6 dscp %s counter ip6 dscp set cs0\n\t}' "$GATYGO_APP_DSCP" "$GATYGO_APP_DSCP")
    fi
    # each block, when there is one, ends its own lines in the heredoc below
    [ -z "$_gatygo_sets" ] || _gatygo_sets=$_gatygo_sets$GATYGO_NL
    [ -z "$_gatygo_pre" ] || _gatygo_pre=$_gatygo_pre$GATYGO_NL
    [ -z "$_gatygo_dnsd" ] || _gatygo_dnsd=$_gatygo_dnsd$GATYGO_NL
    [ -z "$_gatygo_f6" ] || _gatygo_f6=$_gatygo_f6$GATYGO_NL
    [ -z "$_gatygo_hairpin" ] || _gatygo_hairpin=$_gatygo_hairpin$GATYGO_NL
    [ -z "$_gatygo_adscp" ] || _gatygo_adscp=$_gatygo_adscp$GATYGO_NL
    cat <<RULES
table inet gatygo
delete table inet gatygo
table inet gatygo {
	set lan_ifaces {
		type ifname
		elements = { $_gatygo_ifs }
	}
	set reserved4 {
		type ipv4_addr
		flags interval
		elements = { $_gatygo_res }
	}
	set conn_dev {
		type ipv4_addr
		size 4096
		flags dynamic
	}
${_gatygo_sets}	chain prerouting {
		type filter hook prerouting priority mangle; policy accept;
		iifname != @lan_ifaces return
		meta mark $GATYGO_MARK return
		ct direction reply ct status dnat counter return
${_gatygo_pre}${_gatygo_dns53}		fib daddr type local return
		ip daddr @reserved4 return
		meta l4proto { tcp, udp } th dport 53 return
		meta l4proto { tcp, udp } ct state new add @conn_dev { ip saddr ct count over $GATYGO_CONN_PER_DEVICE } counter jump conn_refuse
		meta nfproto ipv4 meta l4proto { tcp, udp } ct state new ct count over $GATYGO_CONN_TOTAL counter jump conn_refuse
		meta l4proto { tcp, udp } tproxy ip to 127.0.0.1:$GATYGO_TPROXY_PORT meta mark set 0x1 counter accept
		meta nfproto ipv4 meta l4proto { tcp, udp } counter jump conn_refuse
	}
	chain conn_refuse {
		meta l4proto tcp reject with tcp reset
		drop
	}
	chain dns_redirect {
		type nat hook prerouting priority dstnat - 1; policy accept;
		iifname != @lan_ifaces return
${_gatygo_dnsd}		fib daddr type local return
		ip daddr @reserved4 return
		meta l4proto { tcp, udp } th dport 53 counter redirect to :$GATYGO_DNS_PORT
	}
RULES
    printf '%s' "$_gatygo_hairpin"
    printf '%s' "$_gatygo_adscp"
    if [ "$GATYGO_IPV6_BLOCK" = 1 ]; then
        cat <<RULES
	chain forward6 {
		type filter hook forward priority filter - 1; policy accept;
		iifname @lan_ifaces ct direction reply counter return
${_gatygo_f6}		iifname @lan_ifaces ip6 daddr != { $_gatygo_res6 } counter drop
	}
RULES
    fi
    echo "}"
}

# gatygo_fw_apply [closed] — load the ruleset (replacing any previous one) and the policy route
gatygo_fw_apply() {
    gatygo_nft_ruleset "${1:-}" | nft -f - || { gatygo_log error "firewall: nft refused the ruleset"; return 1; }
    ip rule del fwmark 0x1 lookup 100 2>/dev/null
    ip rule add fwmark 0x1 lookup 100
    ip route replace local default dev lo table 100
}

# gatygo_fw_refresh — load the ruleset again in the mode the table is in (closed when it refuses the
# home network's DNS), for a change of the devices allowed for the app: it takes effect at once and
# xray is not touched. No table (the VPN stopped): none is made. Under procd's lock of the service,
# the one rc.common holds for start, stop and reload (gatygo_procd_locked, lib/service.sh): a Stop
# removing the table meanwhile would otherwise see it made again, with nothing behind its tproxy. A
# service busy for long: the change waits for its next start, and is no failure.
gatygo_fw_refresh() {
    gatygo_procd_locked firewall _gatygo_fw_refresh
    _gatygo_rc=$?
    [ "$_gatygo_rc" != 75 ] || return 0
    return "$_gatygo_rc"
}
_gatygo_fw_refresh() {
    nft list table inet gatygo >/dev/null 2>&1 || return 0
    if nft list chain inet gatygo prerouting 2>/dev/null | grep -q 'th dport 53 counter.* jump conn_refuse'; then
        gatygo_fw_apply closed
    else
        gatygo_fw_apply
    fi
}

# gatygo_direct_dns_follow — the resolver outside the tunnel is the WAN's DNS unless set (dns.sh),
# and a WAN can get it after gatygo started (a boot) or get another one: what is in place and names
# another resolver is put in place again. The ruleset of the devices going direct (closed while
# the VPN waits for its geo files or the provider refuses, as the init script left it) and
# dnsmasq's entries for the relay names (gatygo's, kept with the user's in the backup); nothing that
# is not in place: a VPN stopped stays as it is. gatygo resolver-check, when a network interface
# comes up or changes.
gatygo_direct_dns_follow() {
    _gatygo_new=$(gatygo_direct_dns)
    _gatygo_was=$(nft list chain inet gatygo dns_redirect 2>/dev/null | sed -n 's/.* dnat ip to \([0-9.]*\)$/\1/p' | head -n 1)
    if [ -n "$_gatygo_was" ] && [ "$_gatygo_was" != "$_gatygo_new" ]; then
        gatygo_log info "the resolver outside the tunnel is now $_gatygo_new (was $_gatygo_was): the devices going direct ask it"
        if [ -f "$GATYGO_RUN/geo-wait" ] || [ -f "$GATYGO_RUN/refused" ]; then gatygo_fw_apply closed; else gatygo_fw_apply; fi
    fi
    [ -f "$GATYGO_STATE/dnsmasq.backup" ] || return 0
    _gatygo_was=$(uci -q get 'dhcp.@dnsmasq[0].server' 2>/dev/null | tr ' ' '\n' | sed -n 's|^/[^/]*/\([0-9.]*\)$|\1|p' | head -n 1)
    if [ -n "$_gatygo_was" ] && [ "$_gatygo_was" != "$_gatygo_new" ]; then
        gatygo_log info "the resolver outside the tunnel is now $_gatygo_new (was $_gatygo_was): the relay names go to it"
        gatygo_dns_apply "$GATYGO_STATE/xray.json"
    fi
    return 0
}

# gatygo_fw_remove — undo gatygo_fw_apply; safe to call when nothing is applied
gatygo_fw_remove() {
    nft delete table inet gatygo 2>/dev/null
    ip rule del fwmark 0x1 lookup 100 2>/dev/null
    ip route flush table 100 2>/dev/null
    return 0
}
