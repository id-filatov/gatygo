#!/bin/sh
# The devices allowed for the gatygo app (lib/apps.sh): a request from the app, Allow on the page,
# the key handed to the app once, its reports, Forget; and the API's guard against what the home
# network may send.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
cp -R "$FIXTURES/sysroot" "$tmp/sr"; mkdir -p "$tmp/sr/etc/config"
export GATYGO_SYSROOT="$tmp/sr" GATYGO_RUN="$tmp/run" GATYGO_STATE="$tmp/state"
mkdir -p "$GATYGO_RUN" "$GATYGO_STATE"
: > "$UCI_STUB_FILE"; uci set gatygo.main=gatygo
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/service.sh"
. "$GATYGO_LIB/firewall.sh"
gatygo_load_config
CLI=/src/gatygo/files/gatygo

# nft: the table is there when $_table is 1 (a running VPN, open); a load is a line in $tmp/loads
_table=0; : > "$tmp/loads"
nft() {
    case "$*" in
        'list table inet gatygo') [ "$_table" = 1 ] ;;
        'list chain inet gatygo prerouting') [ "$_table" = 1 ] && printf '\t\tmeta l4proto { tcp, udp } th dport 53 return\n' ;;
        '-f -') cat > /dev/null; echo x >> "$tmp/loads" ;;
    esac
}
ip() { :; }
# uci as it is, with its commits of gatygo_apps counted
: > "$tmp/commits"
uci() { [ "$1 $2" = "commit gatygo_apps" ] && echo x >> "$tmp/commits"; command uci "$@"; }
_n() { wc -l < "$1" | tr -d ' '; }
# api IP JSON — the app's request from IP; field PATH of the answer: api IP JSON | jq -r PATH
api() { printf '%s' "$2" | gatygo_apps_api "$1"; }
_sha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
TV=192.168.1.60 TVMAC=00:1b:21:aa:01:60

# --- hello: who answers, whether the VPN's rules are in place, the mark to put
assert_eq '{"api":1,"running":false,"dscp":5}' "$(api $TV '{"op":"hello"}' | jq -c '{api, running, dscp}')" "hello: the VPN stopped"
_table=1
assert_eq "true" "$(api $TV '{"op":"hello"}' | jq -r .running)" "hello: the VPN's rules in place"
# only a device of the home network the router sees now, by IPv4
for who in 10.0.2.2 192.168.1.118 192.168.1.99 fd00::5 ''; do
    assert_eq "forbidden" "$(api "$who" '{"op":"hello"}' | jq -r .error)" "not a device of the home network: '$who'"
done

# hello and poll ask only the neighbour table; the list of the network's devices (for a MAC that
# stands for several) is for request and report
gatygo_devices_json() { echo x >> "$tmp/dj"; echo '{"devices":[]}'; }
: > "$tmp/dj"
api $TV '{"op":"hello"}' >/dev/null; api $TV '{"op":"poll","request":"0123456789abcdef"}' >/dev/null
assert_eq "0" "$(_n "$tmp/dj")" "hello and poll do not list the network's devices"
. "$GATYGO_LIB/devices.sh"

# --- a request: the name and platform from the app, the address and MAC from the router
R=$(api $TV '{"op":"request","name":"Mi Box S","platform":"android"}' | jq -r .request)
assert_eq "16" "${#R}" "a request gets an id"
assert_eq '{"id":"'$R'","name":"Mi Box S","platform":"android","ip":"192.168.1.60","mac":"00:1b:21:aa:01:60"}' \
    "$(gatygo_apps_json | jq -c '.requests[0] | {id, name, platform, ip, mac}')" "the page sees it"
assert_eq "$R" "$(api $TV '{"op":"request","name":"Box 2","platform":"android"}' | jq -r .request)" "the same device asking again: the same request"
assert_eq "1 Box 2" "$(gatygo_apps_json | jq -r '"\(.requests | length) \(.requests[0].name)"')" "with the new name"
assert_eq "pending" "$(api $TV '{"op":"poll","request":"'$R'"}' | jq -r .state)" "not answered yet"

