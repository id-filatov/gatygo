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
    jq -r '[.outbounds[] | (.settings.vnext // .settings.servers // [.settings // {}])[]?.address // empty | strings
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

# _gatygo_direct_name URL — the host of URL as the resolver outside the tunnel knows it, in the form
# curl's --resolve takes: host:port:address[,address]. IPv4 only, as that resolver's other uses.
# Exit 1 and nothing printed: an address already, or a name it does not know.
_gatygo_direct_name() {
    _gatygo_dn=${1#*://}
    _gatygo_dn=${_gatygo_dn%%[/?#]*}
    _gatygo_dn=${_gatygo_dn##*@}
    case $1 in https:*) _gatygo_dp=443 ;; *) _gatygo_dp=80 ;; esac
    case $_gatygo_dn in *:*) _gatygo_dp=${_gatygo_dn##*:} _gatygo_dn=${_gatygo_dn%:*} ;; esac
    case $_gatygo_dn in '' | *[!A-Za-z0-9._-]*) return 1 ;; esac
    _gatygo_da=$(nslookup "$_gatygo_dn" "$(gatygo_direct_dns)" 2>/dev/null </dev/null \
        | awk '/^Name:/ { n = 1; next } n && /^Address/ && $NF ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $NF }' | sort -u | tr '\n' ',')
    [ -n "$_gatygo_da" ] || return 1
    printf '%s:%s:%s\n' "$_gatygo_dn" "$_gatygo_dp" "${_gatygo_da%,}"
}

# gatygo_curl ARG... URL — curl for what gatygo itself needs to get the VPN going (the subscription,
# the geo files): prints the HTTP status, exits as curl does. The router's DNS goes through the
# tunnel: with its servers dead no name is found, and the update that brings new servers would never
# come. A name not found is asked of the resolver outside the tunnel, the names of redirects too (4
# at most). -g: brackets in an address are no range of a hundred addresses. The ones found are in
# $GATYGO_RUN/direct-names until the update ends (gatygo_update). The names are not logged: the
# subscription's is a part of the link.
gatygo_curl() {
    _gatygo_cf="$GATYGO_RUN/direct-names" _gatygo_cn=0
    while :; do
        _gatygo_cr=$(sed 's/^/--resolve /' "$_gatygo_cf" 2>/dev/null | tr '\n' ' ')
        # shellcheck disable=SC2086
        _gatygo_co=$(curl -g $_gatygo_cr -w '%{http_code} %{time_namelookup} %{url_effective}' "$@" 2>/dev/null)
        _gatygo_cc=$?
        _gatygo_ct=${_gatygo_co#* }
        # 6: no such name; 28 with no time of a lookup: the DNS did not answer in time
        case $_gatygo_cc:${_gatygo_ct%% *} in 6:* | 28:0.000000) ;; *) break ;; esac
        [ "$_gatygo_cn" -lt 4 ] || break
        _gatygo_cn=$((_gatygo_cn + 1))
        _gatygo_ca=$(_gatygo_direct_name "${_gatygo_ct#* }") || break
        [ -s "$_gatygo_cf" ] || gatygo_log info "a name is not found through the VPN's DNS: asking the resolver outside the tunnel"
        mkdir -p "$GATYGO_RUN" && printf '%s\n' "$_gatygo_ca" >> "$_gatygo_cf"
    done
    printf '%s\n' "${_gatygo_co%% *}"
    return "$_gatygo_cc"
}

# _gatygo_dnsmasq_reload [SERVERS NORESOLV] — dnsmasq with the settings of now. Its init script writes the config
# it runs with to /tmp, an empty one when that is full, and then nobody has DNS: room is made for it
# (the reserve of gatygo_dns_apply, then the config it replaces; emptied, not removed: the running dnsmasq
# holds the file). Exit 1: there was no room all the same, and the config has not got SERVERS.
_gatygo_dnsmasq_reload() {
    _gatygo_i=${GATYGO_DNSMASQ_INIT:-/etc/init.d/dnsmasq} _gatygo_dc=${GATYGO_DNSMASQ_CONF:-/var/etc/dnsmasq.conf}
    rm -f "$GATYGO_RUN/reserve"
    _gatygo_df=0
    if ! gatygo_room /tmp; then
        _gatygo_df=1
        for _gatygo_f in "$_gatygo_dc".* /tmp/hosts/dhcp.*; do [ ! -f "$_gatygo_f" ] || : > "$_gatygo_f"; done
    fi
    [ -x "$_gatygo_i" ] && "$_gatygo_i" reload >/dev/null 2>&1
    [ "$_gatygo_df" = 1 ] || ! gatygo_room /tmp || return 0
    cat "$_gatygo_dc".* >/dev/null 2>&1 || return 0
    for _gatygo_s in ${1:-}; do cat "$_gatygo_dc".* | grep -qxF "server=$_gatygo_s" || return 1; done
    [ -n "${1:-}${2:-}" ] || cat "$_gatygo_dc".* | grep -q '^resolv-file='
}

# _gatygo_dns_own SERVERS — exit 0 when xray's address is among them: gatygo's setting, never the user's
_gatygo_dns_own() { case " $1 " in *" 127.0.0.1#$GATYGO_DNS_PORT "*) return 0 ;; esac; return 1; }

