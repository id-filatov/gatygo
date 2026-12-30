#!/bin/sh
# Load /etc/config/gatygo into GATYGO_* variables and define the paths every module uses.
# GATYGO_SYSROOT prefixes system files (tests point it at a fake root).

. "${GATYGO_LIB:-/usr/lib/gatygo}/common.sh"

GATYGO_STATE=${GATYGO_STATE:-/etc/gatygo}
GATYGO_RUN=${GATYGO_RUN:-/var/run/gatygo}
# geo files for a subscription that names geo rules but gives none (geo.sh): Loyalsoldier's, as in
# Happ's default profile; kept in RAM (GATYGO_GEO_TMP), the flash only links to them
GATYGO_GEO_DEFAULT_BASE=${GATYGO_GEO_DEFAULT_BASE:-https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download}
GATYGO_GEO_TMP=${GATYGO_GEO_TMP:-$GATYGO_RUN/geo}
# where the other authors of geo files the user can choose publish them (geo.sh)
GATYGO_GITHUB=${GATYGO_GITHUB:-https://github.com}
GATYGO_ASSETS=${GATYGO_ASSETS:-/usr/share/xray}
# the xray core gatygo downloads for itself (core.sh); GATYGO_XRAY is what everything runs
GATYGO_CORE_DIR=${GATYGO_CORE_DIR:-/usr/lib/gatygo/core}
GATYGO_XRAY=${GATYGO_XRAY:-$GATYGO_CORE_DIR/xray}
GATYGO_SYSROOT=${GATYGO_SYSROOT:-}
# the local network: always direct, never through xray (firewall.sh's set reserved4; the IPv6
# block leaves GATYGO_LOCAL6 alone); an address rule inside it does nothing, and its status says so
# (addr.sh)
GATYGO_RESERVED4="0.0.0.0/8 10.0.0.0/8 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4"
GATYGO_LOCAL6="fe80::/10 fc00::/7"
# the mark the gatygo app puts on the packets of the programs it sends around the VPN (DSCP 5:
# precedence 0, the usual Wi-Fi queue); apps.sh tells the app, firewall.sh lets them through
GATYGO_APP_DSCP=${GATYGO_APP_DSCP:-5}

# gatygo_cfg KEY DEFAULT — option gatygo.main.KEY, or DEFAULT when unset or empty
gatygo_cfg() {
    _gatygo_v=$(uci -q get "gatygo.main.$1" 2>/dev/null)
    printf '%s\n' "${_gatygo_v:-$2}"
}

# gatygo_cfg_count KEY DEFAULT — option gatygo.main.KEY when it is a whole number above zero,
# DEFAULT otherwise (the value goes into the nft ruleset as it is)
gatygo_cfg_count() {
    _gatygo_v=$(gatygo_cfg "$1" "$2")
    case $_gatygo_v in 0* | *[!0-9]*) _gatygo_v=$2 ;; esac
    printf '%s\n' "$_gatygo_v"
}

# _gatygo_env_get FILE VAR — value of VAR from a *.env file we wrote ourselves (one
# VAR='value' line per variable, quoted by gatygo_shquote). Parsed with sed: no eval, no sourcing.
_gatygo_env_get() {
    sed -n "s/^$2='\(.*\)'\$/\1/p" "$1" 2>/dev/null | head -n 1 | sed "s/'\\\\''/'/g"
}

# gatygo_result_file — the outcome of the last update (gatygo_result)
gatygo_result_file() {
    if [ -f "$GATYGO_RUN/last-update.env" ]; then echo "$GATYGO_RUN/last-update.env"; else echo "$GATYGO_STATE/last-update.env"; fi
}

# gatygo_sub_refused — exit 0 while the provider refuses to give servers (lib/update.sh): refused.json has
# the code, the rows it sent and `first` (nothing was set up before), and goes before a config.
# $GATYGO_RUN/refused: the VPN would be on, and the init script treats the home network as on_crash says
# (what is in there); it stays until xray is started, the update that brings servers looks at it.
gatygo_sub_refused() { [ -f "$GATYGO_STATE/refused.json" ]; }

