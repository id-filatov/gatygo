#!/bin/sh
# gatygo backup / restore: the settings, rules and devices as one file; restoring replaces what is
# there, on this router or another.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
CLI=/src/gatygo/files/gatygo
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" GATYGO_ASSETS="$tmp/assets" GATYGO_CORE_DIR="$tmp/core" \
       GATYGO_INIT=/src/tests/stubs/gatygo-init GATYGO_INIT_LOG="$tmp/init.log" GATYGO_SYSROOT="$tmp/sys"
KEY=$(printf x | sha256sum | cut -d' ' -f1)
LINK=https://panel.example.com/sub/SECRETTOKEN

_populate() {
    rm -rf "${tmp:?}/state" "${tmp:?}/run" "${tmp:?}/sys"
    mkdir -p "$GATYGO_STATE" "$GATYGO_RUN/apps" "$tmp/sys/etc/config" "$tmp/sys/sys/class/net/br-lan"
    echo x > "$GATYGO_STATE/subscription.json"; echo x > "$GATYGO_STATE/xray.json"
    : > "$UCI_STUB_FILE"
    uci set gatygo.main=gatygo
    uci set gatygo.main.enabled=1; uci set gatygo.main.sub_url=$LINK; uci set gatygo.main.hwid=0123456789abcdef
    uci set gatygo.main.profile="🇪🇺 It's = \"Bravo\" \$HOME"; uci set gatygo.main.update_interval=off
    uci set gatygo.main.on_crash=direct; uci set gatygo.main.lan_ifaces=br-lan; uci set gatygo.main.mark=0xff
    uci set gatygo.main.release_api=http://127.0.0.1/api
    uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].domain=rare.example'; uci set 'gatygo.@rule[0].to=direct'
    uci set 'gatygo.@rule[1]=rule'; uci set 'gatygo.@rule[1].ip=203.0.113.0/24'; uci set 'gatygo.@rule[1].to=proxy'
    uci set 'gatygo.@block[0]=block'; uci set 'gatygo.@block[0].domain=other.example'
    uci set 'gatygo.@device[0]=device'; uci set 'gatygo.@device[0].mac=3c:22:fb:90:11:ae'; uci set 'gatygo.@device[0].name=My TV'
    uci set gatygo_apps.d0a1b2c=device; uci set gatygo_apps.d0a1b2c.key="$KEY"; uci set gatygo_apps.d0a1b2c.name=Box
    uci set gatygo_apps.d0a1b2c.mac=3c:22:fb:90:11:af; uci set 'gatygo_apps.d0a1b2c.apps=["a.b","c d"]'
    uci set gatygo.routing=routing; uci set gatygo.routing.source=roscomvpn; uci set gatygo.routing.rest=direct
    uci add_list gatygo.routing.block=geosite:win-spy; uci add_list gatygo.routing.proxy=geosite:youtube; uci add_list gatygo.routing.proxy=geosite:geolocation-!cn
    uci add_list gatygo.routing.direct=geoip:direct
    : > "$GATYGO_INIT_LOG"; : > "$SYSLOG_STUB_FILE"
}
_settings() { grep -v 'hwid\|release_api' "$UCI_STUB_FILE" | sort; }
_log() { tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//'; }

# --- the file
_populate
sh "$CLI" backup > "$tmp/b.json"; assert_eq "0" "$?" "backup succeeds"
assert_eq "1 $LINK rare.example,203.0.113.0/24 other.example My TV Box" \
    "$(jq -r '"\(.gatygo_backup) \(.main.sub_url) \([.rules[] | .domain // .ip] | join(",")) \(.blocks[0].domain) \(.devices[0].name) \(.apps[0].name)"' "$tmp/b.json")" \
    "the link, the rules in their order, the blocks, the devices, the app's devices"
assert_eq "null null" "$(jq -r '"\(.main.hwid) \(.main.release_api)"' "$tmp/b.json")" "the device ID stays with the router; only the known options"
assert_eq '{"source":"roscomvpn","rest":"direct","block":["geosite:win-spy"],"proxy":["geosite:youtube","geosite:geolocation-!cn"],"direct":["geoip:direct"]}' "$(jq -c .routing "$tmp/b.json")" "the choice of routing"
_before=$(_settings)

# --- back on the same router: what changed meanwhile is replaced, the subscription stays
uci set gatygo.main.on_crash=block; uci set gatygo.main.conn_total=2000; uci set gatygo.main.profile=Other
uci set 'gatygo.@rule[0].domain=new.example'
uci set 'gatygo.@rule[2]=rule'; uci set 'gatygo.@rule[2].domain=third.example'; uci set 'gatygo.@rule[2].to=proxy'
uci delete gatygo.routing; uci set gatygo.routing=routing; uci set gatygo.routing.source=loyalsoldier; uci set gatygo.routing.block=geosite:other
uci delete gatygo_apps.d0a1b2c
uci set gatygo_apps.dffff=device; uci set gatygo_apps.dffff.key="$KEY"; uci set gatygo_apps.dffff.mac=3c:22:fb:90:11:b0
: > "$GATYGO_INIT_LOG"
assert_exit 0 "restore succeeds" sh "$CLI" restore "$tmp/b.json"
assert_eq "$_before" "$(_settings)" "every setting, rule and device as in the backup, byte for byte; what was added since is gone"
assert_eq "0123456789abcdef" "$(uci get gatygo.main.hwid)" "the router's own device ID stays"
assert_eq "reload" "$(_log)" "the same link: applied as Save & Apply does"
assert_exit 0 "the subscription stays" test -s "$GATYGO_STATE/subscription.json"
assert_exit 1 "no update lock left" test -e "$GATYGO_RUN/update.lock"
assert_exit 1 "the link never reaches the log" grep -q SECRETTOKEN "$SYSLOG_STUB_FILE"

# --- on another router: its own subscription goes, the backup's comes; its device ID stays
_populate; uci set gatygo.main.sub_url=https://other.example/s/2; uci set gatygo.main.hwid=fedcba9876543210
assert_exit 0 "restore on another router, from stdin" sh -c "sh $CLI restore - < $tmp/b.json"
assert_eq "$_before" "$(_settings)" "the settings are the backup's"
assert_eq "fedcba9876543210" "$(uci get gatygo.main.hwid)" "the device ID is its own"
assert_eq "stop enable start" "$(_log)" "the VPN stops, the new subscription is downloaded by the start"
assert_eq "" "$(ls -A "$GATYGO_STATE")" "nothing of the old subscription is left"
# a new router: nothing set, an interface with another name
_populate; : > "$UCI_STUB_FILE"; rm -f "$GATYGO_STATE"/*.json; rmdir "$tmp/sys/sys/class/net/br-lan"
assert_exit 0 "restore on a new router" sh "$CLI" restore "$tmp/b.json"
assert_eq "$LINK 1" "$(uci get gatygo.main.sub_url) $(uci get gatygo.main.enabled)" "the link is there, the VPN on"
assert_exit 1 "an interface this router does not have is left out" uci -q get gatygo.main.lan_ifaces
# another link: the VPN starts, whatever autostart is and whether it ran before
_populate; uci set gatygo.main.sub_url=https://other.example/s/2; touch "$GATYGO_RUN/stopped"
jq '.main.enabled = "0"' "$tmp/b.json" > "$tmp/noauto.json"
assert_exit 0 "autostart off in the backup, the VPN stopped" sh "$CLI" restore "$tmp/noauto.json"
assert_eq "stop enable start 0" "$(_log) $(uci get gatygo.main.enabled)" "the VPN starts, autostart stays off"
# in the background, for the page
_populate; assert_exit 0 "bg" sh "$CLI" restore "$tmp/b.json" bg
_i=0; until [ -s "$GATYGO_INIT_LOG" ] || [ "$_i" -ge 5 ]; do sleep 1; _i=$((_i + 1)); done
assert_eq "reload" "$(_log)" "bg: applied all the same"
# rpcd reads what it says to the end: that must not be the end of a slow start
printf '#!/bin/sh\ncase $1 in start | reload) sleep 6 ;; esac\nexec %s "$@"\n' "$GATYGO_INIT" > "$tmp/slow-init"; chmod +x "$tmp/slow-init"
jq --arg l "$LINK/other" '.main.sub_url = $l' "$tmp/b.json" > "$tmp/slow.json"
for _x in b slow; do
    _populate; _t0=$(date +%s); _e=$(GATYGO_INIT="$tmp/slow-init" sh "$CLI" restore - bg 2>&1 >/dev/null < "$tmp/$_x.json"); assert_eq "0" "$?" "bg, a slow start ($_x)"
    assert_exit 0 "it is not waited for ($_x)" test $(($(date +%s) - _t0)) -lt 5
done; sleep 6
# a backup without a link
_populate; jq 'del(.main.sub_url)' "$tmp/b.json" > "$tmp/nolink.json"
assert_exit 0 "a backup without a link" sh "$CLI" restore "$tmp/nolink.json"
assert_eq "stop" "$(_log)" "the VPN stops and nothing starts it"
assert_exit 1 "it is off" uci -q get gatygo.main.enabled

# --- not a backup, or not now: nothing is touched
for _f in '' 'junk' '[]' '{"main":{}}' '{"gatygo_backup":2,"main":{}}' '{"gatygo_backup":1}'; do
    _populate; _was=$(cat "$UCI_STUB_FILE"); printf '%s' "$_f" > "$tmp/bad.json"
    assert_exit 3 "refused: '$_f'" sh "$CLI" restore "$tmp/bad.json"
    assert_eq "$_was " "$(cat "$UCI_STUB_FILE") $(_log)" "untouched after '$_f'"
done
assert_exit 3 "no such file" sh "$CLI" restore "$tmp/none.json"
for _l in update upgrade; do
    _populate; _was=$(cat "$UCI_STUB_FILE"); mkdir -p "$GATYGO_RUN/$_l.lock"; sleep 30 & _p=$!; echo "$_p" > "$GATYGO_RUN/$_l.lock/pid"
    assert_exit 2 "an $_l runs: busy" sh "$CLI" restore "$tmp/b.json"
    assert_eq "$_was " "$(cat "$UCI_STUB_FILE") $(_log)" "untouched during an $_l"
    kill "$_p"; wait "$_p" 2>/dev/null
done

full_tmp "$tmp/full"
for _f in b nolink; do
    _populate; _was=$(cat "$UCI_STUB_FILE")
    PATH="$tmp/full:$PATH" sh "$CLI" restore "$tmp/$_f.json" 2>/dev/null
    assert_eq "5 $_was " "$? $(cat "$UCI_STUB_FILE") $(_log)" "a full /tmp: not busy, nothing is touched ($_f)"
done
mkdir "$tmp/mk"; ln -s /dev/full "$tmp/in"; printf '#!/bin/sh\necho "%s"\n' "$tmp/in" > "$tmp/mk/mktemp"; chmod +x "$tmp/mk/mktemp"
_populate; _was=$(cat "$UCI_STUB_FILE")
PATH="$tmp/mk:$PATH" sh "$CLI" restore - < "$tmp/b.json" 2>/dev/null
assert_eq "5 $_was " "$? $(cat "$UCI_STUB_FILE") $(_log)" "no room for the file: not told as another file"
printf '#!/bin/sh\nexit 1\n' > "$tmp/mk/dd"; chmod +x "$tmp/mk/dd"; rm -f "$tmp/mk/mktemp"
PATH="$tmp/mk:$PATH" sh "$CLI" restore "$tmp/b.json" 2>/dev/null
assert_eq "5 $_was " "$? $(cat "$UCI_STUB_FILE") $(_log)" "nor for what is made of it"

# a full flash: neither the settings nor the subscription change, with the same link, another one and none
full_flash "$tmp/ff"; jq '.main.sub_url = "https://panel.example.com/sub/other"' "$tmp/b.json" > "$tmp/otherlink.json"
for _f in b otherlink nolink; do
    _populate; echo x > "$GATYGO_RUN/apps/seen.d0a1b2c"; _was=$(cat "$UCI_STUB_FILE")
    PATH="$tmp/ff:$PATH" sh "$CLI" restore "$tmp/$_f.json" 2>/dev/null
    assert_eq "6 $_was  subscription.json xray.json seen.d0a1b2c" "$? $(cat "$UCI_STUB_FILE") $(_log) $(ls "$GATYGO_STATE" | tr '\n' ' ')$(ls "$GATYGO_RUN/apps")" "a full flash: nothing is touched ($_f)"
done
# the changes do not go through, or /tmp fills up on the way: known before anything is deleted
mkdir "$tmp/ub"; printf '#!/bin/sh\ncase " $* " in *" add gatygo device "*) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v uci)" > "$tmp/ub/uci"; chmod +x "$tmp/ub/uci"
GATYGO_STATE=$GATYGO_RUN full_flash "$tmp/fr"
# (uci may say so itself, when what it has collected is cut short)
mkdir "$tmp/uf"; cp "$tmp/fr/dd" "$tmp/uf/"; sed 's/ exit 1 / echo "uci: Invalid argument" >\&2; exit 1 /' "$tmp/ub/uci" > "$tmp/uf/uci"; chmod +x "$tmp/uf/uci"
_populate; assert_eq "the router ran out of memory (is /tmp full?)" "$(PATH="$tmp/uf:$PATH" sh "$CLI" restore "$tmp/otherlink.json" 2>&1 >/dev/null | grep -v '\[error\]')" "what is said is ours, not uci's"
for _x in 1:ub 5:fr 5:uf; do for _f in b otherlink; do
    _populate; _was=$(cat "$UCI_STUB_FILE")
    PATH="$tmp/${_x#*:}:$PATH" sh "$CLI" restore "$tmp/$_f.json" 2>/dev/null
    assert_eq "${_x%:*} $_was  subscription.json xray.json " "$? $(cat "$UCI_STUB_FILE") $(_log) $(ls "$GATYGO_STATE" | tr '\n' ' ')" "nothing is touched ($_x, $_f)"
done; done
# a backup larger than the settings of now: the room is counted for it
_populate; _was=$(cat "$UCI_STUB_FILE"); full_flash "$tmp/ff" 5
jq '.rules = [range(20) | {domain: ("a" * 220 + "\(.).example"), to: "direct"}]' "$tmp/b.json" > "$tmp/large.json"
PATH="$tmp/ff:$PATH" sh "$CLI" restore "$tmp/large.json" 2>/dev/null; assert_eq "6 $_was" "$? $(cat "$UCI_STUB_FILE")" "room for the old ones is not enough"
PATH="$tmp/ff:$PATH" sh "$CLI" restore "$tmp/b.json" 2>/dev/null; assert_eq "0" "$?" "and it is for as many"

# --- a file edited by hand: a value its option does not take is left out, the rest comes back
_populate
jq '.main.tproxy_port = "99999" | .main.loglevel = "x; reboot" | .main.mark = "0xzz" | .main.direct_dns = "1.1.1.1\nset gatygo.main.enabled=0" | .main.evil = "1"
    | .main.conn_total = 5 | .rules += [{domain: "a b", to: "direct"}, {domain: "ok.example", to: "nowhere"}, {ip: "1.1.1.1", to: "direct"}, 7]
    | .devices += [{name: "x"}, {ip: "192.168.1.5", name: "two\nlines"}] | .apps += [{id: "a.b", key: "x"}]' "$tmp/b.json" > "$tmp/odd.json"
assert_exit 0 "an edited backup" sh "$CLI" restore "$tmp/odd.json"
assert_eq "" "$(grep -E 'tproxy_port|loglevel|mark|direct_dns|evil|conn_total|a b|ok\.example|two|apps\.a' "$UCI_STUB_FILE")" "odd values are left out"
assert_eq "1.1.1.1 192.168.1.5 1" "$(uci get 'gatygo.@rule[2].ip') $(uci get 'gatygo.@device[1].ip') $(uci get gatygo.main.enabled)" "the good ones beside them come back"
# the choice of routing: an old backup, one of no choice, a bad value among good ones, or in the place of the author
_routing() { _populate; jq "$1" "$tmp/b.json" > "$tmp/r.json"; sh "$CLI" restore "$tmp/r.json" 2>/dev/null; echo "$? $(uci show gatygo.routing | sed 's/^gatygo.routing[.=]//' | tr '\n' ' ')"; }
assert_eq "0 " "$(_routing 'del(.routing)')" "a backup from before there was one: no lists"
_populate; uci delete gatygo.routing; sh "$CLI" backup > "$tmp/none.json"
assert_eq "{}" "$(jq -c .routing "$tmp/none.json")" "no choice in the settings: none in the backup"
assert_eq "0 " "$(_routing ".routing = $(jq -c .routing "$tmp/none.json")")" "and none after it"
for _v in '.routing.source = "someone"' '.routing.source = "roscomvpn\nset gatygo.main.enabled=0"' '.routing.source = ["roscomvpn"]' 'del(.routing.source)' '.routing = "roscomvpn"' '.routing = [1]'; do
    assert_eq "0 " "$(_routing "$_v")" "no author gatygo knows: no lists: $_v"
    assert_eq "rare.example 1" "$(uci get 'gatygo.@rule[0].domain') $(uci get gatygo.main.enabled)" "the rest comes back: $_v"
done
assert_eq "0 routing source=roscomvpn block=geosite:win-spy proxy=geosite:youtube proxy=geosite:geolocation-!cn direct=geoip:direct " "$(_routing '.routing.rest = "nowhere"')" "an odd rest: the default"
assert_eq "0 routing source=roscomvpn rest=direct block=geosite:ok proxy=geosite:youtube direct=geoip:direct " \
    "$(_routing '.routing.block = ["geosite:", "geosite:A", "domain:a.example", "geosite:a b", "geosite:a\nset gatygo.main.enabled=0", 7, null, ["geosite:x"], "geosite:ok", "geosite:ok", "geosite:" + "x" * 300] | .routing.proxy = ["geosite:ok", "geosite:youtube"] | .routing.evil = "1"')" "odd categories, and ones listed twice, are left out"
assert_eq "0 routing source=roscomvpn rest=direct proxy=geosite:youtube proxy=geosite:geolocation-!cn direct=geoip:direct " "$(_routing '.routing.block = "geosite:win-spy"')" "a list that is none"
# the settings could not be written
_populate; assert_exit 1 "a full flash" env UCI_STUB_COMMIT_RC=1 sh "$CLI" restore "$tmp/b.json"
assert_eq "" "$(_log)" "nothing is applied"

# --- a server's key in the link's place, its name with a space; half a key is no link
SRV="vless://11111111-2222-4333-8444-555555555555@h.example:443?type=tcp#📍 It's here"
_populate; uci set "gatygo.main.sub_url=$SRV"; sh "$CLI" backup > "$tmp/key.json"
_populate; assert_exit 0 "a backup with a key" sh "$CLI" restore "$tmp/key.json"
assert_eq "$SRV" "$(uci get gatygo.main.sub_url)" "the key comes back as it was"
_populate; jq '.main.sub_url = "vless://no-server"' "$tmp/key.json" > "$tmp/nokey.json"
sh "$CLI" restore "$tmp/nokey.json" 2>/dev/null
assert_eq "" "$(uci -q get gatygo.main.sub_url)" "half a key is left out"
for SRV in "vmess://eyJhZGQiOiJoIn0=" "ss://YTpi@h.example:1#a b" "trojan://p@h.example:443"; do
    _populate; jq --arg k "$SRV" '.main.sub_url = $k' "$tmp/key.json" > "$tmp/other.json"
    sh "$CLI" restore "$tmp/other.json" 2>/dev/null
    assert_eq "$SRV" "$(uci -q get gatygo.main.sub_url)" "a key comes back: $SRV"
done

rm -rf "${tmp:?}"
report