# gatygo_dns_apply XRAY_JSON — point dnsmasq at xray and add direct entries for the relay names.
# The previous settings are saved once; re-applying rebuilds the list without touching the backup.
# Exit 1: they could not be saved, and dnsmasq is left alone.
gatygo_dns_apply() {
    _gatygo_bk=$GATYGO_STATE/dnsmasq.backup
    if [ ! -f "$_gatygo_bk" ]; then
        _gatygo_srv=$(uci -q get 'dhcp.@dnsmasq[0].server' 2>/dev/null)
        _gatygo_nr=$(uci -q get 'dhcp.@dnsmasq[0].noresolv' 2>/dev/null)
        if _gatygo_dns_own "$_gatygo_srv"; then _gatygo_srv='' _gatygo_nr=''; fi
        if ! { printf 'SERVER=%s\nNORESOLV=%s\n' "$(gatygo_shquote "$_gatygo_srv")" "$(gatygo_shquote "$_gatygo_nr")" \
            > "$_gatygo_bk.tmp" && chmod 600 "$_gatygo_bk.tmp" && mv "$_gatygo_bk.tmp" "$_gatygo_bk"; }; then
            rm -f "$_gatygo_bk.tmp"
            gatygo_log error "the router's DNS settings could not be saved, they are left as they are: is the router's flash full?"
            return 1
        fi
    fi
    _gatygo_direct=$(gatygo_direct_dns)
    gatygo_uci delete 'dhcp.@dnsmasq[0].server'
    gatygo_uci add_list "dhcp.@dnsmasq[0].server=127.0.0.1#$GATYGO_DNS_PORT"
    gatygo_relay_hosts "$1" | while read -r _gatygo_h; do
        gatygo_uci add_list "dhcp.@dnsmasq[0].server=/$_gatygo_h/$_gatygo_direct"
    done
    gatygo_uci set 'dhcp.@dnsmasq[0].noresolv=1'
    gatygo_uci commit dhcp
    _gatygo_dnsmasq_reload
    # room for the way back
    mkdir -p "$GATYGO_RUN"
    dd if=/dev/zero of="$GATYGO_RUN/reserve" bs=4096 count=16 2>/dev/null
    return 0
}

# gatygo_dns_restore — undo gatygo_dns_apply from the backup; no-op when there is none. The backup goes only
# after the settings are read back. Exit 1: they, or dnsmasq's own config, could not be written; tried
# again every minute, and by the next Stop or boot. A backup with xray's address, or none with
# dnsmasq left at xray (up to v20261226.1710, a Stop with a full /tmp): OpenWrt's default.
gatygo_dns_restore() {
    _gatygo_bk=$GATYGO_STATE/dnsmasq.backup _gatygo_dr=$GATYGO_RUN/dnsmasq-reload
    _gatygo_srv=$(uci -q get 'dhcp.@dnsmasq[0].server' 2>/dev/null)
    _gatygo_nr=$(uci -q get 'dhcp.@dnsmasq[0].noresolv' 2>/dev/null)
    if [ -f "$_gatygo_bk" ] || { [ "$_gatygo_nr" = 1 ] && _gatygo_dns_own "$_gatygo_srv"; }; then
        if [ -f "$_gatygo_bk" ]; then
            _gatygo_srv=$(_gatygo_env_get "$_gatygo_bk" SERVER)
            _gatygo_nr=$(_gatygo_env_get "$_gatygo_bk" NORESOLV)
        fi
        if _gatygo_dns_own "$_gatygo_srv"; then _gatygo_srv='' _gatygo_nr=''; fi
        gatygo_uci delete 'dhcp.@dnsmasq[0].server'
        for _gatygo_s in $_gatygo_srv; do gatygo_uci add_list "dhcp.@dnsmasq[0].server=$_gatygo_s"; done
        if [ -n "$_gatygo_nr" ]; then gatygo_uci set "dhcp.@dnsmasq[0].noresolv=$_gatygo_nr"; else gatygo_uci delete 'dhcp.@dnsmasq[0].noresolv'; fi
        gatygo_uci commit dhcp
        if [ "$(gatygo_uci get 'dhcp.@dnsmasq[0].server')" != "$_gatygo_srv" ] || [ "$(gatygo_uci get 'dhcp.@dnsmasq[0].noresolv')" != "$_gatygo_nr" ]; then
            _gatygo_dns_retry
            return 1
        fi
        rm -f "$_gatygo_bk"
    elif [ ! -e "$_gatygo_dr" ]; then
        return 0
    fi
    # (an empty file fits a full /tmp)
    mkdir -p "$GATYGO_RUN" && : > "$_gatygo_dr"
    if ! _gatygo_dnsmasq_reload "$_gatygo_srv" "$_gatygo_nr"; then _gatygo_dns_retry; return 1; fi
    rm -f "$_gatygo_dr"
}

# _gatygo_dns_retry — the restore every minute in the background, away from the locks of the caller, until it
# works or xray runs again; then the crash of xray that asked for it has let the home network out
_gatygo_dns_retry() {
    mkdir -p "$GATYGO_RUN"
    mkdir "$GATYGO_RUN/dns-retry" 2>/dev/null || return 0
    gatygo_log error "the router's own DNS settings could not be put back: is /tmp (RAM) or the flash full? Tried again every minute"
    (
        until sleep "${GATYGO_DNS_RETRY:-60}"; gatygo_dns_unless_running; do :; done
        rmdir "$GATYGO_RUN/dns-retry"
        gatygo_log info "the router's own DNS settings: nothing is left to put back"
        [ "$GATYGO_ON_CRASH" != direct ] || [ ! -s "$GATYGO_RUN/crash.env" ] || sed -i "s/^DIRECT=.*/DIRECT='1'/" "$GATYGO_RUN/crash.env"
    ) 9>&- 1000>&- </dev/null >/dev/null 2>&1 &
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
