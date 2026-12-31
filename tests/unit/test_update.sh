#!/bin/sh
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_SYSROOT="$FIXTURES/sysroot" GATYGO_STATE="$tmp/state" GATYGO_ASSETS="$tmp/assets" \
       GATYGO_RUN="$tmp/run" GATYGO_INIT=/src/tests/stubs/gatygo-init \
       GATYGO_INIT_LOG="$tmp/init.log" GATYGO_GEO_DEFAULT_BASE=http://127.0.0.1:8789/geo/default
mkdir -p "$GATYGO_ASSETS" "$tmp/geo-src"
cp "$FIXTURES/geo/"*.dat "$tmp/geo-src/"
: > "$UCI_STUB_FILE"; : > "$GATYGO_INIT_LOG"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/update.sh"

python3 /src/tests/mock/sub_server.py 8789 "$FIXTURES/subscription.json" "$tmp/geo-src" http://127.0.0.1:8789 &
_mock=$!
for _ in $(seq 1 50); do curl -fs -o /dev/null http://127.0.0.1:8789/log && break; sleep 0.1; done
_geo_requests() { curl -fs http://127.0.0.1:8789/log | jq '[.[] | select(.path | startswith("/geo/"))] | length'; }
_last() { ( . "$GATYGO_STATE/last-update.env"; eval "printf '%s' \"\$$1\"" ); }
# the subscription requests since _mark, "<path> <user agent>" joined by ";" (lib/fetch.sh's ways)
M=http://127.0.0.1:8789 MX='Happ/3.0.0 (gatygo/dev)'
_mark() { _m=$(curl -fs $M/log | jq length); }
_asked() { curl -fs $M/log | jq -r --argjson m "$_m" '[.[$m:][] | select(.path | startswith("/sub")) | "\(.path) \(.headers["user-agent"])"] | join(";")'; }
_way() { _gatygo_env_get "$GATYGO_STATE/sub-way.env" GATYGO_WAY; }
_ino() { ls -i "$GATYGO_STATE/sub-way.env" | awk '{print $1}'; }
# stderr goes to its own file so the leak check below covers both it and the system log

# --- no URL configured (never connected, or deleted by gatygo forget): nothing to update and
# nothing recorded — an update scheduled before a delete leaves no trace behind
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "no sub_url -> nothing updated"
assert_exit 1 "no result recorded" test -e "$GATYGO_STATE/last-update.env"
assert_exit 1 "nor in the run dir" test -e "$GATYGO_RUN/last-update.env"
assert_eq "1" "$(grep -c '\[info\] update skipped: no subscription link$' "$SYSLOG_STUB_FILE")" "one info line says why"

# --- first update from an empty state
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub
_mark
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "first update succeeds"
assert_eq "/sub gatygo/dev;/sub $MX" "$(_asked)" "first update: gatygo's own name first, then the mixed one"
assert_eq "mixed" "$(_way)" "the way that worked is kept"
assert_eq "-rw-------" "$(ls -l "$GATYGO_STATE/sub-way.env" | cut -c1-10)" "sub-way.env is 0600"
assert_eq "ok" "$(_last RESULT)" "RESULT=ok"
assert_eq "updated" "$(_last CODE)" "CODE=updated"
assert_eq "🌐 Auto" "$(_last PROFILE)" "first balancer profile used when profile is empty"
assert_eq "🌐 Auto" "$(cat "$GATYGO_STATE/profile")" "the installed profile is recorded next to the config"
assert_eq "1" "$(_last RESTARTED)" "first apply asks for a reload"
assert_eq "1" "$(grep -c ' gatygo\[[0-9]*\]: .*\[info\] subscription updated$' "$SYSLOG_STUB_FILE")" "result message goes to the system log (cron and rpcd show nothing else)"
assert_eq "running start" "$(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "init asked: running? then start (procd re-submits the instance)"
assert_exit 0 "xray.json installed" test -s "$GATYGO_STATE/xray.json"
assert_eq "-rw-------" "$(ls -l "$GATYGO_STATE/xray.json" | cut -c1-10)" "xray.json is 0600"
assert_eq "-rw-------" "$(ls -l "$GATYGO_STATE/subscription.json" | cut -c1-10)" "subscription.json is 0600"
assert_exit 0 "headers.env saved" test -s "$GATYGO_STATE/headers.env"
assert_exit 0 "geo installed" test -s "$GATYGO_ASSETS/geoip.dat"
assert_eq '["tproxy","dns-in","api","check"]' "$(jq -c '[.inbounds[].tag]' "$GATYGO_STATE/xray.json")" "installed config is transformed"
assert_eq "-rw------- $(jq -r '.inbounds[3].settings.accounts[0].pass' "$GATYGO_STATE/xray.json")" \
    "$(ls -l "$GATYGO_STATE/check.secret" | cut -c1-10) $(cat "$GATYGO_STATE/check.secret")" "the check inbound's password is the router's own, kept 0600"
assert_eq "2" "$(_geo_requests)" "both geo files downloaded once"
_sha1=$(sha256sum < "$GATYGO_STATE/xray.json")

# --- second update, nothing changed: no reload, no geo traffic
: > "$GATYGO_INIT_LOG"
_mark; _i0=$(_ino)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "unchanged update succeeds"
assert_eq "/sub gatygo/dev;/sub $MX" "$(_asked)" "the second update: gatygo's name, then the saved way"
assert_eq "$_i0" "$(_ino)" "unchanged way: the file is not rewritten"
assert_eq "0" "$(_last RESTARTED)" "unchanged -> no restart"
assert_eq "" "$(cat "$GATYGO_INIT_LOG")" "init not called when nothing changed"
assert_eq "$_sha1" "$(sha256sum < "$GATYGO_STATE/xray.json")" "xray.json untouched"
assert_eq "2" "$(_geo_requests)" "geo not re-downloaded while fresh and subscription unchanged"

# --- the user's rules go into every config an update builds
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=rare.example'; uci set 'gatygo.@rule[0].to=direct'
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "an update with a user rule succeeds"
assert_eq "1" "$(jq '[.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))] | length' "$GATYGO_STATE/xray.json")" "an update puts the user's rule in"
assert_eq '[{"domain":"rare.example","to":"direct"}]' "$(cat "$GATYGO_STATE/rules.json")" "the rules of the installed config are noted"
assert_eq "-rw-------" "$(ls -l "$GATYGO_STATE/rules.json" | cut -c1-10)" "rules.json is 0600"
uci delete 'gatygo.@rule[0]'
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$_sha1" "$(sha256sum < "$GATYGO_STATE/xray.json")" "no rules: the config is the same as before them"
assert_eq '[]' "$(cat "$GATYGO_STATE/rules.json")" "and so is the note"

# --- profile switch
uci set gatygo.main.profile="📍 Bravo"
: > "$GATYGO_INIT_LOG"
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "📍 Bravo" "$(_last PROFILE)" "profile from UCI"
assert_eq "1" "$(_last RESTARTED)" "profile change restarts"
assert_eq "11" "$(jq '.outbounds | length' "$GATYGO_STATE/xray.json")" "Bravo: 10 outbounds + dns-out"

# --- profile missing from the subscription -> warning + fallback
uci set gatygo.main.profile="📍 Missing"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "fallback is not an error"
assert_eq "warning" "$(_last RESULT)" "RESULT=warning"
assert_eq "profile_missing" "$(_last CODE)" "CODE=profile_missing"
assert_eq "🌐 Auto" "$(_last PROFILE)" "fell back to the first balancer profile"
uci set gatygo.main.profile="📍 Bravo"; gatygo_update 2>>"$tmp/stderr.log"
_sha_de=$(sha256sum < "$GATYGO_STATE/xray.json")

# --- the provider's refusal is obeyed (more below); other errors keep the current config
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub-maxdev
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "device limit -> error"
case $(_last MESSAGE) in *"device limit"*) _t_ok ;; *) _t_bad "message mentions the device limit: $(_last MESSAGE)" ;; esac
assert_eq "device_limit" "$(_last CODE)" "CODE=device_limit"
assert_exit 1 "device limit: the old config is not used any more" test -e "$GATYGO_STATE/xray.json"
assert_exit 1 "nor are the old servers" test -e "$GATYGO_STATE/subscription.json"
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$_sha_de" "$(sha256sum < "$GATYGO_STATE/xray.json")" "servers again: the saved country, as before"
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub-broken
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "HTTP 500 -> error"
assert_eq "fetch_failed" "$(_last CODE)" "CODE=fetch_failed"
assert_eq "$_sha_de" "$(sha256sum < "$GATYGO_STATE/xray.json")" "config untouched on HTTP error"
assert_eq "📍 Bravo" "$(cat "$GATYGO_STATE/profile")" "a failed update does not forget the profile in use"
uci set gatygo.main.sub_url=http://127.0.0.1:1/sub
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "unreachable -> error"
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub

# --- geo refresh when due: identical content -> no restart
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS/geosite.dat" "$GATYGO_ASSETS/geoip.dat"
_before=$(_geo_requests)
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$((_before + 2))" "$(_geo_requests)" "geo re-checked when older than 24h"
assert_eq "0" "$(_last RESTARTED)" "same geo content -> no restart"

# --- service not running: no reload call
: > "$GATYGO_INIT_LOG"; uci set gatygo.main.profile="📍 Golf"
GATYGO_INIT_RUNNING_RC=1 gatygo_update 2>>"$tmp/stderr.log"
assert_eq "running" "$(cat "$GATYGO_INIT_LOG")" "reload skipped when the service is not running"
assert_eq "1" "$(_last RESTARTED)" "but the change is recorded"

# --- a relay moved: the config is the same, but xray still holds the address the relay's name had
#     (lib/relay.sh; DNS answers and xray's connections come from the nslookup and netstat stubs)
export UBUS_STUB_RUNNING=1 NSLOOKUP_STUB_FILE="$tmp/dns" NETSTAT_STUB_FILE="$tmp/tcp"
_relay=$(jq -r '[.outbounds[].settings.vnext[]?.address] | first' "$GATYGO_STATE/xray.json")
printf '%s 198.51.100.1\n' "$_relay" > "$NSLOOKUP_STUB_FILE"
printf 'tcp 0 0 192.168.1.1:40000 198.51.100.1:443 ESTABLISHED 4242/xray\n' > "$NETSTAT_STUB_FILE"
: > "$GATYGO_INIT_LOG"
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 " "$(_last RESTARTED) $(cat "$GATYGO_INIT_LOG")" "xray on the address the relay has: no restart"
printf '%s 198.51.100.2\n' "$_relay" > "$NSLOOKUP_STUB_FILE"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "an update that finds a moved relay succeeds"
assert_eq "1 running start" "$(_last RESTARTED) $(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "the relay moved: xray restarted though the config is the same"
assert_exit 0 "with a new value for the instance" test -s "$GATYGO_RUN/reconnect"
assert_eq "1" "$(grep -c "\[info\] relay $_relay moved; " "$SYSLOG_STUB_FILE")" "the log says why"
printf 'tcp 0 0 192.168.1.1:40000 198.51.100.2:443 ESTABLISHED 4242/xray\n' > "$NETSTAT_STUB_FILE"
: > "$GATYGO_INIT_LOG"
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 " "$(_last RESTARTED) $(cat "$GATYGO_INIT_LOG")" "xray on the new address: no restart"
unset UBUS_STUB_RUNNING NSLOOKUP_STUB_FILE NETSTAT_STUB_FILE

# --- the subscription names geo rules but gives no geo files: the default ones (Loyalsoldier's),
#     kept in RAM; the flash only links to them
_def_requests() { curl -fs $M/log | jq '[.[] | select(.path | startswith("/geo/default/"))] | length'; }
_loyal() { grep -c "\[info\] geo: the subscription names geo rules but gives no geo files; using Loyalsoldier's$" "$SYSLOG_STUB_FILE"; }
GATYGO_STATE="$tmp/state-norouting" GATYGO_ASSETS="$tmp/assets-norouting"
mkdir -p "$GATYGO_ASSETS"; uci set gatygo.main.sub_url=$M/sub-norouting; uci set gatygo.main.profile=""
_before=$(_def_requests); _l0=$(_loyal)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "geo rules and no geo files in the subscription -> the default files, the update succeeds"
assert_eq "$((_before + 2))" "$(_def_requests)" "both default files downloaded"
for n in geosite.dat geoip.dat; do
    assert_eq "$GATYGO_RUN/geo/$n" "$(readlink "$GATYGO_ASSETS/$n")" "the flash holds only a link to $n in RAM"
    assert_eq "$(sha256sum < "$FIXTURES/geo/$n")" "$(sha256sum < "$GATYGO_RUN/geo/$n")" "$n in RAM is the downloaded file"
done
assert_eq "-rw-r--r--" "$(ls -l "$GATYGO_RUN/geo/geoip.dat" | cut -c1-10)" "the files in RAM are 0644"
assert_eq "$GATYGO_GEO_DEFAULT_BASE/geosite.dat 1" "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOSITE_URL) $(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEO_DEFAULT)" "their source is recorded: the default URLs, marked as the default files"
assert_exit 1 "the default URLs are not saved as the provider's" test -e "$GATYGO_STATE/geo-urls.env"
assert_eq "$((_l0 + 1))" "$(_loyal)" "the log says the default files are used"
_before=$(_geo_requests)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the same subscription again"
assert_eq "$_before" "$(_geo_requests)" "the same subscription within a day: no geo requests"
assert_eq "$((_l0 + 1))" "$(_loyal)" "no download, no log line"
assert_eq "0" "$(_last RESTARTED)" "nothing changed"
# a due check the server answers with 304: nothing downloaded, so no line about Loyalsoldier's
touch -d '2026-01-01 00:00:00' "$tmp/geo-src/"*.dat "$GATYGO_RUN/geo/"*.dat
_before=$(_def_requests)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a due check of the default files"
assert_eq "$((_before + 2))" "$(_def_requests)" "due: both default files asked again"
assert_eq "$((_l0 + 1))" "$(_loyal)" "304: no line about Loyalsoldier's"
touch "$tmp/geo-src/"*.dat
# the default files are being downloaded in the background (after a reboot): an update leaves them
# to it, not a second 28 MB at the same time
rm -f "$GATYGO_RUN/geo/"*.dat; sleep 30 & _w=$!; echo "$_w" > "$GATYGO_RUN/geo-retry"
_before=$(_def_requests)
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$_before" "$(_def_requests)" "a download runs in the background: the update does not download them too"
case $(_last MESSAGE) in *"the geo files are being downloaded"*) _t_ok ;; *) _t_bad "the error says they are being downloaded: $(_last MESSAGE)" ;; esac
kill "$_w"; wait "$_w" 2>/dev/null; rm -f "$GATYGO_RUN/geo-retry"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "no download in the background: the update brings them"
# the xray test of a config gets links to the default files in RAM, not 28 MB copies
mkdir -p "$tmp/st-none" "$tmp/st-test"
gatygo_stage_assets "$tmp/st-none" "$tmp/st-test"
for n in geosite.dat geoip.dat; do
    assert_eq "$GATYGO_RUN/geo/$n" "$(readlink "$tmp/st-test/$n")" "the xray test links to $n in RAM"
done
# the provider gives geo files again: they go on the flash, the ones in RAM go
uci set gatygo.main.sub_url=$M/sub
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "default -> provider: the update succeeds"
for n in geosite.dat geoip.dat; do
    assert_exit 1 "default -> provider: $n on the flash is no link" test -L "$GATYGO_ASSETS/$n"
    assert_eq "$(sha256sum < "$FIXTURES/geo/$n")" "$(sha256sum < "$GATYGO_ASSETS/$n")" "default -> provider: $n is the provider's file"
    assert_exit 1 "default -> provider: $n in RAM is gone" test -e "$GATYGO_RUN/geo/$n"
done
assert_eq "$M/geo/geosite.dat" "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOSITE_URL)" "default -> provider: the provider's source is recorded"
# and stops again (its saved links gone, as after routing off): the files it gave before stay
rm -f "$GATYGO_STATE/geo-urls.env"
uci set gatygo.main.sub_url=$M/sub-norouting
_before=$(_def_requests)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the provider stops giving geo files: the update succeeds"
assert_eq "$_before" "$(_def_requests)" "the provider's files in place: no default files downloaded"
assert_exit 1 "the provider's files stay on the flash" test -L "$GATYGO_ASSETS/geosite.dat"
# its files are lost (a sysupgrade keeps the state, not the dats): the default ones
rm -f "$GATYGO_ASSETS/geosite.dat" "$GATYGO_ASSETS/geoip.dat"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "provider -> default: the update succeeds"
for n in geosite.dat geoip.dat; do
    assert_eq "$GATYGO_RUN/geo/$n" "$(readlink "$GATYGO_ASSETS/$n")" "provider -> default: the file on the flash is a link again ($n)"
    assert_exit 0 "provider -> default: $n is in RAM" test -s "$GATYGO_RUN/geo/$n"
done
# the subscription names no geo data any more: the default files go, links, RAM and record
uci set gatygo.main.sub_url=$M/sub-nogeo
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a subscription without geo rules: the update succeeds"
for n in geosite.dat geoip.dat; do
    assert_exit 1 "no geo rules any more: no $n on the flash" test -L "$GATYGO_ASSETS/$n" -o -e "$GATYGO_ASSETS/$n"
    assert_exit 1 "no geo rules any more: no $n in RAM" test -e "$GATYGO_RUN/geo/$n"
done
assert_exit 1 "no geo rules any more: no record of geo files" test -e "$GATYGO_STATE/geo-source.env"
assert_eq "1" "$(grep -c "\[info\] geo: the subscription names no geo rules any more; Loyalsoldier's geo files removed$" "$SYSLOG_STUB_FILE")" "the log says the default files went"

# --- the default files do not fit the config: downloaded again once a day, not on every update
_bad_requests() { curl -fs $M/log | jq '[.[] | select(.path | startswith("/geo-bad/"))] | length'; }
GATYGO_STATE="$tmp/state-baddefault" GATYGO_ASSETS="$tmp/assets-baddefault"; mkdir -p "$GATYGO_ASSETS"
uci set gatygo.main.sub_url=$M/sub-norouting
_db=$GATYGO_GEO_DEFAULT_BASE; GATYGO_GEO_DEFAULT_BASE=$M/geo-bad
_before=$(_bad_requests)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "the default files do not fit -> error"
assert_eq "$((_before + 2))" "$(_bad_requests)" "the default files downloaded once"
case $(_last MESSAGE) in *"with Loyalsoldier's geo files"*) _t_ok ;; *) _t_bad "the error names the default files: $(_last MESSAGE)" ;; esac
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "the same subscription again -> error again"
assert_eq "$((_before + 2))" "$(_bad_requests)" "the same subscription again: the default files are not downloaded again"
case $(_last MESSAGE) in *"with Loyalsoldier's geo files"*) _t_ok ;; *) _t_bad "and the error still names them: $(_last MESSAGE)" ;; esac
assert_exit 1 "nothing of them in RAM" test -e "$GATYGO_RUN/geo/geosite.dat"
touch -d '2026-01-01 00:00:00' "$GATYGO_RUN/geo-failed"
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$((_before + 4))" "$(_bad_requests)" "a day later: downloaded again"
GATYGO_GEO_DEFAULT_BASE=$_db
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "default files that fit: the update succeeds"
assert_exit 1 "a success drops the mark" test -e "$GATYGO_RUN/geo-failed"

# --- the config fails for something else than its geo files: no mark against them
GATYGO_STATE="$tmp/state-badport" GATYGO_ASSETS="$tmp/assets-badport"; mkdir -p "$GATYGO_ASSETS"
rm -f "$GATYGO_RUN/geo-failed" "$GATYGO_RUN/geo/"*.dat; uci set gatygo.main.tproxy_port=abc
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "a bad port -> error"
assert_exit 1 "not the geo files: no mark against them" test -e "$GATYGO_RUN/geo-failed"
case $(_last MESSAGE) in *Loyalsoldier*) _t_bad "the error does not blame the geo files: $(_last MESSAGE)" ;; *) _t_ok ;; esac
uci delete gatygo.main.tproxy_port

# --- the VPN waited with default files that did not fit: an update that goes through starts it
GATYGO_STATE="$tmp/state-unfit" GATYGO_ASSETS="$tmp/assets-unfit"; mkdir -p "$GATYGO_ASSETS"
printf "GATYGO_GEO_WAIT='unfit'\nGATYGO_GEO_NEXT=''\nGATYGO_GEO_BLOCK='1'\n" > "$GATYGO_RUN/geo-wait"
: > "$GATYGO_INIT_LOG"
GATYGO_INIT_RUNNING_RC=1 sh /src/gatygo/files/gatygo update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the update goes through"
assert_eq "running start" "$(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "the VPN that waited is started"
rm -f "$GATYGO_RUN/geo-wait"

# --- the default files cannot be downloaded: no config, and the error says why
GATYGO_STATE="$tmp/state-nodefault" GATYGO_ASSETS="$tmp/assets-nodefault"; mkdir -p "$GATYGO_ASSETS"
_db=$GATYGO_GEO_DEFAULT_BASE; GATYGO_GEO_DEFAULT_BASE=$M/geo-missing
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "the default geo files are not there -> error"
GATYGO_GEO_DEFAULT_BASE=$_db
case $(_last MESSAGE) in *"geo files could not be downloaded"*) _t_ok ;; *) _t_bad "the error says the geo files could not be downloaded: $(_last MESSAGE)" ;; esac
assert_eq "test_failed" "$(_last CODE)" "CODE=test_failed"
assert_exit 1 "no config installed" test -e "$GATYGO_STATE/xray.json"

# --- geo files of unknown origin with a fresh mtime (feed package, another panel, a wiped state dir):
#     replaced on the first update, their source recorded, later fetches conditional
GATYGO_STATE="$tmp/state-foreign" GATYGO_ASSETS="$tmp/assets-foreign"; mkdir -p "$GATYGO_ASSETS"
printf 'not a geosite\n' > "$GATYGO_ASSETS/geosite.dat"; printf 'not a geoip\n' > "$GATYGO_ASSETS/geoip.dat"
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub; uci set gatygo.main.profile=""
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "foreign geo files do not block the first update"
assert_eq "$(sha256sum < "$FIXTURES/geo/geosite.dat")" "$(sha256sum < "$GATYGO_ASSETS/geosite.dat")" "geosite replaced by the subscription's file"
assert_eq "http://127.0.0.1:8789/geo/geoip.dat" "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOIP_URL)" "source of the installed files recorded"
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS/geosite.dat" "$GATYGO_ASSETS/geoip.dat"
_before=$(_geo_requests)
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$((_before + 2))" "$(_geo_requests)" "due again -> re-checked"
assert_eq "true" "$(curl -fs http://127.0.0.1:8789/log | jq '[.[] | select(.path == "/geo/geosite.dat")][-1].headers | has("if-modified-since")')" "recorded source -> conditional GET"
assert_eq "0" "$(_last RESTARTED)" "304 -> nothing changed"

# --- send_hwid=0: no hwid generated, no x-hwid header, update still succeeds
GATYGO_STATE="$tmp/state-nohwid" GATYGO_ASSETS="$tmp/assets-nohwid"; mkdir -p "$GATYGO_ASSETS"
uci delete gatygo.main.hwid; uci set gatygo.main.send_hwid=0; uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub-nohwid; uci set gatygo.main.profile=""
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "update succeeds without a hwid"
assert_eq "" "$(uci -q get gatygo.main.hwid)" "no hwid generated when send_hwid=0"
assert_eq "false" "$(curl -fs http://127.0.0.1:8789/log | jq '[.[] | select(.path == "/sub-nohwid")][-1].headers | has("x-hwid")')" "request carried no x-hwid"

