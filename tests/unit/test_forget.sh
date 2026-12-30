#!/bin/sh
# gatygo forget: the subscription and everything it brought go (the link, the chosen country, the
# files); the user's own settings, rules and devices, the xray core and the device ID stay.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
CLI=/src/gatygo/files/gatygo
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" GATYGO_ASSETS="$tmp/assets" GATYGO_CORE_DIR="$tmp/core" \
       GATYGO_INIT=/src/tests/stubs/gatygo-init GATYGO_INIT_LOG="$tmp/init.log"
HWID=0123456789abcdef0123456789abcdef

# what a connected router holds
_populate() {
    rm -rf "$GATYGO_STATE" "$GATYGO_RUN" "$GATYGO_ASSETS"
    mkdir -p "$GATYGO_STATE" "$GATYGO_RUN/ping.lock" "$GATYGO_ASSETS" "$GATYGO_CORE_DIR"
    for f in subscription.json xray.json headers.env last-update.env profile geo-urls.env geo-source.env check.secret dnsmasq.backup; do
        echo x > "$GATYGO_STATE/$f"
    done
    for f in check.json ping.json crash.env crash.log swap-result stopped refused boot-update-done; do echo x > "$GATYGO_RUN/$f"; done
    echo '{"code":"device_limit","rows":[]}' > "$GATYGO_STATE/refused.json"
    for f in geosite.dat geoip.dat other.dat; do echo x > "$GATYGO_ASSETS/$f"; done
    echo x > "$GATYGO_CORE_DIR/xray"
    : > "$UCI_STUB_FILE"
    uci set gatygo.main=gatygo
    uci set gatygo.main.enabled=1
    uci set gatygo.main.sub_url=https://panel.example.com/sub/SECRETTOKEN
    uci set gatygo.main.user_agent=custom/1.0
    uci set gatygo.main.profile="📍 Bravo"
    uci set gatygo.main.tproxy_port=23456
    uci set gatygo.main.hwid=$HWID
    uci set gatygo.main.ipv6_block=0
    uci set gatygo.main.on_crash=direct
    uci set gatygo.main.update_interval=off
    uci set gatygo.main.direct_dns=192.0.2.53
    uci set gatygo.main.conn_per_device=300
    uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=rare.example'; uci set 'gatygo.@rule[0].to=direct'
    uci set 'gatygo.@rule[1]=rule'; uci set 'gatygo.@rule[1].domain=example.org'; uci set 'gatygo.@rule[1].to=proxy'
    uci set 'gatygo.@rule[2]=rule'; uci set 'gatygo.@rule[2].ip=203.0.113.0/24'; uci set 'gatygo.@rule[2].to=direct'
    uci set 'gatygo.@block[0]=block'; uci set 'gatygo.@block[0].domain=other.example'
    uci set 'gatygo.@device[0]=device'; uci set 'gatygo.@device[0].mac=3c:22:fb:90:11:ae'
    uci set gatygo_apps.cfg0a1b2c=device; uci set gatygo_apps.cfg0a1b2c.name=Box
    : > "$GATYGO_INIT_LOG"; : > "$SYSLOG_STUB_FILE"
}
# --- a connected router
_populate
assert_exit 0 "forget succeeds" sh "$CLI" forget
assert_eq "stop" "$(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "the service is stopped (dnsmasq, firewall, cron put back); the boot link stays, as after an install"
assert_eq "" "$(ls -A "$GATYGO_STATE")" "nothing of the subscription left in the state dir"
assert_exit 0 "the state dir itself stays (sysupgrade keep list)" test -d "$GATYGO_STATE"
assert_eq "stopped" "$(ls -A "$GATYGO_RUN")" "the run dir is empty, the update lock released too; the VPN stays marked as stopped: a link saved later does not start it"
assert_eq "other.dat" "$(ls "$GATYGO_ASSETS")" "gatygo's geo files go, anything else stays"
assert_exit 0 "the xray core stays" test -s "$GATYGO_CORE_DIR/xray"
assert_exit 1 "the link goes" uci -q get gatygo.main.sub_url
assert_exit 1 "the chosen country goes" uci -q get gatygo.main.profile
assert_eq "0" "$(uci get gatygo.main.enabled)" "autostart is off, as after an install"
assert_eq "$HWID 23456 0 direct off 192.0.2.53 300" \
    "$(for o in hwid tproxy_port ipv6_block on_crash update_interval direct_dns conn_per_device; do uci get gatygo.main.$o; done | tr '\n' ' ' | sed 's/ $//')" \
    "the user's own settings and the device ID stay"
