#!/bin/sh
# The init script's own decisions (procd, the firewall and dnsmasq are stand-ins): after a reboot
# the default geo files come again in the background, and the VPN waits for them only when its
# config names geo data.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" GATYGO_ASSETS="$tmp/assets" GATYGO_CORE_DIR="$tmp/core" \
       GATYGO_XRAY="$tmp/core/xray" GATYGO_INIT=/src/tests/stubs/gatygo-init GATYGO_INIT_LOG="$tmp/init.log" \
       GATYGO_GEO_DEFAULT_BASE=http://127.0.0.1:8790/geo/default GATYGO_GEO_RETRY_DELAY=1 GATYGO_BIN="$tmp/cli" NSLOOKUP_STUB_FILE="$tmp/dns"
mkdir -p "$GATYGO_STATE" "$GATYGO_RUN" "$GATYGO_ASSETS" "$GATYGO_CORE_DIR" "$tmp/geo-src" "$tmp/geo-away"
printf '#!/bin/sh\n' > "$GATYGO_XRAY"; chmod +x "$GATYGO_XRAY"
cp "$FIXTURES/geo/"*.dat "$tmp/geo-away/"
echo "localhost 127.0.0.1" > "$tmp/dns"

python3 /src/tests/mock/sub_server.py 8790 "$FIXTURES/subscription.json" "$tmp/geo-src" http://127.0.0.1:8790 &
_mock=$!
for _ in $(seq 1 50); do curl -fs -o /dev/null http://127.0.0.1:8790/log && break; sleep 0.1; done

# the init script with this tree's libraries and a stand-in for the CLI; the real _gatygo_env,
# then stand-ins for what reaches the firewall, dnsmasq and cron
sed -e "s#^GATYGO_LIB=.*#GATYGO_LIB=$GATYGO_LIB#" -e "s#/usr/bin/gatygo#$tmp/cli#g" \
    -e 's/^_gatygo_env() {/_gatygo_env_real() {/' /src/gatygo/files/gatygo.init > "$tmp/init.sh"
# the CLI stand-in: an update takes a while, as a real one does
printf '#!/bin/sh\necho "$*" >> %s\n[ "$1" != update ] || sleep 3\n' "$tmp/cli.log" > "$tmp/cli"; chmod +x "$tmp/cli"
procd_open_instance() { echo "open $1" >> "$tmp/procd.log"; }
procd_set_param() { :; }
procd_close_instance() { :; }
procd_open_service() { echo "service $1" >> "$tmp/procd.log"; }
procd_close_service() { :; }
. "$tmp/init.sh"
# rc.common's own start and stop (reload_service and boot call them)
start() { echo start >> "$tmp/calls"; }
stop() { echo stop >> "$tmp/calls"; stop_service; service_stopped; }
_gatygo_env() {
    _gatygo_env_real
    gatygo_fw_apply() { echo "fw_apply${1:+ $1}" >> "$tmp/calls"; }
    gatygo_fw_remove() { echo fw_remove >> "$tmp/calls"; }
    gatygo_dns_restore() { echo dns_restore >> "$tmp/calls"; return "${DNS_RC:-0}"; }
    gatygo_dns_apply() { echo dns_apply >> "$tmp/calls"; }
    gatygo_cron_sync() { echo "cron $1" >> "$tmp/cron"; }
    gatygo_cron_remove() { echo "cron removed" >> "$tmp/cron"; }
    gatygo_relay_note() { [ -z "${RELAY_SLOW:-}" ] || { sleep 5; echo relay_note >> "$tmp/calls"; }; }
}
CLI=/src/gatygo/files/gatygo
_calls() { tr '\n' ' ' < "$tmp/calls" 2>/dev/null | sed 's/ $//'; }
_wait() { _gatygo_env_get "$GATYGO_RUN/geo-wait" "$1"; }
_worker() { cat "$GATYGO_RUN/geo-retry" 2>/dev/null; }
# _gone PID — wait (up to 30 s) until PID is gone; busybox `kill -0 ""` means the whole process group
_gone() { [ -n "$1" ] || return 0; _i=0; while kill -0 "$1" 2>/dev/null && [ "$_i" -lt 30 ]; do _i=$((_i + 1)); sleep 1; done; }
_reset() { : > "$tmp/calls"; : > "$tmp/procd.log"; : > "$GATYGO_INIT_LOG"; : > "$tmp/cli.log"; : > "$tmp/cron"; rm -rf "$GATYGO_RUN/geo" "$GATYGO_RUN/stopped" "$GATYGO_RUN/refused"; }
# _holders — the processes but this one that hold procd's lock file open (rc.common: fd 1000)
_holders() { _n=0; for _f in /proc/[0-9]*/fd/1000; do [ "$(readlink "$_f" 2>/dev/null)" = "$tmp/procd.lock" ] && _n=$((_n + 1)); done; echo "$_n"; }

# a router that ran on the default geo files before the reboot: the config names geo data, the
# links on the flash lead into the empty RAM
: > "$UCI_STUB_FILE"; uci set gatygo.main=gatygo; uci set gatygo.main.enabled=1; uci set gatygo.main.on_crash=block
printf '{"routing":{"rules":[{"domain":["geosite:category-ru"],"outboundTag":"direct"}]}}' > "$tmp/geo.json"
printf '{"routing":{"rules":[{"domain":["domain:example.com"],"outboundTag":"direct"}]}}' > "$tmp/nogeo.json"
cp "$tmp/geo.json" "$GATYGO_STATE/xray.json"
printf "GATYGO_GEOSITE_URL='%s'\nGATYGO_GEOIP_URL='%s'\nGATYGO_GEO_DEFAULT='1'\n" \
    "$GATYGO_GEO_DEFAULT_BASE/geosite.dat" "$GATYGO_GEO_DEFAULT_BASE/geoip.dat" > "$GATYGO_STATE/geo-source.env"
for n in geosite.dat geoip.dat; do ln -s "$GATYGO_RUN/geo/$n" "$GATYGO_ASSETS/$n"; done