# --- subscription-always-hwid-enable: the provider wants the device ID on every request, whatever
#     send_hwid says (send_hwid itself is left as the user set it)
GATYGO_STATE="$tmp/state-always" GATYGO_ASSETS="$tmp/assets-always"; mkdir -p "$GATYGO_ASSETS"
uci delete gatygo.main.hwid; uci set gatygo.main.send_hwid=0; uci set gatygo.main.profile=""
# the flag arrives in the answer to a request without the device ID: asked again with it at once
uci set gatygo.main.sub_url=$M/sub-alwayshwid
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the provider wants the device ID always"
assert_eq "false true" "$(curl -fs $M/log | jq -r --argjson m "$_m" '[.[$m:][] | select(.path == "/sub-alwayshwid")] | "\(.[0].headers | has("x-hwid")) \(.[-1].headers | has("x-hwid"))"')" "first without x-hwid, the repeat with it"
assert_exit 0 "a hwid is generated" test -n "$(uci -q get gatygo.main.hwid)"
assert_eq "1" "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_HWID_ALWAYS)" "the flag is kept"
assert_eq "0" "$(uci get gatygo.main.send_hwid)" "the user's send_hwid stays as it was"
assert_eq "1" "$(sh /src/gatygo/files/gatygo status | jq -r .hwid_flags.always)" "status reports it"
# the next update sends it from the first request
_mark; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "true" "$(curl -fs $M/log | jq -r --argjson m "$_m" '[.[$m:][] | select(.path == "/sub-alwayshwid")][0].headers | has("x-hwid")')" "the flag kept: x-hwid from the first request"
# the effective value is what is noted: send_hwid flipped while the flag is on changes nothing
uci set gatygo.main.send_hwid=1; gatygo_load_config
assert_exit 1 "send_hwid flipped under the flag: no new download" gatygo_fetched_changed "$M/sub-alwayshwid" "$(gatygo_hwid_send)"
uci set gatygo.main.send_hwid=0; gatygo_load_config
# the flag is the provider's of that link: a link changed by hand does not inherit it
uci set gatygo.main.sub_url=$M/sub-nohwid; gatygo_load_config
assert_eq "0" "$(gatygo_hwid_send)" "another link: send_hwid=0 counts again"
assert_eq "0" "$(sh /src/gatygo/files/gatygo status | jq -r .hwid_flags.always)" "status: not for this link"
_mark; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "false" "$(curl -fs $M/log | jq -r --argjson m "$_m" '[.[$m:][] | select(.path == "/sub-nohwid")][0].headers | has("x-hwid")')" "the new link's first request goes without x-hwid"
assert_eq "0" "$(sh /src/gatygo/files/gatygo status | jq -r .hwid_flags.always)" "status: no flag"
# the flag in a base64 answer (no Xray JSON without the device ID): repeated with it
rm -f "$GATYGO_STATE/headers.env"; uci set gatygo.main.sub_url=$M/sub-alwayshwid-strict
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the flag in a base64 answer: the repeat with x-hwid gets the subscription"
# the repeat asks the address that answered, not a dead link again
rm -f "$GATYGO_STATE/headers.env" "$GATYGO_STATE/sub-way.env"
printf "GATYGO_URLS_FOR='http://127.0.0.1:1/sub'\nGATYGO_URLS_FALLBACK='$M/sub-alwayshwid'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
uci set gatygo.main.sub_url=http://127.0.0.1:1/sub; mkdir -p "$tmp/binr"; : > "$tmp/curlr.urls"
printf '#!/bin/sh\nfor a; do u=$a; done\necho "$u" >> "%s/curlr.urls"\nexec /usr/bin/curl "$@"\n' "$tmp" > "$tmp/binr/curl"; chmod +x "$tmp/binr/curl"
PATH="$tmp/binr:$PATH" gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a dead link, the flag from its spare"
assert_eq "2" "$(grep -c '^http://127.0.0.1:1/' "$tmp/curlr.urls")" "the repeat with x-hwid asks the spare only"
rm -f "$GATYGO_STATE/sub-urls.env"
# a repeat that is refused names the way it asked in the log
rm -f "$GATYGO_STATE/headers.env" "$GATYGO_STATE/sub-way.env"; uci set gatygo.main.sub_url=$M/sub-alwayshwid-refuse
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "the repeat with x-hwid refused"
assert_eq "1" "$(grep -c '\[info\] subscription: the mixed request failed; the next update tries every way again$' "$SYSLOG_STUB_FILE")" "the log names the way the repeat asked"
uci set gatygo.main.send_hwid=1

# --- the xray core: an update makes sure the pinned one is in place before anything runs it.
#     The "release" is a zip on the mock panel; its binary hands over to the image's xray.
GATYGO_STATE="$tmp/state-core" GATYGO_ASSETS="$tmp/assets-core"; mkdir -p "$GATYGO_ASSETS"
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub; uci set gatygo.main.profile=""
export GATYGO_CORE_DIR="$tmp/core" GATYGO_XRAY="$tmp/core/xray" GATYGO_CORE_BASE=http://127.0.0.1:8789/geo GATYGO_CORE_PIN="$tmp/core.pin"
_core_zip() {
    python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1], "w").writestr("xray", "#!/bin/sh\n# " + sys.argv[2] + "\nexec /usr/local/bin/xray \"$@\"\n")' \
        "$tmp/geo-src/Xray-linux-arm64-v8a.zip" "$1"
}
_core_pin() { printf '%s  %s/Xray-linux-arm64-v8a.zip\n' "$2" "$1" > "$GATYGO_CORE_PIN"; }
_core_zip one
_core_pin v1.0.0 "$(printf '%064d' 0)"
_before=$(curl -fs http://127.0.0.1:8789/log | jq '[.[] | select(.path == "/sub")] | length')
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "no core and none to be had -> error"
assert_eq "core_failed damaged" "$(_last CODE) $(_last TEXT)" "CODE=core_failed, the cause in TEXT"
assert_eq "core_failed damaged" "$(sh /src/gatygo/files/gatygo status | jq -r '.last_update | "\(.code) \(.text)"')" "status: the page picks its words by them"
while IFS='|' read -r _why _says; do
    (gatygo_core_ensure() { echo "$_why"; return 1; }; gatygo_update 2>>"$tmp/stderr.log")
    assert_eq "$_why|the xray core is not installed: $_says" "$(_last TEXT)|$(_last MESSAGE)" "the message names the cause: $_why"
done <<'EOF'
download|it could not be downloaded
damaged|the downloaded file is damaged or does not run on this router
no_room|it could not be written, is the router's flash full? It takes about 35 MB
no_memory|the router ran out of memory (is /tmp full?)
no_build|there is no build of it for this router's processor
EOF
assert_eq "$_before" "$(curl -fs http://127.0.0.1:8789/log | jq '[.[] | select(.path == "/sub")] | length')" "the subscription is not asked for without a core to test it with"
_core_pin v1.0.0 "$(sha256sum < "$tmp/geo-src/Xray-linux-arm64-v8a.zip" | cut -d' ' -f1)"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the update installs the pinned core and goes on"
assert_exit 0 "the core is in place" test -x "$GATYGO_XRAY"
assert_exit 0 "the config was tested with it and installed" test -s "$GATYGO_STATE/xray.json"
: > "$GATYGO_INIT_LOG"
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 " "$(_last RESTARTED) $(cat "$GATYGO_INIT_LOG")" "the pinned core in place, nothing changed: no restart"
_core_zip two
_core_pin v2.0.0 "$(sha256sum < "$tmp/geo-src/Xray-linux-arm64-v8a.zip" | cut -d' ' -f1)"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a newly pinned core (the package was updated)"
assert_eq "1 running start" "$(_last RESTARTED) $(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "a replaced core restarts xray though the config is the same"
assert_exit 0 "it is the new one" grep -q '^# two$' "$GATYGO_XRAY"
rm -rf "$GATYGO_CORE_DIR"; : > "$GATYGO_INIT_LOG"
GATYGO_INIT_RUNNING_RC=1 sh /src/gatygo/files/gatygo update 2>>"$tmp/stderr.log"
assert_eq "0 running start" "$? $(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "a VPN that is on and had no core to start with: started by the update that brings it"
assert_exit 0 "the pinned one, for the CLI too" grep -q '^# two$' "$GATYGO_XRAY"
_core_pin v3.0.0 "$(printf '%064d' 0)"
: > "$GATYGO_INIT_LOG"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a core that cannot be replaced does not stop the update"
assert_eq "ok 0" "$(_last RESULT) $(_last RESTARTED)" "the one in place goes on working"
GATYGO_XRAY=$(command -v xray)

# --- gatygo select waits its turn behind an update or a delete, and writes nothing without a link
CLI=/src/gatygo/files/gatygo
_prof=$(uci -q get gatygo.main.profile)
mkdir -p "$GATYGO_RUN/update.lock"; sleep 30 & _upd=$!; echo "$_upd" > "$GATYGO_RUN/update.lock/pid"
: > "$GATYGO_INIT_LOG"
assert_exit 2 "select while an update or a delete runs: busy" sh "$CLI" select "📍 Bravo"
assert_eq "an update is running; try again when it finishes" "$(sh "$CLI" select "📍 Bravo" 2>&1 >/dev/null)" "busy says why"
assert_eq "$_prof" "$(uci -q get gatygo.main.profile)" "the profile is left alone"
assert_eq "" "$(cat "$GATYGO_INIT_LOG")" "and xray too"
kill "$_upd" 2>/dev/null; wait "$_upd" 2>/dev/null; rm -rf "$GATYGO_RUN/update.lock"
# after a delete (a stale page still offers the countries): nothing written
_sub=$(uci get gatygo.main.sub_url); uci delete gatygo.main.sub_url
mv "$GATYGO_STATE/last-update.env" "$tmp/lu.keep"
assert_exit 1 "select without a subscription fails" sh "$CLI" select "📍 Bravo"
assert_eq "$_prof" "$(uci -q get gatygo.main.profile)" "no profile written over the defaults"
assert_exit 1 "no result written into the wiped state" test -e "$GATYGO_STATE/last-update.env"
uci set gatygo.main.sub_url="$_sub"; mv "$tmp/lu.keep" "$GATYGO_STATE/last-update.env"

# --- a switch keeps the update's outcome: a failed update stays failed and its time stays its own;
#     the switch has a record of its own until the next update applies the saved country again
uci set gatygo.main.sub_url=http://127.0.0.1:8789/sub-broken
gatygo_update 2>>"$tmp/stderr.log"
uci set gatygo.main.sub_url="$_sub"
_t0=$(_last TIME)
assert_eq "null" "$(sh "$CLI" status | jq -c .last_select)" "no switch yet: nothing to show"
sleep 1
assert_exit 0 "a switch after a failed update goes through" sh "$CLI" select "📍 Bravo"
assert_eq "error fetch_failed $_t0" "$(_last RESULT) $(_last CODE) $(_last TIME)" "the failed update stays as it was"
assert_eq "ok applied" "$(sh "$CLI" status | jq -r '"\(.last_select.result) \(.last_select.code)"')" "the switch reports its own result"
assert_eq "error fetch_failed" "$(sh "$CLI" status | jq -r '"\(.last_update.result) \(.last_update.code)"')" "status keeps the update's"
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "ok null" "$(_last RESULT) $(sh "$CLI" status | jq -c .last_select)" "the next update: the switch's result is done with"

# the flash is full: the country in use stays, in the settings too, and the page learns why
_p0=$(uci get gatygo.main.profile); full_flash "$tmp/ff"
PATH="$tmp/ff:$PATH" sh "$CLI" select "📍 Charlie" >/dev/null 2>>"$tmp/stderr.log"
assert_eq "1 $_p0 error write_failed 📍 Charlie" "$? $(uci get gatygo.main.profile) $(sh "$CLI" status | jq -r '.last_select | "\(.result) \(.code) \(.profile)"')" "a switch with a full flash"
rm -f "$GATYGO_RUN/last-select.env"; GATYGO_STATE=$GATYGO_RUN full_flash "$tmp/ff"
PATH="$tmp/ff:$PATH" sh "$CLI" select "📍 Charlie" >/dev/null 2>>"$tmp/stderr.log"; assert_eq "5 $_p0" "$? $(uci get gatygo.main.profile)" "/tmp fills up on the way: told as that"

# --- gatygo apply: the settings and the user's rules on the cached subscription, no download
mkdir -p "$GATYGO_RUN/update.lock"; sleep 30 & _upd=$!; echo "$_upd" > "$GATYGO_RUN/update.lock/pid"
assert_exit 2 "apply while an update runs: busy" sh "$CLI" apply
(sleep 2; kill "$_upd") &
assert_exit 0 "apply wait goes through once the update is over" sh "$CLI" apply wait
wait "$_upd" 2>/dev/null
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=rare.example'; uci set 'gatygo.@rule[0].to=direct'
_before=$(curl -fs http://127.0.0.1:8789/log | jq "[.[] | select(.path != \"/log\")] | length")
_lu=$(sha256sum < "$GATYGO_STATE/last-update.env")
assert_exit 0 "apply" sh "$CLI" apply
assert_eq "$_before" "$(curl -fs http://127.0.0.1:8789/log | jq "[.[] | select(.path != \"/log\")] | length")" "apply downloads nothing"
assert_eq "1" "$(jq '[.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))] | length' "$GATYGO_STATE/xray.json")" "the rule is in the installed config"
assert_eq "$_lu" "$(sha256sum < "$GATYGO_STATE/last-update.env")" "apply records no result of its own"
assert_exit 1 "nor a switch's" test -e "$GATYGO_RUN/last-select.env"
assert_exit 1 "a plain apply asks for no update" test -e "$GATYGO_RUN/update-wanted"
# the rebuild of a gatygo upgrade (the new version's own) asks for an update as well: the provider's
# answer was read by the old version, the new one may read more from it; the upgrade runs it after
assert_exit 0 "the upgrade's apply" env GATYGO_UPGRADE_RUN=1 sh "$CLI" apply
assert_exit 0 "the upgrade's apply asks for an update" test -e "$GATYGO_RUN/update-wanted"
rm -f "$GATYGO_RUN/update-wanted"
mv "$GATYGO_STATE/subscription.json" "$tmp/sub.keep"
assert_exit 1 "no cached subscription: apply fails" sh "$CLI" apply
assert_eq "1" "$(grep -c 'settings could not be applied to the cached subscription' "$SYSLOG_STUB_FILE")" "and says so in the log"
assert_exit 1 "the upgrade's failed apply" env GATYGO_UPGRADE_RUN=1 sh "$CLI" apply
assert_exit 1 "asks for no update: the upgrade rolls back" test -e "$GATYGO_RUN/update-wanted"
mv "$tmp/sub.keep" "$GATYGO_STATE/subscription.json"
_x=$(sha256sum < "$GATYGO_STATE/xray.json")
_sub=$(uci get gatygo.main.sub_url); uci delete gatygo.main.sub_url; uci delete 'gatygo.@rule[0]'
assert_exit 0 "apply without a link: nothing to do" sh "$CLI" apply
assert_eq "$_x" "$(sha256sum < "$GATYGO_STATE/xray.json")" "the config is left alone"
uci set gatygo.main.sub_url="$_sub"

# --- the provider moves the subscription; spare addresses when the link does not answer (lib/suburl.sh)
_urls() { _gatygo_env_get "$GATYGO_STATE/sub-urls.env" "$1"; }
_sub=$(uci get gatygo.main.sub_url)
P=http://127.0.0.1:8789
uci set gatygo.main.sub_url=$P/sub-move
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "an update with new-url succeeds"
assert_eq "$P/sub-moved" "$(uci get gatygo.main.sub_url)" "new-url: the link is the new address"
assert_eq "$P/sub-move" "$(_urls GATYGO_URLS_PREVIOUS)" "the old link is kept as the previous address"
assert_eq "$(_way)" "$(gatygo_way_saved "$P/sub-moved")" "the way that worked is kept for the new one"
_moved=$(_urls GATYGO_URLS_MOVED)
case $_moved in '' | *[!0-9]*) _t_bad "the move is noted with its time: '$_moved'" ;; *) _t_ok ;; esac
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the next update goes to the new address"
assert_eq "|$_moved" "$(_urls GATYGO_URLS_PREVIOUS)|$(_urls GATYGO_URLS_MOVED)" "it answered: the previous address goes, the move stays noted"

# a move to an address that does not answer: the previous one keeps the router updated
uci set gatygo.main.sub_url=$P/sub-movebroken
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$P/sub-broken" "$(uci get gatygo.main.sub_url)" "moved to a dead address"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the dead address: the update still succeeds"
assert_eq "ok" "$(_last RESULT)" "RESULT=ok from the previous address"
assert_eq "$P/sub-broken|$P/sub-movebroken" "$(uci get gatygo.main.sub_url)|$(_urls GATYGO_URLS_PREVIOUS)" "the link stays; the previous address is kept"
assert_eq "1" "$(grep -c 'subscription downloaded from the previous address' "$SYSLOG_STUB_FILE")" "the log says where it came from"

# the fallback-url of the last good answer, when the link does not answer
uci set gatygo.main.sub_url=$P/sub-fallback
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$P/sub" "$(_urls GATYGO_URLS_FALLBACK)" "fallback-url kept"
printf "GATYGO_URLS_FOR='http://127.0.0.1:1/sub'\nGATYGO_URLS_FALLBACK='$P/sub'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
uci set gatygo.main.sub_url=http://127.0.0.1:1/sub
_fb0=$(grep -c 'subscription downloaded from the fallback address' "$SYSLOG_STUB_FILE")
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the link does not answer: the fallback does"
assert_eq "http://127.0.0.1:1/sub" "$(uci get gatygo.main.sub_url)" "the link is not replaced by the fallback"
assert_eq "$((_fb0 + 1))" "$(grep -c 'subscription downloaded from the fallback address' "$SYSLOG_STUB_FILE")" "the log says where it came from"

# a link changed by hand: the spares kept for another link are not tried
printf "GATYGO_URLS_FOR='http://127.0.0.1:9/x'\nGATYGO_URLS_FALLBACK='$P/sub'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "another link's fallback is not used"
assert_eq "fetch_failed" "$(_last CODE)" "CODE=fetch_failed"

# a spare gets one try: an outage does not hold the update (and the page) for long
printf "GATYGO_URLS_FOR='http://127.0.0.1:1/sub'\nGATYGO_URLS_FALLBACK='$P/sub-broken'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
uci set gatygo.main.sub_url=http://127.0.0.1:1/sub
_b0=$(curl -fs $P/log | jq '[.[] | select(.path == "/sub-broken")] | length')
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "the link and the fallback fail"
assert_eq "3" "$(( $(curl -fs $P/log | jq '[.[] | select(.path == "/sub-broken")] | length') - _b0 ))" "the fallback is asked in three ways (gatygo's name, the saved mixed one, one more), without retries"

# a failed update moves nothing
uci set gatygo.main.sub_url=$P/sub-move-maxdev
_u0=$(sha256sum < "$GATYGO_STATE/sub-urls.env")
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "device limit with new-url -> error"
assert_eq "$P/sub-move-maxdev" "$(uci get gatygo.main.sub_url)" "the link stays"
assert_eq "$_u0" "$(sha256sum < "$GATYGO_STATE/sub-urls.env")" "and the spares too"

# new-domain sent on every answer: one move
uci set gatygo.main.sub_url=$P/sub-domain
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "http://localhost:8789/sub-domain" "$(uci get gatygo.main.sub_url)" "new-domain: the host changes"
_moved=$(_urls GATYGO_URLS_MOVED); _n=$(grep -c 'moved the subscription to a new address' "$SYSLOG_STUB_FILE")
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the new host answers"
assert_eq "http://localhost:8789/sub-domain $_moved $_n" "$(uci get gatygo.main.sub_url) $(_urls GATYGO_URLS_MOVED) $(grep -c 'moved the subscription to a new address' "$SYSLOG_STUB_FILE")" "the same new-domain again: no second move"

# bad addresses are ignored
uci set gatygo.main.sub_url=$P/sub-badmove
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "bad new-url and new-domain: the update succeeds"
assert_eq "$P/sub-badmove" "$(uci get gatygo.main.sub_url)" "the link stays"
assert_eq "1" "$(grep -c 'ignored new-url' "$SYSLOG_STUB_FILE")" "the log says why (new-domain is not looked at when new-url is there)"
uci set gatygo.main.sub_url="$_sub"

# --- the ways of asking for the subscription (lib/fetch.sh), against servers that give Xray JSON
# to different requests (tests/mock/sub_server.py)
uci set gatygo.main.sub_url=$M/sub; uci set gatygo.main.profile=""
gatygo_update 2>>"$tmp/stderr.log"
printf "GATYGO_WAY='v2rayn'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' http://127.0.0.1:9/x | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "/sub gatygo/dev;/sub $MX" "$(_asked)" "another link: the saved way is not used"
uci set gatygo.main.user_agent=Happ/3.0.0
_mark; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "/sub gatygo/dev;/sub $MX" "$(_asked)" "a user_agent left in UCI is ignored"
assert_eq "Happ/3.0.0" "$(uci get gatygo.main.user_agent)" "and stays there (an older version reads it after a rollback)"
uci delete gatygo.main.user_agent

uci set gatygo.main.sub_url=$M/sub-closed
_e0=$(grep -c '\[error\] fetch: HTTP 403' "$SYSLOG_STUB_FILE")
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "/json closed, only an exact name: the update succeeds"
assert_eq "$_e0" "$(grep -c '\[error\] fetch: HTTP 403' "$SYSLOG_STUB_FILE")" "a closed /json is not logged as an error"
assert_eq "/sub-closed gatygo/dev;/sub-closed $MX;/sub-closed/json $MX;/sub-closed Happ/3.0.0" "$(_asked)" "the ways in turn until one works"
assert_eq "happ" "$(_way)" "and that one is kept"
assert_eq "1" "$(grep -c '\[info\] subscription: the panel gives a Xray JSON list to the happ request$' "$SYSLOG_STUB_FILE")" "the log says which way works now"
_mark; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "/sub-closed gatygo/dev;/sub-closed Happ/3.0.0" "$(_asked)" "the next update: gatygo's name, then the saved one"
assert_eq "1" "$(grep -c '\[info\] subscription: the panel gives a Xray JSON list to the happ request$' "$SYSLOG_STUB_FILE")" "the same way again: no second log line"

uci set gatygo.main.sub_url=$M/sub-own
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a server with a rule for gatygo's name"
assert_eq "/sub-own gatygo/dev" "$(_asked)" "gatygo's own name is asked first"
assert_eq "gatygo" "$(_way)" "gatygo's own name is kept"

uci set gatygo.main.sub_url=$M/sub
printf "GATYGO_WAY='mixed-json'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' "$M/sub" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a saved /json way"
assert_eq "/sub gatygo/dev;/sub/json $MX" "$(_asked)" "gatygo's name, then straight to the saved /json"

_xr=$(sha256sum < "$GATYGO_STATE/xray.json")
uci set gatygo.main.sub_url=$M/sub-refuse
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "a server that refuses gatygo's name"
assert_eq "/sub-refuse gatygo/dev;/sub-refuse $MX;/sub-refuse/json $MX;/sub-refuse Happ/3.0.0;/sub-refuse v2rayNG/1.10.5;/sub-refuse v2rayN/7.13.2;/sub-refuse Streisand/1.6.40" "$(_asked)" "a refusal of gatygo's name: the other names follow"
assert_eq "not_recognised" "$(_last CODE)" "CODE=not_recognised"
assert_eq "the panel answered, but none of the ways gatygo asks gave a Xray JSON list or links it can use; keeping the current config" "$(_last MESSAGE)" "the message says so"
assert_eq "$_xr" "$(sha256sum < "$GATYGO_STATE/xray.json")" "the config is untouched"

uci set gatygo.main.sub_url=$M/sub-never
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "a server that never gives Xray JSON"
assert_eq "7 /sub-never Streisand/1.6.40" "$(curl -fs $M/log | jq -r --argjson m "$_m" '[.[$m:][] | select(.path | startswith("/sub"))] | "\(length) \(.[-1].path) \(.[-1].headers["user-agent"])"')" "every way is tried once"
assert_eq "not_recognised" "$(_last CODE)" "CODE=not_recognised"

uci set gatygo.main.sub_url=$M/sub-maxdev
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "device limit"
assert_eq "/sub-maxdev gatygo/dev;/sub-maxdev $MX|device_limit" "$(_asked)|$(_last CODE)" "the device limit stops at the first answer that has it"

uci set gatygo.main.sub_url=$M/sub-broken
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "HTTP 500 and no spares"
# (curl itself retries a 500 on the link's first request)
assert_eq "/sub-broken $MX;/sub-broken gatygo/dev|fetch_failed" "$(_asked | tr ';' '\n' | sort -u | tr '\n' ';' | sed 's/;$//')|$(_last CODE)" "the link's refusal: gatygo's name, then the mixed one, nothing more"
case $(_last MESSAGE) in *"HTTP 500"*) _t_ok ;; *) _t_bad "the message has the link's status: $(_last MESSAGE)" ;; esac

