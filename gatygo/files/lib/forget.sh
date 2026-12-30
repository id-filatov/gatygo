#!/bin/sh
# gatygo forget: drop the subscription and everything it brought: the link, the chosen country,
# the files downloaded from the provider. The VPN is stopped first. What is the user's own stays,
# as it is not the provider's and a new link may follow: the settings, my rules, the choice of
# routing (its geo files go), the devices going direct and the ones allowed for the gatygo app
# (their own config), the xray core (not tied to a subscription) and the device ID (derived from the hardware: a new one would come out the same).
# Requires config.sh and service.sh (the update lock).

. "${GATYGO_LIB:-/usr/lib/gatygo}/routing.sh"

GATYGO_INIT=${GATYGO_INIT:-/etc/init.d/gatygo}

# gatygo_forget — exit 0 done, 2 an update is running (nothing touched), 1 the VPN could not be
# stopped (nothing erased), 3 the settings could not be written (6: the flash is full; the link is
# still in the config), 4 a state path is not absolute, 5 /tmp is full
_gatygo_forget_set() {
    uci -q set gatygo.main=gatygo; uci -q delete gatygo.main.sub_url; uci -q delete gatygo.main.profile; uci -q set gatygo.main.enabled=0
}
gatygo_forget() {
    # the one guard between an empty or relative path and `rm -rf /*`; config.sh never gives one
    case $GATYGO_STATE:$GATYGO_RUN in /?*:/?*) ;; *) return 4 ;; esac
    # an upgrade of gatygo rebuilds the config with the settings it finds: not under its feet
    gatygo_locked upgrade && return 2
    # an update is never cut off halfway through writing its files
    gatygo_update_lock || { [ $? = 2 ] && return 5; return 2; }
    # a link or anything in the state dir: there is a subscription to remove (and to log)
    _gatygo_had=0
    [ -n "$GATYGO_SUB_URL" ] || [ -n "$(ls -A "$GATYGO_STATE" 2>/dev/null)" ] && _gatygo_had=1
    # the geo files are gatygo's when it recorded where it downloaded them from: read before the wipe
    _gatygo_geo=''
    for _gatygo_f in geosite.dat geoip.dat; do ! gatygo_geo_ours "$_gatygo_f" || _gatygo_geo="$_gatygo_geo $_gatygo_f"; done
    # the usual stop, running or not: dnsmasq gets its DNS back (from dnsmasq.backup, hence before
    # the wipe), the nft table goes (with an on_crash=block block), the cron line goes. The boot
    # link stays, as after an install.
    gatygo_update_to_init
    if ! "$GATYGO_INIT" stop >/dev/null 2>&1; then
        gatygo_update_unlock
        # (off, but its DNS could not be put back, lib/dns.sh)
        gatygo_xray_running || return 5
        return 1
    fi
    # everything the subscription brought; the directories stay (/etc/gatygo is in the keep list).
    # The state goes before the run dir: see gatygo_check_store.
    # The user's DNS settings stay while they are not on the flash (it was full, lib/dns.sh).
    for _gatygo_f in "$GATYGO_STATE"/* "$GATYGO_STATE"/.[!.]*; do
        [ "$_gatygo_f" = "$GATYGO_STATE/dnsmasq.backup" ] || rm -rf "$_gatygo_f"
    done
    for _gatygo_f in $_gatygo_geo; do rm -f "$GATYGO_ASSETS/$_gatygo_f"; done
    rm -f "$GATYGO_ASSETS/geosite.dat.new" "$GATYGO_ASSETS/geoip.dat.new"
    gatygo_routing_lists_drop
    for _gatygo_f in "$GATYGO_RUN"/* "$GATYGO_RUN"/.[!.]*; do
        [ -e "$_gatygo_f" ] || continue
        # the update lock is ours to release; an upgrade's lock and its outcome are the upgrade's; the
        # VPN stays stopped (the init script): a link saved in the settings later does not start it
        case $_gatygo_f in "$GATYGO_RUN"/stopped | "$GATYGO_RUN"/update.lock | "$GATYGO_RUN"/upgrade.lock | "$GATYGO_RUN"/upgrade.json) continue ;; esac
        rm -rf "$_gatygo_f"
    done
    # the provider's part of the settings: its link and the country chosen among its own; autostart
    # as after an install, `gatygo connect` turns it on
    gatygo_uci_own gatygo _gatygo_forget_set
    _gatygo_uc=$?
    if [ "$_gatygo_uc" != 0 ] || [ -n "$(uci -q get gatygo.main.sub_url)" ]; then
        gatygo_update_unlock
        case $_gatygo_uc in 5 | 6) return "$_gatygo_uc" ;; esac
        return 3
    fi
    [ "$_gatygo_had" = 1 ] && gatygo_log info "subscription removed"
    gatygo_update_unlock
    return 0
}
