#!/bin/sh
# The devices of the home network that go direct, around the VPN, as if gatygo were not there:
# `config device` sections of /etc/config/gatygo, a MAC (option mac) or the IPv4 address of one
# device (option ip), and the name the page saw it by (option name, shown only). firewall.sh keeps
# their traffic away from tproxy and their DNS away from xray. A gatygo without them (rolled back
# by an upgrade from the page) neither reads nor rewrites these sections.
# The page checks what it saves; this checks again: the file can be edited by hand, and one bad
# section must not cost the home its ruleset. Requires config.sh.

. "${GATYGO_LIB:-/usr/lib/gatygo}/addr.sh"

# gatygo_device_mac_norm MAC — print MAC as stored: six pairs of lowercase hex digits joined by
# ':'. Typed with ':' or '-' (not both), in any case. A multicast or all-zero MAC is no device's:
# exit 1, nothing printed.
gatygo_device_mac_norm() {
    case $1 in *:*-* | *-*:*) return 1 ;; esac
    _gatygo_m=$(printf '%s' "$1" | tr 'ABCDEF-' 'abcdef:')
    case $_gatygo_m in
        [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
        *) return 1 ;;
    esac
    case $_gatygo_m in ?[13579bdf]:* | 00:00:00:00:00:00) return 1 ;; esac
    printf '%s\n' "$_gatygo_m"
}

# gatygo_device_ip_norm IP — print IP in its canonical form (addr.sh) when it is the IPv4 address
# of one device: no subnet (a /32 is one address), not in 0.0.0.0/8, 127.0.0.0/8 or 224.0.0.0/3
# (multicast and the reserved block above it); exit 1 otherwise, nothing printed
gatygo_device_ip_norm() {
    _gatygo_a=$(gatygo_addr_norm "$1") || return 1
    case $_gatygo_a in */* | *:* | 0.* | 127.*) return 1 ;; esac
    [ "${_gatygo_a%%.*}" -lt 224 ] || return 1
    printf '%s\n' "$_gatygo_a"
}

# gatygo_devices_direct — print `mac <mac>` or `ip <address>` for each valid device section, in the
# order of the settings. A section with neither, with both, with a MAC or an address that is not
# one, or naming a device listed before is skipped, with a warning in the log.
gatygo_devices_direct() {
    _gatygo_seen=' ' _gatygo_n=0 _gatygo_i=0
    while uci -q get "gatygo.@device[$_gatygo_n]" >/dev/null 2>&1; do _gatygo_n=$((_gatygo_n + 1)); done
    while [ "$_gatygo_i" -lt "$_gatygo_n" ]; do
        _gatygo_mac=$(uci -q get "gatygo.@device[$_gatygo_i].mac" 2>/dev/null)
        _gatygo_ip=$(uci -q get "gatygo.@device[$_gatygo_i].ip" 2>/dev/null)
        _gatygo_i=$((_gatygo_i + 1))
        _gatygo_why='' _gatygo_k=mac _gatygo_raw=$_gatygo_mac _gatygo_v=''
        if [ -n "$_gatygo_mac" ] && [ -n "$_gatygo_ip" ]; then _gatygo_why='a device is a MAC or an address, not both'
        elif [ -n "$_gatygo_mac" ]; then _gatygo_v=$(gatygo_device_mac_norm "$_gatygo_mac") || _gatygo_why='not a MAC address'
        elif [ -n "$_gatygo_ip" ]; then
            _gatygo_k=ip _gatygo_raw=$_gatygo_ip
            _gatygo_v=$(gatygo_device_ip_norm "$_gatygo_ip") || _gatygo_why='not the IPv4 address of one device'
        else _gatygo_why='neither a MAC nor an address'
        fi
        if [ -z "$_gatygo_why" ]; then
            case $_gatygo_seen in *" $_gatygo_v "*) _gatygo_why='listed twice' ;; esac
        fi
        if [ -n "$_gatygo_why" ]; then
            gatygo_log warn "device '$_gatygo_raw' skipped: $_gatygo_why"
            continue
        fi
        _gatygo_seen="$_gatygo_seen$_gatygo_v "
        printf '%s %s\n' "$_gatygo_k" "$_gatygo_v"
    done
}