# an expired subscription: the message has the main way's status, not that of gatygo's name
uci set gatygo.main.sub_url=$M/sub-expired
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "an expired subscription"
case $(_last MESSAGE) in *"HTTP 403"*) _t_ok ;; *) _t_bad "the message has the mixed request's status: $(_last MESSAGE)" ;; esac

# a server that drops the connection to gatygo's name is no dead address
uci set gatygo.main.sub_url=$M/sub-dropown; rm -f "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "gatygo's name dropped: the update goes on"
assert_eq "/sub-dropown gatygo/dev;/sub-dropown $MX|mixed" "$(_asked)|$(_way)" "and the mixed name gets it"

# a server that refuses gatygo's name and gives the mixed one Xray JSON
uci set gatygo.main.sub_url=$M/sub-refuseown; rm -f "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "gatygo's name refused: the update goes on"
assert_eq "/sub-refuseown gatygo/dev;/sub-refuseown $MX|mixed" "$(_asked)|$(_way)" "and the mixed name gets it"

# a 200 to gatygo's name is no answer of the address: a refusal of the main request is the
# link's failure (fetch_failed with its status), and the spares are still tried
uci set gatygo.main.sub_url=$M/sub-probeok; rm -f "$GATYGO_STATE/sub-way.env" "$GATYGO_STATE/sub-urls.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "gatygo's name answered, the main request refused"
assert_eq "fetch_failed" "$(_last CODE)" "CODE=fetch_failed, not not_recognised"
case $(_last MESSAGE) in *"HTTP 403"*) _t_ok ;; *) _t_bad "the message has the main request's status: $(_last MESSAGE)" ;; esac
printf "GATYGO_URLS_FOR='$M/sub-probeok'\nGATYGO_URLS_FALLBACK='$M/sub'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the same, with a spare: the spare gives it"
rm -f "$GATYGO_STATE/sub-urls.env"

# a saved way that gets a refusal is forgotten: no other name after it in this update, the next one starts over
uci set gatygo.main.sub_url=$M/sub-picky
printf "GATYGO_WAY='v2rayn'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' "$M/sub-picky" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "the saved name refused"
assert_eq "/sub-picky gatygo/dev;/sub-picky v2rayN/7.13.2" "$(_asked)" "gatygo's name, then the saved one, refused"
assert_exit 1 "the refused way is forgotten" test -e "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the next update"
assert_eq "/sub-picky gatygo/dev;/sub-picky $MX|mixed" "$(_asked)|$(_way)" "starts over with gatygo's name"

# a /json that drops the connection is passed over like a closed one
uci set gatygo.main.sub_url=$M/sub-jsondrop; rm -f "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "/json without an answer"
assert_eq "/sub-jsondrop gatygo/dev;/sub-jsondrop $MX;/sub-jsondrop/json $MX;/sub-jsondrop Happ/3.0.0" "$(_asked)" "the other names are still tried"

# the status in fetch_failed is the link's own, not that of a /json that is not there
uci set gatygo.main.sub_url=$M/sub-gone
printf "GATYGO_WAY='mixed-json'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' "$M/sub-gone" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "/json 404, the link 403"
assert_eq "/sub-gone gatygo/dev;/sub-gone/json $MX;/sub-gone $MX|fetch_failed" "$(_asked)|$(_last CODE)" "fetch_failed after gatygo's name, /json and the link"
case $(_last MESSAGE) in *"HTTP 403"*) _t_ok ;; *) _t_bad "the link's status in the message: $(_last MESSAGE)" ;; esac

# a saved way that answers, but not with Xray JSON: the rest follow, without it
uci set gatygo.main.sub_url=$M/sub
printf "GATYGO_WAY='gatygo'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' "$M/sub" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a saved way that no longer gives Xray JSON"
assert_eq "/sub gatygo/dev;/sub $MX|mixed" "$(_asked)|$(_way)" "the others follow, the saved one is not asked twice"

# --- a message in place of the subscription: Xray JSON whose servers are none (a provider that does
# not serve gatygo's name). It is no subscription: the next name is asked; a message to every name is a refusal
_names0=${NSLOOKUP_STUB_FILE:-}
export NSLOOKUP_STUB_FILE="$tmp/names"
printf 'one.example.com 192.0.2.10\nstub.example.com 192.0.2.11\n' > "$NSLOOKUP_STUB_FILE"
_to() { uci set gatygo.main.sub_url="$M/$1"; rm -f "$GATYGO_STATE/sub-way.env"; _mark; gatygo_update 2>>"$tmp/stderr.log"; }
uci set gatygo.main.profile=''
_to sub-stub; assert_eq "0" "$?" "a message to gatygo's name: the update succeeds"
assert_eq "/sub-stub gatygo/dev;/sub-stub $MX|mixed" "$(_asked)|$(_way)" "the next name gets the subscription"
assert_eq "ok 22" "$(_last RESULT) $(jq length "$GATYGO_STATE/subscription.json")" "the countries, not the message"
_to sub-stubexact; assert_eq "0 happ" "$? $(_way)" "a message to every name but one: that one is found"
# gatygo's name was kept by a version that took the message for a subscription
uci set gatygo.main.sub_url=$M/sub-stub
printf "GATYGO_WAY='gatygo'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' "$M/sub-stub" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0 mixed" "$? $(_way)" "gatygo's name saved: the next one all the same"
_to sub-stuball; assert_eq "1" "$?" "a message to every name"
assert_eq "7" "$(_asked | tr ';' '\n' | grep -c .)" "every way is asked once"
assert_eq "error provider_message" "$(_last RESULT) $(_last CODE)" "CODE=provider_message"
assert_eq "Your plan has ended" "$(_last TEXT)" "what the provider says is kept for the page"
assert_eq "" "$(cd "$GATYGO_STATE" && ls xray.json subscription.json profile 2>/dev/null)" "the config, the countries and the profile in use go"
assert_eq '{"code":"provider_message","rows":["Your plan has ended"],"first":false}' "$(cat "$GATYGO_STATE/refused.json")" "the refusal is kept with its rows"
assert_eq "5 5" "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_USERINFO_DOWNLOAD) $(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_USERINFO_TOTAL)" "the traffic and the notices that came with it are the page's"
assert_eq "$(printf '%s' "$M/sub-stuball" | sha256sum | cut -d' ' -f1) -rw-------" "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_HEADERS_FOR) $(ls -l "$GATYGO_STATE/headers.env" | cut -c1-10)" "noted as this link's, 0600"
assert_eq "provider_message Your plan has ended" "$(sh "$CLI" status | jq -r '"\(.last_update.code) \(.last_update.text)"')" "the status has it"
_to sub-stubrefuse; assert_eq "1 provider_message" "$? $(_last CODE)" "a message to gatygo's name, a refusal to the next: the message is the answer"
assert_eq "/sub-stubrefuse gatygo/dev;/sub-stubrefuse $MX" "$(_asked)" "and no other name after the refusal"
assert_eq "App not supported / Install <b>Another</b> app" "$(_last TEXT)" "as the provider wrote it"
assert_eq "provider_message" "$(jq -r .code "$GATYGO_STATE/refused.json")" "the refusal there was stays in force"
_to sub; assert_eq "ok " "$(_last RESULT) $(_last TEXT)" "a good update: no text is left"
# one server to gatygo's name: a message on a server that has an address, or all there is. One more name tells
_to sub-stubreal; assert_eq "0 mixed 22" "$? $(_way) $(jq length "$GATYGO_STATE/subscription.json")" "one server to gatygo's name, many to the next: the many"
_to sub-one; assert_eq "0 gatygo 1" "$? $(_way) $(jq length "$GATYGO_STATE/subscription.json")" "one server to both names: it is the subscription"
assert_eq "/sub-one gatygo/dev;/sub-one $MX" "$(_asked)" "after one more request"
_to sub-oneown; assert_eq "0 gatygo 1" "$? $(_way) $(jq length "$GATYGO_STATE/subscription.json")" "one server to gatygo's name, nothing to the next: it is the subscription"
assert_eq "/sub-oneown gatygo/dev;/sub-oneown $MX" "$(_asked)" "after one more request too"
assert_eq "Example VPN" "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_PROFILE_TITLE)" "with the headers of its own answer"

# --- the provider refuses: the old servers are not used any more, xray stops, and the VPN comes back by
# itself with the servers. The init script here notes what it is called with
printf '#!/bin/sh\n[ "$1" = running ] || echo "$1 self=${GATYGO_SELF_START:-} asked=${GATYGO_REFUSED:-}" >> %s\n[ "$1" != running ]\n' "$tmp/refused.log" > "$tmp/refused-init"; chmod +x "$tmp/refused-init"
_init0=$GATYGO_INIT; GATYGO_INIT=$tmp/refused-init
# _answers BODY HEADER... — what /sub-file gives to every name
_answers() { printf '%s' "$1" > "$tmp/geo-src/sub.body"; shift; printf '%s\n' "$@" > "$tmp/geo-src/sub.headers"; }
_row() { jq -nc --arg r "$1" '{remarks: $r, outbounds: [{tag: "proxy", protocol: "vless", settings: {vnext: [{address: "0.0.0.0", port: 1, users: [{id: "00000000-0000-0000-0000-000000000000"}]}]}}]}'; }
_calls() { tr '\n' ';' < "$tmp/refused.log"; : > "$tmp/refused.log"; }
_refused() { sh "$CLI" status | jq -c .refused; }
_h() { _gatygo_env_get "$GATYGO_STATE/headers.env" "GATYGO_$1"; }
_up() { sh "$CLI" update 2>>"$tmp/stderr.log"; }
_page='<html>not a subscription</html>' _traffic='subscription-userinfo: upload=1; download=2; total=3; expire=4102444800'
uci set gatygo.main.profile="📍 Bravo"; _to sub; _calls >/dev/null; rm -f "$GATYGO_RUN/stopped" "$GATYGO_RUN/refused"
assert_eq "null" "$(_refused)" "status: nothing is refused"
# the limit beside real servers: a refusal, their names are the rows, all of them
_to sub-maxdev; assert_eq "1 device_limit start self=1 asked=1;" "$? $(_last CODE) $(_calls)" "the device limit: the init script is told to take xray down"
assert_eq "device_limit 22 false" "$(_refused | jq -r '"\(.code) \(.rows | length) \(.block)"')" "status: the refusal with every name"
assert_eq "[] " "$(sh "$CLI" status | jq -r '"\(.profiles) \(.profile_used)"')" "no countries, none in use"
assert_eq "📍 Bravo" "$(uci get gatygo.main.profile)" "the saved country is the user's"
assert_eq "-rw-------" "$(ls -l "$GATYGO_STATE/refused.json" | cut -c1-10)" "refused.json is 0600"
# it goes on: nothing is done twice, nothing written again
echo block > "$GATYGO_RUN/refused"; touch -d '2026-01-01 00:00:00' "$GATYGO_STATE/refused.json" "$GATYGO_STATE/headers.env"
export GATYGO_CRONTAB="$tmp/refused.cron" GATYGO_CRON_INIT=/src/tests/stubs/cron-init
_up; assert_eq "1 " "$? $(_calls)" "the same refusal again: the init script is not called"
assert_eq "2026-01-01" "$(date -r "$GATYGO_STATE/refused.json" +%Y-%m-%d)" "the flash is not written"
assert_eq "2026-01-01" "$(date -r "$GATYGO_STATE/headers.env" +%Y-%m-%d)" "nor with the same headers"
assert_eq "0 */3 * * * /usr/bin/gatygo update # gatygo" "$(cat "$GATYGO_CRONTAB")" "the cron line follows the provider's interval"
assert_eq "true true" "$(sh "$CLI" status | jq -r '"\(.refused.block) \(.next_update != null)"')" "status: the home network is closed, the updates go on"
# no old config back, no crash
: > "$GATYGO_INIT_LOG"
assert_exit 0 "apply during a refusal: nothing to do" sh "$CLI" apply
assert_exit 1 "no config from it" test -e "$GATYGO_STATE/xray.json"
assert_eq "device_limit" "$(_last CODE)" "the update's result stays"
uci set gatygo.main.update_interval=off; sh "$CLI" apply; assert_eq "device_limit" "$(_last CODE)" "with updates only by hand too"
_mark; sh "$CLI" update settings; assert_eq "0 " "$? $(_asked)" "Save & Apply with nothing of the subscription's changed does not ask the provider then"
uci delete gatygo.main.update_interval
assert_exit 1 "a country cannot be chosen" sh "$CLI" select "📍 Alpha"
assert_eq "📍 Bravo refused" "$(uci get gatygo.main.profile) $(sh "$CLI" status | jq -r .last_select.code)" "the saved one stays"
assert_eq '[]' "$(sh "$CLI" ping | jq -c .profiles)" "ping: nothing to measure"
assert_eq 'false false none false []' "$(sh "$CLI" check | jq .available) $(sh "$CLI" route example.com | jq .available) $(sh "$CLI" routing | jq -r .mode) $(sh "$CLI" nodes | jq .api) $(sh "$CLI" nodes | jq -c .nodes)" "check, route, routing, nodes"
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=rare.example'; uci set 'gatygo.@rule[0].to=direct'
assert_eq 'false false 1' "$(sh "$CLI" rules | jq -r '"\(.available) \(.pending) \(.rules | length)"')" "rules: saved, nothing is on its way"
uci delete 'gatygo.@rule[0]'
assert_exit 0 "relay-check" sh "$CLI" relay-check
# an ordinary failure during it: the refusal stays
uci set gatygo.main.sub_url=$M/sub-broken; _up; assert_eq "1 fetch_failed device_limit" "$? $(_last CODE) $(_refused | jq -r .code)" "no answer: still refused"
# servers again
_calls >/dev/null; _to sub; _up; assert_eq "0 start self=1 asked=;" "$? $(_calls)" "servers again: the VPN is started by itself"
assert_eq "null 22 📍 Bravo" "$(_refused) $(sh "$CLI" status | jq -r '"\(.profiles | length) \(.profile_used)"')" "with the saved country"
rm -f "$GATYGO_RUN/refused"; _up; assert_eq "" "$(_calls)" "once"
# the VPN is stopped by hand: nothing is closed or started, then or after
touch "$GATYGO_RUN/stopped"; _to sub-maxdev; _up; assert_eq "device_limit false " "$(_refused | jq -r '"\(.code) \(.block)"') $(_calls)" "stopped: the refusal is noted, no more"
_to sub; _up; assert_eq "null " "$(_refused) $(_calls)" "servers again: still stopped"
rm -f "$GATYGO_RUN/stopped"
# an update the init script runs itself (a start without a config): the start does the rest
export GATYGO_STARTING=1; _to sub-maxdev; assert_eq "device_limit " "$(_refused | jq -r .code) $(_calls)" "inside a start: no second one"; unset GATYGO_STARTING
# the limit without rows; what its answer says of the traffic is the page's
_to sub; _calls >/dev/null; _answers "$_page" 'x-hwid-max-devices-reached: true' "$_traffic"
_to sub-file; assert_eq '{"code":"device_limit","rows":[],"first":false,"block":false}' "$(_refused)" "the limit and no rows: an empty list"
assert_eq "1 2 3 4102444800" "$(_h USERINFO_UPLOAD) $(_h USERINFO_DOWNLOAD) $(_h USERINFO_TOTAL) $(_h USERINFO_EXPIRE)" "the traffic and the term of this answer"
# every row, in order, on one line each and of a bounded length
_answers "$(for _i in 1 2 3 4 5 6; do _row "row $_i"; done | jq -sc --arg long "$(printf 'x%.0s' $(seq 1 300))" '.[1].remarks = "two\nlines" | .[5].remarks = $long')" 'x-hwid-max-devices-reached: true'
_to sub-file; assert_eq '["row 1","two lines","row 3","row 4","row 5"] 200' "$(_refused | jq -c '.rows[:5]') $(_refused | jq '.rows[5] | length')" "all the rows, not five"
_answers "$(printf 'vless://%s@0.0.0.0:1#Limit%%20reached\nvless://%s@relay-1.example.com:443?security=none#Alpha\n' 00000000-0000-0000-0000-000000000000 11111111-1111-1111-1111-111111111111)" 'x-hwid-max-devices-reached: true'
_to sub-file; assert_eq '["Limit reached","Alpha"]' "$(_refused | jq -c .rows)" "links alike: the messages and the servers"
# the provider needs the device ID
_to sub; _answers "$_page" 'x-hwid-not-supported: true' "$_traffic"
_to sub-file; assert_eq '1 hwid_required {"code":"hwid_required","rows":[],"first":false,"block":false} 2' "$? $(_last CODE) $(_refused) $(_h USERINFO_DOWNLOAD)" "x-hwid-not-supported and no servers: a refusal"
_answers "[$(_row 'Turn the device ID on')]" 'x-hwid-not-supported: true'
_to sub-file; assert_eq 'provider_message ["Turn the device ID on"]' "$(_last CODE) $(_refused | jq -c .rows)" "with a message: the message"
_answers "$(cat "$FIXTURES/subscription.json")" 'x-hwid-not-supported: true'
_to sub-file; assert_eq "0 null" "$? $(_refused)" "with servers: no refusal"
# first: nothing was set up when the refusal came (the page shows the form then). It stays what it was while
# the refusal goes on
_first() { echo "$(_refused | jq -r '"\(.code) \(.first)"')"; }
_unset() { rm -f "$GATYGO_STATE/xray.json" "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/profile" "$GATYGO_STATE/refused.json"; }
_unset; _answers "$_page" 'x-hwid-max-devices-reached: true'; _to sub-file; assert_eq "device_limit true" "$(_first)" "the first setup is refused"
_up; assert_eq "device_limit true" "$(_first)" "and again"
_answers "$_page" 'x-hwid-not-supported: true'; _up; assert_eq "hwid_required true" "$(_first)" "for another reason"
_to sub-stuball; assert_eq "provider_message true" "$(_first)" "by another link"
_to sub; assert_eq "null" "$(_refused)" "servers: no refusal"
_to sub-stuball; assert_eq "provider_message false" "$(_first)" "a working setup is refused"
_up; assert_eq "provider_message false" "$(_first)" "and again"
echo '{"code":"device_limit","rows":["A"]}' > "$GATYGO_STATE/refused.json"; assert_eq "device_limit false" "$(_first)" "a refused.json without the key"
_up; assert_eq "provider_message false" "$(_first)" "and the next refusal over it"
# gatygo's own name alone gets the message, or the wish for the device ID: no refusal, the servers stay
# whatever the other names' requests end with
_to sub; _calls >/dev/null
_st() { sha256sum < "$GATYGO_STATE/xray.json"; sha256sum < "$GATYGO_STATE/subscription.json"; }
_s0=$(_st)
_own() { echo "$1" > "$tmp/geo-src/sub.rest"; uci set gatygo.main.sub_url=$M/sub-ownfile; _way_own; _up; echo "$(_last CODE)|$(_last TEXT)|$(_refused)|$(_calls)|$([ "$(_st)" = "$_s0" ] && echo same)"; }
_way_own() { rm -f "$GATYGO_STATE/sub-way.env"; }
for _w in new saved; do
    [ "$_w" = new ] || _way_own() { printf "GATYGO_WAY='gatygo'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' "$M/sub-ownfile" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"; }
    _answers "[$(_row 'App not supported')]" 'x-hwid-not-supported: true'
    for _r in drop 502 429; do assert_eq "fetch_failed||null||same" "$(_own $_r)" "a message to gatygo's name ($_w), $_r to the rest: an outage"; done
    assert_eq "not_recognised||null||same" "$(_own page)" "a message to gatygo's name ($_w), a web page to the rest: not recognised"
    assert_eq "provider_message|App not supported|null||same" "$(_own 403)" "a message to gatygo's name ($_w), 403 to the rest: it is told, nothing goes"
    _answers "$_page" 'x-hwid-not-supported: true'
    for _r in drop 502 429 403; do assert_eq "fetch_failed||null||same" "$(_own $_r)" "the device ID wanted of gatygo's name ($_w), $_r to the rest: no refusal"; done
    assert_eq "not_recognised||null||same" "$(_own page)" "the device ID wanted of gatygo's name ($_w), a web page to the rest"
done
case $(_own 502; _last MESSAGE) in *"HTTP 502"*) _t_ok ;; *) _t_bad "the message has the main request's status: $(_last MESSAGE)" ;; esac
echo drop > "$tmp/geo-src/sub.rest"; _way_own; _up; case $(_last MESSAGE) in *"HTTP none"*) _t_ok ;; *) _t_bad "none without an answer: $(_last MESSAGE)" ;; esac
_answers "$_page" 'x-hwid-max-devices-reached: true'; case $(_own drop) in 'device_limit||{"code":"device_limit"'*) _t_ok ;; *) _t_bad "the limit is of the device, not of the name: $(_last CODE)" ;; esac
_to sub; _calls >/dev/null; _answers "[$(_row 'Your plan has ended')]" "$_traffic"; _to sub-file
assert_eq 'provider_message ["Your plan has ended"] start self=1 asked=1;' "$(_last CODE) $(_refused | jq -c .rows) $(_calls)" "a message to every name is a refusal"
assert_eq "" "$(cd "$GATYGO_STATE" && ls xray.json subscription.json 2>/dev/null)" "the servers go"
# the way that brought the servers (sub-way.env) does not answer, or 5xx, 408, 429, and every other one gets the
# message: an outage of that way, however many updates it lasts; the way is kept, or the next update would be refused
# (curl's own retries, 5 s apart, are left out here)
mkdir -p "$tmp/once"; printf '#!/bin/sh\nexec /usr/bin/curl "$@" --retry 0\n' > "$tmp/once/curl"; chmod +x "$tmp/once/curl"
_path0=$PATH; PATH=$tmp/once:$PATH
# _lost WAY AGENT WHAT N — WAY, asked as AGENT, brought the servers and gets WHAT from now on: what N updates end with
# ($_then: what else changes then)
_lost() {
    rm -f "$GATYGO_STATE/refused.json"; echo "sub $2" > "$tmp/geo-src/sub.way"; uci set gatygo.main.sub_url=$M/sub-wayfile
    printf "GATYGO_WAY='%s'\nGATYGO_WAY_FOR='%s'\n" "$1" "$(printf '%s' "$M/sub-wayfile" | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
    _up; _s1=$(_st); [ "$(_last CODE) $(_way)" = "updated $1" ] || echo "no servers by $1"; _calls >/dev/null
    echo "$3 $2" > "$tmp/geo-src/sub.way"; eval "${_then:-}"
    for _i in $(seq 1 "$4"); do _up; printf '%s ' "$(_last CODE)"; done
    echo "$(_refused | jq -r '.code // "none"' 2>/dev/null)|$(_calls)|$(_way)|$([ "$(_st 2>/dev/null)" = "$_s1" ] && echo same)"
}
_answers "[$(_row 'App not supported')]" "$_traffic"
for _r in drop 502 503 408 429; do
    assert_eq "fetch_failed fetch_failed fetch_failed none||mixed-json|same" "$(_lost mixed-json json $_r 3)" "/json brought the servers, $_r now, a message to the rest: an outage each time"