# gatygo_os_version — DISTRIB_RELEASE of the running OpenWrt (x-ver-os header)
gatygo_os_version() {
    sed -n "s/^DISTRIB_RELEASE='\(.*\)'/\1/p" "$GATYGO_SYSROOT/etc/openwrt_release" 2>/dev/null
}

# gatygo_device_model — board name (x-device-model header)
gatygo_device_model() {
    cat "$GATYGO_SYSROOT/tmp/sysinfo/board_name" 2>/dev/null || echo unknown
}

gatygo_load_config() {
    GATYGO_VERSION=$(cat "${GATYGO_LIB:-/usr/lib/gatygo}/version" 2>/dev/null || echo dev)
    # autostart: whether a boot (or a package just installed) starts the VPN (the init script), nothing else
    GATYGO_ENABLED=$(gatygo_cfg enabled 0)
    GATYGO_SUB_URL=$(gatygo_cfg sub_url "")
    GATYGO_HWID=$(gatygo_cfg hwid "")
    GATYGO_SEND_HWID=$(gatygo_cfg send_hwid 1)
    GATYGO_PROFILE=$(gatygo_cfg profile "")
    GATYGO_UPDATE_INTERVAL=$(gatygo_cfg update_interval "")
    GATYGO_TPROXY_PORT=$(gatygo_cfg tproxy_port 12345)
    GATYGO_DNS_PORT=$(gatygo_cfg dns_port 5353)
    GATYGO_CHECK_PORT=$(gatygo_cfg check_port 10808)
    GATYGO_MARK=$(gatygo_cfg mark 0xff)
    GATYGO_MARK_DEC=$((GATYGO_MARK))
    GATYGO_IPV6_BLOCK=$(gatygo_cfg ipv6_block 1)
    GATYGO_LAN_IFACES=$(gatygo_cfg lan_ifaces "")
    [ -n "$GATYGO_LAN_IFACES" ] || GATYGO_LAN_IFACES=$(uci -q get network.lan.device 2>/dev/null)
    [ -n "$GATYGO_LAN_IFACES" ] || GATYGO_LAN_IFACES=br-lan
    GATYGO_DIRECT_DNS=$(gatygo_cfg direct_dns "")
    GATYGO_LOGLEVEL=$(gatygo_cfg loglevel warning)
    # xray quit by itself: block = the home network stays closed, direct = it goes back to the regular internet
    [ "$(gatygo_cfg on_crash direct)" = direct ] && GATYGO_ON_CRASH=direct || GATYGO_ON_CRASH=block
    # connections xray takes at a time, per device and in all (firewall.sh): xray needs 50-70 KB of
    # memory for each, and running out of it kills xray for the whole home
    GATYGO_CONN_PER_DEVICE=$(gatygo_cfg_count conn_per_device 600)
    GATYGO_CONN_TOTAL=$(gatygo_cfg_count conn_total 1000)
    export GATYGO_VERSION GATYGO_ENABLED GATYGO_SUB_URL GATYGO_HWID GATYGO_SEND_HWID GATYGO_PROFILE \
        GATYGO_UPDATE_INTERVAL GATYGO_TPROXY_PORT GATYGO_DNS_PORT GATYGO_CHECK_PORT GATYGO_MARK GATYGO_MARK_DEC \
        GATYGO_IPV6_BLOCK GATYGO_LAN_IFACES GATYGO_DIRECT_DNS GATYGO_LOGLEVEL GATYGO_ON_CRASH \
        GATYGO_CONN_PER_DEVICE GATYGO_CONN_TOTAL \
        GATYGO_STATE GATYGO_RUN GATYGO_ASSETS GATYGO_SYSROOT GATYGO_CORE_DIR GATYGO_XRAY \
        GATYGO_GEO_DEFAULT_BASE GATYGO_GEO_TMP GATYGO_GITHUB
}