# --- the VPN waits for them; on_crash=block keeps the home network closed meanwhile
_reset
start_service; assert_eq "1" "$?" "the config names geo data, the files are not there: no start yet"
assert_eq "" "$(cat "$tmp/procd.log")" "no xray instance while the files are missing"
assert_eq "dns_restore fw_apply closed" "$(_calls)" "the router's DNS for the download, the home network closed, its DNS too"
# the download in the background may have failed already: the first state either way
case $(_wait GATYGO_GEO_WAIT) in downloading | failed) _t_ok ;; *) _t_bad "the page is told the VPN waits: $(_wait GATYGO_GEO_WAIT)" ;; esac
assert_eq "1" "$(_wait GATYGO_GEO_BLOCK)" "and that the home network is closed"
assert_eq "" "$(cat "$tmp/cli.log")" "the subscription is not downloaded"
assert_exit 0 "the download goes on in the background" test -n "$(_worker)" -a -d "/proc/$(_worker)"
_t0=$(date +%s); service_started; _t1=$(date +%s)
assert_exit 0 "service_started does not wait for an xray that is not coming" test $((_t1 - _t0)) -lt 3
assert_eq "dns_restore fw_apply closed" "$(_calls)" "and does nothing else"
sleep 2
assert_eq "failed true true" "$(sh "$CLI" status | jq -r '.geo.wait | "\(.state) \(.block) \(.next > 0)"')" "status: the VPN waits for the geo files, the home network closed, the next try"
# Start pressed meanwhile: the same wait, no second download
_p=$(_worker); start_service
assert_eq "$_p" "$(_worker)" "Start while it waits: no second download"
# GitHub answers: the files come, and the service is started
cp "$tmp/geo-away/"*.dat "$tmp/geo-src/"
_gone "$_p"
assert_eq "start" "$(cat "$GATYGO_INIT_LOG")" "the files are there: the service is started"
: > "$tmp/procd.log"
GATYGO_GEO_START=1 start_service; assert_eq "0" "$?" "the start after it"
assert_eq "apply" "$(cat "$tmp/cli.log")" "the config is built again with the settings of now (a Save & Apply meanwhile could not test it)"
assert_eq "open xray open watch" "$(tr '\n' ' ' < "$tmp/procd.log" | sed 's/ $//')" "runs xray"
assert_eq "null" "$(sh "$CLI" status | jq -c .geo.wait)" "status: nothing waits any more"

# --- on_crash=direct: the home network uses the regular internet meanwhile
_reset; rm -f "$tmp/geo-src/"*.dat; uci set gatygo.main.on_crash=direct
start_service
assert_eq "dns_restore fw_remove" "$(_calls)" "direct: the home network is not closed"
assert_eq "0" "$(_wait GATYGO_GEO_BLOCK)" "the page is told it is not closed"
# Stop meanwhile: the wait is over, the page is told at once
stop_service
assert_exit 1 "stop: the download no longer starts the service" test -e "$GATYGO_RUN/geo-start"
assert_exit 1 "stop: the page is not told the VPN waits any more" test -e "$GATYGO_RUN/geo-wait"
assert_exit 0 "stop: stopped by hand" test -e "$GATYGO_RUN/stopped"
_gone "$(_worker)"
assert_eq "" "$(cat "$GATYGO_INIT_LOG")" "stop: no start after it"
uci set gatygo.main.on_crash=block

# --- on_crash switched while the VPN waits (Save & Apply): the home network follows at once
_reset; rm -f "$tmp/geo-src/"*.dat
start_service
uci set gatygo.main.on_crash=direct; : > "$tmp/calls"
start_service
assert_eq "dns_restore fw_remove" "$(_calls)" "switched to direct while it waits: the rules go"
assert_eq "0" "$(_wait GATYGO_GEO_BLOCK)" "and the page is told at once"
uci set gatygo.main.on_crash=block; : > "$tmp/calls"
start_service
assert_eq "dns_restore fw_apply closed" "$(_calls)" "and back to block: closed again"
assert_eq "1" "$(_wait GATYGO_GEO_BLOCK)" "and the page is told at once"
# Save & Apply while it waits: the config cannot be tested without the files, the start they bring builds it
uci set gatygo.main.sub_url=http://127.0.0.1:8790/sub
assert_exit 0 "apply while the VPN waits for the geo files: nothing to do yet" sh "$CLI" apply
assert_eq "1" "$(grep -c '\[info\] apply: once the geo files are here$' "$SYSLOG_STUB_FILE")" "the log says so"
# an update (cron) meanwhile leaves the files to the download
assert_exit 0 "an update while the files are being downloaded: nothing to do yet" sh "$CLI" update
assert_eq "1" "$(grep -c '\[info\] update skipped: the geo files are being downloaded$' "$SYSLOG_STUB_FILE")" "the log says so"
uci delete gatygo.main.sub_url
# a config without geo data is started meanwhile (another tile): the wait is over, the firewall
# and the DNS go around xray
cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"; : > "$tmp/calls"; touch "$GATYGO_RUN/boot-update-done"
start_service; assert_eq "0" "$?" "a config without geo data starts while the files are missing"
assert_exit 1 "the page is not told the VPN waits any more" test -e "$GATYGO_RUN/geo-wait"
assert_exit 1 "the download no longer starts the service" test -e "$GATYGO_RUN/geo-start"
: > "$tmp/calls"; UBUS_STUB_RUNNING=1 service_started
assert_eq "fw_apply dns_apply" "$(_calls)" "xray runs: the firewall and the DNS around it"
stop_service; _gone "$(_worker)"; cp "$tmp/geo.json" "$GATYGO_STATE/xray.json"

# --- the start the download asks for, with a Stop that came just before it: the Stop wins
_reset; mkdir -p "$GATYGO_RUN/geo"; cp "$tmp/geo-away/"*.dat "$GATYGO_RUN/geo/"; touch "$GATYGO_RUN/stopped"
GATYGO_GEO_START=1 start_service; assert_eq "0" "$?" "stopped meanwhile: no start"
assert_eq "" "$(cat "$tmp/procd.log")" "no xray"
assert_exit 0 "still stopped by hand" test -e "$GATYGO_RUN/stopped"