done
case $(_last MESSAGE) in *"HTTP 429"*) _t_ok ;; *) _t_bad "with the status of that way: $(_last MESSAGE)" ;; esac
for _r in drop 502 429; do
    assert_eq "fetch_failed fetch_failed none||gatygo|same" "$(_lost gatygo gatygo/ $_r 2)" "the same for gatygo's own name, $_r"
    assert_eq "fetch_failed fetch_failed none||mixed|same" "$(_lost mixed 'Happ/3.0.0 (' $_r 2)" "the mixed one, $_r"
    assert_eq "fetch_failed fetch_failed none||v2rayn|same" "$(_lost v2rayn v2rayN/ $_r 2)" "and an app's, $_r"
done
_answers "$_page" 'x-hwid-not-supported: true'
assert_eq "fetch_failed fetch_failed none||mixed-json|same" "$(_lost mixed-json json 502 2)" "the device ID wanted of the rest: an outage too"
_answers "$_page" 'content-type: text/html'
assert_eq "fetch_failed fetch_failed none||mixed-json|same" "$(_lost mixed-json json 502 2)" "and a web page to the rest"
# a refusal all the same: that way is turned away, or gets the message too; the limit is the device's
_answers "[$(_row 'App not supported')]" "$_traffic"
for _r in 403 404; do assert_eq "provider_message provider_message|start self=1 asked=1;||" "$(_lost mixed-json json $_r 1)" "/json $_r, a message to the rest: a refusal"; done
assert_eq "provider_message provider_message|start self=1 asked=1;|mixed-json|" "$(_then=': > "$tmp/geo-src/sub.way"'; _lost mixed-json json 502 1)" "a message to /json too: a refusal"
_then="_answers page 'x-hwid-max-devices-reached: true'"
assert_eq "device_limit device_limit|start self=1 asked=1;|mixed-json|" "$(_lost mixed-json json 502 1)" "the device limit beside a /json that is out: at once"
# another way has the servers: they are taken, nothing waits for the one that is out
_answers "[$(_row 'App not supported')]" "$_traffic"; _then='echo "sub Happ/3.0.0 (" >> "$tmp/geo-src/sub.way"'
for _r in drop 502; do assert_eq "updated none||mixed|same" "$(_lost mixed-json json $_r 1)" "/json out ($_r), servers to the mixed name: they are taken"; done
assert_eq "updated none||mixed|same" "$(_lost v2rayn v2rayN/ 502 1)" "an app's name out, the same"
PATH=$_path0 _then=''
# the whole of it, a table: the saved way gets ANSWER, every other name gets the column's, three updates in a row.
# A cell: what is in use after each (K the servers there were, R refused, J a Xray JSON list from another name,
# 1 its one server, L links) and the way kept (= the same, - forgotten). The requests are stood in for, and so is
# all that comes after the download
_table() { (
    GATYGO_STATE=$tmp/table GATYGO_INIT=/none; mkdir -p "$GATYGO_STATE" "$tmp/tb"; cd "$tmp/tb" || exit
    uci set gatygo.main.sub_url=http://link.example/s
    _for=$(printf http://link.example/s | sha256sum | cut -d' ' -f1)
    _srv() { jq -nc --arg r "$1" --arg a "$2" '{remarks: $r, outbounds: [{tag: "proxy", protocol: "vless", settings: {vnext: [{address: $a, port: 443, users: [{id: "11111111-1111-1111-1111-111111111111"}]}]}}]}'; }
    echo "[$(_srv A 192.0.2.1),$(_srv B 192.0.2.2)]" > servers; echo "[$(_srv C 192.0.2.3),$(_srv D 192.0.2.4)]" > json
    echo "[$(_srv 'App not supported' 192.0.2.9)]" > one; echo "[$(_row 'App not supported')]" > message
    printf 'vless://11111111-1111-1111-1111-111111111111@192.0.2.%s:443?security=none#L%s\n' 5 5 6 6 > links; head -n 1 links > onelink; echo "$_page" > page; cp json limit; cp page wants; cp page always
    printf 'HTTP/1.1 200 OK\r\n\r\n' > hdr; printf 'HTTP/1.1 200 OK\r\nx-hwid-max-devices-reached: true\r\n\r\n' > hdr.limit
    printf 'HTTP/1.1 200 OK\r\nx-hwid-not-supported: true\r\n\r\n' > hdr.wants; printf 'HTTP/1.1 200 OK\r\nsubscription-always-hwid-enable: 1\r\n\r\n' > hdr.always
    # $_w gets $_a, the others $_o ($_og, if set: gatygo's own name); at the spare address, if any, $_sa and $_so
    _og=''
    gatygo_fetch() {
        _x=$_o _y=$_so; [ "$_og:$2" != "$_og:$(gatygo_way_ua gatygo)" ] || _x=${_og:-$_o}; [ "$1 $2" != "$(gatygo_way_url "$_w" "${1%/json}") $(gatygo_way_ua "$_w")" ] || _x=$_a _y=$_sa
        case $1 in *//spare.*) _x=$_y ;; esac
        case $_x in drop) return 2 ;; full) return 3 ;; [2-5]??) echo "$_x"; return 1 ;; esac
        cp "$_x" "$4"; if [ -f "hdr.$_x" ]; then cp "hdr.$_x" "$5"; else cp hdr "$5"; fi; echo 200
    }
    gatygo_core_ensure() { :; }; gatygo_routing_receive() { :; }; gatygo_fetched_note() { :; }; gatygo_suburl_record() { :; }; gatygo_relay_moved() { return 1; }
    gatygo_suburl_spares() { [ -z "$_sa" ] || echo "fallback http://spare.example/s"; }
    _gatygo_update_geo() { _gatygo_geo_ok=0 _gatygo_geo_dl=0 _gatygo_geo_fail=0 _gatygo_own='' _gatygo_rec='' _gatygo_urls='' _gatygo_had='' _gatygo_mark=''; }
    gatygo_apply_profile() { echo same > "$GATYGO_RUN/swap-result"; : > "$GATYGO_STATE/xray.json"; }
    gatygo_room() { [ "$_room" = 0 ]; }; _room=0
    gatygo_result() { _code=$2 _text=${6:-}; }; gatygo_log() { :; }
    _now=1800000000; date() { echo "$_now"; }
    # _set WAY [1]: it brought the servers (1: links)
    _set() {
        _w=$1; rm -f "$GATYGO_STATE"/*; : > "$GATYGO_STATE/xray.json"; cp servers "$GATYGO_STATE/subscription.json"
        gatygo_way_save "$_w" http://link.example/s "${2:-}"
    }
    _look() {
        if [ -f "$GATYGO_STATE/refused.json" ]; then printf R; return; fi
        for _f in servers:K json:J one:1; do ! cmp -s "${_f%:*}" "$GATYGO_STATE/subscription.json" || { printf %s "${_f#*:}"; return; }; done; printf L
    }
    _kept() { case $(_way) in "$_w") echo = ;; '') echo - ;; *) echo "$(_way)" ;; esac; }
    # _run WAY ANSWER OTHERS [SPARE'S ANSWER] [SPARE'S OTHERS]
    _run() { _set "$1"; _a=$2 _o=$3 _sa=${4:-} _so=${5:-}; for _i in 1 2 3; do _gatygo_update; _look; done; _kept; }
    "$@"
) 2>>"$tmp/stderr.log"; }
_rows() { while read -r _w1 _a1 _; do
    printf '%s %s' "$_w1" "$_a1"; for _o1 in message one links json limit; do printf ' %s' "$(_run "$_w1" "$_a1" $_o1)"; done; echo
done; }
cat > "$tmp/table.want" <<'EOF'
gatygo 502 KKK= KKK= KKK= JJJmixed RRR=
mixed 502 KKK= KKK= KKK= JJJgatygo RRR=
mixed-json 502 KKK= KKK= KKK= JJJgatygo RRR=
v2rayn 502 KKK= KKK= KKK= JJJgatygo RRR=
gatygo drop KKK= KKK= KKK= JJJmixed RRR=
mixed drop KKK= KKK= KKK= JJJgatygo RRR=
mixed-json drop KKK= KKK= KKK= JJJgatygo RRR=
v2rayn drop KKK= KKK= KKK= JJJgatygo RRR=
gatygo page KKK= KKK= KKK= JJJmixed RRR=
mixed page KKK= KKK= KKK= JJJgatygo RRR=
mixed-json page KKK= KKK= KKK= JJJgatygo RRR=
v2rayn page KKK= KKK= KKK= JJJgatygo RRR=
gatygo 403 RRR- 111mixed LLLmixed JJJmixed RRR-
mixed 403 KKK- K11gatygo LLLgatygo JJJgatygo RRR=
mixed-json 403 RRR- 111mixed LLLgatygo JJJgatygo RRR=
v2rayn 403 KRR- K11gatygo LLLgatygo JJJgatygo RRR=
gatygo message RRR= 111mixed LLLmixed JJJmixed RRR=
mixed message RRR= RRR= LLLgatygo JJJgatygo RRR=
mixed-json message RRR= RRR= LLLgatygo JJJgatygo RRR=
v2rayn message RRR= RRR= LLLgatygo JJJgatygo RRR=
gatygo limit RRR= RRR= RRR= RRR= RRR=
mixed limit RRR= RRR= RRR= JJJgatygo RRR=
mixed-json limit RRR= RRR= RRR= JJJgatygo RRR=
v2rayn limit RRR= RRR= RRR= JJJgatygo RRR=
EOF
_table _rows < "$tmp/table.want" > "$tmp/table.got"
while read -r _l; do _k="${_l% * * * * *}"; assert_eq "$_l" "$(grep "^$_k " "$tmp/table.got")" "$_k; the others get message one links json limit"; done < "$tmp/table.want"
# how long an outage is one: 3 days of updates that had another answer to pass over. _t DAYS [ANSWER] [HOURS]:
# an update so long after the first
_days() {
    _t() { _now=$((1800000000 + $1 * 86400 + ${3:-0} * 3600)); [ -z "${2:-}" ] || _a=$2; _gatygo_update; _look; }
    _note() { _gatygo_env_get "$GATYGO_STATE/sub-way.env" GATYGO_WAY_OUT; }
    _begin() { _set "$1" "${4:-}"; _a=$2 _o=$3 _sa='' _so=''; }
    _begin mixed-json 502 message; _t 0; _t 1; _t 2; _t 3; _t 4; _kept
    for _x1 in one links; do _begin gatygo drop $_x1; _t 0; _t 2; _t 3; _kept; done
    _begin mixed-json 502 message; _t 0; _t 2 servers; _t 2 502; _t 4; _t 5; echo " answered between"
    _begin mixed-json 502 message; _t 0; _o=page; _t 2 page; echo " a web page to all then: $_code, noted $(_note)"
    for _x1 in message one links; do _begin mixed-json page $_x1; _t 0; _t 2; printf ' %s ' $_code; _t 3; _kept; done
    for _x1 in gatygo mixed-json v2rayn; do _begin $_x1 page page; _t 0; _t 4; echo "$(_kept) a web page to all: $_code$(_note)"; done
    _begin mixed page links 1; _t 0; echo "$(_kept) links in use, a web page to their name, links to another"
    _begin mixed-json page wants; _t 0; echo " a web page, the device ID wanted of the others: $_code"
    for _x1 in wants always; do _begin mixed-json $_x1 message; _t 0; echo " a web page with a word on the device ID ($_x1): $_code"; done
    _begin mixed-json links message; _t 0; echo "$(_kept) links in place of the JSON"
    _begin mixed-json drop drop; _t 0; _o=message; _t 9; _t 11; _t 12; echo " nobody answered at first"
    _begin mixed-json 502 message; gatygo_way_out 2000000000; _t 0; _t 2; _t 3; echo " noted by a clock that was ahead"
    _begin mixed-json 502 message; GATYGO_SYSROOT=$tmp/tb/boot; mkdir -p boot/proc; echo "599.00 1.00" > boot/proc/uptime
    _t 0; printf '%s' "$(_note)"; gatygo_way_out 1; _t 0; echo "600.00 1.00" > boot/proc/uptime; _t 0; _t 3; echo " the clock right after a boot"
    _begin mixed-json 502 message; _t 0; _t 5; _t 5 '' 1; _t 5 '' 2; _t 7; _t 8; echo " two outages 5 days apart, no update between"
    _begin mixed-json 502 message; _t -400; _t 0; _t 0 '' 1; _t 0 '' 2; _t 2; _t 3; echo " noted by a clock that was behind"
    _begin mixed-json 502 message; _t -400; _t -400 '' 1; _t -400 '' 2; _t 0; _t 0 '' 1; _t 1; _t 3; echo " that was behind for some updates"
    _begin mixed-json 502 message; _t 0; _t 7; _t 14; echo " updates by hand, a week apart"
    _begin mixed-json 502 message; _t 0; _t 1; _o=502; _t 2; _t 4; _t 4 drop; _o=message; _t 5; _t 6; _t 7; echo " nobody answered between"
    _begin mixed-json 502 message; _t 0; _o=page; _t 1 page; _t 3 page; _o=message; _t 3 502 1; _t 5; _t 6; _t 7; echo " a web page to all between"
    _begin mixed-json 502 message; gatygo_way_out $((1800000000 - 86400)); _t 0; _t 1; _t 2; echo " noted by the version before, a day ago"
    _begin mixed-json 502 message; gatygo_way_out $((1800000000 - 864000)); _t 0; _t 2; _t 3; echo " noted by the version before, 10 days ago"
    # a saved app's name whose requests are dropped, gatygo's own is not known there
    _og=403
    for _x1 in mixed v2rayn; do _begin $_x1 drop json; _t 0; _kept; done
    _begin v2rayn drop links 1; _t 0; echo "$(_kept) an app's name dropped, links in use, links to another"
    _begin v2rayn drop message; _t 0; _t 2; _t 3; echo "$(_kept) an app's name dropped, a message to the others"
    _begin v2rayn drop drop; _og=drop; _t 0; _t 2; _t 4; _t 9; echo "$(_kept) the link is down for days"
    _og=403 _o=message; _t 9 '' 1; _t 9 '' 2; _t 11; printf ' '; _t 12 servers; echo "$(_kept) and comes back bit by bit"
    _og=''
    # the saved app's name is dropped at the link, the others get something there; a spare address has the servers
    for _x1 in mixed v2rayn; do for _x2 in message one links page; do for _x3 in json ''; do _x4=${_x3:+a json list at the}
        _begin $_x1 drop $_x2; _sa=$_x3 _so=${_x3:+$_x2} _x4=${_x4:-no}; _t 0; _t 0 '' 36; _t 0 '' 73; _t 0 '' 74; echo "$(_kept) $_x1 dropped, $_x2 to the others, $_x4 spare"
    done; done; done
    # (a spare without a list: then the other names at the link, for a list of several servers)
    _sp() { _begin v2rayn drop $1; _sa=$2 _so=$3; _t 0; _t 2; _t 3; echo "$(_kept) dropped, $1 to the others, at the spare $2 and $3"; }
    _og=403; _sp json 404 404; _sp json drop drop; _sp json message message; _sp one message message; _sp message 502 message; _sp limit drop drop; _og=''; _sp links message message
    # a message to the saved way itself, one made-up server to another name, as a link
    for _x1 in gatygo mixed mixed-json v2rayn; do _begin $_x1 message onelink; _t 0; echo " $_x1 gets a message, the others one link"; done
    _begin mixed-json 502 message; _t 0; _t 5; _o=502; _t 5 '' 12; _o=message; _t 10; _t 15; _t 16; _t 18; echo " three updates, after the link was down too"
    # /tmp is full: nothing is told by such an update, for however many days
    for _x1 in gatygo mixed mixed-json v2rayn; do _begin $_x1 full message; _t 0; _t 1; _t 2; _t 3; _t 4; echo "$(_kept) $_x1, no room for its answer: $_code|$_text|$(_note)"; done
    _begin mixed-json message full; _t 0; echo "$(_kept) no room for the answers to the others: $_code|$_text"
    _begin mixed-json message message; _room=1; _t 0; echo "$(_kept) a refusal, no room for what is made of it: $_code|$_text"; _room=0
    _begin mixed-json 502 message; _t 0; uci set gatygo.main.sub_url=http://new.example/s; _t 0 json; echo " a new link:$(_note)"
    uci set gatygo.main.sub_url=http://link.example/s
    echo "$(_begin mixed 502 links 1; _t 0; _kept) links in use, links from another name"
    echo "$(_run mixed-json 502 502 404 message) the link is out, a message at the spare, no /json there"
    echo "$(_run mixed-json drop drop 404 404) the link is out, the spare has nothing"
    echo "$(_run mixed-json 502 502 message message) the link is out, a message to that way at the spare"
    echo "$(_run gatygo one limit) one server to gatygo's name, the device limit to the next"
}
_table _days > "$tmp/days.got"
while read -r _l; do read -r _g <&3; assert_eq "$_l" "$_g" "an outage of the saved way: $_l"; done 3< "$tmp/days.got" <<'EOF'
KKKRR=
KK1mixed
KKLmixed
KKKKR answered between
KK a web page to all then: not_recognised, noted 0 0
KK fetch_failed R=
KK fetch_failed 1mixed
KK fetch_failed Lgatygo
KK= a web page to all: not_recognised
KK= a web page to all: not_recognised
KK= a web page to all: not_recognised
Lgatygo links in use, a web page to their name, links to another
K a web page, the device ID wanted of the others: fetch_failed
R a web page with a word on the device ID (wants): provider_message
R a web page with a word on the device ID (always): provider_message
L= links in place of the JSON
KKKR nobody answered at first
KKR noted by a clock that was ahead
KKKR the clock right after a boot
KKKKKR two outages 5 days apart, no update between
KKKKKR noted by a clock that was behind
KKKKKKR that was behind for some updates
KKR updates by hand, a week apart
KKKKKKKR nobody answered between
KKKKKKR a web page to all between
KKR noted by the version before, a day ago
KKR noted by the version before, 10 days ago
Jmixed-json
Jmixed
Lmixed an app's name dropped, links in use, links to another
KKK= an app's name dropped, a message to the others
KKKK= the link is down for days
KKK K= and comes back bit by bit
JJJJ= mixed dropped, message to the others, a json list at the spare
KKKK= mixed dropped, message to the others, no spare
JJJJ= mixed dropped, one to the others, a json list at the spare
KKKK= mixed dropped, one to the others, no spare
JJJJ= mixed dropped, links to the others, a json list at the spare
KKKK= mixed dropped, links to the others, no spare
JJJJ= mixed dropped, page to the others, a json list at the spare
KKKK= mixed dropped, page to the others, no spare
JJJJ= v2rayn dropped, message to the others, a json list at the spare
KKKK= v2rayn dropped, message to the others, no spare
JJJJ= v2rayn dropped, one to the others, a json list at the spare
KKKK= v2rayn dropped, one to the others, no spare
JJJJ= v2rayn dropped, links to the others, a json list at the spare
KKKK= v2rayn dropped, links to the others, no spare
JJJJ= v2rayn dropped, page to the others, a json list at the spare
KKKK= v2rayn dropped, page to the others, no spare
JJJmixed dropped, json to the others, at the spare 404 and 404
JJJmixed dropped, json to the others, at the spare drop and drop
JJJmixed dropped, json to the others, at the spare message and message
RRR= dropped, one to the others, at the spare message and message
KKR= dropped, message to the others, at the spare 502 and message
RRR= dropped, limit to the others, at the spare drop and drop
LLLgatygo dropped, links to the others, at the spare message and message
L gatygo gets a message, the others one link
R mixed gets a message, the others one link
R mixed-json gets a message, the others one link
R v2rayn gets a message, the others one link
KKKKKKR three updates, after the link was down too
KKKKK= gatygo, no room for its answer: write_failed|no_memory|
KKKKK= mixed, no room for its answer: write_failed|no_memory|
KKKKK= mixed-json, no room for its answer: write_failed|no_memory|
KKKKK= v2rayn, no room for its answer: write_failed|no_memory|
K= no room for the answers to the others: write_failed|no_memory
K= a refusal, no room for what is made of it: write_failed|no_memory
KJ a new link:
Lgatygo links in use, links from another name
KKK= the link is out, a message at the spare, no /json there
KKK= the link is out, the spare has nothing
RRR= the link is out, a message to that way at the spare
RRR= one server to gatygo's name, the device limit to the next
EOF
_to sub; _calls >/dev/null
# a refusal's answer without some of the headers: what it lacks stays, of the same link
_answers "$(cat "$FIXTURES/subscription.json")" 'profile-title: Example VPN' 'support-url: https://example.com/support' 'profile-update-interval: 3' 'announce: Hello' 'subscription-always-hwid-enable: 1'
_to sub-file; _answers "$_page" 'x-hwid-max-devices-reached: true' "$_traffic" 'profile-title: Another name'
_to sub-file; assert_eq "device_limit|Another name|https://example.com/support|3|Hello|2|1|1" \
    "$(_last CODE)|$(_h PROFILE_TITLE)|$(_h SUPPORT_URL)|$(_h UPDATE_INTERVAL)|$(_h ANNOUNCE)|$(_h USERINFO_DOWNLOAD)|$(_h HWID_MAX_DEVICES)|$(_h HWID_ALWAYS)" "the title, the support link, the interval stay; what it has replaces"
_answers "[$(_row Message)]" 'content-type: application/json'
_to sub-file; assert_eq "provider_message|0|Another name|1" "$(_last CODE)|$(_h HWID_MAX_DEVICES)|$(_h PROFILE_TITLE)|$(_h HWID_ALWAYS)" "the limit is what the last answer says"
_to sub-maxdev; _to sub-stuball; assert_eq "|" "$(_h SUPPORT_URL)|$(_h ANNOUNCE)" "nothing of another link's provider stays"
# the refusal cannot be written: nothing is deleted
_to sub; _calls >/dev/null; mkdir -p "$tmp/nocp"
printf '#!/bin/sh\ncase "$*" in *refused.json*) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$tmp/nocp/cp"; chmod +x "$tmp/nocp/cp"
uci set gatygo.main.sub_url=$M/sub-maxdev; PATH="$tmp/nocp:$PATH" sh "$CLI" update 2>>"$tmp/stderr.log"
assert_eq "1 write_failed null  $_s0" "$? $(_last CODE) $(_refused) $(_calls) $(_st)" "no room for refused.json: write_failed, all stays"
assert_eq "|1" "$(_last TEXT)|$(_last MESSAGE | grep -c 'flash full')" "the flash is to blame"
# /tmp is full: the rows came out empty, and so does the refusal
_nr=$(
    _gatygo_rows_keep() { cp "$1/headers.env" "$1/told.env"; : > "$1/rows.json"; }
    gatygo_update 2>>"$tmp/stderr.log"; echo "$?"
)
assert_eq "1 write_failed null  $_s0" "$_nr $(_last CODE) $(_refused) $(_calls) $(_st)" "no room in /tmp for the rows: write_failed, all stays"
assert_eq "no_memory|0" "$(_last TEXT)|$(_last MESSAGE | grep -c 'flash full')" "the memory is to blame, not the flash"
# a full flash: an update says so from RAM, where a result of its own does not fit on the flash either; nothing has changed
_lu() { sh "$CLI" status | jq -r '.last_update | "\(.result) \(.code)"'; }
_noflash() { for _x1 in "$@"; do ln -sf /dev/full "$GATYGO_STATE/$_x1.tmp"; done; }
_to sub; _calls >/dev/null; _s0=$(_st); _answers "$(jq '.[:-1]' "$FIXTURES/subscription.json")" 'content-type: application/json'; uci set gatygo.main.sub_url=$M/sub-file
printf '#!/bin/sh\ncase "$*" in *subscription.json*) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$tmp/nocp/cp"
_noflash last-update.env; PATH="$tmp/nocp:$PATH" sh "$CLI" update 2>>"$tmp/stderr.log"
assert_eq "1 error write_failed ok updated $_s0 " "$? $(_lu) $(_last RESULT) $(_last CODE) $(_st) $(ls "$GATYGO_STATE" | grep 'new\|tmp')" "the servers do not fit: told, nothing is half done, nothing left"
_noflash last-update.env; sh "$CLI" update 2>>"$tmp/stderr.log"; assert_eq "0 ok updated 21" "$? $(_lu) $(jq length "$GATYGO_STATE/subscription.json")" "they fit, the result alone does not"
sh "$CLI" update 2>>"$tmp/stderr.log"; assert_eq "0 ok updated ok " "$? $(_lu) $(_last RESULT) $(ls "$GATYGO_RUN" | grep last-update)" "room again: it is on the flash, the one in RAM is gone"
_noflash last-update.env; uci set gatygo.main.update_interval=off; GATYGO_XRAY=/bin/false sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "1 error settings_failed" "$? $(_lu)" "a failed Save & Apply"
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 ok updated" "$? $(_lu)" "and a good one after it: the update's result is back"
# (each of them told on the flash or in RAM, as there is room: what was told before the first is back after them)
_fails() { GATYGO_XRAY=/bin/false sh "$CLI" apply "$@" 2>>"$tmp/stderr.log"; }
_good() { sh "$CLI" apply 2>>"$tmp/stderr.log"; echo "$? $(_lu) $(ls "$GATYGO_RUN" "$GATYGO_STATE" | grep -c 'last-update.*\(before\|tmp\)')"; }
_fails; _noflash last-update.env; _fails; assert_eq "error settings_failed" "$(_lu)" "failed on the flash, then in RAM"
assert_eq "0 ok updated 0" "$(_good)" "a good one: neither stays"
printf '#!/bin/sh\ncase "$*" in *"$GATYGO_STATE/last-update.env.before") exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$tmp/nocp/cp"
_unfit() { _noflash last-update.env; gatygo_result error write_failed "no room" 2>>"$tmp/stderr.log"; }
_unfit; _fails; assert_eq "0 error write_failed 0" "$(_good)" "an update that did not fit, a failed one with room: the update's failure is back"
_unfit; _noflash last-update.env; PATH="$tmp/nocp:$PATH" _fails; rm -f "$GATYGO_STATE/last-update.env.tmp"
assert_eq "0 error write_failed 0" "$(_good)" "or without room"
sh "$CLI" update 2>>"$tmp/stderr.log"; gatygo_update_lock; _fails wait & _p=$!; sleep 1; _unfit; gatygo_update_unlock; wait "$_p"
assert_eq "0 error write_failed 0" "$(_good)" "an update it waited for has told that in RAM"
sh "$CLI" update 2>>"$tmp/stderr.log"; uci delete gatygo.main.update_interval
# the saved way has answered, and that cannot be noted: the outage of long ago is over all the same, no servers go for it
gatygo_load_config; _w1="GATYGO_WAY='mixed'
GATYGO_WAY_FOR='$(printf '%s' "$M/sub-file" | sha256sum | cut -d' ' -f1)'"
printf "%s\nGATYGO_WAY_OUT='200000 1 1800000000'\n" "$_w1" > "$GATYGO_STATE/sub-way.env"; cp "$GATYGO_STATE/sub-way.env" "$tmp/way.out"
_later() { ( _ln=$((1800000000 + $1)); date() { echo "$_ln"; }; _gatygo_clock_set() { :; }; _gatygo_outage_holds; echo "$? $(gatygo_way_saved "$M/sub-file")" ); }
assert_eq "1 mixed" "$(_later 864000)" "(it would end by what the others get now)"
cp "$tmp/way.out" "$GATYGO_STATE/sub-way.env"; _noflash sub-way.env; gatygo_way_out 2>>"$tmp/stderr.log"
_noflash sub-way.env; assert_eq "0 mixed" "$(_later 864000 2>>"$tmp/stderr.log")" "a full flash is no outage"
rm -f "$GATYGO_STATE/sub-way.env.tmp"; gatygo_way_out; assert_eq "$_w1 " "$(cat "$GATYGO_STATE/sub-way.env") $(ls "$GATYGO_RUN" | grep sub-way)" "room again: noted on the flash"
# and after a reboot, which loses what is in RAM: the next outage, three weeks later, has its 3 days, whatever the note was
_held() { for _h in $(seq 0 12 96); do case $(_later $((1814400 + _h * 3600))) in 1*) break ;; esac; done; echo "$_h"; }
for _x in '200000 1 1800000000' '0 1 1800000000' '216000 0 1800000000' 1800000000; do
    printf "%s\nGATYGO_WAY_LINKS='1'\nGATYGO_WAY_OUT='%s'\n" "$_w1" "$_x" > "$GATYGO_STATE/sub-way.env"; _noflash sub-way.env; gatygo_way_save mixed "$M/sub-file" 1
    assert_eq "$_w1
GATYGO_WAY_LINKS='1' " "$(cat "$GATYGO_STATE/sub-way.env") $(ls "$GATYGO_RUN" "$GATYGO_STATE" | grep 'sub-way.*tmp')$(ls "$GATYGO_RUN" | grep sub-way)" "a full flash, the note '$_x': it goes from the file, the rest stays"
    rm -f "$GATYGO_RUN/sub-way.env"; assert_eq 72 "$(_held)" "the next outage: 3 days"
done
cp "$tmp/way.out" "$GATYGO_STATE/sub-way.env"; _noflash sub-way.env; gatygo_way_save streisand "$M/sub-file"
assert_eq "streisand $_w1" "$(gatygo_way_saved "$M/sub-file") $(cat "$GATYGO_STATE/sub-way.env")" "another way answered: the note of the one before goes, too"
rm "$GATYGO_RUN/sub-way.env"; cp "$tmp/way.out" "$GATYGO_STATE/sub-way.env"; _noflash sub-way.env; ( dd() { return 1; }; gatygo_way_out )
assert_eq "$_w1 $(cat "$tmp/way.out")" "$(cat "$GATYGO_RUN/sub-way.env") $(cat "$GATYGO_STATE/sub-way.env")" "it cannot be cut: told in RAM"; rm "$GATYGO_RUN/sub-way.env"
_noflash sub-way.env; gatygo_way_out '1 0 1800000001'; assert_eq "$(cat "$tmp/way.out")" "$(cat "$GATYGO_STATE/sub-way.env")" "an outage that goes on: the file on the flash stays"; rm "$GATYGO_RUN/sub-way.env"
# /tmp is full too: what is on the flash goes on, an empty note does not take its place
printf() { if [ "$1" = '%s\n' ]; then return 1; fi; command printf "$@"; }
gatygo_way_out 1 2>>"$tmp/stderr.log"; unset -f printf
assert_eq "mixed " "$(gatygo_way_saved "$M/sub-file") $(ls "$GATYGO_RUN" "$GATYGO_STATE" | grep 'sub-way.*tmp')" "no room anywhere: the way is still known"
: > "$GATYGO_RUN/sub-way.env"; assert_eq "mixed" "$(gatygo_way_saved "$M/sub-file")" "nor does an empty one from before"; rm "$GATYGO_RUN/sub-way.env"
# no room in /tmp: for the answer, for what is made of it, for the config, or xray was killed in the test. All stays, the
# note of an outage too
_to sub; _calls >/dev/null; _s0=$(_st); _w0=$(cat "$GATYGO_STATE/sub-way.env")
_ram() { ( eval "$1"; gatygo_update 2>>"$tmp/stderr.log"; echo "$? $(_last CODE) $(_last TEXT)|$(_refused) $(_calls) $(_st)|$(cat "$GATYGO_STATE/sub-way.env")" ); }
mkdir "$tmp/ram"; printf '#!/bin/sh\nexit 23\n' > "$tmp/ram/curl"; printf '#!/bin/sh\n[ "$2" != -test ] || kill -9 $$\nexec xray "$@"\n' > "$tmp/ram/xray"; chmod +x "$tmp/ram/curl" "$tmp/ram/xray"
for _x in 'PATH=$tmp/ram:$PATH' 'gatygo_room() { return 1; }' 'gatygo_transform() { gatygo_room() { return 1; }; return 1; }' 'gatygo_sub_select() { : > "$tmp/ram/x"; return 1; }; gatygo_room() { [ ! -e "$tmp/ram/x" ]; }' \
    'GATYGO_XRAY=$tmp/ram/xray' 'mktemp() { return 1; }'; do
    assert_eq "1 write_failed no_memory|null  $_s0|$_w0" "$(_ram "$_x")" "no memory: $_x"
done
assert_eq "1 test_failed |null  $_s0|$_w0" "$(_ram 'gatygo_transform() { return 1; }')" "with room in /tmp it is the config"
# the geo files in use are kept in RAM while the new ones go in: no room for them there is not a full flash
mkdir "$tmp/ram/geo"; cp "$GATYGO_ASSETS/"*.dat "$tmp/ram/geo/"; mv "$GATYGO_ASSETS/geosite.dat" "$tmp/ram/kept.dat"; echo old > "$GATYGO_ASSETS/geosite.dat"
_kept() { ( cp() { case $1 in -dp) : > "$tmp/ram/x"; return 1 ;; esac; command cp "$@"; }; eval "$1"
    gatygo_apply_profile "$GATYGO_STATE/subscription.json" "$tmp/ram/geo" >/dev/null 2>"$tmp/ram/log"; echo "$? $(cat "$GATYGO_RUN/swap-result") $(grep -c 'flash full' "$tmp/ram/log") $(cat "$GATYGO_ASSETS/geosite.dat")" ); }
rm -f "$tmp/ram/x"; assert_eq "1 nogeo_memory 0 old" "$(_kept 'gatygo_room() { [ ! -e "$tmp/ram/x" ]; }')" "no room in RAM for the old geo files: the memory is to blame"
assert_eq "1 nogeo 1 old" "$(_kept :)" "with room there it is the flash"
# the servers go in with the old ones; a config that needs the new ones is told with its cause
_old() { cat "$tmp/ram/kept.dat" "$tmp/ram/kept.dat" > "$GATYGO_ASSETS/geosite.dat"; touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat; sha256sum < "$GATYGO_ASSETS/geosite.dat"; rm -f "$tmp/ram/x"; echo '{}' > "$GATYGO_STATE/xray.json"; }
_noram='cp() { case $1 in -dp) : > "$tmp/ram/x"; return 1 ;; esac; command cp "$@"; }; gatygo_room() { [ ! -e "$tmp/ram/x" ] || { rm -f "$tmp/ram/x"; return 1; }; }'
_h=$(_old); assert_eq "0 updated |$_h 1" "$( (eval "$_noram"; gatygo_update 2>>"$tmp/stderr.log"; echo "$? $(_last CODE) $(_last TEXT)") )|$(sha256sum < "$GATYGO_ASSETS/geosite.dat") $(grep -c '"outbounds"' "$GATYGO_STATE/xray.json")" "no RAM for the old geo files: the new servers go in with them"
_h=$(_old); echo old > "$GATYGO_ASSETS/geosite.dat"; touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS/geosite.dat"
assert_eq "1 test_failed 1 {}" "$( (eval "$_noram"; gatygo_update 2>>"$tmp/stderr.log"; echo "$? $(_last CODE) $(_last MESSAGE | grep -c 'no memory for the geo files')") ) $(cat "$GATYGO_STATE/xray.json")" "the old ones do not do: why there are no new ones"
mv "$tmp/ram/kept.dat" "$GATYGO_ASSETS/geosite.dat"; _to sub; _calls >/dev/null; _s0=$(_st)
# full to the last byte: no lock can be taken. Told as it is, not as an update that runs, and nothing goes on without it
full_tmp "$tmp/full"; _full() { PATH="$tmp/full:$PATH" sh "$CLI" "$@" 2>>"$tmp/stderr.log"; echo "$? $(ls -d "$GATYGO_RUN"/*.lock 2>/dev/null)"; }
printf '#!/bin/sh\nexit 1\n' > "$tmp/full/dd"; chmod +x "$tmp/full/dd"; _k0=$(uci -q get gatygo.main.sub_url)
: > "$GATYGO_INIT_LOG"; assert_eq "5  the router ran out of memory (is /tmp full?) $_k0 " "$(_full connect "$M/sub-connect") $(PATH="$tmp/full:$PATH" sh "$CLI" connect "$M/sub-connect" 2>&1 >/dev/null) $(uci -q get gatygo.main.sub_url) $(cat "$GATYGO_INIT_LOG")" "connect: nothing is saved, nothing started"; rm "$tmp/full/dd"
rm -f "$GATYGO_STATE/last-update.env"; assert_eq "1  write_failed no_memory" "$(_full update) $(_last CODE) $(_last TEXT)" "update"
_p0=$(uci -q get gatygo.main.profile); assert_eq "5  $_p0 $_s0" "$(_full select "📍 Bravo") $(uci -q get gatygo.main.profile) $(_st)" "select: not busy, nothing is saved"
_t0=$(date +%s); assert_eq "1  $_s0" "$(_full apply wait) $(_st)" "apply"; assert_exit 0 "which does not wait a minute for it" test $(($(date +%s) - _t0)) -lt 10
uci set gatygo.main.update_interval=off; assert_eq "1  settings_failed no_memory" "$(_full apply) $(_last CODE) $(_last TEXT)" "with updates only by hand it is the result"
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 write_failed" "$? $(_last CODE)" "there is room again: the last update's result is back"; uci delete gatygo.main.update_interval
GATYGO_XRAY="$tmp/ram/xray" sh "$CLI" select "📍 Bravo" >/dev/null 2>>"$tmp/stderr.log"; assert_eq "5 apply_failed $_s0" "$? $(_gatygo_env_get "$GATYGO_RUN/last-select.env" CODE) $(_st)" "a switch whose config had no memory for its test"
uci set gatygo.main.profile="$_p0"; rm -f "$GATYGO_RUN/last-select.env"
# the refusal ends while status runs
_to sub-maxdev; _calls >/dev/null; printf '#!/bin/sh\nrm -f "%s/refused.json"\necho "Xray 1.0 (x)"\n' "$GATYGO_STATE" > "$tmp/xray-late"; chmod +x "$tmp/xray-late"
assert_eq "device_limit 1.0" "$(GATYGO_XRAY="$tmp/xray-late" sh "$CLI" status | jq -r '"\(.refused.code) \(.xray_version)"')" "status answers all the same"
# a start gave up without a config, the core or the geo files: the update that brings what was missing starts the
# VPN, unless it is off, a start runs this update, or one is there already (it held procd's lock meanwhile)
export GATYGO_PROCD_LOCK="$tmp/procd_missing.lock"
_to sub; rm -f "$GATYGO_RUN/refused"; _calls >/dev/null; _up; assert_eq "0 " "$? $(_calls)" "nothing was missing, xray does not run: it is not started"
_lose() { rm -f "$GATYGO_STATE/xray.json"; }
_lose; _up; assert_eq "0 start self=1 asked=;" "$? $(_calls)" "the config was missing: the VPN is started"
_up; assert_eq "0 " "$? $(_calls)" "once"
rm -f "$GATYGO_ASSETS/geosite.dat"; _up; assert_eq "0 start self=1 asked=;" "$? $(_calls)" "a geo file was missing: the same"
_lose; touch "$GATYGO_RUN/stopped"; _up; assert_eq "0 " "$? $(_calls)" "stopped (a Stop, a boot without autostart): it stays off"; rm -f "$GATYGO_RUN/stopped"
_lose; GATYGO_STARTING=1 _up; assert_eq "0 " "$? $(_calls)" "inside a start: that one goes on"; unset GATYGO_STARTING
uci set gatygo.main.sub_url=$M/sub-broken; _lose; _up; assert_eq "1 " "$? $(_calls)" "nothing came: nothing to start"; uci set gatygo.main.sub_url=$M/sub
( mkdir -p "$GATYGO_RUN/upgrade.lock"; echo $$ > "$GATYGO_RUN/upgrade.lock/pid" ); _lose; _up; assert_eq "0 " "$? $(_calls)" "an upgrade runs: not beside it"; rm -rf "$GATYGO_RUN/upgrade.lock"
export UBUS_STUB_RUNNING_FILE="$tmp/xray-came"; _lose
( flock 9; until [ -s "$GATYGO_STATE/xray.json" ] && [ ! -d "$GATYGO_RUN/update.lock" ]; do sleep 0.1; done; sleep 2; touch "$UBUS_STUB_RUNNING_FILE" ) 9>"$GATYGO_PROCD_LOCK" & _b=$!
sleep 0.5; _up; assert_eq "0 " "$? $(_calls)" "a start waited for this update and took what it brought: no second one"
wait "$_b"; rm -f "$UBUS_STUB_RUNNING_FILE"; unset UBUS_STUB_RUNNING_FILE GATYGO_PROCD_LOCK
# servers brought by an update a start runs: that start goes on, no second one
_to sub-maxdev; echo block > "$GATYGO_RUN/refused"; uci set gatygo.main.sub_url=$M/sub; _calls >/dev/null
GATYGO_STARTING=1 sh "$CLI" update 2>>"$tmp/stderr.log"; assert_eq "0 null " "$? $(_refused) $(_calls)" "servers again inside a start: no second start"
# refused again after the servers were back, the mark still there (the start had not come to xray)
_to sub-maxdev; assert_eq "start self=1 asked=1;" "$(_calls)" "a new refusal: the init script is called"
rm -f "$GATYGO_RUN/refused"

# no subscription and no refusal: the old servers stay; what the answer says of the traffic is kept, what it
# does not say wipes nothing
_answers "$(cat "$FIXTURES/subscription.json")" 'profile-title: Example VPN' 'profile-update-interval: 3' 'announce: Hello' 'sub-info-text: New countries' \
    'subscription-userinfo: upload=1024; download=123456789; total=0; expire=4102444800'
_to sub-file; _a0=$(_h ANNOUNCE) _i0=$(_h INFO_TEXT) _x0=$(sha256sum < "$GATYGO_STATE/xray.json")
_answers "$_page" 'content-type: text/html'
_to sub-file; assert_eq "not_recognised null $_x0" "$(_last CODE) $(_refused) $(sha256sum < "$GATYGO_STATE/xray.json")" "a web page: the old servers stay"
assert_eq "$_a0|$_i0|123456789|Example VPN" "$(_h ANNOUNCE)|$(_h INFO_TEXT)|$(_h USERINFO_DOWNLOAD)|$(_h PROFILE_TITLE)" "and what is stored"
_answers "$_page" "$_traffic"
_to sub-file; assert_eq "$_a0|2|4102444800" "$(_h ANNOUNCE)|$(_h USERINFO_DOWNLOAD)|$(_h USERINFO_EXPIRE)" "its traffic and term are kept, the announcement stays"
_answers "$_page" "announce: It's over"
_to sub-file; assert_eq "It's over|2|Example VPN|3" "$(_h ANNOUNCE)|$(_h USERINFO_DOWNLOAD)|$(_h PROFILE_TITLE)|$(_h UPDATE_INTERVAL)" "its announcement is kept, the rest stays"
# another link: the servers in use are still the old one's, and so is what the page says of them
_to sub; _h0=$(cat "$GATYGO_STATE/headers.env"); _answers "$_page" "$_traffic" "announce: It's over"
_to sub-file; assert_eq "not_recognised $_h0" "$(_last CODE) $(cat "$GATYGO_STATE/headers.env")" "a web page to a new link: the traffic, the term and the announcement stay the old link's"
_to sub; _h0=$(cat "$GATYGO_STATE/headers.env"); _answers "[$(_row 'App not supported')]" "$_traffic"; echo 403 > "$tmp/geo-src/sub.rest"
_to sub-ownfile; assert_eq "provider_message null $_h0" "$(_last CODE) $(_refused) $(cat "$GATYGO_STATE/headers.env")" "so with a message to gatygo's name and 403 to the rest"
# connect with a link that is refused, and with another one after it: asked at once, not left to the next update
rm -f "$GATYGO_STATE"/*.json; _to sub-maxdev; echo block > "$GATYGO_RUN/refused"; _calls >/dev/null; uci set gatygo.main.update_interval=off
_mark; sh "$CLI" connect "$M/sub-maxdev" 2>>"$tmp/stderr.log"
assert_eq "enable self= asked=;start self= asked=1; /sub-maxdev" "$(_calls) $(_asked | sed 's/ .*//')" "the same link by hand: the provider is asked"
sh "$CLI" connect "$M/sub" 2>>"$tmp/stderr.log"; assert_eq "null 22" "$(_refused) $(jq length "$GATYGO_STATE/subscription.json")" "another link: its countries"
uci delete gatygo.main.update_interval
GATYGO_INIT=$_init0; rm -f "$GATYGO_RUN/refused"; unset GATYGO_CRONTAB GATYGO_CRON_INIT; uci set gatygo.main.profile=''

# --- the router's DNS goes through the tunnel: with its servers dead no name is found, the panel's
# either. The resolver outside the tunnel is asked then (here the nslookup stub knows the name alone)
printf 'panel.example 127.0.0.1\n' > "$NSLOOKUP_STUB_FILE"
uci set gatygo.main.sub_url=http://panel.example:8789/sub; rm -f "$GATYGO_STATE/sub-way.env"
_n0=$(grep -c 'asking the resolver outside the tunnel' "$SYSLOG_STUB_FILE")
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0 ok" "$? $(_last RESULT)" "a name only the resolver outside knows: the update succeeds"
assert_eq "/sub gatygo/dev;/sub $MX" "$(_asked)" "the requests are the same"
assert_eq "$((_n0 + 1))" "$(grep -c 'asking the resolver outside the tunnel' "$SYSLOG_STUB_FILE")" "asked once for the whole update"
assert_exit 1 "and forgotten with it" test -e "$GATYGO_RUN/direct-names"
uci set gatygo.main.sub_url=http://nowhere.example:8789/sub; rm -f "$GATYGO_STATE/sub-way.env"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1 fetch_failed" "$? $(_last CODE)" "a name nobody knows: the download failed"
if [ -n "$_names0" ]; then NSLOOKUP_STUB_FILE=$_names0; else unset NSLOOKUP_STUB_FILE; fi
uci set gatygo.main.sub_url=$M/sub; rm -f "$GATYGO_STATE/sub-way.env"; gatygo_update 2>>"$tmp/stderr.log"

# a link that does not answer at all: gatygo's name and one more request to it (curl retries inside), then the spare
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nfor a; do u=$a; done\necho "$u" >> "%s/curl.urls"\nexec /usr/bin/curl "$@"\n' "$tmp" > "$tmp/bin/curl"; chmod +x "$tmp/bin/curl"
printf "GATYGO_URLS_FOR='http://127.0.0.1:1/sub'\nGATYGO_URLS_FALLBACK='$M/sub'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
uci set gatygo.main.sub_url=http://127.0.0.1:1/sub; : > "$tmp/curl.urls"
_mark; PATH="$tmp/bin:$PATH" gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a dead link with a spare"
assert_eq "2" "$(grep -c '^http://127.0.0.1:1/' "$tmp/curl.urls")" "dead link: gatygo's name and one more request to it, then the spare"
assert_eq "/sub gatygo/dev;/sub $MX" "$(_asked)" "the spare is asked with the first ways"
printf "GATYGO_WAY='mixed-json'\nGATYGO_WAY_FOR='%s'\n" "$(printf '%s' http://127.0.0.1:1/sub | sha256sum | cut -d' ' -f1)" > "$GATYGO_STATE/sub-way.env"
# (the good answer above kept its own fallback-url, none: the spare is written again)
printf "GATYGO_URLS_FOR='http://127.0.0.1:1/sub'\nGATYGO_URLS_FALLBACK='$M/sub'\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED=''\n" > "$GATYGO_STATE/sub-urls.env"
: > "$tmp/curl.urls"
_mark; PATH="$tmp/bin:$PATH" gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a dead link, /json saved, a spare"
assert_eq "3|/sub gatygo/dev;/sub/json $MX" "$(grep -c '^http://127.0.0.1:1/' "$tmp/curl.urls")|$(_asked)" "three requests to the dead link (only its /json could be out), then the spare: gatygo's name, its /json"
uci set gatygo.main.sub_url="$_sub"

# gatygo's name is given 10 s at most: a server that holds names it does not know costs little
mkdir -p "$tmp/bint"; : > "$tmp/curlt.args"; rm -f "$GATYGO_STATE/sub-way.env"
printf '#!/bin/sh\necho "$*" >> "%s/curlt.args"\nexec /usr/bin/curl "$@"\n' "$tmp" > "$tmp/bint/curl"; chmod +x "$tmp/bint/curl"
PATH="$tmp/bint:$PATH" gatygo_update 2>>"$tmp/stderr.log"
case " $(grep -- '-A gatygo/dev ' "$tmp/curlt.args" | head -n 1) " in *" --max-time 10 "*) _t_ok ;; *) _t_bad "gatygo's name: --max-time 10: $(grep -- '-A gatygo/dev ' "$tmp/curlt.args" | head -n 1)" ;; esac
case " $(grep -- '-A Happ/3.0.0 (gatygo/dev) ' "$tmp/curlt.args" | head -n 1) " in *" --max-time 30 "*) _t_ok ;; *) _t_bad "the mixed name: --max-time 30" ;; esac

