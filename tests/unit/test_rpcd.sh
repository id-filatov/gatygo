#!/bin/sh
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
RPCD=/src/luci-app-gatygo/root/usr/libexec/rpcd/gatygo
export GATYGO_BIN=/src/tests/stubs/gatygo-cli GATYGO_CLI_LOG="$tmp/calls" GATYGO_CLI_UPDATE_MARK="$tmp/updated"
: > "$GATYGO_CLI_LOG"
call() { _m=$1; shift; printf '%s' "${1:-{\}}" | sh "$RPCD" call "$_m"; }

assert_eq '["apps","apps_allow","apps_forget","apps_reject","backup","check","connect","devices","forget","log","newurl_dismiss","ping","restore","room","route","routing","routing_find","routing_lists","rules","select","status","update","upgrade"]' "$(sh "$RPCD" list | jq -c 'keys')" "list names twenty-two methods"
assert_eq '{}' "$(call newurl_dismiss)" "newurl_dismiss answers an empty object"
assert_eq "1" "$(grep -c '^newurl dismiss$' "$GATYGO_CLI_LOG")" "and hides the notice through the CLI"
assert_eq "true" "$(jq '.["luci-app-gatygo"].write.ubus.gatygo | index("newurl_dismiss") != null' /src/luci-app-gatygo/root/usr/share/rpcd/acl.d/luci-app-gatygo.json)" "the page may call it"
assert_eq "32" "$(sh "$RPCD" list | jq '.log.lines')" "log declares a numeric argument"
assert_eq "true" "$(call status | jq .running)" "status passes the CLI JSON through"
assert_eq "unknown method" "$(call nodes | jq -r .error)" "the page has no node list: no nodes method"
assert_eq "3" "$(call log '{"lines":3}' | jq -r .log | grep -c .)" "log honours lines"
assert_eq "200" "$(call log '{}' | jq -r .log | grep -c .)" "log defaults to 200"
assert_eq "200" "$(call log '{"lines":"abc"}' | jq -r .log | grep -c .)" "non-numeric lines -> default"
assert_eq "true" "$(call update | jq .started)" "update starts"
assert_exit 1 "update returns before the CLI finishes" test -e "$GATYGO_CLI_UPDATE_MARK"
sleep 1.5
assert_exit 0 "the backgrounded update did run" test -e "$GATYGO_CLI_UPDATE_MARK"
assert_eq "false" "$(GATYGO_CLI_UPDATING_RC=0 call update | jq .started)" "update refused while one runs"
assert_eq "1" "$(grep -c '^update$' "$GATYGO_CLI_LOG")" "the CLI was started exactly once"
_sel=$(call select '{"profile":"📍 Bravo"}')
assert_eq "ok" "$(printf '%s' "$_sel" | jq -r .result)" "select reports the switch's result, not the last update's"
assert_eq "applied" "$(printf '%s' "$_sel" | jq -r .code)" "select reports the switch's result code"
assert_eq "🌐 Auto" "$(printf '%s' "$_sel" | jq -r .profile)" "select reports the profile in use"
assert_eq "1" "$(grep -c '^select 📍 Bravo$' "$GATYGO_CLI_LOG")" "select passed the profile verbatim"
assert_eq "profile required" "$(call select '{}' | jq -r .error)" "select without a profile"
assert_eq '{"result":"busy"}' "$(GATYGO_CLI_SELECT_RC=2 call select '{"profile":"📍 Bravo"}')" "select while an update or a delete runs: busy"

# --- check: the cached result by default, a new run on request
assert_eq "true" "$(call check | jq .available)" "check passes the CLI JSON through"
assert_eq "true" "$(call check '{"fresh":true}' | jq .available)" "check with fresh"
assert_eq "check
check fresh" "$(grep '^check' "$GATYGO_CLI_LOG")" "fresh reaches the CLI as its argument, and only when asked"

# --- ping: the kept result at once; a run (10-20 s) goes on in the background when it is due or asked for
_p=$(call ping)
assert_eq "false 12" "$(printf '%s' "$_p" | jq -r '"\(.measuring) \(.profiles[0].ms)"')" "ping passes the kept result through"
assert_eq "0" "$(grep -c '^ping$' "$GATYGO_CLI_LOG")" "a recent result -> no run"
_p=$(call ping '{"fresh":true}')
assert_eq "true 12" "$(printf '%s' "$_p" | jq -r '"\(.measuring) \(.profiles[0].ms)"')" "ping with fresh: the kept result, marked as being measured"
assert_exit 1 "ping returns before the run finishes" test -e "$GATYGO_CLI_UPDATE_MARK.ping"
sleep 1.5
assert_exit 0 "the backgrounded run did happen" test -e "$GATYGO_CLI_UPDATE_MARK.ping"
assert_eq "true" "$(GATYGO_CLI_PING_KEPT_RC=1 call ping | jq .measuring)" "an old or missing result -> a run by itself"
sleep 1.5
assert_eq "2" "$(grep -c '^ping$' "$GATYGO_CLI_LOG")" "two runs in all"

