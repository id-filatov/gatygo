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

# _gatygo_dns_now OPTION — server (a list, with spaces between) or noresolv of dnsmasq's settings
_gatygo_dns_now() { uci -q get "dhcp.@dnsmasq[0].$1" 2>/dev/null | tr -s ' '; }

# _gatygo_dnsmasq_reload — dnsmasq with the settings of now. Its init script writes the config it runs
# with to /tmp, an empty one when that is full, and then nobody has DNS: room is made for it (the
# reserve of gatygo_dns_apply, then the config it replaces; emptied, not removed: the running dnsmasq
# holds the file). Exit 1: there was no room all the same, and the config has not got the servers.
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
    _gatygo_ds=$(_gatygo_dns_now server)
    for _gatygo_s in $_gatygo_ds; do cat "$_gatygo_dc".* | grep -qxF "server=$_gatygo_s" || return 1; done
    [ -n "$_gatygo_ds$(_gatygo_dns_now noresolv)" ] || cat "$_gatygo_dc".* | grep -q '^resolv-file='
}

# gatygo_dns_apply keeps the user's settings in $GATYGO_STATE/dnsmasq.backup (SERVER, NORESOLV) with the
# address of xray it puts in their place (XRAY; after a change of the port the former one too: until the
# settings are written dnsmasq is still there); the file is there for as long as something is to be put
# back.

# _gatygo_dns_other PORT — a program other than xray answers at 127.0.0.1#PORT. On UDP only one that
# listens at this very address: mDNS has the port 5353 too
_gatygo_dns_other() { netstat -lntup 2>/dev/null | grep -e "^tcp.*:$1 " -e " 127\.0\.0\.1:$1 " | grep -qv /xray; }

# _gatygo_dns_user — the user's own settings, in _gatygo_srv and _gatygo_nr. Exit 0: they are the ones
# dnsmasq has now (never changed, put back already, or set by hand meanwhile). Exit 1: dnsmasq is at
# xray (or what is left of that: no server but for some domains, and none of the internet provider's),
# they are in the backup. Up to v20261226.1710 a Stop with a full /tmp left dnsmasq at xray without a
# backup, and the next start took xray's address for the user's: OpenWrt's default then, unless a
# resolver of the user's listens there. The backups of those versions have no XRAY: the port may have
# been changed since, so an address on the router first in the list is xray's, with the same exception.
_gatygo_dns_user() {
    _gatygo_bk=$GATYGO_STATE/dnsmasq.backup _gatygo_xo=$(_gatygo_env_get "$GATYGO_STATE/dnsmasq.backup" XRAY)
    _gatygo_xa=${_gatygo_xo:-127.0.0.1#$GATYGO_DNS_PORT}
    _gatygo_srv=$(_gatygo_dns_now server) _gatygo_nr=$(_gatygo_dns_now noresolv)
    case $_gatygo_xo:$_gatygo_nr:$_gatygo_srv in
        :1:127.0.0.1#*)
            _gatygo_s=${_gatygo_srv%% *}
            ! grep -q ^SERVER= "$_gatygo_bk" 2>/dev/null || _gatygo_dns_other "${_gatygo_s#*#}" || _gatygo_xa="$_gatygo_xa $_gatygo_s" ;;
    esac
    _gatygo_at=''
    for _gatygo_s in $_gatygo_xa; do case " $_gatygo_srv " in *" $_gatygo_s "*) _gatygo_at=1 ;; esac; done
    case "$_gatygo_at $_gatygo_srv " in
        1*)
            [ -f "$_gatygo_bk" ] || ! _gatygo_dns_other "$GATYGO_DNS_PORT" || return 0 ;;
        *' '[!/\ ]* | *' /#/'*) return 0 ;;
        *) [ -f "$_gatygo_bk" ] && [ "$_gatygo_nr" = 1 ] || return 0 ;;
    esac
    _gatygo_srv=$(_gatygo_env_get "$_gatygo_bk" SERVER | tr -s ' ')
    _gatygo_nr=$(_gatygo_env_get "$_gatygo_bk" NORESOLV)
    case $_gatygo_xo:" $_gatygo_srv " in :*" 127.0.0.1#$GATYGO_DNS_PORT "*) _gatygo_srv='' _gatygo_nr='' ;; esac
    return 1
}

# gatygo_dns_apply XRAY_JSON — point dnsmasq at xray and add direct entries for the relay names; again
# for new ones. Exit 1: the backup could not be written, dnsmasq is left as it is.
gatygo_dns_apply() {
    _gatygo_dns_user
    _gatygo_xa=127.0.0.1#$GATYGO_DNS_PORT
    case " $_gatygo_xo " in *" $_gatygo_xa "*) ;; *) _gatygo_xo="${_gatygo_xo:+$_gatygo_xo }$_gatygo_xa" ;; esac
    _gatygo_bkt="SERVER=$(gatygo_shquote "$_gatygo_srv")