# --- Allow: a key for the app, once, to the address that asked; the router keeps its hash
assert_eq '{"ok":true}' "$(gatygo_apps_allow "$R")" "allow"
assert_exit 0 "the config of its own is made" test -f "$tmp/sr/etc/config/gatygo_apps"
assert_eq "1" "$(_n "$tmp/loads")" "the ruleset is loaded again: Allow works at once"
assert_eq "forbidden" "$(api 192.168.1.140 '{"op":"poll","request":"'$R'"}' | jq -r .error)" "another device gets no key"
K=$(api $TV '{"op":"poll","request":"'$R'"}' | jq -r 'select(.state == "approved") | .key')
assert_eq "32" "${#K}" "the device that asked gets its key"
assert_eq "expired" "$(api $TV '{"op":"poll","request":"'$R'"}' | jq -r .state)" "only once"
S=$(command uci show gatygo_apps | sed -n 's/^gatygo_apps\.\([^.=]*\)=device$/\1/p')
assert_eq "$(_sha "$K")" "$(command uci get "gatygo_apps.$S.key")" "the router keeps the key's hash"
assert_eq "0" "$(command uci show gatygo_apps | grep -c "$K")" "and not the key"
assert_eq "mac $TVMAC" "$(gatygo_apps_direct)" "its marked packets go direct, by its MAC"

# --- reports: the programs it sends direct, that it is online, my rules for it
_rep() { api "$1" '{"op":"report","key":"'$K'","apps":'"$2"'}'; }
assert_eq '{"state":"ok","dscp":5,"running":true}' "$(_rep $TV '["qBittorrent","Counter-Strike 2"]' | jq -c '{state, dscp, running}')" "report"
assert_eq '{"apps":["Counter-Strike 2","qBittorrent"],"online":true,"ip":"192.168.1.60","mac":"00:1b:21:aa:01:60","name":"Box 2"}' \
    "$(gatygo_apps_json | jq -c '.devices[0] | {apps, online, ip, mac, name}')" "the page sees its programs (sorted)"
: > "$tmp/commits"
_rep $TV '["qBittorrent","Counter-Strike 2"]' >/dev/null
assert_eq "0" "$(_n "$tmp/commits")" "the same programs: nothing written to the flash"
_rep $TV '["Counter-Strike 2","qBittorrent","qBittorrent"]' >/dev/null
assert_eq "0" "$(_n "$tmp/commits")" "the same programs in another order, one twice: nothing written"
assert_eq '["Counter-Strike 2","qBittorrent"]' "$(gatygo_apps_json | jq -c '.devices[0].apps')" "kept sorted, once each"
_rep $TV '["Steam"]' >/dev/null
_rep $TV '["qBittorrent"]' >/dev/null
assert_eq "0" "$(_n "$tmp/commits")" "other programs within a minute of the last write: not yet (the flash)"
assert_eq '["qBittorrent"]' "$(gatygo_apps_json | jq -c '.devices[0].apps')" "the page sees the last of them at once (RAM)"
assert_eq '["Counter-Strike 2","qBittorrent"]' "$(command uci get "gatygo_apps.$S.apps")" "the flash keeps the written ones"
# after a reboot RAM is empty: the page sees what the flash has until the next report
mv "$GATYGO_RUN/apps/apps.$S" "$tmp/apps.ram"
assert_eq '["Counter-Strike 2","qBittorrent"]' "$(gatygo_apps_json | jq -c '.devices[0].apps')" "nothing in RAM: the flash's"
mv "$tmp/apps.ram" "$GATYGO_RUN/apps/apps.$S"
_wrote=$(ls "$GATYGO_RUN"/apps/wrote.* | head -n 1); echo "$(( $(cat "$_wrote") - 61 ))" > "$_wrote"
_rep $TV '["qBittorrent"]' >/dev/null
assert_eq "1" "$(_n "$tmp/commits")" "a minute later: written"
assert_eq '["qBittorrent"]' "$(command uci get "gatygo_apps.$S.apps")" "the last of them"
# the answer carries the router's version, as hello's
assert_eq "$(api $TV '{"op":"hello"}' | jq -r .gatygo)" "$(_rep $TV '["qBittorrent"]' | jq -r .gatygo)" "the answer carries gatygo's version, as hello's"
# --- a name from the report (renamed in the app): the page sees it at once (RAM), the flash takes
#     it as the programs, at most once a minute
_repn() { api $TV '{"op":"report","key":"'$K'","apps":["qBittorrent"],"name":'"$1"'}'; }
: > "$tmp/commits"
assert_eq "ok" "$(_repn '"Гостиная TV"' | jq -r .state)" "a report with a new name"
assert_eq "Гостиная TV" "$(gatygo_apps_json | jq -r '.devices[0].name')" "the page sees the new name at once"
assert_eq "0 Box 2" "$(_n "$tmp/commits") $(command uci get "gatygo_apps.$S.name")" "within a minute of the last write: not on the flash yet"
mv "$GATYGO_RUN/apps/name.$S" "$tmp/name.ram"
assert_eq "Box 2" "$(gatygo_apps_json | jq -r '.devices[0].name')" "nothing in RAM (a reboot): the flash's"
mv "$tmp/name.ram" "$GATYGO_RUN/apps/name.$S"
echo "$(( $(cat "$_wrote") - 61 ))" > "$_wrote"
_repn '"Гостиная TV"' >/dev/null
assert_eq "1 Гостиная TV" "$(_n "$tmp/commits") $(command uci get "gatygo_apps.$S.name")" "a minute later: written"
echo "$(( $(cat "$_wrote") - 61 ))" > "$_wrote"
_repn '"Гостиная TV"' >/dev/null
assert_eq "1" "$(_n "$tmp/commits")" "the same name: nothing written"
# a name is data: kept as it came, never run
for n in '"Кино в зале"' '"TV 📺 Box"' '"Box \"1\" '"'"'2'"'"'"' '"<script>alert(1)</script>"' '"$(touch '"$tmp"'/ran2)"'; do
    _want=$(printf '%s' "$n" | jq -r .)
    assert_eq "ok $_want" "$(_repn "$n" | jq -r .state) $(gatygo_apps_json | jq -r '.devices[0].name')" "a name kept as it came: $n"