# --- connect: the link goes to the CLI verbatim, the call returns before the first download ends
assert_eq "true" "$(call connect '{"url":"https://panel.example.com/sub/a b&c"}' | jq .started)" "connect starts"
assert_exit 1 "connect returns before the CLI finishes" test -e "$GATYGO_CLI_UPDATE_MARK.connect"
sleep 1.5
assert_exit 0 "the backgrounded connect did run" test -e "$GATYGO_CLI_UPDATE_MARK.connect"
assert_eq "1" "$(grep -c '^connect https://panel.example.com/sub/a b&c bg$' "$GATYGO_CLI_LOG")" "connect passed the link verbatim"
assert_eq "true" "$(call connect '{"url":"vless://u@h.example:443?type=tcp#My 🇩🇪"}' | jq .started)" "connect takes a server's key"
assert_eq "true" "$(call connect '{"url":"ss://YTpi@h.example:1"}' | jq .started)" "an ss key too"
# /tmp or the flash is full: nothing could be set up, and no status could tell it
for _x in 1:failed 5:no_memory 6:no_room; do
    assert_eq "{\"started\":false,\"code\":\"${_x#*:}\"}" "$(GATYGO_CLI_CONNECT_RC=${_x%%:*} call connect '{"url":"https://panel.example.com/sub/full"}')" "connect says so: $_x"