# --- updates only by hand (update_interval off): Save & Apply runs `gatygo update settings`,
# which downloads only for a new link or Device ID
rm -f "$GATYGO_STATE/sub-urls.env" "$GATYGO_STATE/sub-way.env"
uci set gatygo.main.sub_url=$M/sub; uci set gatygo.main.send_hwid=1; uci set gatygo.main.update_interval=''
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "an update to note the link"
assert_exit 1 "a good update notes its link and Device ID" gatygo_fetched_changed "$M/sub" 1
uci set gatygo.main.sub_url=http://127.0.0.1:1/sub
gatygo_update 2>>"$tmp/stderr.log"
assert_exit 1 "a failed update notes nothing" gatygo_fetched_changed "$M/sub" 1
uci set gatygo.main.sub_url=$M/sub
_skipped() { grep -c '\[info\] update skipped: automatic updates are off and neither the link nor Device ID changed$' "$SYSLOG_STUB_FILE"; }
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_exit 0 "settings, automatic updates on: downloads as always" test -n "$(_asked)"
uci set gatygo.main.update_interval=off; _n0=$(_skipped)
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "settings, off, nothing changed: exit 0"
assert_eq "" "$(_asked)" "settings, off, nothing changed: no download"
assert_eq "$((_n0 + 1))" "$(_skipped)" "settings, off, nothing changed: one line says why"
# (the mock's /sub wants x-hwid: without one the download fails and notes nothing)
uci set gatygo.main.sub_url=$M/sub-nohwid
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_exit 0 "settings, off, a new link: downloads" test -n "$(_asked)"
uci set gatygo.main.send_hwid=0
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_exit 0 "settings, off, Device ID changed: downloads" test -n "$(_asked)"
assert_exit 1 "and notes it" gatygo_fetched_changed "$M/sub-nohwid" 0
uci set gatygo.main.send_hwid=1
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_exit 0 "settings, off, Device ID back: downloads" test -n "$(_asked)"
uci set gatygo.main.sub_url=$M/sub-moved
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_exit 0 "settings, off, a new link: downloads" test -n "$(_asked)"
# the provider moves the link (new-url): the update writes it to the settings itself
uci set gatygo.main.sub_url=$M/sub-move
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_eq "$M/sub-moved" "$(uci get gatygo.main.sub_url)" "settings, off, a link the provider moves"
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_eq "" "$(_asked)" "off: a move by the provider is not a change"
# a new link while another update runs: Save & Apply waits for it to end, then downloads (with
# updates only by hand nothing else would)
uci set gatygo.main.sub_url=$M/sub
gatygo_update_lock; ( sleep 3; gatygo_update_unlock ) & _held=$!
_mark; sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_exit 0 "settings, off, a new link while an update runs: waits, then downloads" test -n "$(_asked)"
wait "$_held"
# a new link while there is a config: its update runs in the background, after the shell that started it. It holds the
# lock by a pid of its own, to the end or till it is killed
mkdir -p "$tmp/held"; printf '#!/bin/sh\n: > "%s"\nwhile [ -e "%s" ]; do sleep 0.1; done\nexec /usr/bin/curl "$@"\n' "$tmp/held/asks" "$tmp/held/hold" > "$tmp/held/curl"; chmod +x "$tmp/held/curl"
_until() { for _ in $(seq 1 150); do ! "$@" || return 0; sleep 0.2; done; return 1; }
_free() { ! sh "$CLI" updating; }
_bg() { rm -f "$tmp/held/asks"; : > "$tmp/held/hold"; PATH="$tmp/held:$PATH" GATYGO_INIT=/bin/true sh "$CLI" connect "$M/$1" bg; _until test -e "$tmp/held/asks"; }
_bg sub-nohwid; assert_exit 0 "a new link: its update is seen to run" sh "$CLI" updating
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq 2 "$?" "nothing else takes its lock"
rm "$tmp/held/hold"; _until _free; assert_exit 1 "it ends: the lock is free" test -e "$GATYGO_RUN/update.lock"
_bg sub; kill -9 "$(cat "$GATYGO_RUN/update.lock/pid")"; assert_exit 0 "killed: it is not taken to run" _until _free
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq 0 "$?" "and its lock is taken over"; rm "$tmp/held/hold"
uci set gatygo.main.sub_url=$M/sub; gatygo_update 2>>"$tmp/stderr.log"
# settings that fail on the cached subscription: no download follows to show it, so the failure
# is the page's result; the next good apply puts the last update's result back
_lu=$(sha256sum < "$GATYGO_STATE/last-update.env")
mv "$GATYGO_STATE/subscription.json" "$tmp/sub.keep"
assert_exit 1 "off: settings that fail" sh "$CLI" apply
assert_eq "error settings_failed" "$(_last RESULT) $(_last CODE)" "off: a failed apply is the page's result"
assert_exit 1 "off: and fail again" sh "$CLI" apply
assert_exit 1 "off: the upgrade's failed apply" env GATYGO_UPGRADE_RUN=1 sh "$CLI" apply
mv "$tmp/sub.keep" "$GATYGO_STATE/subscription.json"
assert_exit 0 "off: settings that work again" sh "$CLI" apply
assert_eq "$_lu" "$(sha256sum < "$GATYGO_STATE/last-update.env")" "off: the good apply puts the last update's result back"
uci set gatygo.main.update_interval=''
mv "$GATYGO_STATE/subscription.json" "$tmp/sub.keep"
sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "$_lu" "$(sha256sum < "$GATYGO_STATE/last-update.env")" "automatic updates: a failed apply records nothing (the download after it does)"
mv "$tmp/sub.keep" "$GATYGO_STATE/subscription.json"
uci set gatygo.main.update_interval=off
# the rebuild of a gatygo upgrade asks for no update when updates are only by hand
rm -f "$GATYGO_RUN/update-wanted"
assert_exit 0 "off: the upgrade's apply" env GATYGO_UPGRADE_RUN=1 sh "$CLI" apply
assert_exit 1 "off: the upgrade's apply asks for no update" test -e "$GATYGO_RUN/update-wanted"
uci set gatygo.main.update_interval=''; uci set gatygo.main.sub_url="$_sub"; rm -f "$GATYGO_STATE/sub-urls.env"