# --- Save & Apply: the update after it lets go of procd's lock (a Stop would wait for it)
_reset; touch "$GATYGO_RUN/stopped"
exec 1000>"$tmp/procd.lock"; reload_service; exec 1000>&-
sleep 1
assert_exit 0 "stopped by hand: the update after Save & Apply runs" pgrep -f "$tmp/cli update settings"
assert_eq "0" "$(_holders)" "stopped by hand: it does not hold procd's lock"
rm -f "$GATYGO_RUN/stopped"; sleep 3
exec 1000>"$tmp/procd.lock"; UBUS_STUB_RUNNING=1 reload_service; exec 1000>&-
sleep 1
assert_exit 0 "running: the update after Save & Apply runs" pgrep -f "$tmp/cli update settings"
assert_eq "0" "$(_holders)" "running: it does not hold procd's lock"
sleep 3

# --- the selected profile names no geo data: the VPN starts at once, the files follow for the others
_reset; cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"; cp "$tmp/geo-away/"*.dat "$tmp/geo-src/"
start_service; assert_eq "0" "$?" "no geo data in the config: the start goes on"
assert_eq "open xray open watch" "$(tr '\n' ' ' < "$tmp/procd.log" | sed 's/ $//')" "xray runs at once"
assert_exit 1 "nothing waits: the page is not told" test -e "$GATYGO_RUN/geo-wait"
_gone "$(_worker)"
assert_exit 0 "the files follow in the background" test -s "$GATYGO_RUN/geo/geoip.dat"
assert_eq "" "$(cat "$GATYGO_INIT_LOG")" "and no start after them"