done
assert_exit 1 "and never run" test -e "$tmp/ran2"
# a name that is not one is left out; the rest of the report is taken as ever
_good=$(gatygo_apps_json | jq -r '.devices[0].name')
for n in '"   "' '""' '"a\nb"' '"a\u2028b"' '"\u2029"' '"x\u202ey"' '"\u200f"' '"'"$(printf '%041d' 0)"'"' '42' '["x"]' 'null'; do
    _a=$(api $TV '{"op":"report","key":"'$K'","apps":["Steam"],"name":'"$n"'}' | jq -r .state)
    assert_eq "ok $_good [\"Steam\"]" "$_a $(gatygo_apps_json | jq -r '.devices[0] | "\(.name) \(.apps | tojson)"')" "a name left out, the report taken: $n"
    _rep $TV '["qBittorrent"]' >/dev/null
done
# no report for 15 minutes: offline
_seen=$(ls "$GATYGO_RUN"/apps/seen.* | head -n 1); read -r _t _a < "$_seen"; echo "$((_t - 901)) $_a" > "$_seen"
assert_eq "false" "$(gatygo_apps_json | jq -r '.devices[0].online')" "no report for 15 minutes: offline"
assert_eq '{"api":1,"state":"forgotten"}' "$(api $TV '{"op":"report","key":"00000000000000000000000000000000","apps":[],"name":"x"}')" "an unknown key: forgotten, nothing more"

# --- a new address (DHCP): the report from it is enough, nothing to allow again; by its MAC the
#     ruleset stays as it is
sed -i 's/^192\.168\.1\.60 /192.168.1.61 /' "$tmp/sr/proc/net/arp"
: > "$tmp/loads"
assert_eq "ok" "$(_rep 192.168.1.61 '["qBittorrent"]' | jq -r .state)" "a report from the new address"
assert_eq "192.168.1.61 0" "$(gatygo_apps_json | jq -r '.devices[0].ip') $(_n "$tmp/loads")" "the page sees it; the ruleset by its MAC is left alone"
# --- a new MAC (a private address that rotates): the report moves it, the ruleset follows at once
sed -i "s/$TVMAC/02:1b:21:aa:01:61/" "$tmp/sr/proc/net/arp"; TVMAC=02:1b:21:aa:01:61
assert_eq "ok" "$(_rep 192.168.1.61 '["qBittorrent"]' | jq -r .state)" "a report from the new MAC"
assert_eq "mac $TVMAC 1" "$(gatygo_apps_direct) $(_n "$tmp/loads")" "its marked packets go direct by the new MAC, at once"