# --- a Stop under way (rc.common holds procd's lock of the service) puts dnsmasq back before procd
#     stops xray: an update, a switch or a rebuild that saw xray running before it does not point
#     dnsmasq at the xray that is going (the router and the home network would be left without DNS)
. "$GATYGO_LIB/dns.sh"
export GATYGO_PROCD_LOCK="$tmp/procd_gatygo.lock" UBUS_STUB_RUNNING_FILE="$tmp/xray-runs"
_dnsmasq() { echo "$(uci -q get 'dhcp.@dnsmasq[0].server')|$(uci -q get 'dhcp.@dnsmasq[0].noresolv')"; }
# _stop_under_way — gatygo set up as start leaves it, then a Stop: procd's lock, dnsmasq put back,
# xray stopped 5 s later (procd_kill), the lock let go
_stop_under_way() {
    touch "$tmp/xray-runs"; gatygo_dns_apply "$GATYGO_STATE/xray.json"; rm -f "$tmp/stop-locked"
    ( flock 9; touch "$tmp/stop-locked"; gatygo_dns_restore; sleep 5; rm -f "$tmp/xray-runs" ) 9>"$GATYGO_PROCD_LOCK" &
    _stop=$!
    until [ -e "$tmp/stop-locked" ]; do sleep 0.1; done
}
_stop_under_way
sh "$CLI" update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "an update during a Stop goes through"
wait "$_stop"
assert_eq "|" "$(_dnsmasq)" "an update during a Stop: dnsmasq stays as the Stop put it back"
assert_exit 1 "and no backup of the Stop's settings is left to restore later" test -e "$GATYGO_STATE/dnsmasq.backup"
_stop_under_way
sh "$CLI" select "📍 Charlie" >/dev/null 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a switch during a Stop goes through"
wait "$_stop"
assert_eq "|" "$(_dnsmasq)" "a switch during a Stop: dnsmasq stays as the Stop put it back"
_stop_under_way
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=other.example'; uci set 'gatygo.@rule[0].to=direct'
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a rebuild during a Stop goes through"
wait "$_stop"
assert_eq "|" "$(_dnsmasq)" "a rebuild during a Stop: dnsmasq stays as the Stop put it back"
# the init script's own (reload runs `gatygo apply`, a start without a config `gatygo update`)
# holds the lock already (fd 1000, as rc.common takes it): it goes at once
touch "$tmp/xray-runs"; uci set 'gatygo.@rule[0].domain=third.example'
exec 1000>"$GATYGO_PROCD_LOCK"; flock 1000
_t0=$(date +%s); sh "$CLI" apply 2>>"$tmp/stderr.log"; _t1=$(date +%s)
exec 1000>&-
case $(_dnsmasq) in "127.0.0.1#"*"|1") _t_ok ;; *) _t_bad "the reload's own rebuild points dnsmasq at xray: $(_dnsmasq)" ;; esac
assert_eq "1" "$((_t1 - _t0 < 5))" "and does not wait for the lock its init script holds"
gatygo_dns_restore; rm -f "$tmp/xray-runs"; uci delete 'gatygo.@rule[0]'
unset GATYGO_PROCD_LOCK UBUS_STUB_RUNNING_FILE

# --- a subscription that is a list of links (lib/links.jq): taken when no way gives Xray JSON; the
#     provider's messages in it join its announcement, what gatygo cannot use is counted
GATYGO_STATE="$tmp/state-links" GATYGO_ASSETS="$tmp/assets-links"; mkdir -p "$GATYGO_ASSETS"
uci set gatygo.main.sub_url=$M/sub-links; uci set gatygo.main.profile=''; uci set gatygo.main.send_hwid=1
_mark; _g0=$(_geo_requests)
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a list of links is a subscription"
assert_eq "7" "$(_asked | tr ';' '\n' | grep -c .)" "every way is asked for Xray JSON first"
assert_eq "📍 Alpha|Bravo|Charlie" "$(gatygo_sub_profiles "$GATYGO_STATE/subscription.json" | jq -r 'map(.remarks) | join("|")')" "a profile for every server"
assert_eq "ok 📍 Alpha" "$(_last RESULT) $(cat "$GATYGO_STATE/profile")" "the first one is used"
assert_eq "$_g0" "$(_geo_requests)" "links need no geo files"
assert_eq "gatygo 1" "$(_way) $(_gatygo_env_get "$GATYGO_STATE/sub-way.env" GATYGO_WAY_LINKS)" "the way is kept, and what it brings"
assert_eq "From the header
Until 31.12.2099" "$(sh "$CLI" status | jq -r .provider.announce)" "the messages: the header's, then the list's"
assert_eq "1" "$(grep -c "links: 2 left out, gatygo cannot use them (1 want a certificate" "$SYSLOG_STUB_FILE")" "the log counts the links left out"
_mark; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 /sub-links gatygo/dev" "$(_last RESTARTED) $(_asked)" "the next update: one request, nothing changed"
uci set gatygo.main.profile=Charlie; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "Charlie hysteria" "$(cat "$GATYGO_STATE/profile") $(jq -r '.outbounds[0].protocol' "$GATYGO_STATE/xray.json")" "a hysteria2 server is used"
uci set gatygo.main.profile=''; uci set gatygo.main.sub_url=$M/sub-linksjson; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "streisand  22" "$(_way) $(_gatygo_env_get "$GATYGO_STATE/sub-way.env" GATYGO_WAY_LINKS) $(jq length "$GATYGO_STATE/subscription.json")" "Xray JSON from the last way goes before the links of the first"
uci set gatygo.main.sub_url=$M/sub-linksmsg
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "a list that is a message is no subscription"
assert_eq "provider_message The app is too old / Update it" "$(_last CODE) $(_last TEXT)" "the message is told"
assert_eq '["The app is too old","Update it"]' "$(sh "$CLI" status | jq -c .refused.rows)" "and its lines are the rows"

# --- a server's key in the link's place: nothing is downloaded
uci set "gatygo.main.sub_url=hysteria2://k3ysecret@relay-9.example.com:443?sni=n.example#My server"
_mark; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "a key works"
assert_eq "ok My server " "$(_last RESULT) $(cat "$GATYGO_STATE/profile") $(_asked)" "its name is the profile's, no request is made"
assert_eq "null" "$(sh "$CLI" status | jq -c .provider.announce)" "nothing of the last provider is shown"
_sha=$(sha256sum < "$GATYGO_STATE/xray.json")
uci set "gatygo.main.sub_url=hysteria2://k3ysecret@relay-9.example.com:443?insecure=1#x"
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "1" "$?" "a key with no check of the certificate"
assert_eq "key_unsupported" "$(_last CODE)" "is refused"
case $(_last MESSAGE) in *certificate*) _t_ok ;; *) _t_bad "and the message says why: $(_last MESSAGE)" ;; esac
assert_eq "$_sha" "$(sha256sum < "$GATYGO_STATE/xray.json")" "the config stays"
assert_eq "0" "$(cat "$SYSLOG_STUB_FILE" "$tmp/stderr.log" | grep -c "k3ysecret")" "a key is never logged"

# --- connect with another link while there is a config: it is used at once, not with the next update
uci set gatygo.main.sub_url=$M/sub; gatygo_update 2>>"$tmp/stderr.log"
_mark; sh "$CLI" connect "trojan://k3ysecret@relay-9.example.com:443#Other" 2>>"$tmp/stderr.log"
assert_eq "0 Other trojan" "$? $(cat "$GATYGO_STATE/profile") $(jq -r '.outbounds[0].protocol' "$GATYGO_STATE/xray.json")" "connect with a key over a subscription"
_mark; sh "$CLI" connect "$M/sub-links" 2>>"$tmp/stderr.log"
assert_eq "0 📍 Alpha" "$? $(cat "$GATYGO_STATE/profile")" "connect with a link over a key"

# --- the user's own routing (lib/routing.sh), for a subscription without one, here a server's key: the
#     files of the author chosen are downloaded, and the config is made of the categories they have
GATYGO_STATE="$tmp/state-own" GATYGO_ASSETS="$tmp/assets-own"; mkdir -p "$GATYGO_ASSETS"
export GATYGO_GITHUB=$M/geo
RSRC=$tmp/geo-src/hydraponique/roscomvpn-geosite/releases/latest/download RIP=$tmp/geo-src/hydraponique/roscomvpn-geoip/releases/latest/download
ASRC=$tmp/geo-src/itdoginfo/allow-domains/releases/latest/download
# _dats DIR SITES IPS — a pair of files with these categories
_dats() {
    python3 - "$@" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", "/src/tools/gen-geodat.py")
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
g.GEOSITE = {c.upper(): [(2, c + ".example")] for c in sys.argv[2].split()}
g.GEOIP = {c.upper(): ["198.51.100.0/24"] for c in sys.argv[3].split()}
g.main()
PYEOF
}
_dats "$RSRC" "win-spy youtube category-ru" x; _dats "$RIP" x "direct"; rm "$RSRC/geoip.dat" "$RIP/geosite.dat"
_dats "$ASRC" "russia-inside youtube" x; rm "$ASRC/geoip.dat"
mkdir -p "$tmp/bind"
printf '#!/bin/sh\necho "Filesystem 1K-blocks Used Available Use%% Mounted on"\necho "overlay 99999 1 ${FREE_KB:-99999} 1%% /"\n' > "$tmp/bind/df"; chmod +x "$tmp/bind/df"
_path=$PATH; PATH=$tmp/bind:$PATH
# _rules — what the config does with the categories; _files — the dats of the assets dir and their mark
_rules() { jq -r '[.routing.rules[] | .outboundTag as $t | (.domain // .ip)[]? | select(startswith("geosite:") or startswith("geoip:")) | "\(.)>\($t)"] | join(" ")' "$GATYGO_STATE/xray.json"; }
_files() { echo "$(cd "$GATYGO_ASSETS" && ls | tr '\n' ' ')$(gatygo_geo_mark)"; }
_logged() { grep -c "$1" "$SYSLOG_STUB_FILE"; }
_state() { cat "$GATYGO_STATE/xray.json" "$GATYGO_STATE/geo-source.env" "$GATYGO_ASSETS"/*.dat | sha256sum; }
_choose() { uci delete gatygo.routing; uci set gatygo.routing=routing; for _l; do uci add_list "gatygo.routing.$_l"; done; }
# _save — Save & Apply on a running VPN, as reload_service does it; exit status of the update
_save() { sh "$CLI" apply 2>>"$tmp/stderr.log" || echo "apply: $?"; sh "$CLI" update settings 2>>"$tmp/stderr.log"; }
KEY="trojan://k3ysecret@relay-9.example.com:443#Mine"
uci set "gatygo.main.sub_url=$KEY"; uci set gatygo.main.profile=''; uci set gatygo.main.update_interval=off
_g0=$(_geo_requests); gatygo_update 2>>"$tmp/stderr.log"; _plain=$(sha256sum < "$GATYGO_STATE/xray.json")
_choose rest=direct proxy=geosite:youtube; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 $_g0 $_plain" "$? $(_geo_requests) $(sha256sum < "$GATYGO_STATE/xray.json")" "no author: nothing downloaded, the config of before"

_choose source=roscomvpn block=geosite:win-spy proxy=geosite:youtube direct=geosite:category-ru direct=geoip:direct
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 $_plain" "$? $(sha256sum < "$GATYGO_STATE/xray.json")" "apply does not build a config without the author's files"
assert_exit 1 "and is no failure" test "$(_last CODE)" = settings_failed
_mine() { uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=mine.example'; uci set 'gatygo.@rule[0].to=direct'; }
_names() { jq -r '[.routing.rules[].domain[0]? // empty] | join(" ")' "$GATYGO_STATE/xray.json"; }
_mine; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 domain:mine.example" "$? $(_names)" "no choice in force yet: my rules work as without lists"
uci delete 'gatygo.@rule[0]'; sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"; assert_eq "0 $_plain" "$? $(sha256sum < "$GATYGO_STATE/xray.json")" "so does a switch of the country"
uci set gatygo.main.profile=''
GATYGO_GITHUB=$M/geo-missing; _save
assert_eq "0 warning lists_pending $_plain" "$? $(_last RESULT) $(_last CODE) $(sha256sum < "$GATYGO_STATE/xray.json")" "his files cannot be had, no choice in force: the update goes through as without lists, with a warning"
# without lists again: nothing waits, and the result does not say so any more (its time is the update's)
sed -i 's/^TIME=.*/TIME=1795800000/' "$GATYGO_STATE/last-update.env"
_choose; sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 ok updated 1795800000 $_plain" "$? $(_last RESULT) $(_last CODE) $(_last TIME) $(sha256sum < "$GATYGO_STATE/xray.json")" "the choice is taken back: the warning goes"
_choose source=roscomvpn block=geosite:win-spy proxy=geosite:youtube direct=geosite:category-ru direct=geoip:direct
GATYGO_GITHUB=$M/geo
_save; assert_eq "0 ok" "$? $(_last RESULT)" "updates only by hand: a chosen author is reason enough for one"
assert_eq "geosite:win-spy>block geosite:youtube>proxy geosite:category-ru>direct geoip:direct>direct" "$(_rules)" "the categories are in the config"
assert_eq "geoip.dat geosite.dat roscomvpn" "$(_files)" "the files are there, small ones"
assert_exit 1 "on the flash" test -L "$GATYGO_ASSETS/geosite.dat"
assert_eq "1" "$(_logged "geo: RoscomVPN's geo files downloaded$")" "the log names the author"
_mark; _g0=$(_geo_requests); _n0=$(_skipped); _save
assert_eq "$_g0 $((_n0 + 1))" "$(_geo_requests) $(_skipped)" "Save & Apply with the same author: no update"
_choose source=roscomvpn rest=direct proxy=geosite:youtube
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=mine.example'; uci set 'gatygo.@rule[0].to=direct'
_save; assert_eq "$_g0 geosite:youtube>proxy direct" "$(_geo_requests) $(_rules) $(jq -r '.routing.rules[-1].outboundTag' "$GATYGO_STATE/xray.json")" "other categories: at once, from the files there"
assert_eq "geosite:youtube domain:mine.example" "$(_names)" "my rules go after the categories"
uci delete 'gatygo.@rule[0]'
sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"
assert_eq "0 geosite:youtube>proxy geosite:youtube" "$? $(_rules) $(jq -r '[.routing.rules[].domain[0]? // empty] | join(" ")' "$GATYGO_STATE/xray.json")" "a switch of the country keeps the user's routing"
uci set gatygo.main.profile=''

# a category the files do not have: left out, one warning, the choice stays
_choose source=roscomvpn proxy=geosite:youtube proxy=geosite:nowhere direct=geoip:nobody
_w0=$(_logged '\[warn\] routing: ')
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 geosite:youtube>proxy" "$? $(_rules)" "a missing category: the rest works"
assert_eq "$((_w0 + 1)) 1" "$(_logged '\[warn\] routing: ') $(_logged "routing: left out, RoscomVPN's geo files have no such category: geosite:nowhere geoip:nobody$")" "one warning names them"
assert_eq "geosite:youtube geosite:nowhere" "$(uci get gatygo.routing.proxy)" "the settings keep them"
# it goes from the files with the daily update
_dats "$RSRC" "win-spy category-ru" x; rm "$RSRC/geoip.dat"; touch -d '+1 day' "$RSRC/geosite.dat"
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat
gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0 ok " "$? $(_last RESULT) $(_rules)" "the last category goes from the files: the update goes through without it"
assert_eq "10.0.0.0/8 tcp,udp" "$(jq -r '"\([.routing.rules[] | select(.ip)][0].ip[0]) \(.routing.rules[-1].network)"' "$GATYGO_STATE/xray.json")" "what is left is still the user's routing"
_dats "$RSRC" "win-spy youtube category-ru" x; rm "$RSRC/geoip.dat"; touch -d '+2 days' "$RSRC/geosite.dat"
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "geosite:youtube>proxy" "$(_rules)" "it is back in the files: back in the config"

# a damaged daily download of the author in use is a failed download: the files there stay, and the fresh
# subscription goes in
uci set "gatygo.main.sub_url=trojan://k3ysecret@relay-11.example.com:443#Mine"
mv "$RSRC/geosite.dat" "$tmp/good.dat"; echo damaged > "$RSRC/geosite.dat"; touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat
_g0=$(cat "$GATYGO_STATE/geo-source.env" "$GATYGO_ASSETS"/*.dat | sha256sum); _w0=$(_logged "geo download failed; keeping the current geo files$")
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 ok updated geosite:youtube>proxy 1" "$? $(_last RESULT) $(_last CODE) $(_rules) $(grep -c relay-11 "$GATYGO_STATE/xray.json" | sed 's/^[1-9].*/1/')" "a damaged daily download: the fresh subscription is installed"
assert_eq "$_g0 $((_w0 + 1)) 1" "$(cat "$GATYGO_STATE/geo-source.env" "$GATYGO_ASSETS"/*.dat | sha256sum) $(_logged "geo download failed; keeping the current geo files$") $(_logged "geo: the downloaded geosite.dat is not a geo file$")" "the files there stay, the log says so"
mv "$tmp/good.dat" "$RSRC/geosite.dat"; uci set "gatygo.main.sub_url=$KEY"; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 ok geosite:youtube>proxy" "$? $(_last RESULT) $(_rules)" "the next one is good"

# another author, and his files cannot be had: the choice in force stays, and the result says why
_choose source=allow-domains rest=direct proxy=geosite:youtube; _s0=$(_state)
for _way_bad in "geo-cut:could not be downloaded" "geo-missing:could not be downloaded" "geo-bad:allow-domains' geo files do not fit"; do
    GATYGO_GITHUB=$M/${_way_bad%%:*}; _save; assert_eq "0 warning lists_pending $_s0" "$? $(_last RESULT) $(_last CODE) $(_state)" "${_way_bad%%:*}: the config, the files and their record stay"
    case $(_last MESSAGE) in *"${_way_bad#*:}"*) _t_ok ;; *) _t_bad "${_way_bad%%:*}: the result says why: $(_last MESSAGE)" ;; esac
