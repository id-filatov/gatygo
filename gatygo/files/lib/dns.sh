#!/bin/sh
# LAN DNS through xray. dnsmasq stays the LAN resolver and forwards to xray's dns-in.
# Relay host names get a direct dnsmasq entry (server=/host/<direct dns>): xray resolves its own
# outbound servers with the system resolver, which would otherwise loop back into xray.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/addr.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/service.sh"

# gatygo_relay_hosts XRAY_JSON — unique outbound server host names (IP literals skipped), one per line.
# No jq regex functions: OpenWrt's `jq` package is built without oniguruma (only `jq-full` has it).
# An IPv4 literal is a string of digits and dots (codepoints 48-57 and 46); IPv6 contains ':'.
gatygo_relay_hosts() {
    jq -r '[.outbounds[].settings.vnext[]?.address // empty
            | select((explode | all(. == 46 or (. >= 48 and . <= 57))) | not)
            | select(contains(":") | not)] | unique | .[]' "$1"
}

# gatygo_direct_dns — the resolver outside the tunnel, for relay names and for the devices going
# direct (firewall.sh DNATs their queries to it): UCI direct_dns, else the WAN's first IPv4 DNS,
# else 1.1.1.1. It goes into the firewall's ruleset, which a bad value would make nft refuse
# whole: always one IPv4 address of a host (addr.sh); a direct_dns that is not one is logged and
# passed over, and an IPv6 WAN DNS is skipped.
gatygo_direct_dns() {
    if [ -n "$GATYGO_DIRECT_DNS" ]; then
        gatygo_addr_host4 "$GATYGO_DIRECT_DNS" && return 0
        gatygo_log warn "direct_dns '$GATYGO_DIRECT_DNS' is not the IPv4 address of a resolver: the WAN DNS is used"
    fi
    _gatygo_ns=$(awk '$1 == "nameserver" && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2 }' \
        "$GATYGO_SYSROOT/tmp/resolv.conf.d/resolv.conf.auto" 2>/dev/null | while read -r _gatygo_n4; do
            gatygo_addr_host4 "$_gatygo_n4" && break
        done)
    printf '%s\n' "${_gatygo_ns:-1.1.1.1}"
}

_gatygo_dnsmasq_reload() {
    _gatygo_i=${GATYGO_DNSMASQ_INIT:-/etc/init.d/dnsmasq}
    [ -x "$_gatygo_i" ] && "$_gatygo_i" reload >/dev/null 2>&1
    return 0
}

# gatygo_dns_apply XRAY_JSON — point dnsmasq at xray and add direct entries for the relay names.
# The previous settings are saved once; re-applying rebuilds the list without touching the backup.
gatygo_dns_apply() {
    _gatygo_bk=$GATYGO_STATE/dnsmasq.backup
    if [ ! -f "$_gatygo_bk" ]; then
        {
            echo "SERVER=$(gatygo_shquote "$(uci -q get 'dhcp.@dnsmasq[0].server' 2>/dev/null)")"
            echo "NORESOLV=$(gatygo_shquote "$(uci -q get 'dhcp.@dnsmasq[0].noresolv' 2>/dev/null)")"
        } > "$_gatygo_bk.tmp" && chmod 600 "$_gatygo_bk.tmp" && mv "$_gatygo_bk.tmp" "$_gatygo_bk"
    fi
    _gatygo_direct=$(gatygo_direct_dns)
    uci -q delete 'dhcp.@dnsmasq[0].server'
    uci add_list "dhcp.@dnsmasq[0].server=127.0.0.1#$GATYGO_DNS_PORT"
    gatygo_relay_hosts "$1" | while read -r _gatygo_h; do
        uci add_list "dhcp.@dnsmasq[0].server=/$_gatygo_h/$_gatygo_direct"
    done
    uci set 'dhcp.@dnsmasq[0].noresolv=1'
    uci commit dhcp
    _gatygo_dnsmasq_reload
}

# gatygo_dns_restore — undo gatygo_dns_apply from the backup; no-op when there is none
gatygo_dns_restore() {
    _gatygo_bk=$GATYGO_STATE/dnsmasq.backup
    [ -f "$_gatygo_bk" ] || return 0
    _gatygo_srv=$(_gatygo_env_get "$_gatygo_bk" SERVER)
    _gatygo_nr=$(_gatygo_env_get "$_gatygo_bk" NORESOLV)
    uci -q delete 'dhcp.@dnsmasq[0].server'
    for _gatygo_s in $_gatygo_srv; do uci add_list "dhcp.@dnsmasq[0].server=$_gatygo_s"; done
    if [ -n "$_gatygo_nr" ]; then uci set "dhcp.@dnsmasq[0].noresolv=$_gatygo_nr"; else uci -q delete 'dhcp.@dnsmasq[0].noresolv'; fi
    uci commit dhcp
    rm -f "$_gatygo_bk"
    _gatygo_dnsmasq_reload
}

# For a command outside the init script (an update, a profile switch, a rebuild of the config):
# whether xray runs is seen under procd's lock of the service (gatygo_procd_locked), as start and
# stop leave it. A Stop puts dnsmasq back before procd stops xray: an apply that saw xray running a
# moment before would point dnsmasq at an xray that is going, the router and the home network left
# without DNS; one interleaved with the Stop's own writes through uci's shared changes (/tmp/.uci)
# would leave noresolv and the relay names without xray's entry. procd still lists an xray that is
# exiting until the Stop registers the service again (service_stopped), under the lock: past it,
# xray is not seen.

# gatygo_dns_if_running XRAY_JSON [CMD [ARG...]] — gatygo_dns_apply, then CMD under the same lock,
# while xray runs. Exit 1: it does not.
gatygo_dns_if_running() { gatygo_procd_locked dnsmasq _gatygo_dns_if_running "$@"; }
_gatygo_dns_if_running() {
    gatygo_xray_running || return 1
    gatygo_dns_apply "$1"
    shift
    [ "$#" = 0 ] || "$@"
}

# gatygo_dns_unless_running — gatygo_dns_restore while xray does not run
gatygo_dns_unless_running() { gatygo_procd_locked dnsmasq _gatygo_dns_unless_running; }
_gatygo_dns_unless_running() { gatygo_xray_running || gatygo_dns_restore; }