# --- my rules for the app: all of them, in the order the router's xray tries them (the first that
#     matches wins): the blocks first, then domains, the more specific first, then addresses, IPv4
#     first, the narrower first. "proxy" is "vpn" in the API; one listed twice is left out.
uci set 'gatygo.@block[0]=block'; uci set 'gatygo.@block[0].ip=198.51.100.9'
uci set 'gatygo.@block[1]=block'; uci set 'gatygo.@block[1].domain=blocked.example'
uci set 'gatygo.@rule[0]=rule'; uci set 'gatygo.@rule[0].ip=2001:db8::/32'; uci set 'gatygo.@rule[0].to=proxy'
uci set 'gatygo.@rule[1]=rule'; uci set 'gatygo.@rule[1].ip=203.0.113.0/24'; uci set 'gatygo.@rule[1].to=proxy'
uci set 'gatygo.@rule[2]=rule'; uci set 'gatygo.@rule[2].domain=kino.example'; uci set 'gatygo.@rule[2].to=proxy'
uci set 'gatygo.@rule[3]=rule'; uci set 'gatygo.@rule[3].ip=203.0.113.7'; uci set 'gatygo.@rule[3].to=direct'
uci set 'gatygo.@rule[4]=rule'; uci set 'gatygo.@rule[4].domain=cdn.kino.example'; uci set 'gatygo.@rule[4].to=direct'
uci set 'gatygo.@rule[5]=rule'; uci set 'gatygo.@rule[5].domain=blocked.example'; uci set 'gatygo.@rule[5].to=direct'
# the rules are made after the lock is let go: many rules must not keep the buttons waiting
gatygo_rules_json() { [ -d "$GATYGO_RUN/apps.lock" ] && echo held >> "$tmp/rl"; echo '[]'; }
: > "$tmp/rl"; _rep 192.168.1.61 '[]' >/dev/null
assert_eq "0" "$(_n "$tmp/rl")" "the rules for the app are made outside the lock"
. "$GATYGO_LIB/rules.sh"
H=$(_rep 192.168.1.61 '[]' | jq -r .rules_hash)
assert_eq '[{"to":"block","domain":"blocked.example"},{"to":"block","ip":"198.51.100.9"},{"to":"direct","domain":"cdn.kino.example"},{"to":"vpn","domain":"kino.example"},{"to":"direct","ip":"203.0.113.7"},{"to":"vpn","ip":"203.0.113.0/24"},{"to":"vpn","ip":"2001:db8::/32"}]' \
    "$(_rep 192.168.1.61 '[]' | jq -c .rules)" "the rules for the app, in the router's order"
assert_eq "false" "$(api 192.168.1.61 '{"op":"report","key":"'$K'","apps":[],"rules_hash":"'$H'"}' | jq 'has("rules")')" "unchanged rules are not sent again"
# the settings' order alone changes nothing on the router: nor for the app
uci set 'gatygo.@rule[2].domain=cdn.kino.example'; uci set 'gatygo.@rule[2].to=direct'
uci set 'gatygo.@rule[4].domain=kino.example'; uci set 'gatygo.@rule[4].to=proxy'
assert_eq "$H" "$(_rep 192.168.1.61 '[]' | jq -r .rules_hash)" "the rules reordered in the settings: the same list, the same hash"
uci set 'gatygo.@rule[2].to=proxy'
assert_exit 1 "a rule that goes elsewhere: another hash" test "$H" = "$(_rep 192.168.1.61 '[]' | jq -r .rules_hash)"
# two rules of one rank never take the same connection: their order is the values', not the settings'
uci set 'gatygo.@rule[5].domain=other.example'
H2=$(_rep 192.168.1.61 '[]' | jq -r .rules_hash)
uci set 'gatygo.@rule[4].domain=other.example'; uci set 'gatygo.@rule[4].to=direct'
uci set 'gatygo.@rule[5].domain=kino.example'; uci set 'gatygo.@rule[5].to=proxy'
assert_eq "$H2" "$(_rep 192.168.1.61 '[]' | jq -r .rules_hash)" "two rules of one rank swapped in the settings: the same hash"