NORESOLV=$(gatygo_shquote "$_gatygo_nr")
XRAY=$(gatygo_shquote "$_gatygo_xo")"
    if [ "$(cat "$_gatygo_bk" 2>/dev/null)" != "$_gatygo_bkt" ] && ! { printf '%s\n' "$_gatygo_bkt" > "$_gatygo_bk.tmp" \
        && chmod 600 "$_gatygo_bk.tmp" && mv "$_gatygo_bk.tmp" "$_gatygo_bk" && sync; }; then
        rm -f "$_gatygo_bk.tmp"
        gatygo_log error "the router's DNS settings could not be saved, they are left as they are: is the router's flash full?"
        return 1
    fi
    _gatygo_direct=$(gatygo_direct_dns)
    {
        echo 'delete dhcp.@dnsmasq[0].server'
        echo "add_list dhcp.@dnsmasq[0].server=127.0.0.1#$GATYGO_DNS_PORT"
        gatygo_relay_hosts "$1" | while read -r _gatygo_h; do echo "add_list dhcp.@dnsmasq[0].server=/$_gatygo_h/$_gatygo_direct"; done
        echo 'set dhcp.@dnsmasq[0].noresolv=1'
    } | gatygo_uci_write dhcp
    case $? in
        0) ;;
        2) gatygo_log error "dnsmasq's settings could not be written, they are left as they were: are /tmp (RAM) and the router's flash full?" ;;
        *) gatygo_log warn "dnsmasq's settings could not be written, they hold until a reboot: is the router's flash full?" ;;
    esac
    _gatygo_dnsmasq_reload
    # room for the way back
    mkdir -p "$GATYGO_RUN"
    dd if=/dev/zero of="$GATYGO_RUN/reserve" bs=4096 count=16 2>/dev/null
    return 0
}

# gatygo_dns_restore — undo gatygo_dns_apply; no-op without its backup, which goes once all is written.
# Until then it is tried again every minute, and by the next Stop or boot. Exit 1: dnsmasq has not got
# the user's DNS (a full /tmp); with a full flash it has, from RAM. What the user has set by hand stays.
gatygo_dns_restore() {
    [ -f "$GATYGO_STATE/dnsmasq.backup" ] || return 0
    _gatygo_rc=0
    if _gatygo_dns_user; then echo; else
        echo 'delete dhcp.@dnsmasq[0].server'
        for _gatygo_s in $_gatygo_srv; do echo "add_list dhcp.@dnsmasq[0].server=$_gatygo_s"; done
        if [ -n "$_gatygo_nr" ]; then echo "set dhcp.@dnsmasq[0].noresolv=$_gatygo_nr"; else echo 'delete dhcp.@dnsmasq[0].noresolv'; fi
    fi | gatygo_uci_write dhcp
    _gatygo_dw=$?
    _gatygo_dns_user || [ "$(_gatygo_dns_now server)|$(_gatygo_dns_now noresolv)" = "$_gatygo_srv|$_gatygo_nr" ] || _gatygo_rc=1
    _gatygo_dnsmasq_reload || _gatygo_rc=1
    if [ "$_gatygo_dw$_gatygo_rc" = 00 ]; then rm -f "$_gatygo_bk"; else _gatygo_dns_retry; fi
    return "$_gatygo_rc"
}

# _gatygo_dns_retry — the restore every minute in the background, away from the locks of the caller, until
# all is written or xray runs again; then the crash of xray that asked for it has let the home network
# out. One at a time: the lock goes with its process
_gatygo_dns_retry() {
    mkdir -p "$GATYGO_RUN"
    (
        flock -n 8 || exit 0
        gatygo_log error "the router's own DNS settings could not be written: is /tmp (RAM) or the flash full? Tried again every minute"
        while sleep "${GATYGO_DNS_RETRY:-60}" 8>&-; ! gatygo_xray_running; do
            gatygo_dns_unless_running
            [ -f "$GATYGO_STATE/dnsmasq.backup" ] || break
        done
        gatygo_log info "the router's own DNS settings: nothing is left to put back"
        [ "$GATYGO_ON_CRASH" != direct ] || [ ! -s "$GATYGO_RUN/crash.env" ] || sed -i "s/^DIRECT=.*/DIRECT='1'/" "$GATYGO_RUN/crash.env"
    ) 8>"$GATYGO_RUN/dns-retry" 9>&- 1000>&- </dev/null >/dev/null 2>&1 &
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