done
# the servers of a fresh subscription do not wait for them either
uci set "gatygo.main.sub_url=trojan://k3ysecret@relay-10.example.com:443#Mine"
for _way_bad in geo-missing geo-bad; do
    GATYGO_GITHUB=$M/$_way_bad; _g0=$(curl -fs $M/log | jq length); sh "$CLI" update 2>>"$tmp/stderr.log"
    assert_eq "0 lists_pending geosite:youtube>proxy roscomvpn 1" "$? $(_last CODE) $(_rules) $(gatygo_geo_mark) $(grep -c relay-10 "$GATYGO_STATE/xray.json" | sed 's/^[1-9].*/1/')" "$_way_bad: the new server is in the config, with the choice in force"
    assert_exit 0 "$_way_bad: the files are tried every time" test "$(curl -fs $M/log | jq length)" -gt $((_g0 + 1))
done
uci set "gatygo.main.sub_url=$KEY"; sh "$CLI" update 2>>"$tmp/stderr.log"
# the other settings do not wait for his files: they are built with the choice in force
GATYGO_GITHUB=$M/geo-missing; _mine; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 geosite:youtube domain:mine.example proxy" "$? $(_names) $(jq -r '.routing.rules[-1].outboundTag' "$GATYGO_STATE/xray.json")" "GitHub is down: my rules work, the author in force stays"
uci delete 'gatygo.@rule[0]'; sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"
assert_eq "0 geosite:youtube ok" "$? $(_names) $(_gatygo_env_get "$GATYGO_RUN/last-select.env" RESULT)" "GitHub is down: the country is switched"
uci set gatygo.main.profile=''
assert_eq "lists_pending" "$(_last CODE)" "the new author is still waited for, and the result says so"
_choose source=roscomvpn proxy=geosite:youtube proxy=geosite:nowhere direct=geoip:nobody; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 ok updated" "$? $(_last RESULT) $(_last CODE)" "the author in force again: the warning goes"
# the new config cannot be written: nothing is installed at all
_choose source=allow-domains rest=direct proxy=geosite:russia-inside; GATYGO_GITHUB=$M/geo; _s0=$(_state)
printf '#!/bin/sh\ncase "$*" in *"$GATYGO_STATE/xray.json"*) [ -z "$NO_ROOM" ] || exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$tmp/bind/cp"; chmod +x "$tmp/bind/cp"
NO_ROOM=1 sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_eq "1 error write_failed $_s0" "$? $(_last RESULT) $(_last CODE) $(_state)" "a config that cannot be written: the files, their record and the config stay"
_choose source=allow-domains rest=direct proxy=geosite:russia-inside direct=geoip:direct
_save; assert_eq "0 geosite.dat allow-domains geosite:russia-inside>proxy" "$? $(_files) $(_rules)" "allow-domains after RoscomVPN: no geoip.dat is left, its categories are left out"
touch "$GATYGO_ASSETS/geosite.dat"; _g0=$(_geo_requests); gatygo_update 2>>"$tmp/stderr.log"
assert_eq "$_g0" "$(_geo_requests)" "and it is not asked for again and again"
# the files are there as the provider's, from the same URLs: the server has nothing newer, and they are the author's
_choose source=roscomvpn proxy=geosite:youtube; _save
set -- $(gatygo_geo_author_urls roscomvpn); gatygo_geo_record "$1" "$2"; rm -f "$GATYGO_STATE/routing.json"
_save; assert_eq "0 geosite:youtube>proxy roscomvpn" "$? $(_rules) $(gatygo_geo_mark)" "the provider's files of the same URLs become the author's"
# the files the page downloaded for the choice are the ones the update installs
_lists_wait() { for _ in $(seq 1 100); do sh "$CLI" routing lists "$1" 2>>"$tmp/stderr.log" | jq -e '.state == "downloading"' >/dev/null || break; sleep 0.1; done; }
_choose source=roscomvpn proxy=geosite:youtube; _lists_wait allow-domains; _g0=$(_geo_requests)
sh "$CLI" update 2>>"$tmp/stderr.log"; assert_exit 0 "an update of before Save leaves them" test -s "$GATYGO_RUN/geo-lists/names.json"
_choose source=allow-domains proxy=geosite:russia-inside; _g0=$(_geo_requests); _save
assert_eq "0 ok geosite:russia-inside>proxy geosite.dat allow-domains $_g0" "$? $(_last RESULT) $(_rules) $(_files) $(_geo_requests)" "chosen on the page and saved: not downloaded twice"
assert_exit 1 "nothing waits any more" test -e "$GATYGO_RUN/geo-lists"
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS/geosite.dat"; _g0=$(_geo_requests); gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 $((_g0 + 1)) allow-domains" "$? $(_geo_requests) $(gatygo_geo_mark)" "the daily update asks for newer ones as ever"
# saved before the page's download ended: one download, not two (it is held while $tmp/hold is there)
printf '#!/bin/sh\nwhile [ -n "$HOLD" ] && [ -e "%s" ]; do sleep 0.1; done\nexec /usr/bin/curl "$@"\n' "$tmp/hold" > "$tmp/bind/curl"; chmod +x "$tmp/bind/curl"; hash -r; : > "$tmp/hold"
_pages() { echo "$(ps -o args | grep '[r]outing lists' | sort -u | wc -l) $(ls "$GATYGO_RUN" | grep -c lists)"; }
_choose; HOLD=1 sh "$CLI" routing lists roscomvpn >/dev/null 2>>"$tmp/stderr.log"; sleep 0.3; assert_eq "1 2" "$(_pages)" "the page downloads"
_choose source=roscomvpn proxy=geosite:youtube; _save
assert_eq "0 ok geosite:youtube>proxy roscomvpn 0 0" "$? $(_last RESULT) $(_rules) $(gatygo_geo_mark) $(_pages)" "the update downloads them, the page's download is stopped"
# the same after a reboot: the files that wait are taken, a download that runs is stopped
rm "$GATYGO_ASSETS"/*.dat; HOLD='' ; _lists_wait roscomvpn; _g0=$(_geo_requests)
gatygo_geo_restore 2>>"$tmp/stderr.log"; assert_eq "0 geosite.dat $_g0 0 0" "$? $(ls "$GATYGO_ASSETS" | grep geosite) $(_geo_requests) $(_pages)" "after a reboot: the page has them already"
rm "$GATYGO_ASSETS"/*.dat; HOLD=1 sh "$CLI" routing lists roscomvpn >/dev/null 2>>"$tmp/stderr.log"; sleep 0.3
gatygo_geo_restore 2>>"$tmp/stderr.log"; assert_eq "0 $((_g0 + 2)) 0 0" "$? $(_geo_requests) $(_pages)" "or has them on the way: one download"
rm "$tmp/hold" "$tmp/bind/curl"; hash -r; _choose source=allow-domains proxy=geosite:russia-inside; _save
# a backup brings the choice back as Save does
sh "$CLI" backup > "$tmp/lists.json"; _choose; _save; assert_eq " " "$(_rules) $(_files)" "no lists"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bind/init"; chmod +x "$tmp/bind/init"
mkdir -p "$tmp/sys/etc/config" # restore makes the config of the app's devices there
GATYGO_SYSROOT="$tmp/sys" GATYGO_INIT="$tmp/bind/init" sh "$CLI" restore "$tmp/lists.json" 2>>"$tmp/stderr.log"
assert_eq "0 allow-domains" "$? $(uci -q get gatygo.routing.source)" "the backup is restored"; _save
assert_eq "0 geosite:russia-inside>proxy geosite.dat allow-domains" "$? $(_rules) $(_files)" "restored: the choice is in force, its files are here"
# too little space: RAM
_choose source=allow-domains proxy=geosite:youtube; _save
_choose source=roscomvpn proxy=geosite:youtube; export FREE_KB=5000
_save; assert_eq "0 $GATYGO_RUN/geo/geosite.dat $GATYGO_RUN/geo/geoip.dat roscomvpn" "$? $(readlink "$GATYGO_ASSETS/geosite.dat") $(readlink "$GATYGO_ASSETS/geoip.dat") $(gatygo_geo_mark)" "less than 5 MB would be left: the files are in RAM"
# a reboot: the files are gone. Nothing can be built with them, and nothing is built without them
_built() { cat "$GATYGO_STATE/xray.json" "$GATYGO_STATE/routing.json" 2>&1 | sha256sum; }
rm -rf "$GATYGO_RUN"; mkdir "$GATYGO_RUN"; _b0=$(_built)
sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"
assert_eq "0 warning geo_wait $_b0" "$? $(_gatygo_env_get "$GATYGO_RUN/last-select.env" RESULT) $(_gatygo_env_get "$GATYGO_RUN/last-select.env" CODE) $(_built)" "select while the files are away: the user's routing stays, the switch waits"
assert_eq "Mine" "$(uci get gatygo.main.profile)" "the country is saved"
touch "$GATYGO_RUN/stopped"; _mine; _n0=$(_logged "apply: once the geo files are here$"); sh "$CLI" apply wait 2>>"$tmp/stderr.log"
assert_eq "0 $((_n0 + 1)) $_b0" "$? $(_logged "apply: once the geo files are here$") $(_built)" "Save & Apply with the VPN stopped meanwhile: put off"
_choose source=allow-domains proxy=geosite:youtube; GATYGO_GITHUB=$M/geo-missing; sh "$CLI" update 2>>"$tmp/stderr.log"
assert_eq "1 geo_wait $_b0" "$? $(_last CODE) $(_built)" "nor can an update fall back to them: an error, nothing changes"
_nofiles() { case $(_last MESSAGE) in "nothing can be built until the geo files are here"*) echo said ;; *) _last MESSAGE ;; esac; }
assert_eq "said" "$(_nofiles)" "the result does not speak of a test that never ran"
_choose source=roscomvpn proxy=geosite:youtube; sh "$CLI" update 2>>"$tmp/stderr.log"
assert_eq "1 geo_wait $_b0 said" "$? $(_last CODE) $(_built) $(_nofiles)" "the author in force, his files gone: the same"
GATYGO_GITHUB=$M/geo
printf '#!/bin/sh\n[ "$1 $2" != "run -test" ] || exit 23\nexec "%s" "$@"\n' "$GATYGO_XRAY" > "$tmp/bind/xray-no"; chmod +x "$tmp/bind/xray-no"
GATYGO_XRAY="$tmp/bind/xray-no" sh "$CLI" update 2>>"$tmp/stderr.log"
assert_eq "1 test_failed $_b0" "$? $(_last CODE) $(_built)" "they came, and xray does not take the config: that is the result"
rm "$GATYGO_RUN/stopped"
assert_exit 0 "the files are back" gatygo_geo_restore
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 geosite:youtube domain:mine.example" "$? $(_names)" "what was saved meanwhile is built"
uci delete 'gatygo.@rule[0]'; uci set gatygo.main.profile=''
unset FREE_KB

# the provider starts to give routing: its rules and files, as without a choice; it stops: the choice again
uci set gatygo.main.sub_url=$M/sub; gatygo_update 2>>"$tmp/stderr.log"; assert_eq "0" "$?" "the provider gives routing: the update succeeds"
_x=$(sha256sum < "$GATYGO_STATE/xray.json")
assert_eq "$M/geo/geosite.dat ||" "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOSITE_URL) |$(gatygo_geo_mark)|$(ls "$GATYGO_RUN/geo")" "its files replace the author's"
assert_eq "$(sha256sum < "$FIXTURES/geo/geoip.dat")" "$(sha256sum < "$GATYGO_ASSETS/geoip.dat")" "on the flash"
_choose; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "$_x" "$(sha256sum < "$GATYGO_STATE/xray.json")" "the choice changes nothing there"
_choose source=roscomvpn proxy=geosite:youtube
uci set "gatygo.main.sub_url=$KEY"; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 geosite:youtube>proxy roscomvpn" "$? $(_rules) $(gatygo_geo_mark)" "the provider gives none any more: the choice is in force again"
# rules of the provider without geo data: no geo files at all
uci set gatygo.main.sub_url=$M/sub-nogeo; gatygo_geo_drop; rm -f "$GATYGO_STATE/geo-urls.env"; uci set "gatygo.main.sub_url=$KEY"; gatygo_update 2>>"$tmp/stderr.log"
uci set gatygo.main.sub_url=$M/sub-nogeo; gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 " "$? $(_files)" "rules that name no geo data: the author's files and their record go"

# Loyalsoldier's files are there for a subscription that names geo data; the user chooses them: the same ones
uci set gatygo.main.sub_url=$M/sub-norouting; gatygo_update 2>>"$tmp/stderr.log"
_choose source=loyalsoldier direct=geosite:local; uci set "gatygo.main.sub_url=$KEY"; _l0=$(_loyal); _g0=$(_logged "geo: Loyalsoldier's geo files downloaded$")
gatygo_update 2>>"$tmp/stderr.log"
assert_eq "0 geosite:local>direct $_l0 $_g0" "$? $(_rules) $(_loyal) $(_logged "geo: Loyalsoldier's geo files downloaded$")" "the user's choice of Loyalsoldier: the files there are used"
assert_eq "default $GATYGO_RUN/geo/geosite.dat" "$(gatygo_geo_mark) $(readlink "$GATYGO_ASSETS/geosite.dat")" "one copy, in RAM"
# no lists any more: `gatygo apply` is enough
_choose; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 $_plain " "$? $(sha256sum < "$GATYGO_STATE/xray.json") $(_files)$(ls "$GATYGO_RUN/geo")" "no lists: the plain config, the files and their record go"
assert_eq "1" "$(_logged "geo: Loyalsoldier's geo files are not needed any more; removed$")" "the log does not blame the subscription"
# one damaged download of them does not keep the user's choice waiting for a day
_choose source=loyalsoldier direct=geosite:local; mkdir "$tmp/geo-src/default"; echo damaged > "$tmp/geo-src/default/geosite.dat"
_save; assert_eq "0 lists_pending $_plain" "$? $(_last CODE) $(sha256sum < "$GATYGO_STATE/xray.json")" "a damaged file: the config stays"
case $(_last MESSAGE) in *tomorrow*) _t_bad "the result does not speak of tomorrow: $(_last MESSAGE)" ;; *) _t_ok ;; esac
rm -r "$tmp/geo-src/default"; _save
assert_eq "0 geosite:local>direct" "$? $(_rules)" "the next update downloads them again"
# the provider names the same files in its header, its rules name no geo data: they are not the user's to drop
_choose; jq '[.[0] | .routing.rules = [{type: "field", domain: ["domain:own.example"], outboundTag: "direct"}] + .routing.rules[-1:] | del(.dns)]' "$FIXTURES/subscription.json" > "$tmp/own-rules.json"
_drop_state() {
    cp "$tmp/own-rules.json" "$GATYGO_STATE/subscription.json"; : > "$GATYGO_STATE/headers.env"; rm -f "$GATYGO_STATE/geo-urls.env" "$GATYGO_STATE/routing.json"
    uci set gatygo.main.sub_url=$M/sub-nogeo
}
_named() { printf "GATYGO_GEOSITE_URL='%s'\nGATYGO_GEOIP_URL='%s'\n" "$GATYGO_GEO_DEFAULT_BASE/geosite.dat" "$GATYGO_GEO_DEFAULT_BASE/geoip.dat"; }
_drop_state; _named > "$GATYGO_STATE/headers.env"; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 geoip.dat geosite.dat default" "$? $(_files)" "apply: files the provider's header names stay"
_drop_state; _named > "$GATYGO_STATE/geo-urls.env"; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 geoip.dat geosite.dat default" "$? $(_files)" "apply: files an earlier header named stay"
_drop_state; sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 " "$? $(_files)" "apply: nobody names them: they go"
uci set "gatygo.main.sub_url=$KEY"; gatygo_update 2>>"$tmp/stderr.log"
# (the update's own path, a config that cannot be written: the provider's files stay too)
_n0=$(_skipped); sh "$CLI" update settings 2>>"$tmp/stderr.log"; assert_eq "$((_n0 + 1))" "$(_skipped)" "and no update is needed"
uci set gatygo.main.sub_url=$M/sub; _s0=$(cat "$GATYGO_STATE/xray.json" | sha256sum); NO_ROOM=1 sh "$CLI" update 2>>"$tmp/stderr.log"
assert_eq "1 write_failed $_s0 " "$? $(_last CODE) $(sha256sum < "$GATYGO_STATE/xray.json") $(_files)" "the provider's config cannot be written: its files are not installed either"
uci delete gatygo.routing

# --- the provider's routing beside a list of links (lib/record.jq), in a header, a line or a file of its own
# (its addresses are never the router's own: the server has a name here)
echo "127.0.0.1 files.example" >> /etc/hosts; F=http://files.example:8789
GATYGO_STATE="$tmp/state-rec" GATYGO_ASSETS="$tmp/assets-rec" SRC=$tmp/geo-src; mkdir -p "$GATYGO_ASSETS"
# (the server gives a file of the same name in GEO_DIR for one it does not have)
rm -f "$SRC"/*.dat; PSRC=$SRC/prov; _dats "$PSRC" "win-spy youtube category-ru" "direct"
LINK="trojan://k3ysecret@192.0.2.9:443?sni=relay.example#Mine"
_b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
# _panel HEADERS [LINE] — what the provider sends from now on; _up — an update; what comes of it
_panel() { printf '%s\n' "$LINK" ${2:+"$2"} > "$SRC/sub.body"; printf '%s' "${1:+$1
}" > "$SRC/sub.headers"; }
_up() { gatygo_update 2>>"$tmp/stderr.log"; _urc=$?; echo "$_urc $(_last CODE) $(gatygo_routing_mode "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env")"; }
_way_of() { jq -r '[.routing.rules[] | select(.domain) | "\(.domain | join(","))>\(.outboundTag)"] | join(" ")' "$GATYGO_STATE/xray.json"; }
_cfg() { sha256sum < "$GATYGO_STATE/xray.json"; }
uci set gatygo.main.sub_url=$M/sub-file; uci set gatygo.main.profile=''
_panel ''; assert_eq "0 updated own" "$(_up)" "no routing sent"; _plain=$(_cfg)
GEO="\"Geositeurl\":\"$F/geo/prov/geosite.dat\",\"Geoipurl\":\"$F/geo/prov/geoip.dat\""
FLAT="{\"BlockSites\":[\"geosite:win-spy\"],\"ProxySites\":[\"geosite:youtube\"],\"DirectSites\":[\"geosite:category-ru\",\"domain:home.example\"],\"DirectIp\":[\"geoip:direct\"],\"DomesticDNSIP\":\"9.9.9.9\",$GEO}"
FLAT_WAY="geosite:win-spy>block geosite:youtube>proxy geosite:category-ru,domain:home.example>direct"
_panel "routing: app://routing/onadd/$(_b64 "$FLAT")"
assert_eq "0 updated provider $FLAT_WAY" "$(_up) $(_way_of)" "the routing header, a flat record"
assert_eq "-rw------- $F/geo/prov/geosite.dat record" "$(ls -l "$GATYGO_STATE/provider-routing.json" | cut -c1-10) $(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOSITE_URL) $(gatygo_geo_mark)" "the record is kept 0600; its geo files are marked as its own"
assert_eq "9.9.9.9" "$(jq -r '.dns.servers[] | objects | select(.tag == "gatygo-dns-direct") | .address' "$GATYGO_STATE/xray.json")" "its DNS"
_n0=$(_logged "remote DNS is missing"); _i0=$(ls -i "$GATYGO_STATE/provider-routing.json"); _g0=$(_geo_requests); _c0=$(_cfg)
assert_eq "0 updated provider 0" "$(_up) $(_last RESTARTED)" "the same again"
assert_eq "1 $_n0 $_i0 $_g0" "$_n0 $(_logged "remote DNS is missing") $(ls -i "$GATYGO_STATE/provider-routing.json") $(_geo_requests)" "what it lacks is logged once, nothing is written or downloaded"
# select and apply ask nobody
_m=$(curl -fs $M/log | jq length); _mine; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 $FLAT_WAY domain:mine.example>direct tcp,udp" "$? $(_way_of) $(jq -r '.routing.rules[-1].network' "$GATYGO_STATE/xray.json")" "apply: my rule goes after the provider's and before its catch-all"
uci delete 'gatygo.@rule[0]'; sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"
assert_eq "0 $_c0 $((_m + 1))" "$? $(_cfg) $(curl -fs $M/log | jq length)" "select: the same config, no request"
uci set gatygo.main.profile=''
# the user's choice waits while the provider gives routing
_choose source=roscomvpn proxy=geosite:youtube; assert_eq "0 updated provider $_c0" "$(_up) $(_cfg)" "the user's choice changes nothing"; _choose

# the other places and forms
_panel '' "://routing/add/$(_b64 '{"DirectSites":["line.example"]}')"
assert_eq "0 updated provider line.example>direct" "$(_up) $(_way_of)" "a line in the list"
_panel "routing: \"$(_b64 '{"domainStrategy":"AsIs","rules":[{"type":"field","outboundTag":"direct","domain":["x.example"]}]}')\""
assert_eq "0 updated provider x.example>direct" "$(_up) $(_way_of)" "xray's rules in bare base64"
printf '{"DirectSites":["auto.example"]}' > "$SRC/r.json"
_panel "autorouting: app://autorouting/onadd/$F/geo/r.json
routing: $(_b64 '{"DirectSites":["h.example"]}')" "://routing/add/$(_b64 '{"DirectSites":["line.example"]}')"
assert_eq "0 updated provider auto.example>direct" "$(_up) $(_way_of)" "autorouting goes over the others"
_b64 '{"DirectSites":["auto2.example"]}' > "$SRC/r.json"; _panel '' "://autorouting/onadd/$F/geo/r.json"
assert_eq "0 updated provider auto2.example>direct" "$(_up) $(_way_of)" "a line of it, the file in base64, from the same address"
# its file cannot be had, or is none: the record of the last time, from the same address alone
rm "$SRC/r.json"; assert_eq "0 updated provider auto2.example>direct" "$(_up) $(_way_of)" "the file is gone: the last one"
echo '<html>Bad gateway</html>' > "$SRC/r.json"; assert_eq "0 updated provider auto2.example>direct" "$(_up) $(_way_of)" "a page in its place: the last one"
python3 -c 'print("{\"DirectSites\":[" + "\"a.example\"," * 100000 + "\"a.example\"]}")' > "$SRC/r.json"
assert_eq "0 updated provider auto2.example>direct" "$(_up) $(_way_of)" "more than 1 MB: the last one"
_panel "autorouting: ://autorouting/add/$F/geo/other.json"; assert_eq "0 updated unreadable $_plain" "$(_up) $(_cfg)" "another address, no file: no routing, and the page is told"
printf '{"DirectSites":["auto3.example"]}' > "$SRC/other.json"; assert_eq "0 updated provider auto3.example>direct" "$(_up) $(_way_of)" "it is there"
_panel "autorouting: ://autorouting/add/$F/redirect"; assert_eq "0 updated unreadable" "$(_up)" "a redirect to plain http is refused"
_panel "routing: off" "://routing/add/$(_b64 "$FLAT")"; assert_eq "0 updated own $_plain" "$(_up) $(_cfg)" "off"
assert_exit 1 "no record is kept" test -e "$GATYGO_STATE/provider-routing.json"
_panel "routing: $(_b64 "{\"DirectSites\":[],\"DirectIp\":[\"10.0.0.0/8\"],$GEO}")"; _n0=$(_logged "the provider's record")
assert_eq "0 updated own $_plain $_n0" "$(_up) $(_cfg) $(_logged "the provider's record")" "geo files and no rules: no routing, and nothing to say of it"

# anything else never breaks an update
printf '%s\n' 'not-base64!' "$(_b64 'not json')" "$(_b64 '{"DirectSites":{"a":["b"]},"BlockIp":"x"}')" "$(_b64 '[[[]]]')" "';reboot;'" '$(reboot)' 'a"b' '://routing/onadd/' '://routing/onadd/file:///etc/passwd' \
    "$(_b64 '{"DirectSites":["a\nb","\"","regexp:("],"DnsHosts":{"\"":"\n"},"DomainStrategy":["x"]}')" > "$tmp/hostile"
while read -r _v; do
    _panel "routing: $_v"; assert_eq "0 updated unreadable $_plain" "$(_up) $(_cfg)" "a header: $_v"
    case $_v in *://*) _panel '' "$_v"; assert_eq "0 updated $_plain" "$(_up | cut -d' ' -f1,2) $(_cfg)" "a line: $_v" ;; esac
done < "$tmp/hostile"
_panel "routing: $(_b64 "{\"DirectSites\":[\"geosite:x\"],\"Geositeurl\":\"-K/etc/passwd\",\"Geoipurl\":\"x'y\"}")"
GATYGO_GEO_DEFAULT_BASE=$M/geo-missing; assert_eq "0 lists_pending $_plain" "$(_up | cut -d' ' -f1,2) $(_cfg)" "geo files' addresses that are none: the default files are asked for"
GATYGO_GEO_DEFAULT_BASE=$M/geo/default

# --- its geo files
rm -f "$GATYGO_ASSETS"/*.dat "$GATYGO_STATE/geo-source.env"
_panel "routing: $(_b64 "$FLAT")"; mv "$PSRC" "$PSRC.away"
assert_eq "0 lists_pending provider $_plain" "$(_up) $(_cfg)" "they cannot be had and were never here: the servers go in, without its routing"
case $(_last MESSAGE) in *"could not be downloaded; everything goes through the VPN until"*) _t_ok ;; *) _t_bad "the result says why: $(_last MESSAGE)" ;; esac
mv "$PSRC.away" "$PSRC"; assert_eq "0 updated provider $FLAT_WAY" "$(_up) $(_way_of)" "the next update brings them"
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat; mv "$PSRC" "$PSRC.away"; LINK="trojan://k3ysecret@192.0.2.12:443?sni=relay.example#Mine"; _panel "routing: $(_b64 "$FLAT")"
assert_eq "0 updated provider $FLAT_WAY" "$(_up) $(_way_of)" "no new ones: those here stay in use"
mkdir "$PSRC"; echo damaged > "$PSRC/geosite.dat"; cp "$PSRC.away/geoip.dat" "$PSRC/"; _f0=$(cat "$GATYGO_ASSETS"/*.dat | sha256sum)
assert_eq "0 updated provider $FLAT_WAY $_f0" "$(_up) $(_way_of) $(cat "$GATYGO_ASSETS"/*.dat | sha256sum)" "damaged ones: a failed download"
rm -r "$PSRC"; mv "$PSRC.away" "$PSRC"
_panel "routing: $(_b64 "{\"ProxySites\":[\"geosite:youtube\",\"geosite:nowhere\"],$GEO}")"
assert_eq "0 updated provider geosite:youtube>proxy 1" "$(_up) $(_way_of) $(_logged "routing: left out, the geo files have no such category: geosite:nowhere$")" "a category they do not have"
# nothing of it is left: the user's choice is in force
_panel "routing: $(_b64 "{\"ProxySites\":[\"geosite:nowhere\"],\"GlobalProxy\":\"false\",$GEO}")"
assert_eq "0 updated unreadable $(jq -r '.outbounds[0].tag' "$GATYGO_STATE/xray.json")" "$(_up) $(jq -r '.routing.rules[-1].outboundTag' "$GATYGO_STATE/xray.json")" "no category of it is there: unreadable, not everything direct"
_choose source=roscomvpn proxy=geosite:youtube
assert_eq "0 updated unreadable geosite:youtube>proxy roscomvpn" "$(_up) $(_way_of) $(gatygo_geo_mark)" "with the user's choice"
_panel "routing: $(_b64 "$FLAT")"; assert_eq "0 updated provider $FLAT_WAY record" "$(_up) $(_way_of) $(gatygo_geo_mark)" "the provider's is good again: it is in force, with its files"
assert_eq "$(cat "$GATYGO_STATE/provider-routing.json")" "$(cat "$GATYGO_STATE/routing.json")" "what the config is made with is noted"
_choose

# no addresses: the default files, in RAM, as for Xray JSON
mkdir -p "$SRC/default"; _dats "$SRC/default" "youtube category-ru" "direct"
_panel "routing: $(_b64 '{"ProxySites":["geosite:youtube"],"DirectSites":["geosite:category-ru"]}')"; D_WAY="geosite:youtube>proxy geosite:category-ru>direct"
assert_eq "0 updated provider $D_WAY default" "$(_up) $(_way_of) $(gatygo_geo_mark)" "the default files"
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 $D_WAY default $GATYGO_RUN/geo/geosite.dat" "$? $(_way_of) $(gatygo_geo_mark) $(readlink "$GATYGO_ASSETS/geosite.dat")" "apply leaves them"
rm -rf "$GATYGO_RUN"; mkdir "$GATYGO_RUN"; _c0=$(_cfg); _mine
sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 $_c0" "$? $(_cfg)" "a reboot: nothing is built without them"
assert_exit 0 "their arrival builds it" test -e "$GATYGO_RUN/apply-wanted"
sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"; assert_eq "0 geo_wait $_c0" "$? $(_gatygo_env_get "$GATYGO_RUN/last-select.env" CODE) $(_cfg)" "nor is a switch of the country"
uci set gatygo.main.profile=''; mv "$SRC/default" "$SRC/default.away"; mkdir "$SRC/default"; echo damaged > "$SRC/default/geosite.dat"; cp "$SRC/default.away/geoip.dat" "$SRC/default/"
assert_eq "1 geo_wait $_c0" "$(_up | cut -d' ' -f1,2) $(_cfg)" "nor by an update that cannot get them"
assert_eq "said" "$(_nofiles)" "and the result says why"
rm -r "$SRC/default"; mv "$SRC/default.away" "$SRC/default"; _dats "$SRC/default" "youtube" "direct"
assert_exit 0 "they come, one category less" gatygo_geo_restore
assert_eq "geosite:youtube>proxy domain:mine.example>direct" "$(_way_of)" "the config is built again without it"
uci delete 'gatygo.@rule[0]'; rm -r "$SRC/default"

# --- rules in the Xray JSON: the same config, byte for byte, whatever else is sent, and nothing is asked for it
# (the files here are those of the record until now: they are not for these rules)
_panel "routing: $(_b64 "$FLAT")"; assert_eq "0 updated provider record" "$(_up) $(gatygo_geo_mark)" "a record with files of its own"
cp "$FIXTURES/subscription.json" "$SRC/sub.body"; : > "$SRC/sub.headers"; mkdir -p "$SRC/default"; cp "$FIXTURES/geo/"*.dat "$SRC/default/"
assert_eq "0 updated provider" "$(_up)" "Xray JSON with rules"; _c0=$(_cfg)
_m=$(curl -fs $M/log | jq length)
printf '%s\n' "autorouting: ://autorouting/onadd/$F/geo/other.json" "routing: $(_b64 '{"BlockSites":["a.example"],"GlobalProxy":"false","RemoteDNSIP":"1.1.1.1"}')" > "$SRC/sub.headers"
assert_eq "0 updated provider $_c0" "$(_up) $(_cfg)" "a record beside it changes nothing"
assert_eq "0" "$(curl -fs $M/log | jq --argjson m "$_m" '[.[$m:][] | select(.path == "/geo/other.json")] | length')" "nor is its file asked for"
assert_exit 1 "nor kept" test -e "$GATYGO_STATE/provider-routing.json"
# Xray JSON without rules takes the record
jq '[.[0] | .routing.rules |= .[-1:] | del(.dns)]' "$FIXTURES/subscription.json" > "$SRC/sub.body"
assert_eq "0 updated provider auto3.example" "$(_up) $(jq -r '[.routing.rules[].domain[0]? // empty] | join(" ")' "$GATYGO_STATE/xray.json")" "Xray JSON without rules: the record is in force"
rm -r "$SRC/default"

# --- the geo files of a record: where they go, and what works while they are not here
_fresh() { uci set gatygo.main.profile=''; _choose "$@"; rm -rf "$GATYGO_STATE" "$GATYGO_ASSETS" "$GATYGO_RUN"; mkdir -p "$GATYGO_ASSETS" "$GATYGO_RUN"; }
_where() { for _n in geosite geoip; do if [ -L "$GATYGO_ASSETS/$_n.dat" ]; then echo ram; elif [ -f "$GATYGO_ASSETS/$_n.dat" ]; then echo flash; else echo none; fi; done | tr '\n' ' '; ls -A "$GATYGO_ASSETS" | grep -c 'tmp\|new'; }
_sel() { _gatygo_env_get "$GATYGO_RUN/last-select.env" CODE; }
GATYGO_STATE="$tmp/state-rec2" GATYGO_ASSETS="$tmp/assets-rec2"
printf '%s\n' "$LINK" > "$SRC/sub.body"
_fresh; _panel "routing: $(_b64 "$FLAT")"; assert_eq "0 updated provider flash flash 0" "$(_up) $(_where)" "small files: on the flash"
# a sysupgrade: the state is there, the files are not
rm "$GATYGO_ASSETS"/*.dat; _c0=$(_cfg); sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"
assert_eq "0 geo_wait $_c0" "$? $(_sel) $(_cfg)" "a sysupgrade: a switch of the country waits for them"
_mine; sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 $_c0" "$? $(_cfg)" "so does Save & Apply"
assert_exit 0 "and is noted" test -e "$GATYGO_RUN/apply-wanted"
assert_exit 0 "they come again without the subscription" gatygo_geo_restore; uci delete 'gatygo.@rule[0]'
_fresh; export FREE_KB=5000; assert_eq "0 updated provider ram ram 0 $FLAT_WAY" "$(_up) $(_where) $(_way_of)" "no room: in RAM"
rm -rf "$GATYGO_RUN"; mkdir "$GATYGO_RUN"; assert_exit 0 "a reboot: gone" gatygo_geo_gone
assert_exit 0 "and downloaded again" gatygo_geo_restore; assert_eq "ram ram 0" "$(_where)" "to the same place"; unset FREE_KB
# the flash takes no more in the middle of a file
printf '#!/bin/sh\nfor _a; do :; done\ncase "$1 $_a" in "-dp $GATYGO_ASSETS"/*) [ -z "$NO_BACK" ] || { echo cut > "$_a"; exit 1; } ;; esac\ncase "$_a" in "$GATYGO_ASSETS"/*) [ -z "$NO_FLASH" ] || case "$_a" in *$NO_FLASH*) echo cut > "$_a"; exit 1 ;; esac ;; *"$GATYGO_STATE"/xray.json*) [ -z "$NO_ROOM" ] || exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$tmp/bind/cp"; chmod +x "$tmp/bind/cp"; hash -r
export NO_FLASH=dat; _fresh; assert_eq "0 updated provider ram ram 0 $FLAT_WAY" "$(_up) $(_where) $(_way_of)" "the flash is full after all: in RAM"
# the files an Xray JSON names stay on the flash: with no room for them they count as not downloaded
uci set gatygo.main.sub_url=$M/sub; cp "$FIXTURES/geo/"*.dat "$SRC/"
for NO_FLASH in geosite geoip; do
    _fresh; assert_eq "1 test_failed none none 0" "$(_up | cut -d' ' -f1,2) $(_where)" "Xray JSON, no room for $NO_FLASH.dat: an error, nothing of it is left"
    assert_exit 1 "and no config without its files" test -e "$GATYGO_STATE/xray.json"
done
NO_FLASH=''; _fresh; assert_eq "0 updated flash flash 0" "$(_up | cut -d' ' -f1,2) $(_where)" "there is room"
_s0=$(_state); python3 - "$SRC" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", "/src/tools/gen-geodat.py")
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
g.GEOSITE["NEWER"] = [(2, "newer.example")]; k = next(iter(g.GEOIP)); g.GEOIP["NEWER"] = g.GEOIP[k]
g.main()
PYEOF
for NO_FLASH in geosite geoip; do
    touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat; assert_eq "0 updated $_s0 flash flash 0" "$(_up | cut -d' ' -f1,2) $(_state) $(_where)" "newer files, no room for $NO_FLASH.dat: both of the old ones stay"
done
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat; NO_FLASH='' NO_ROOM=1; export NO_ROOM
# (the file of before cannot be put back either: none is better than half of it, the start brings a new one)
cp -a "$GATYGO_ASSETS" "$tmp/assets.kept"; export NO_BACK=1 NO_FLASH=geoip; _up >/dev/null
assert_eq "none flash 0" "$(_where)" "an old file that cannot be put back: no half of it, and nothing beside"; unset NO_BACK; NO_FLASH=''
rm -rf "$GATYGO_ASSETS"; mv "$tmp/assets.kept" "$GATYGO_ASSETS"
printf '%s' x >> "$GATYGO_STATE/xray.json"; _s1=$(_state)
assert_eq "1 write_failed $_s1 0" "$(_up | cut -d' ' -f1,2) $(_state) $(_where | cut -d' ' -f3)" "no room for the config: the files of before stay too"
unset NO_ROOM NO_FLASH; assert_eq "0 updated flash flash 0" "$(_up | cut -d' ' -f1,2) $(_where)" "the next one is good"
assert_exit 1 "the newer files" test "$_s0" = "$(_state)"; rm -f "$SRC"/*.dat; uci set gatygo.main.sub_url=$M/sub-file

# a record whose files cannot be had: what was in force stays in force, the servers go in
AWAY="$F/geo/away/geosite.dat"; OTHER="{\"ProxySites\":[\"geosite:telegram\"],\"Geositeurl\":\"$AWAY\",\"Geoipurl\":\"$F/geo/away/geoip.dat\"}"
_kept() { case $(_last MESSAGE) in *"could not be downloaded; the routing stays as it was"*) echo kept ;; *) _last MESSAGE ;; esac; }
_pend() { gatygo_routing_pending "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env" && echo waits; }
_fresh source=roscomvpn proxy=geosite:youtube; _panel ''; assert_eq "0 updated own geosite:youtube>proxy" "$(_up) $(_way_of)" "the user's choice"
LINK="trojan://k3ysecret@192.0.2.21:443?sni=relay.example#Mine"; _panel "routing: $(_b64 "$OTHER")"
assert_eq "0 lists_pending provider geosite:youtube>proxy roscomvpn kept waits 1" "$(_up) $(_way_of) $(gatygo_geo_mark) $(_kept) $(_pend) $(grep -c 192.0.2.21 "$GATYGO_STATE/xray.json" | sed 's/^[1-9].*/1/')" "the user's choice in force stays until they come"
_mine; sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "0 geosite:youtube>proxy domain:mine.example>direct" "$? $(_way_of)" "with my rules"; uci delete 'gatygo.@rule[0]'
sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"; assert_eq "0 applied geosite:youtube>proxy" "$? $(_sel) $(_way_of)" "and a switch of the country"; uci set gatygo.main.profile=''
_dats "$SRC/away" telegram direct; assert_eq "0 updated provider geosite:telegram>proxy record " "$(_up) $(_way_of) $(gatygo_geo_mark) $(_pend)" "they come: the record is in force"
# another record, its files elsewhere and away: the one of before
_panel "routing: $(_b64 "$FLAT")"; mv "$PSRC" "$PSRC.away"
assert_eq "0 lists_pending provider geosite:telegram>proxy kept waits" "$(_up) $(_way_of) $(_kept) $(_pend)" "the record of before stays in force"
sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"; assert_eq "0 geosite:telegram>proxy" "$? $(_way_of)" "for a switch of the country too"; uci set gatygo.main.profile=''
mv "$PSRC.away" "$PSRC"; assert_eq "0 updated provider $FLAT_WAY " "$(_up) $(_way_of) $(_pend)" "the next update brings them"
uci set gatygo.main.update_interval=off; _n0=$(curl -fs $M/log | jq length); sh "$CLI" update settings 2>>"$tmp/stderr.log"
assert_eq "$((_n0 + 1))" "$(curl -fs $M/log | jq length)" "nothing waits: Save & Apply asks for nothing"