# --- a device behind a repeater (its MAC stands for several): by its address
R2=$(api 192.168.1.30 '{"op":"request","name":"Laptop","platform":"windows"}' | jq -r .request)
gatygo_apps_allow "$R2" >/dev/null
K2=$(api 192.168.1.30 '{"op":"poll","request":"'$R2'"}' | jq -r .key)
assert_eq "ip 192.168.1.30" "$(gatygo_apps_direct | grep '^ip ')" "a shared MAC: by its address"

# --- the same device allowed twice (the app installed again): one section, one element
R3=$(api 192.168.1.61 '{"op":"request","name":"Box 3","platform":"android"}' | jq -r .request)
assert_exit 0 "the old one's programs and name are in RAM" test -e "$GATYGO_RUN/apps/apps.$S" -a -e "$GATYGO_RUN/apps/name.$S"
gatygo_apps_allow "$R3" >/dev/null
assert_eq "1" "$(gatygo_apps_direct | grep -c "^mac $TVMAC$")" "allowed again: the old one replaced"
assert_exit 1 "its programs in RAM gone with it" test -e "$GATYGO_RUN/apps/apps.$S"
assert_exit 1 "its name in RAM gone with it" test -e "$GATYGO_RUN/apps/name.$S"
assert_eq "forgotten" "$(_rep 192.168.1.61 '[]' | jq -r .state)" "the old key is gone with it"

# --- limits: five waiting at most, one per device, ten minutes, Reject
for a in 192.168.1.140 192.168.1.30 192.168.1.31 192.168.1.70 192.168.1.80; do
    api $a '{"op":"request","name":"x","platform":"macos"}' >/dev/null
done
assert_eq "busy" "$(api 192.168.1.61 '{"op":"request","name":"x","platform":"macos"}' | jq -r .error)" "a sixth waiting request"
R4=$(gatygo_apps_json | jq -r '.requests[] | select(.ip == "192.168.1.140") | .id')
_req="$GATYGO_RUN/apps/req.$R4"; jq -c '.time -= 601' "$_req" > "$_req.t" && mv "$_req.t" "$_req"
assert_eq "expired" "$(api 192.168.1.140 '{"op":"poll","request":"'$R4'"}' | jq -r .state)" "ten minutes without an answer: expired"
assert_eq "4" "$(gatygo_apps_json | jq '.requests | length')" "and no longer waiting"
# the page reads without the lock: it removes nothing, and a file being written is no request
: > "$GATYGO_RUN/apps/req.0123456789abcdef.t"
_old="$GATYGO_RUN/apps/req.fedcba9876543210"
echo '{"id":"fedcba9876543210","name":"old","platform":"macos","ip":"192.168.1.99","mac":"00:00:5e:00:53:01","shared":false,"time":1,"state":"pending"}' > "$_old"
_n=$(gatygo_apps_json | jq '.requests | length')
assert_exit 0 "the page's read leaves a file being written alone" test -e "$GATYGO_RUN/apps/req.0123456789abcdef.t"
assert_exit 0 "and removes no expired request: that is for the one holding the lock" test -e "$_old"
assert_eq "4" "$_n" "neither is listed"
rm -f "$GATYGO_RUN/apps/req.0123456789abcdef.t"
R5=$(gatygo_apps_json | jq -r '.requests[] | select(.ip == "192.168.1.70") | .id')
assert_eq '{"ok":true}' "$(gatygo_apps_reject "$R5")" "reject"
assert_eq "rejected" "$(api 192.168.1.70 '{"op":"poll","request":"'$R5'"}' | jq -r .state)" "the app hears it"
assert_eq '{"error":"not_found"}' "$(gatygo_apps_allow 0123456789abcdef)" "allow: no such request"
# the page shows the newest on top by turning this list over
R7=$(api 192.168.1.80 '{"op":"request","name":"Newest","platform":"macos"}' | jq -r .request)
gatygo_apps_allow "$R7" >/dev/null
assert_eq "true Newest" "$(gatygo_apps_json | jq -r '"\(.devices | length > 1) \(.devices[-1].name)"')" "a device just allowed is the last of the list"
gatygo_apps_forget "$(gatygo_apps_json | jq -r '.devices[-1].id')" >/dev/null

