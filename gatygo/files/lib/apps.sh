#!/bin/sh
# The devices allowed for the gatygo app: a program chosen in the app goes around the VPN, the rest
# of the device does not. The app marks the packets of those programs (DSCP $GATYGO_APP_DSCP);
# firewall.sh lets marked packets of an allowed device leave before tproxy, as a device going
# direct as a whole (devices.sh), and clears the mark before the WAN. The devices live in a config
# of their own, /etc/config/gatygo_apps (named sections `device`): the page's form never saves
# over them, Forget leaves them (they are not the provider's), and a gatygo without them (rolled
# back by an upgrade from the page) neither reads nor rewrites them. A section holds the device's
# key as sha256 (option key), the name and platform the app gave, its MAC (option mac) or, when that
# MAC stands for several devices (a repeater), its IPv4 address (option ip), and the programs it
# sends direct (option apps, a JSON array). Requires config.sh.

. "${GATYGO_LIB:-/usr/lib/gatygo}/devices.sh"

# _gatygo_apps_ids — the names of the device sections, in the order of the file
_gatygo_apps_ids() {
    uci -q show gatygo_apps 2>/dev/null | sed -n 's/^gatygo_apps\.\([^.=]*\)=device$/\1/p'
}

# gatygo_apps_direct — print `mac <mac>` or `ip <address>` for each valid device section (by its
# address when it has one), in the order of the file. A section without a key, with a MAC or an
# address that is not one, or naming a device listed before is skipped, with a warning in the log.
gatygo_apps_direct() {
    _gatygo_seen=' '
    for _gatygo_id in $(_gatygo_apps_ids); do
        _gatygo_mac=$(uci -q get "gatygo_apps.$_gatygo_id.mac" 2>/dev/null)
        _gatygo_ip=$(uci -q get "gatygo_apps.$_gatygo_id.ip" 2>/dev/null)
        _gatygo_why='' _gatygo_k=mac _gatygo_v=''
        if [ -z "$(uci -q get "gatygo_apps.$_gatygo_id.key" 2>/dev/null)" ]; then _gatygo_why='no key'
        elif [ -n "$_gatygo_ip" ]; then
            _gatygo_k=ip
            _gatygo_v=$(gatygo_device_ip_norm "$_gatygo_ip") || _gatygo_why='not the IPv4 address of one device'
        else _gatygo_v=$(gatygo_device_mac_norm "$_gatygo_mac") || _gatygo_why='not a MAC address'
        fi
        if [ -z "$_gatygo_why" ]; then
            case $_gatygo_seen in *" $_gatygo_v "*) _gatygo_why='listed twice' ;; esac
        fi
        if [ -n "$_gatygo_why" ]; then
            gatygo_log warn "app device '$_gatygo_id' skipped: $_gatygo_why"
            continue
        fi
        _gatygo_seen="$_gatygo_seen$_gatygo_v "
        printf '%s %s\n' "$_gatygo_k" "$_gatygo_v"
    done
}