# --- a config with a record that xray does not take, and without it does: the record is not used
cat > "$tmp/bind/refusing" <<'SH'
#!/bin/sh
[ "$1 $2" = "run -test" ] && [ -n "$REFUSE" ] && grep -q "$REFUSE" "$4" && { echo "refused"; exit 23; }
exec "$REAL_XRAY" "$@"
SH
chmod +x "$tmp/bind/refusing"; export REAL_XRAY=$GATYGO_XRAY GATYGO_XRAY="$tmp/bind/refusing" REFUSE=refused.example
_refused() { _logged "routing: xray does not take the config with the provider's routing; it is not used$"; }
_choose; LINK="trojan://k3ysecret@192.0.2.22:443?sni=relay.example#Mine"; _panel "routing: $(_b64 '{"DirectSites":["refused.example"]}')"; _n0=$(_refused)
assert_eq "0 updated unreadable  1 $((_n0 + 1))" "$(_up) $(_way_of) $(grep -c 192.0.2.22 "$GATYGO_STATE/xray.json" | sed 's/^[1-9].*/1/') $(_refused)" "the servers go in, the log says why"
sh "$CLI" select Mine >/dev/null 2>>"$tmp/stderr.log"; assert_eq "0 applied" "$? $(_sel)" "a switch of the country does not try it again"; uci set gatygo.main.profile=''
_choose source=roscomvpn proxy=geosite:youtube; assert_eq "0 updated unreadable geosite:youtube>proxy" "$(_up) $(_way_of)" "the user's choice is in force then"
# one in force that xray refuses from now on (a new core, another country)
_choose; REFUSE=nothing-at-all; assert_eq "0 updated provider refused.example>direct" "$(_up) $(_way_of)" "xray takes it"
REFUSE=refused.example; _mine; sh "$CLI" apply 2>>"$tmp/stderr.log"
assert_eq "0 domain:mine.example>direct unreadable" "$? $(_way_of) $(gatygo_routing_mode "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env")" "Save & Apply goes on without it"; uci delete 'gatygo.@rule[0]'
# the servers are what it refuses: the record is not to blame, and nothing changes
REFUSE=nothing-at-all; _up >/dev/null; _c0=$(_cfg); REFUSE=192.0.2.23; LINK="trojan://k3ysecret@192.0.2.23:443?sni=relay.example#Mine"; _panel "routing: $(_b64 '{"DirectSites":["refused.example"]}')"
assert_eq "1 test_failed provider $_c0" "$(_up) $(_cfg)" "a config that fails without it too"
REFUSE=192.0.2.22; _mine; sh "$CLI" apply 2>>"$tmp/stderr.log"; assert_eq "1 $_c0 provider" "$? $(_cfg) $(gatygo_routing_mode "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env")" "Save & Apply: the same"; uci delete 'gatygo.@rule[0]'
GATYGO_XRAY=$REAL_XRAY; unset REFUSE
# files that come after a reboot, and the record does not work with them
_dats "$PSRC" "win-spy youtube category-ru" "direct"; _panel "routing: $(_b64 "{\"ProxySites\":[\"geosite:youtube\"],$GEO}")"
_fresh; export FREE_KB=5000; assert_eq "0 updated provider ram ram 0" "$(_up) $(_where)" "a record with files in RAM"
rm -rf "$GATYGO_RUN"; mkdir "$GATYGO_RUN"; _dats "$PSRC" "win-spy" "direct"
assert_exit 0 "a reboot, its only category is gone: no waiting for ever" gatygo_geo_restore
assert_eq "unreadable " "$(gatygo_routing_mode "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env") $(_way_of)" "the VPN works without it"; unset FREE_KB

# --- addresses in the home network are not asked
_m=$(curl -fs $M/log | jq length); printf '{"DirectSites":["auto.example"]}' > "$SRC/r.json"; _panel "autorouting: ://autorouting/add/$M/geo/r.json"
assert_eq "0 updated unreadable 0" "$(_up) $(curl -fs $M/log | jq --argjson m "$_m" '[.[$m:][] | select(.path == "/geo/r.json")] | length')" "the router itself"

uci set gatygo.main.update_interval=''; PATH=$_path

assert_eq "0" "$(cat "$SYSLOG_STUB_FILE" "$tmp/stderr.log" | grep -cE '127\.0\.0\.1|localhost')" "system log and stderr never contain the subscription host"

kill $_mock 2>/dev/null; rm -rf "$tmp"
report