assert_eq "3" "$(uci show gatygo.@rule | grep -c '=rule$')" "the user's rules stay: they are not the provider's"
assert_eq "other.example" "$(uci get 'gatygo.@block[0].domain')" "block rules stay"
assert_eq "3c:22:fb:90:11:ae" "$(uci get 'gatygo.@device[0].mac')" "the devices going direct stay"
assert_eq "Box" "$(uci get gatygo_apps.cfg0a1b2c.name)" "the devices allowed for the app stay"
assert_eq "1" "$(grep -c '\[info\] subscription removed$' "$SYSLOG_STUB_FILE")" "one log line says so"
assert_exit 1 "the link never reaches the log" grep -q SECRETTOKEN "$SYSLOG_STUB_FILE"

# --- an upgrade is running: nothing is touched (it rebuilds the config with the settings it finds)
_populate
mkdir -p "$GATYGO_RUN/upgrade.lock"; sleep 30 & _upg=$!; echo "$_upg" > "$GATYGO_RUN/upgrade.lock/pid"
assert_exit 2 "forget during an upgrade: busy" sh "$CLI" forget
assert_eq "x" "$(cat "$GATYGO_STATE/subscription.json")" "the subscription stays"
assert_eq "https://panel.example.com/sub/SECRETTOKEN" "$(uci -q get gatygo.main.sub_url)" "the link stays"
kill "$_upg"; wait "$_upg" 2>/dev/null; rm -rf "$GATYGO_RUN/upgrade.lock"

# --- an upgrade's progress and lock stay (here a lock its killed executor left): the page shows
# how the upgrade ended
_populate
mkdir -p "$GATYGO_RUN/upgrade.lock"; echo 999999 > "$GATYGO_RUN/upgrade.lock/pid"
echo '{"state":"failed"}' > "$GATYGO_RUN/upgrade.json"
assert_exit 0 "forget with an upgrade's files in the run dir" sh "$CLI" forget
assert_eq "stopped upgrade.json upgrade.lock" "$(ls "$GATYGO_RUN" | tr '\n' ' ' | sed 's/ $//')" "the upgrade's lock and progress stay"

# --- an update is running: nothing is touched
_populate
mkdir -p "$GATYGO_RUN/update.lock"; sleep 30 & _upd=$!; echo "$_upd" > "$GATYGO_RUN/update.lock/pid"
assert_exit 2 "busy while an update runs" sh "$CLI" forget
assert_eq "an update is running; try again when it finishes" "$(sh "$CLI" forget 2>&1 >/dev/null)" "busy says why"
assert_eq "" "$(cat "$GATYGO_INIT_LOG")" "the service is left alone"
assert_exit 0 "the subscription stays" test -s "$GATYGO_STATE/subscription.json"
assert_eq "https://panel.example.com/sub/SECRETTOKEN" "$(uci get gatygo.main.sub_url)" "and the settings too"
assert_eq "$_upd" "$(cat "$GATYGO_RUN/update.lock/pid")" "the update keeps its lock"
kill "$_upd" 2>/dev/null; wait "$_upd" 2>/dev/null