# --- what the home network may send: refused, nothing written, nothing run
_before=$(command uci show gatygo_apps; ls "$GATYGO_RUN/apps")
_big=$(head -c 16400 /dev/zero | tr '\0' 'a')
_bad() { assert_eq "$1" "$(printf '%s' "$2" | gatygo_apps_api 192.168.1.71 | jq -r .error)" "$3"; }
_bad bad_request '{"op":"request","name":"a\nb","platform":"android"}' "a line break in the name"
_bad bad_request '{"op":"request","name":"'"$(printf '%041d' 0)"'","platform":"android"}' "a name of 41 characters"
_bad bad_request '{"op":"request","name":"","platform":"android"}' "an empty name"
_bad bad_request '{"op":"request","name":"x","platform":"linux"}' "an unknown platform"
_bad bad_request "$(printf '{"op":"request","name":"\377\376","platform":"android"}')" "bytes that are not UTF-8"
_bad bad_request '{"op":"request","name":["x"],"platform":"android"}' "a name that is not a string"
for c in 0085 009b 061c 200e 200f 2028 2029 202a 202e 2066 2069; do
    _bad bad_request '{"op":"request","name":"Mi\u'$c'Box","platform":"android"}' "a name with U+$c (a control, line-separator or text-direction character)"
done
_bad bad_request '{"op":"request","name":"   ","platform":"android"}' "a name of spaces only"
_bad bad_request '{"op":"report","key":"'$K2'","apps":"qBittorrent"}' "programs not as a list"
_bad bad_request '{"op":"report","key":"'$K2'","apps":'"$(jq -nc '[range(51) | "p\(.)"]')"'}' "51 programs"
_bad bad_request '{"op":"report","key":"'$K2'","apps":["'"$(printf '%061d' 0)"'"]}' "a program name of 61 characters"
_bad bad_request '{"op":"report","key":"../../etc","apps":[]}' "a key that is not one"
_bad bad_request '{"op":"poll","request":"../req.x"}' "a request id that is not one"
_bad bad_request '{"op":"request","name":"'"$_big"'","platform":"android"}' "a body over 16 KiB"
_bad bad_request 'not json' "not JSON"
_bad bad_request '["op","hello"]' "not an object"
_bad unknown_op '{"op":"reboot"}' "an unknown operation"
_bad bad_request '' "an empty body"
# several JSON values in one body: only one object is a request (jq -e alone looks at the last)
_bad bad_request '{"op":"request","name":"a\nb","platform":"linux"} {"op":null,"name":"ok","platform":"android"}' "two values, the first a bad request"
_bad bad_request '{"op":"request","name":"ok","platform":"android"} {"op":"request","name":"ok2","platform":"android"}' "two good requests in one body"
_bad bad_request '{"op":"report","key":"","apps":["\u0001"]} {"op":null,"key":"'$K2'","apps":[]}' "two values, the first a bad report"
assert_eq "$_before" "$(command uci show gatygo_apps; ls "$GATYGO_RUN/apps")" "none of them wrote anything"
assert_exit 1 "the log holds none of what they sent" grep -q -e 'evil' -e 'touch ' -e 'a\\nb' "$SYSLOG_STUB_FILE"
# a name is data: kept as it came, never run
R6=$(api 192.168.1.71 '{"op":"request","name":"$(touch '"$tmp"'/ran)'"'"';\"","platform":"macos"}' | jq -r .request)
assert_eq "\$(touch $tmp/ran)';\"" "$(gatygo_apps_json | jq -r '.requests[] | select(.id == "'$R6'") | .name')" "a name is kept as it came"
gatygo_apps_allow "$R6" >/dev/null
assert_eq "\$(touch $tmp/ran)';\"" "$(gatygo_apps_json | jq -r '.devices[] | select(.mac == "00:22:33:44:55:66") | .name')" "and so in the settings"
assert_exit 1 "and never run" test -e "$tmp/ran"

# --- Forget: at once; the app hears it at its next report
S2=$(gatygo_apps_json | jq -r '.devices[] | select(.ip == "192.168.1.30") | .id')
api 192.168.1.30 '{"op":"report","key":"'$K2'","apps":["Steam"],"name":"Laptop 2"}' >/dev/null
assert_exit 0 "its programs and name are in RAM" test -e "$GATYGO_RUN/apps/apps.$S2" -a -e "$GATYGO_RUN/apps/name.$S2"
: > "$tmp/loads"
assert_eq '{"ok":true}' "$(gatygo_apps_forget "$S2")" "forget"
assert_eq "1 0" "$(_n "$tmp/loads") $(gatygo_apps_direct | grep -c '^ip ')" "the ruleset without it, at once"
assert_exit 1 "its programs in RAM gone with it" test -e "$GATYGO_RUN/apps/apps.$S2"
assert_exit 1 "its name in RAM gone with it" test -e "$GATYGO_RUN/apps/name.$S2"
assert_eq "forgotten" "$(api 192.168.1.30 '{"op":"report","key":"'$K2'","apps":[]}' | jq -r .state)" "the app hears it"
assert_eq '{"error":"not_found"}' "$(gatygo_apps_forget d000000000000)" "forget: no such device"