# --- the user's own routing, its files in RAM (lib/routing.sh): after a reboot they are waited for, too
_gone "$(_worker)"; rm -f "$tmp/geo-src/"*.dat
export GATYGO_GITHUB=http://127.0.0.1:8790/geo
printf '[{"remarks":"A","outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"192.0.2.7","port":443,"users":[{"id":"11111111-1111-1111-1111-111111111111","encryption":"none"}]}]},"streamSettings":{"security":"tls"}}]}]' > "$GATYGO_STATE/subscription.json"
uci set gatygo.main.sub_url=http://127.0.0.1:8790/sub
# _author — the state such a router comes back with: the record, the links into the empty RAM
_author() {
    _reset; cp "$tmp/geo.json" "$GATYGO_STATE/xray.json"; rm -f "$GATYGO_ASSETS"/*.dat
    uci set gatygo.routing=routing; uci set gatygo.routing.source=roscomvpn; uci set gatygo.routing.direct=geosite:category-ru
    . "$GATYGO_LIB/geo.sh"
    set -- $(gatygo_geo_author_urls roscomvpn); gatygo_geo_record "$1" "$2" roscomvpn
    for n in geosite.dat geoip.dat; do ln -s "$GATYGO_RUN/geo/$n" "$GATYGO_ASSETS/$n"; done
}
_author
start_service; assert_eq "1" "$?" "the author's files are not there: no start yet"
assert_eq "dns_restore fw_apply closed" "$(_calls)" "the home network is closed meanwhile"
assert_eq "1" "$(grep -c "geo: downloading RoscomVPN's geo files again (they are kept in RAM); the VPN starts" "$SYSLOG_STUB_FILE")" "the log names the author"
# Save & Apply with another author meanwhile: an update brings his files, nothing else would
uci set gatygo.routing.source=allow-domains; : > "$tmp/cli.log"; reload_service; sleep 1
assert_eq "apply update settings" "$(tr '\n' ' ' < "$tmp/cli.log" | sed 's/ $//')" "another author while the VPN waits: an update"
uci set gatygo.routing.source=roscomvpn; sleep 3; : > "$tmp/cli.log"; reload_service; sleep 1
assert_eq "apply" "$(tr '\n' ' ' < "$tmp/cli.log" | sed 's/ $//')" "the same author: the download that runs is enough"
# an author chosen while the VPN was off (or after procd gave up on xray): the start runs the config
# there is, and nothing but an update brings his files
stop_service; _gone "$(_worker)"; rm -f "$GATYGO_RUN/stopped"; cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"
uci set gatygo.routing.source=allow-domains; sleep 3; : > "$tmp/cli.log"
reload_service; sleep 1
assert_eq "apply update settings" "$(tr '\n' ' ' < "$tmp/cli.log" | sed 's/ $//')" "another author while xray does not run: an update"
sleep 3; uci set gatygo.routing.source=roscomvpn; _author; start_service >/dev/null
# and without lists: the VPN does not have to wait any more
uci delete gatygo.routing; printf '#!/bin/sh\nexit 0\n' > "$GATYGO_XRAY"
assert_exit 0 "no lists while the VPN waits: apply" sh "$CLI" apply
assert_exit 1 "builds the config without them" grep -q geosite: "$GATYGO_STATE/xray.json"
assert_exit 1 "their record goes" test -e "$GATYGO_STATE/geo-source.env"
assert_exit 0 "so do the links" test ! -L "$GATYGO_ASSETS/geosite.dat"
: > "$tmp/procd.log"; start_service; assert_eq "0 open xray open watch" "$? $(tr '\n' ' ' < "$tmp/procd.log" | sed 's/ $//')" "the VPN starts"
_gone "$(_worker)"
# the new files lack a category of the config: it is built again without it, and the VPN starts
_author; uci add_list gatygo.routing.proxy=geosite:streaming
printf '#!/bin/sh\nexec /usr/local/bin/xray "$@"\n' > "$GATYGO_XRAY"
jq '.outbounds = [{tag: "direct", protocol: "freedom"}]' "$tmp/geo.json" > "$GATYGO_STATE/xray.json"
cp "$tmp/geo-away/"*.dat "$tmp/geo-src/"
start_service; _gone "$(_worker)"
assert_eq "start" "$(cat "$GATYGO_INIT_LOG")" "files without a category of the config: the VPN starts all the same"
assert_eq "geosite:streaming" "$(jq -r '[.. | strings | select(startswith("geosite:"))] | unique | join(" ")' "$GATYGO_STATE/xray.json")" "without that category"
assert_exit 0 "the files are in place" test -s "$GATYGO_ASSETS/geosite.dat" -a -s "$GATYGO_ASSETS/geoip.dat"
assert_exit 1 "nothing waits" test -e "$GATYGO_RUN/geo-wait"
# the choice in force names no category: the VPN runs without the files. What is saved before they are
# back is built with it, but for the new category; that one follows with the files
_author; uci delete gatygo.routing.direct; uci delete gatygo.routing.proxy; rm -f "$tmp/geo-src/"*.dat "$GATYGO_STATE/routing.json"
mkdir -p "$GATYGO_RUN/geo"; cp "$tmp/geo-away/"*.dat "$GATYGO_RUN/geo/"
assert_exit 0 "an author and no category" sh "$CLI" apply
rm -rf "$GATYGO_RUN/geo"; : > "$tmp/cli.log"
start_service; assert_eq "0" "$?" "after a reboot the VPN starts at once"
uci set gatygo.routing.direct=geosite:streaming
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=mine.example'; uci set 'gatygo.@rule[0].to=direct'
assert_exit 0 "a category and a site of mine while the files are away: apply" sh "$CLI" apply
_names() { jq -r '[.routing.rules[].domain[]?] | join(" ")' "$GATYGO_STATE/xray.json"; }
assert_eq "domain:mine.example" "$(_names)" "my site works at once"
cp "$tmp/geo-away/"*.dat "$tmp/geo-src/"; _gone "$(_worker)"
assert_eq "apply wait" "$(cat "$tmp/cli.log")" "the files are back: the config is built again with the settings of now"
sh "$CLI" apply; assert_eq "geosite:streaming domain:mine.example" "$(_names)" "with the category"
# the choice in force names only a category its files lack: the VPN runs without them, but nothing can be
# built until they are here. What was saved meanwhile follows with them, the choice itself did not change
uci delete 'gatygo.@rule[0]'; uci set gatygo.routing.direct=geosite:nowhere; sh "$CLI" apply; _c0=$(cat "$GATYGO_STATE/routing.json")
rm -rf "$GATYGO_RUN/geo"; rm -f "$GATYGO_ASSETS"/*.dat "$tmp/geo-src/"*.dat; : > "$tmp/cli.log"
start_service; assert_eq "0 " "$? $(_names)" "no category left in the config: the VPN starts at once"
_mine() { uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=mine.example'; uci set 'gatygo.@rule[0].to=direct'; }
_mine; assert_exit 0 "a site of mine while the files are away: apply" sh "$CLI" apply
assert_eq "$_c0 " "$(cat "$GATYGO_STATE/routing.json" 2>&1) $(_names)" "is put off, the choice is not dropped"
cp "$tmp/geo-away/"*.dat "$tmp/geo-src/"; _gone "$(_worker)"
assert_eq "apply wait" "$(cat "$tmp/cli.log")" "the files are back: the config is built"
sh "$CLI" apply; assert_eq "$_c0 domain:mine.example" "$(cat "$GATYGO_STATE/routing.json") $(_names)" "with my site"
uci delete 'gatygo.@rule[0]'
# the VPN waits for the files of its config, something is saved, and it is stopped before they come: the
# next Start, with the files there, builds the config with it
cp "$tmp/cli" "$tmp/cli.before"; cp "$GATYGO_STATE/subscription.json" "$tmp/sub.before"
printf '#!/bin/sh\necho "$*" >> %s\n[ "$1" != apply ] || exec sh %s "$@"\n' "$tmp/cli.log" "$CLI" > "$tmp/cli"
jq '. + [.[0] | .remarks = "B" | .outbounds[0].settings.vnext[0].address = "192.0.2.8"]' "$tmp/sub.before" > "$GATYGO_STATE/subscription.json"
_now() { echo "$(cat "$GATYGO_STATE/profile") $(jq -r '.outbounds[0].settings.vnext[0].address' "$GATYGO_STATE/xray.json") $(_names)"; }
# _waits — a router with the files in RAM after a reboot
_waits() {
    _author; uci set gatygo.routing.direct=geosite:streaming; uci set gatygo.main.profile=A
    mkdir -p "$GATYGO_RUN/geo"; cp "$tmp/geo-away/"*.dat "$GATYGO_RUN/geo/"; sh "$CLI" apply
    rm -rf "$GATYGO_RUN/geo"; rm -f "$tmp/geo-src/"*.dat
    start_service
}
# _stopped_start — Stop, the files come (the download that runs ends with them), Start
_stopped_start() {
    stop_service; _gone "$(_worker)"; cp "$tmp/geo-away/"*.dat "$tmp/geo-src/"
    (. "$GATYGO_LIB/geo.sh"; gatygo_geo_restore); : > "$tmp/cli.log"
    start_service
}
_waits; assert_eq "1 A 192.0.2.7 geosite:streaming" "$? $(_now)" "the VPN waits for the files"
sh "$CLI" select B >/dev/null; _stopped_start
assert_eq "0 B 192.0.2.8 geosite:streaming" "$? $(_now)" "a country chosen while it waited, Stop, the files come, Start: the VPN runs it"
_waits; _mine; sh "$CLI" apply; _stopped_start
assert_eq "0 A 192.0.2.7 geosite:streaming domain:mine.example" "$? $(_now)" "and a site of mine saved while it waited"
: > "$tmp/cli.log"; start_service; assert_eq "" "$(cat "$tmp/cli.log")" "once is enough: the next start builds nothing"
uci delete 'gatygo.@rule[0]'; uci delete gatygo.main.profile; mv "$tmp/cli.before" "$tmp/cli"; mv "$tmp/sub.before" "$GATYGO_STATE/subscription.json"
# back to the router of before
uci delete gatygo.routing; uci delete gatygo.main.sub_url; rm -f "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/routing.json" "$GATYGO_ASSETS"/*.dat
printf '#!/bin/sh\n' > "$GATYGO_XRAY"
printf "GATYGO_GEOSITE_URL='%s'\nGATYGO_GEOIP_URL='%s'\nGATYGO_GEO_DEFAULT='1'\n" \
    "$GATYGO_GEO_DEFAULT_BASE/geosite.dat" "$GATYGO_GEO_DEFAULT_BASE/geoip.dat" > "$GATYGO_STATE/geo-source.env"
for n in geosite.dat geoip.dat; do ln -s "$GATYGO_RUN/geo/$n" "$GATYGO_ASSETS/$n"; done

# _asleep — wait (up to 10 s) until the boot-time refresh in the background sleeps; exit 1 if it does not
_asleep() { _i=0; until pgrep -f "^sleep 30$" >/dev/null; do [ "$_i" -lt 10 ] || return 1; _i=$((_i + 1)); sleep 1; done; }

# --- the boot-time refresh in the background lets go of procd's lock (rc.common, fd 1000):
#     kept, a Stop would wait for it
_reset; rm -f "$GATYGO_RUN/boot-update-done"; cp "$tmp/geo.json" "$GATYGO_STATE/xray.json"
exec 1000>"$tmp/procd.lock"
UBUS_STUB_RUNNING=1 service_started
exec 1000>&-
assert_exit 0 "the boot-time refresh waits in the background" _asleep
assert_eq "0" "$(_holders)" "the boot-time refresh does not hold the init script's lock"
# the refresh itself goes, not only its sleep (which would let it run the update right away)
for _s in $(pgrep -f "^sleep 30$"); do kill "$(cut -d' ' -f4 "/proc/$_s/stat")" "$_s" 2>/dev/null; done

# --- half a minute later the refresh finds the VPN stopped, or the subscription deleted or another one: it
#     does nothing then (the new one has a refresh or a download of its own)
sleep() { [ "$1" != 30 ] || set -- 3; command sleep "$1"; }
# _refresh DOES — the updates that a boot-time refresh ran, DOES done while it slept
_refresh() {
    _reset; rm -f "$GATYGO_RUN/boot-update-done"; uci set gatygo.main.sub_url=http://127.0.0.1:8790/sub
    UBUS_STUB_RUNNING=1 service_started; eval "$1"; sleep 5; grep -c '^update$' "$tmp/cli.log"
}
_wipe='rm -rf "$GATYGO_RUN"; mkdir -p "$GATYGO_RUN"; uci delete gatygo.main.sub_url; touch "$GATYGO_RUN/stopped"'
_again='uci set gatygo.main.sub_url=http://127.0.0.1:8790/sub; rm -f "$GATYGO_RUN/stopped"; UBUS_STUB_RUNNING=1 service_started'
assert_eq "1" "$(_refresh :)" "nothing happened: the refresh"
assert_eq "0" "$(_refresh 'touch "$GATYGO_RUN/stopped"')" "stopped: none"
assert_eq "1" "$(_refresh 'touch "$GATYGO_RUN/stopped"; rm -f "$GATYGO_RUN/stopped"; UBUS_STUB_RUNNING=1 service_started')" "stopped and started again: one"
assert_eq "1" "$(_refresh 'touch "$GATYGO_RUN/stopped"; sleep 4; rm -f "$GATYGO_RUN/stopped"; UBUS_STUB_RUNNING=1 service_started')" "stopped then, started later: that start has one"
assert_eq "0" "$(_refresh "$_wipe")" "the subscription deleted: none"
assert_eq "1" "$(_refresh "$_wipe; sleep 1; $_again")" "deleted and connected again: that start's own alone"
assert_eq "0" "$(_refresh 'uci set gatygo.main.sub_url=http://127.0.0.1:8790/other')" "another link connected: none"
unset -f sleep; uci delete gatygo.main.sub_url

# --- the relays' addresses are looked up in the background: a name server that does not answer costs
#     seconds per name, and a Stop would wait for all of them
_reset; touch "$GATYGO_RUN/boot-update-done"
RELAY_SLOW=1
exec 1000>"$tmp/procd.lock"
_t0=$(date +%s); UBUS_STUB_RUNNING=1 service_started; _t1=$(date +%s)
exec 1000>&-
assert_eq "1" "$((_t1 - _t0 < 4))" "relay names without an answer do not hold up the start ($((_t1 - _t0)) s)"
assert_eq "0" "$(_holders)" "nor procd's lock"
RELAY_SLOW=''
_i=0; until grep -qsx relay_note "$tmp/calls" || [ "$_i" -ge 20 ]; do _i=$((_i + 1)); sleep 1; done
assert_exit 0 "their addresses are noted all the same" grep -qx relay_note "$tmp/calls"

# --- a start while an update runs (the boot-time refresh, cron) and the config is missing: it waits
#     for that update instead of skipping its own, and xray starts only with what it needs
uci set gatygo.main.sub_url=http://127.0.0.1:8790/sub
_reset; rm -f "$GATYGO_STATE/xray.json"; mkdir -p "$GATYGO_RUN/update.lock"
( sleep 2; cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"; rm -rf "$GATYGO_RUN/update.lock" ) &
_b=$!; echo "$_b" > "$GATYGO_RUN/update.lock/pid"
start_service; assert_eq "0" "$?" "the update that ran brought the config: the start goes on"
assert_eq "" "$(cat "$tmp/cli.log")" "no update of its own"
assert_eq "open xray open watch" "$(tr '\n' ' ' < "$tmp/procd.log" | sed 's/ $//')" "xray runs on what the update brought"
wait "$_b" 2>/dev/null
# --- the holder of the update lock comes to the init script while the start waits for it: both would
#     wait for the other (procd's lock is the start's), so the start goes on. The init script and apk
#     stand-ins below return only after the start, as procd's lock makes them (12 s at most here).
printf '#!/bin/sh\n_i=0\nuntil [ -e %s ] || [ "$_i" -ge 12 ]; do _i=$((_i + 1)); sleep 1; done\n' "$tmp/start-done" > "$tmp/init-busy"
chmod +x "$tmp/init-busy"; mkdir -p "$tmp/bin"; cp "$tmp/init-busy" "$tmp/bin/apk"
# _start_beside HOLDER — a start without a config while HOLDER (a function) holds the update lock;
# sets _rc and _took (seconds)
_start_beside() {
    _reset; rm -f "$GATYGO_STATE/xray.json" "$tmp/start-done"; rm -rf "$GATYGO_RUN/update.lock"
    ( "$1" ) >/dev/null 2>&1 & _b=$!
    until [ -s "$GATYGO_RUN/update.lock/pid" ]; do sleep 0.1; done
    _t0=$(date +%s); start_service; _rc=$?; _took=$(($(date +%s) - _t0))
    touch "$tmp/start-done"; wait "$_b"
}
_own_lock() { read -r GATYGO_LOCK_PID _x < /proc/self/stat; gatygo_update_lock; }
_updates() {
    . "$GATYGO_LIB/update.sh"; GATYGO_INIT=$tmp/init-busy; _own_lock
    sleep 2; cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"
    _gatygo_reload; gatygo_update_unlock
}
_start_beside _updates
assert_eq "0 1" "$_rc $((_took < 10))" "an update that put the config in place and restarts the service: the start goes on at once (${_took} s)"
assert_eq "open xray open watch" "$(tr '\n' ' ' < "$tmp/procd.log" | sed 's/ $//')" "xray runs on what it brought"
_forgets() { GATYGO_INIT=$tmp/init-busy sh "$CLI" forget; }
cp "$UCI_STUB_FILE" "$tmp/uci.before"
_start_beside _forgets
assert_eq "1 1" "$_rc $((_took < 10))" "a forget that stops the service: the start gives way to it (${_took} s)"
cp "$tmp/uci.before" "$UCI_STUB_FILE"; cp "$tmp/geo.json" "$GATYGO_STATE/xray.json"
printf '#!/bin/sh\n' > "$GATYGO_XRAY"; chmod +x "$GATYGO_XRAY"
_upgrades() {
    . "$GATYGO_LIB/update.sh"; . "$GATYGO_LIB/upgrade.sh"; PATH=$tmp/bin:$PATH; _own_lock
    mkdir -p "$tmp/work"; gatygo_upgrade_install "$tmp/work"; gatygo_update_unlock
}
_start_beside _upgrades
assert_eq "1 1" "$_rc $((_took < 10))" "an upgrade whose package starts the service: the start does not wait for its own upgrade (${_took} s)"
# the upgrade code of v20261226.1710 leaves no to-init: its two locks name the same process, and apk's
# post-upgrade script sets PKG_UPGRADE
_upgrades_1710() { _own_lock; gatygo_lock upgrade; "$tmp/init-busy"; gatygo_unlock upgrade; gatygo_update_unlock; }
PKG_UPGRADE=1; _start_beside _upgrades_1710; PKG_UPGRADE=''
assert_eq "1 1" "$_rc $((_took < 10))" "nor for one run by the release before, which does not mark its lock (${_took} s)"
# _awaited UPDATE_PID UPGRADE_PID — whether a start waits, with these pids in the locks (none: no file)
_awaited() {
    rm -rf "$GATYGO_RUN/update.lock" "$GATYGO_RUN/upgrade.lock"; mkdir -p "$GATYGO_RUN/update.lock" "$GATYGO_RUN/upgrade.lock"
    [ "$1" = none ] || echo "$1" > "$GATYGO_RUN/update.lock/pid"
    [ "$2" = none ] || echo "$2" > "$GATYGO_RUN/upgrade.lock/pid"
    if gatygo_update_awaited; then echo waits; else echo goes on; fi
    rm -rf "$GATYGO_RUN/update.lock" "$GATYGO_RUN/upgrade.lock"
}
assert_eq "goes on" "$(PKG_UPGRADE=1; _awaited $$ $$)" "one process holds both locks, the start is its package's: not waited for"
assert_eq "waits" "$(_awaited $$ $$)" "a Start by the user in an upgrade's first steps: waited for"
assert_eq "waits" "$(PKG_UPGRADE=1; _awaited $$ 99999)" "an update beside an upgrade of another process: waited for"
assert_eq "waits" "$(PKG_UPGRADE=1; _awaited $$ none)" "the upgrade's lock without its pid yet: waited for"
assert_eq "waits" "$(PKG_UPGRADE=1; _awaited none none)" "both without a pid yet: waited for"
# nothing brings it: its own update, and no xray without a config
_reset; rm -f "$GATYGO_STATE/xray.json"
start_service; assert_eq "1" "$?" "still no config after its own update: no start"
assert_eq "update" "$(cat "$tmp/cli.log")" "it downloaded itself"
assert_eq "" "$(cat "$tmp/procd.log")" "no xray without a config"
# the updates come all the same: one of them brings what is missing and starts the VPN (cmd_update)
: > "$tmp/calls"; : > "$tmp/cron"; service_started
assert_eq "cron 12 " "$(cat "$tmp/cron") $(_calls)" "a start that gave up leaves the cron line, and nothing around the VPN"
: > "$tmp/cron"; uci set gatygo.main.update_interval=off; service_started; uci delete gatygo.main.update_interval
assert_eq "cron off" "$(cat "$tmp/cron")" "updates only by hand: no update"
: > "$tmp/cron"; touch "$GATYGO_RUN/stopped"; service_started; rm -f "$GATYGO_RUN/stopped"
assert_eq "" "$(cat "$tmp/cron")" "stopped: no line"
cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"

# --- autostart (`enabled`) decides about the boot alone
_xray() { grep -c '^open xray$' "$tmp/procd.log"; }
_off() { test -e "$GATYGO_RUN/stopped" && echo off || echo on; }
_boot() { rm -rf "$GATYGO_RUN"; _reset; boot; }
touch "$GATYGO_RUN/boot-update-done"
_boot; assert_eq "start on" "$(_calls) $(_off)" "autostart on: a boot starts the VPN"
uci set gatygo.main.enabled=0
_reset; DNS_RC=1; stop; assert_eq "1 stop dns_restore fw_remove off" "$? $(_calls) $(_off)" "a Stop that could not put the DNS back does the rest, and fails"
DNS_RC=0; _reset; stop; assert_eq "0 stop dns_restore fw_remove off" "$? $(_calls) $(_off)" "one that could does not"
_boot; assert_eq "stop dns_restore fw_remove off" "$(_calls) $(_off)" "autostart off: a boot leaves the VPN as a Stop does, the DNS a power cut left at xray put back"
assert_eq "service gatygo" "$(cat "$tmp/procd.log")" "registered with procd, so that Save & Apply reaches it; no xray"
reload_service; sleep 1
assert_eq "apply wait update settings 0 off" "$(tr '\n' ' ' < "$tmp/cli.log")$(_xray) $(_off)" "Save & Apply after it: the settings are applied, nothing starts"
sleep 3; mkdir -p "$GATYGO_RUN"; touch "$GATYGO_RUN/boot-update-done"
_reset; touch "$GATYGO_RUN/stopped"
start_service; assert_eq "0 1 on" "$? $(_xray) $(_off)" "autostart off: Start starts it"
: > "$tmp/calls"; UBUS_STUB_RUNNING=1 service_started
assert_eq "fw_apply dns_apply" "$(_calls)" "with the firewall and the DNS around it"
stop_service; assert_eq "off" "$(_off)" "autostart off: a Stop is a Stop"
# Save & Apply with autostart switched
for _e in 0 1; do
    uci set gatygo.main.enabled=$_e
    _reset; UBUS_STUB_RUNNING=1 reload_service
    assert_eq "start on" "$(_calls) $(_off)" "autostart switched to $_e: a VPN that runs goes on"
    sleep 4; _reset; touch "$GATYGO_RUN/stopped"; reload_service
    assert_eq " off" "$(_calls) $(_off)" "autostart switched to $_e: a stopped one stays stopped"
    sleep 4
done
# a package upgrade (its script calls `start` with PKG_UPGRADE=1 and pkgname)
uci set gatygo.main.enabled=0
_reset; PKG_UPGRADE=1 pkgname=gatygo start_service; service_started
assert_eq "0 off " "$(_xray) $(_off) $(_calls)" "autostart off, the VPN off, no mark (a version before left none): stays off, marked now"
_reset; UBUS_STUB_RUNNING=1 PKG_UPGRADE=1 pkgname=gatygo start_service
assert_eq "1 on" "$(_xray) $(_off)" "autostart off, the VPN runs: it goes on"
_reset; UBUS_STUB_CRASHED=1 PKG_UPGRADE=1 pkgname=gatygo start_service
assert_eq "1 on" "$(_xray) $(_off)" "autostart off, xray quit by itself: started again, as with autostart on"
_reset; echo "GATYGO_GEO_WAIT='unfit'" > "$GATYGO_RUN/geo-wait"; PKG_UPGRADE=1 pkgname=gatygo start_service
assert_eq "1 on" "$(_xray) $(_off)" "autostart off, the VPN waits for its geo files: it is on"
_reset; GATYGO_GEO_START=1 PKG_UPGRADE=1 pkgname=gatygo start_service
assert_eq "1 on" "$(_xray) $(_off)" "nor does the start their download asks for end there, with the upgrade's environment"
# a first install over settings that were kept (a firmware upgrade keeps them, not the package): no PKG_UPGRADE
_reset; pkgname=gatygo start_service; assert_eq "0 off" "$(_xray) $(_off)" "autostart off: an install does not start the VPN"
_reset; pkgname=other start_service; assert_eq "1 on" "$(_xray) $(_off)" "only its own package's script counts"
uci set gatygo.main.enabled=1
_reset; touch "$GATYGO_RUN/stopped"; pkgname=gatygo start_service; assert_eq "1 on" "$(_xray) $(_off)" "autostart on: an install starts it (the removal before it stopped it)"
_reset; PKG_UPGRADE=1 pkgname=gatygo start_service; assert_eq "1 on" "$(_xray) $(_off)" "autostart on, no mark: the upgrade starts it"
_reset; touch "$GATYGO_RUN/stopped"; PKG_UPGRADE=1 pkgname=gatygo start_service; assert_eq "0 off" "$(_xray) $(_off)" "autostart on, stopped by hand: stays off"

# --- the provider refuses (lib/update.sh leaves refused.json and no config): no xray, the home network as
#     on_crash says, the updates go on
uci set gatygo.main.enabled=1; PKG_UPGRADE='' pkgname='' _gatygo_booting=''
_cli() { tr '\n' ' ' < "$tmp/cli.log" | sed 's/ $//'; }
# (every call of the init script is a process of its own: nothing of the last one)
_refuse() { _reset; GATYGO_REFUSED='' _gatygo_booting=''; rm -f "$GATYGO_STATE/xray.json" "$GATYGO_STATE/subscription.json"; echo '{"code":"device_limit","rows":["A"]}' > "$GATYGO_STATE/refused.json"; }
_start() { start_service && service_started; }
_block() { sh "$CLI" status | jq -c '[.refused.block, .running, .geo.wait]'; }
_refuse; echo "GATYGO_GEO_WAIT='unfit'" > "$GATYGO_RUN/geo-wait"; uci set gatygo.main.on_crash=block
exec 1000>"$tmp/procd.lock"; _start; assert_eq "0" "$?" "Start during a refusal"; exec 1000>&-
sleep 1
assert_eq "dns_restore fw_apply closed" "$(_calls)" "block: the home network is closed, the router's own DNS is the regular one"
assert_eq " update cron 12 [true,false,null]" "$(cat "$tmp/procd.log") $(_cli) $(cat "$tmp/cron") $(_block)" "no xray; the provider is asked again; the cron line stays; the page is told"
assert_eq "0" "$(_holders)" "a Stop does not wait for the answer"
_refuse; uci set gatygo.main.on_crash=direct; GATYGO_REFUSED=1; _start; GATYGO_REFUSED=''; sleep 1
assert_eq "dns_restore fw_remove  [false,false,null]" "$(_calls) $(_cli) $(_block)" "direct: the rules and the DNS are taken back; just asked: not asked again"
# Save & Apply switches on_crash: at once, whatever the provider answers
_refuse; uci set gatygo.main.on_crash=block; start() { _start; }; reload_service; sleep 1
assert_eq "dns_restore fw_apply closed update settings [true,false,null]" "$(_calls) $(_cli) $(_block)" "Save & Apply: the home network follows, one question to the provider"
sleep 3; _refuse; uci set gatygo.main.on_crash=direct; reload_service
assert_eq "dns_restore fw_remove" "$(_calls)" "and back"
# Stop: the internet is open, and it is a Stop
sleep 3; _refuse; uci set gatygo.main.on_crash=block; _start; : > "$tmp/calls"; stop_service
assert_eq "dns_restore fw_remove off [false,false,null]" "$(_calls) $(_off) $(_block)" "Stop during a refusal opens the internet"
assert_eq "cron removed" "$(tail -n 1 "$tmp/cron")" "and ends the updates"
: > "$tmp/calls"; GATYGO_SELF_START=1; _start; GATYGO_SELF_START=''
assert_eq " off" "$(_calls) $(_off)" "a start of gatygo's own after it does nothing"
sleep 3; : > "$tmp/cli.log"; reload_service; sleep 1
assert_eq " apply wait update settings off" "$(_calls) $(_cli) $(_off)" "nor does Save & Apply"
# a reboot
sleep 3; _refuse; rm -rf "$GATYGO_RUN"; boot
assert_eq "dns_restore fw_apply closed " "$(_calls) $(_cli)" "a boot during a refusal: closed at once"
assert_exit 0 "the provider is asked once the network is up" _asleep
for _s in $(pgrep -f "^sleep 30$"); do kill "$(cut -d' ' -f4 "/proc/$_s/stat")" "$_s" 2>/dev/null; done
sleep() { [ "$1" != 30 ] || set -- 2; command sleep "$1"; }
for _x in : 'stop'; do _refuse; rm -rf "$GATYGO_RUN"; boot; $_x; sleep 3; printf '%s ' "$(grep -c '^update$' "$tmp/cli.log")"; done > "$tmp/asked"; unset -f sleep
assert_eq "1 0 " "$(cat "$tmp/asked")" "half a minute after the boot, or not at all after a Stop"
uci set gatygo.main.update_interval=off; _refuse; rm -rf "$GATYGO_RUN"; boot; sleep 1
assert_eq "dns_restore fw_apply closed  1" "$(_calls) $(_cli) $(pgrep -f "^sleep 30$" >/dev/null; echo $?)" "updates only by hand: a boot does not ask"
_refuse; _start; sleep 1; assert_eq "update" "$(_cli)" "Start does"
uci delete gatygo.main.update_interval; sleep 3
uci set gatygo.main.enabled=0; _refuse; rm -rf "$GATYGO_RUN"; boot
assert_eq "stop dns_restore fw_remove off" "$(_calls) $(_off)" "autostart off: a boot leaves it open"
# a package upgrade with autostart off: on stays on, a first install starts nothing
_refuse; echo block > "$GATYGO_RUN/refused"; PKG_UPGRADE=1; pkgname=gatygo; _start; assert_eq "dns_restore fw_apply closed on" "$(_calls) $(_off)" "an upgrade during a refusal: as it was"
_refuse; PKG_UPGRADE=''; _start; assert_eq " off" "$(_calls) $(_off)" "an install over kept settings: off"
pkgname=''; uci set gatygo.main.enabled=1
for _s in $(pgrep -f "^sleep 30$"); do kill "$(cut -d' ' -f4 "/proc/$_s/stat")" "$_s" 2>/dev/null; done
# the first setup: the start's own update is refused
_refuse; rm -f "$GATYGO_STATE/refused.json"; cp "$tmp/cli" "$tmp/cli.before"
printf '#!/bin/sh\necho "$* starting=${GATYGO_STARTING:-}" >> %s\necho "{\\"code\\":\\"provider_message\\",\\"rows\\":[]}" > %s\nexit 1\n' "$tmp/cli.log" "$GATYGO_STATE/refused.json" > "$tmp/cli"
_start; sleep 1; assert_eq "dns_restore dns_restore fw_apply closed update starting=1  [true,false,null]" "$(_calls) $(_cli) $(cat "$tmp/procd.log") $(_block)" "the first setup refused: the same state, asked once"
mv "$tmp/cli.before" "$tmp/cli"; GATYGO_REFUSED=''
# the link is taken away in the settings: nobody is left to refuse
_l=$(uci get gatygo.main.sub_url); uci delete gatygo.main.sub_url; : > "$tmp/calls"; reload_service
assert_eq "stop dns_restore fw_remove off" "$(_calls) $(_off)" "no link any more: open"
assert_exit 1 "and no refusal" test -e "$GATYGO_STATE/refused.json"
_refuse; touch "$GATYGO_RUN/stopped"; reload_service; assert_eq "" "$(_calls)" "the VPN stopped before: nothing to stop"
assert_exit 1 "the refusal goes too" test -e "$GATYGO_STATE/refused.json"
_refuse; start_service; assert_exit 1 "so it does at a start" test -e "$GATYGO_STATE/refused.json"
uci set gatygo.main.sub_url="$_l"
# servers again: the usual start, no trace of the refusal
_refuse; echo block > "$GATYGO_RUN/refused"; rm -f "$GATYGO_STATE/refused.json"; cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"
GATYGO_SELF_START=1; start_service; GATYGO_SELF_START=''
assert_eq "open xray open watch" "$(tr '\n' ' ' < "$tmp/procd.log" | sed 's/ $//')" "servers again: xray runs"
assert_exit 1 "the refusal is over" test -e "$GATYGO_RUN/refused"
_refuse; touch "$GATYGO_RUN/stopped"; start_service; assert_eq "block" "$(cat "$GATYGO_RUN/refused" 2>&1)" "a Start after a Stop: marked before service_started"
# a start sees the refusal, and the update that runs ends it before the start is over: the mark is still
# there for that update, which starts the VPN
_refuse; echo block > "$GATYGO_RUN/refused"; start_service; rm -f "$GATYGO_STATE/refused.json"
assert_exit 0 "the mark stays until xray is started" test -e "$GATYGO_RUN/refused"
_reset; echo block > "$GATYGO_RUN/refused"; start_service; assert_eq "1 block" "$? $(cat "$GATYGO_RUN/refused" 2>&1)" "a start that comes to nothing keeps it too"
cp "$tmp/nogeo.json" "$GATYGO_STATE/xray.json"
start() { echo start >> "$tmp/calls"; }; uci delete gatygo.main.on_crash

# no subscription (just installed): nothing to start; a link saved in the settings is applied, not started
uci delete gatygo.main.sub_url; rm -f "$GATYGO_STATE/xray.json"
_reset; start_service; assert_eq "0 off" "$? $(_off)" "no link: nothing to start"
service_started; reload_service; sleep 1
assert_eq "  " "$(_calls) $(cat "$tmp/procd.log") $(cat "$tmp/cli.log")" "nor to download, nor for Save & Apply"
uci set gatygo.main.sub_url=http://127.0.0.1:8790/sub; reload_service; sleep 1
assert_eq "apply wait update settings  off" "$(tr '\n' ' ' < "$tmp/cli.log")$(_calls) $(_off)" "a link saved: downloaded, Start is the user's"

kill $_mock 2>/dev/null; rm -rf "$tmp"
report