# --- /tmp is full to the last byte: no lock, nothing is touched, and it is not told as busy
_populate; full_tmp "$tmp/full"; rm -rf "$GATYGO_RUN/update.lock"
assert_eq "the router ran out of memory (is /tmp full?) 5" "$(_m=$(PATH="$tmp/full:$PATH" sh "$CLI" forget 2>&1 >/dev/null); echo "$_m $?")" "a full /tmp: says so"
assert_eq " x" "$(cat "$GATYGO_INIT_LOG") $(cat "$GATYGO_STATE/subscription.json")" "the service and the subscription are left alone"
assert_exit 1 "no lock stays" test -e "$GATYGO_RUN/update.lock"

# --- geo files gatygo did not download (no record of their source) are not its to delete
_populate; rm -f "$GATYGO_STATE/geo-source.env"
sh "$CLI" forget 2>/dev/null
assert_eq "geoip.dat geosite.dat other.dat" "$(ls "$GATYGO_ASSETS" | tr '\n' ' ' | sed 's/ $//')" "geo files of unknown origin stay"

# --- the default geo files: in RAM, the flash only links to them; the links and the files go
_populate
mkdir -p "$GATYGO_RUN/geo"
for f in geosite.dat geoip.dat; do
    rm -f "$GATYGO_ASSETS/$f"; echo x > "$GATYGO_RUN/geo/$f"; ln -s "$GATYGO_RUN/geo/$f" "$GATYGO_ASSETS/$f"
done
printf "GATYGO_GEOSITE_URL='https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat'\nGATYGO_GEOIP_URL='https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat'\n" > "$GATYGO_STATE/geo-source.env"
assert_exit 0 "forget with the default geo files" sh "$CLI" forget
assert_eq "other.dat" "$(ls "$GATYGO_ASSETS")" "the links on the flash go"
assert_exit 1 "the files in RAM go" test -e "$GATYGO_RUN/geo"

# --- the user's own routing: the choice stays, the author's files go, from the flash too
_populate; rm -f "$GATYGO_ASSETS/geoip.dat"
printf "GATYGO_GEOSITE_URL='https://example.com/geosite.dat'\nGATYGO_GEOIP_URL=''\nGATYGO_GEO_AUTHOR='allow-domains'\n" > "$GATYGO_STATE/geo-source.env"
uci set gatygo.routing=routing; uci set gatygo.routing.source=allow-domains; uci add_list gatygo.routing.proxy=geosite:russia-inside
assert_exit 0 "forget with the files of an author" sh "$CLI" forget
assert_eq "other.dat" "$(ls "$GATYGO_ASSETS")" "the author's files go"
assert_eq "allow-domains geosite:russia-inside" "$(uci get gatygo.routing.source) $(uci get gatygo.routing.proxy)" "the choice stays"
uci delete gatygo.routing
# allow-domains has no geoip.dat: the one there is not gatygo's
_populate
printf "GATYGO_GEOSITE_URL='https://example.com/geosite.dat'\nGATYGO_GEOIP_URL=''\nGATYGO_GEO_AUTHOR='allow-domains'\n" > "$GATYGO_STATE/geo-source.env"
: > "$GATYGO_ASSETS/geoip.dat.new"; echo x > "$GATYGO_ASSETS/geosite.dat.new"
assert_exit 0 "forget with a geoip.dat from elsewhere" sh "$CLI" forget
assert_eq "geoip.dat other.dat" "$(ls "$GATYGO_ASSETS" | tr '\n' ' ' | sed 's/ $//')" "it stays; what an interrupted change of the files left goes"

# --- the router's DNS is back, but the flash was too full to keep it: what is left to do is not forgotten
_populate; GATYGO_INIT_DNS_LEFT=1 sh "$CLI" forget 2>/dev/null
assert_eq "dnsmasq.backup" "$(ls -A "$GATYGO_STATE")" "the backup of the DNS settings stays, alone"