done
for _x in FORGET:forget RESTORE:restore; do
    assert_eq "error no_room" "$(export "GATYGO_CLI_${_x%%:*}_RC=6"; call "${_x#*:}" '{"data":"x"}' | jq -r '"\(.result) \(.code)"')" "a full flash: $_x"
done
assert_eq "link required" "$(call connect '{"url":"ftp://x"}' | jq -r .error)" "connect wants an http(s) link"
assert_eq '{"result":"error","code":"no_memory"}' "$(GATYGO_CLI_SELECT_RC=5 call select '{"profile":"📍 Bravo"}')" "select with a full /tmp: the status has nothing of it"

# --- forget: waits for the CLI (seconds), its exit code becomes the result
assert_eq '{"result":"ok"}' "$(call forget)" "forget done"
assert_eq '{"result":"busy"}' "$(GATYGO_CLI_FORGET_RC=2 call forget)" "an update is running"
assert_eq '{"result":"error","message":"the VPN could not be stopped"}' "$(GATYGO_CLI_FORGET_RC=1 call forget | jq -c .)" "any other failure carries the CLI's words"
assert_eq "no_memory" "$(GATYGO_CLI_FORGET_RC=5 call forget | jq -r .code)" "a full /tmp"
assert_eq "5" "$(grep -c '^forget$' "$GATYGO_CLI_LOG")" "every call reached the CLI"
# the page may call it, and revert its own pending gatygo changes first
ACL=/src/luci-app-gatygo/root/usr/share/rpcd/acl.d/luci-app-gatygo.json
assert_exit 0 "ACL: forget is a write method" jq -e '.["luci-app-gatygo"].write.ubus.gatygo | index("forget")' "$ACL"
assert_exit 0 "ACL: uci revert, nothing more of uci over ubus" jq -e '.["luci-app-gatygo"].write.ubus.uci == ["revert"]' "$ACL"
# --- Save & Apply asks first whether the flash has room; an answer that is none does not stop it
for _x in '0:{"room":true}' '6:{"room":false}' '1:{}'; do
    assert_eq "${_x#*:}" "$(GATYGO_CLI_ROOM_RC=${_x%%:*} call room '{"session":"0123456789abcdef"}')" "room, exit ${_x%%:*}"
done
assert_eq "3" "$(grep -c '^room 0123456789abcdef$' "$GATYGO_CLI_LOG")" "the session reaches the CLI"
assert_exit 0 "ACL: for the one who may save" jq -e '.["luci-app-gatygo"].write.ubus.gatygo | index("room")' "$ACL"
# --- the settings as a file and back: the link is in it, so an account that may only read gets neither
assert_eq "1" "$(call backup | jq -r .gatygo_backup)" "backup passes the CLI JSON through"
assert_eq '{"result":"ok"}' "$(call restore '{"data":"{\"gatygo_backup\":1}"}')" "restore done"
assert_eq '{"gatygo_backup":1}' "$(cat "$GATYGO_CLI_UPDATE_MARK.restore")" "the file reached the CLI as it is"
assert_eq "2" "$(grep -c '^restore - bg$' "$GATYGO_CLI_LOG")" "applied in the background: the page does not wait"
assert_eq '{"result":"busy"}' "$(GATYGO_CLI_RESTORE_RC=2 call restore '{"data":"x"}')" "an update is running"
assert_eq '{"result":"not_backup"}' "$(GATYGO_CLI_RESTORE_RC=3 call restore '{"data":"x"}')" "another file"
assert_eq '{"result":"error","message":"the settings could not be written"}' "$(GATYGO_CLI_RESTORE_RC=1 call restore '{"data":"x"}' | jq -c .)" "any other failure carries the CLI's words"
assert_eq "no_memory" "$(GATYGO_CLI_RESTORE_RC=5 call restore '{"data":"x"}' | jq -r .code)" "a full /tmp"
assert_exit 0 "ACL: both are write methods" jq -e '.["luci-app-gatygo"].write.ubus.gatygo | index("backup") and index("restore")' "$ACL"
assert_exit 1 "ACL: neither is a read method" jq -e '.["luci-app-gatygo"].read.ubus.gatygo | index("backup") or index("restore")' "$ACL"
# --- the user's rules: statuses and the site check, both read-only
assert_eq "works" "$(call rules | jq -r '.rules[0].status')" "rules passes the CLI JSON through"
assert_eq "direct" "$(call route '{"domain":"rare.example"}' | jq -r .to)" "route passes the CLI JSON through"
assert_eq "1" "$(grep -c '^route rare.example$' "$GATYGO_CLI_LOG")" "route passed the domain verbatim"
assert_eq "domain required" "$(call route '{}' | jq -r .error)" "route without a domain"
assert_exit 0 "ACL: rules and route are read methods" jq -e '.["luci-app-gatygo"].read.ubus.gatygo | index("rules") and index("route")' "$ACL"
# --- the routing: the state to read, the lists of an author to download
assert_eq "own" "$(call routing | jq -r .mode)" "routing passes the CLI JSON through"
assert_eq '{"state":"downloading","categories":[]}' "$(call routing_lists '{"source":"allow-domains"}' | jq -c .)" "routing_lists too"
assert_eq "1" "$(grep -c '^routing lists allow-domains$' "$GATYGO_CLI_LOG")" "the source reached the CLI"
assert_eq "unknown_source" "$(call routing_lists '{}' | jq -r .code)" "routing_lists without a source: the CLI refuses it"
assert_eq "string" "$(sh "$RPCD" list | jq -r '.routing_lists.source | type')" "routing_lists declares its argument"
assert_eq '{"state":"ready","categories":["geosite:youtube"]}' "$(call routing_find '{"source":"allow-domains","text":"tube.example"}' | jq -c .)" "routing_find too"
assert_eq "1" "$(grep -c '^routing find allow-domains tube.example$' "$GATYGO_CLI_LOG")" "the source and the text reached the CLI"
assert_eq "bad_text" "$(call routing_find '{"source":"allow-domains"}' | jq -r .code)" "routing_find without a text: the CLI refuses it"
call routing_find '{"source":"allow-domains","text":"$(rm x); `id` \"a b"}' >/dev/null
assert_eq '1' "$(grep -cF 'routing find allow-domains $(rm x); `id` "a b' "$GATYGO_CLI_LOG")" "a text is one argument, as it is"
assert_eq "string string" "$(sh "$RPCD" list | jq -r '.routing_find | "\(.source | type) \(.text | type)"')" "routing_find declares its arguments"
assert_exit 0 "ACL: routing is a read method" jq -e '.["luci-app-gatygo"].read.ubus.gatygo | index("routing") and (index("routing_lists", "routing_find") | not)' "$ACL"
assert_exit 0 "ACL: routing_lists and routing_find are write methods" jq -e '.["luci-app-gatygo"].write.ubus.gatygo | index("routing_lists") and index("routing_find")' "$ACL"
# --- the devices the router knows: read-only
assert_eq "8c:79:f5:1a:22:0b" "$(call devices | jq -r '.devices[0].mac')" "devices passes the CLI JSON through"
assert_exit 0 "ACL: devices is a read method" jq -e '.["luci-app-gatygo"].read.ubus.gatygo | index("devices")' "$ACL"
# --- the gatygo app's devices: the list to read, the buttons to write, by an id
assert_eq '{"requests":[],"devices":[]}' "$(call apps | jq -c .)" "apps passes the CLI JSON through"
for m in allow reject forget; do
    assert_eq "id required" "$(call apps_$m '{}' | jq -r .error)" "apps_$m without an id"
    assert_eq "id required" "$(call apps_$m '{"id":"x; reboot"}' | jq -r .error)" "apps_$m with an id that is not one"
    assert_eq '{"ok":true}' "$(call apps_$m '{"id":"d0a0b0c0d0e01"}' | jq -c .)" "apps_$m"
    assert_eq "1" "$(grep -c "^apps $m d0a0b0c0d0e01\$" "$GATYGO_CLI_LOG")" "apps_$m reaches the CLI with the id"
    assert_exit 0 "ACL: apps_$m is a write method" jq -e ".[\"luci-app-gatygo\"].write.ubus.gatygo | index(\"apps_$m\")" "$ACL"
done
assert_exit 0 "ACL: apps is a read method" jq -e '.["luci-app-gatygo"].read.ubus.gatygo | index("apps")' "$ACL"

# --- the CGI the gatygo app talks to: a JSON POST of at most 16 KiB, passed to gatygo app-api with
#     the device's address; anything else answered without reaching gatygo
CGI=/src/luci-app-gatygo/root/www/cgi-bin/gatygo-app
cgi() { printf '%s' "$3" | REQUEST_METHOD=$1 CONTENT_LENGTH=$2 CONTENT_TYPE=${4-application/json} REMOTE_ADDR=192.168.1.60 sh "$CGI"; }
: > "$GATYGO_CLI_LOG"
_out=$(cgi POST 15 '{"op":"hello"}')
assert_eq "Content-Type: application/json" "$(printf '%s\n' "$_out" | head -n 1 | tr -d '\r')" "the answer is JSON"
assert_eq '{"api":1,"from":"192.168.1.60"}' "$(printf '%s\n' "$_out" | tail -n 1)" "the body and the address reach gatygo app-api"
assert_eq "bad_request" "$(cgi GET 0 '' | tail -n 1 | jq -r .error)" "GET is no request"
assert_eq "bad_request" "$(cgi POST 16385 '{}' | tail -n 1 | jq -r .error)" "over 16 KiB"
assert_eq "bad_request" "$(cgi POST abc '{}' | tail -n 1 | jq -r .error)" "a length that is not a number"
# a web page in a browser at home may POST here as a form (text/plain, no preflight): JSON only
assert_eq "bad_request" "$(cgi POST 15 '{"op":"hello"}' text/plain | tail -n 1 | jq -r .error)" "text/plain, as a web page's form sends"
assert_eq "bad_request" "$(cgi POST 15 '{"op":"hello"}' '' | tail -n 1 | jq -r .error)" "no type at all"
assert_eq "1" "$(grep -c '^app-api$' "$GATYGO_CLI_LOG")" "only the good one reached gatygo"
assert_eq '{"api":1,"from":"192.168.1.60"}' "$(cgi POST 15 '{"op":"hello"}' 'application/json; charset=utf-8' | tail -n 1)" "JSON with a charset is JSON"

assert_eq "unknown method" "$(call bogus | jq -r .error)" "unknown method"

# --- upgrade: one detached runner; the page's status call looks for a new release once a day
: > "$GATYGO_CLI_LOG"
assert_eq "true" "$(call upgrade '{"action":"start"}' | jq .started)" "upgrade starts"
assert_eq "false" "$(GATYGO_CLI_UPGRADE_START='{"started":false}' call upgrade '{"action":"start"}' | jq .started)" "start passes the CLI's answer through"
assert_eq "2" "$(grep -c '^upgrade start$' "$GATYGO_CLI_LOG")" "start is the CLI's: it launches the runner and waits for its lock"
assert_eq "false" "$(GATYGO_CLI_UPGRADE_START='' call upgrade '{"action":"start"}' | jq .started)" "no answer from the CLI: not started"
assert_eq '{"result":"ok"}' "$(call upgrade '{"action":"dismiss"}')" "dismiss"
assert_eq "1" "$(grep -c '^upgrade dismiss$' "$GATYGO_CLI_LOG")" "dismiss reached the CLI"
assert_eq "unknown action" "$(call upgrade '{}' | jq -r .error)" "no action"
assert_eq "unknown action" "$(call upgrade '{"action":"run"}' | jq -r .error)" "an action the page does not have"
assert_eq "true" "$(GATYGO_CLI_UPGRADE_DUE_RC=0 call status | jq .running)" "status still answers when a check is due"
sleep 1.5
assert_exit 0 "a due check runs in the background" test -e "$GATYGO_CLI_UPDATE_MARK.check"
call status >/dev/null; assert_eq "1" "$(grep -c '^upgrade check$' "$GATYGO_CLI_LOG")" "not due: no second check"
assert_eq "true" "$(jq '.["luci-app-gatygo"].write.ubus.gatygo | index("upgrade") != null' "$ACL")" "ACL grants upgrade as a write"

rm -rf "$tmp"
report