# --- a stopped VPN: no table is made by Allow or Forget
_table=0; : > "$tmp/loads"
R7=$(api 192.168.1.80 '{"op":"request","name":"y","platform":"macos"}' | jq -r .request)
gatygo_apps_allow "$R7" >/dev/null
assert_eq "0 false" "$(_n "$tmp/loads") $(api 192.168.1.80 '{"op":"hello"}' | jq -r .running)" "the VPN stopped: Allow makes no table, the app hears it is off"

# --- Allow near the end of the ten minutes: the app still gets ten minutes to pick its key up
R8=$(api 192.168.1.140 '{"op":"request","name":"late","platform":"macos"}' | jq -r .request)
_req="$GATYGO_RUN/apps/req.$R8"; jq -c '.time -= 590' "$_req" > "$_req.t" && mv "$_req.t" "$_req"
gatygo_apps_allow "$R8" >/dev/null
jq -c '.time -= 20' "$_req" > "$_req.t" && mv "$_req.t" "$_req"
assert_eq "approved" "$(api 192.168.1.140 '{"op":"poll","request":"'$R8'"}' | jq -r .state)" "allowed late: the key still waits for the app"

# --- a device whose MAC comes to stand for several (a repeater put in front of it), and back: the
#     report moves it to its address and back to its MAC
echo "192.168.1.90     0x1         0x2         00:44:55:66:77:88     *        br-lan" >> "$tmp/sr/proc/net/arp"
R9=$(api 192.168.1.90 '{"op":"request","name":"pc","platform":"windows"}' | jq -r .request)
gatygo_apps_allow "$R9" >/dev/null
K9=$(api 192.168.1.90 '{"op":"poll","request":"'$R9'"}' | jq -r .key)
api 192.168.1.90 '{"op":"report","key":"'$K9'","apps":[]}' >/dev/null
assert_eq "1 0" "$(gatygo_apps_direct | grep -c '^mac 00:44:55:66:77:88$') $(gatygo_apps_direct | grep -c '^ip 192.168.1.90$')" "by its MAC first"
echo "192.168.1.91     0x1         0x2         00:44:55:66:77:88     *        br-lan" >> "$tmp/sr/proc/net/arp"
echo "1796300000 00:aa:00:00:00:91 192.168.1.91 behind-repeater *" >> "$tmp/sr/tmp/dhcp.leases"
api 192.168.1.90 '{"op":"report","key":"'$K9'","apps":[]}' >/dev/null
assert_eq "0 1" "$(gatygo_apps_direct | grep -c '^mac 00:44:55:66:77:88$') $(gatygo_apps_direct | grep -c '^ip 192.168.1.90$')" "its MAC now shared: by its address"
sed -i '/192\.168\.1\.91/d' "$tmp/sr/proc/net/arp" "$tmp/sr/tmp/dhcp.leases"
api 192.168.1.90 '{"op":"report","key":"'$K9'","apps":[]}' >/dev/null
assert_eq "1 0" "$(gatygo_apps_direct | grep -c '^mac 00:44:55:66:77:88$') $(gatygo_apps_direct | grep -c '^ip 192.168.1.90$')" "its own MAC again: by its MAC"

# --- the command line: the CGI's call and the page's
assert_eq "1" "$(printf '{"op":"hello"}' | REMOTE_ADDR=192.168.1.80 sh "$CLI" app-api | jq -r .api)" "gatygo app-api"
assert_eq '["devices","requests"]' "$(sh "$CLI" apps | jq -c 'keys')" "gatygo apps"
assert_eq '{"error":"not_found"}' "$(sh "$CLI" apps forget d000000000000)" "gatygo apps forget"

rm -rf "$tmp"
report