# --- the VPN could not be stopped: nothing is erased under a running xray
_populate
assert_exit 1 "a failed stop fails" env UBUS_STUB_RUNNING=1 GATYGO_INIT_STOP_RC=1 sh "$CLI" forget
assert_eq "the VPN could not be stopped" "$(UBUS_STUB_RUNNING=1 GATYGO_INIT_STOP_RC=1 sh "$CLI" forget 2>&1 >/dev/null)" "and says so"
assert_eq "5 the router ran out of memory (is /tmp full?)" "$(GATYGO_INIT_STOP_RC=1 sh "$CLI" forget >/dev/null 2>&1; echo $?) $(GATYGO_INIT_STOP_RC=1 sh "$CLI" forget 2>&1 >/dev/null)" "the VPN is off, its DNS could not be put back: that is not what is said"
assert_exit 0 "the subscription stays" test -s "$GATYGO_STATE/subscription.json"
assert_exit 1 "the lock is released" test -d "$GATYGO_RUN/update.lock"

# --- the settings could not be written (a full overlay): the link may still be in the config,
# so no claim that the subscription is gone
_populate
assert_exit 1 "a failed commit fails" env UCI_STUB_COMMIT_RC=1 sh "$CLI" forget
assert_eq "the settings could not be written" "$(UCI_STUB_COMMIT_RC=1 sh "$CLI" forget 2>&1 >/dev/null)" "and says so"
_populate; full_flash "$tmp/ff"; _was=$(cat "$UCI_STUB_FILE")
PATH="$tmp/ff:$PATH" sh "$CLI" forget 2>/dev/null; assert_eq "6 $_was" "$? $(cat "$UCI_STUB_FILE")" "no room even after the files are gone: the settings are whole"
_populate; GATYGO_STATE=$GATYGO_RUN full_flash "$tmp/ff"
PATH="$tmp/ff:$PATH" sh "$CLI" forget 2>/dev/null; assert_eq "5 $_was" "$? $(cat "$UCI_STUB_FILE")" "nor half of them, when /tmp fills up"
# a full /tmp: uci loses the changes, and its commit succeeds
_populate; echo all > "$UCI_STUB_FILE.lost"
assert_eq "the settings could not be written 1" "$(sh "$CLI" forget 2>&1 >/dev/null) $(sh "$CLI" forget >/dev/null 2>&1; echo $?)" "changes that did not last are not taken for written"
_populate; echo tmp > "$UCI_STUB_FILE.lost"
assert_eq "0 " "$(sh "$CLI" forget >/dev/null 2>&1; echo $?) $(uci -q get gatygo.main.sub_url)" "they are prepared on the flash, where a full /tmp does not matter"
rm -f "$UCI_STUB_FILE.lost"; : > "$SYSLOG_STUB_FILE"; _populate; UCI_STUB_COMMIT_RC=1 sh "$CLI" forget 2>/dev/null
assert_exit 1 "no log line claims it was removed" grep -q 'subscription removed' "$SYSLOG_STUB_FILE"
assert_exit 1 "the lock is released" test -d "$GATYGO_RUN/update.lock"

# --- a relative state path (config.sh never gives one): refused before anything is stopped or erased
_populate
assert_exit 1 "a relative state path is refused" env GATYGO_STATE=state sh "$CLI" forget
assert_eq "refusing to erase: the state paths are not absolute" "$(GATYGO_STATE=state sh "$CLI" forget 2>&1 >/dev/null)" "and says why"
assert_eq "" "$(cat "$GATYGO_INIT_LOG")" "the service is left alone"

# --- nothing to delete (never connected, or deleted already, e.g. from a second tab): exit 0
rm -rf "$GATYGO_STATE" "$GATYGO_RUN"; : > "$UCI_STUB_FILE"; : > "$SYSLOG_STUB_FILE"
assert_exit 0 "forget on a clean router" sh "$CLI" forget
assert_eq "0" "$(uci get gatygo.main.enabled)" "the defaults are written"
assert_exit 0 "and again" sh "$CLI" forget
assert_eq "0" "$(grep -c 'subscription removed' "$SYSLOG_STUB_FILE")" "nothing was there: no line claims a removal"

rm -rf "$tmp"
report
