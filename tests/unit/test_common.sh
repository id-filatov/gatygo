#!/bin/sh
. "$(dirname "$0")/../lib.sh"
. "$GATYGO_LIB/common.sh"

# gatygo_log: "<timestamp> [level] message" to stderr and to the system log, tag gatygo
: > "$SYSLOG_STUB_FILE"
assert_eq "" "$(gatygo_log info hello 2>/dev/null)" "log writes nothing to stdout"
: > "$SYSLOG_STUB_FILE"
_out=$(gatygo_log warn hello world 2>&1)
assert_eq "[warn] hello world" "${_out#* }" "log line is '<timestamp> [level] message'"
assert_eq "daemon.warning gatygo: $_out" "$(sed -E 's/^.* (daemon\.[a-z]+) gatygo\[[0-9]+\]: /\1 gatygo: /' "$SYSLOG_STUB_FILE")" "same line in syslog: tag gatygo, priority warning"
gatygo_log info x 2>/dev/null
gatygo_log error y 2>/dev/null
assert_eq "warning info err" "$(sed -E 's/^.* daemon\.([a-z]+) gatygo\[.*/\1/' "$SYSLOG_STUB_FILE" | tr '\n' ' ' | sed 's/ $//')" "warn/info/error -> syslog warning/info/err"
_out=$(SYSLOG_STUB_FILE=/nonexistent/dir/syslog; export SYSLOG_STUB_FILE; gatygo_log warn no syslog 2>&1)
assert_eq "[warn] no syslog" "${_out#* }" "logger failure: stderr line only, no error text"
assert_exit 0 "logger failure: exit 0" sh -c 'SYSLOG_STUB_FILE=/nonexistent/dir/syslog; export SYSLOG_STUB_FILE; . "$GATYGO_LIB/common.sh"; gatygo_log warn no syslog'

# gatygo_shquote: output is a single-quoted literal that round-trips through the shell
_in="it's \"quoted\" \$HOME \`x\` \\ done"
eval "_back=$(gatygo_shquote "$_in")"
assert_eq "$_in" "$_back" "quotes, dollar, backtick and backslash survive"
_nl=$(printf 'line1\nline2')
eval "_back=$(gatygo_shquote "$_nl")"
assert_eq "$_nl" "$_back" "newline survives"
assert_eq "''" "$(gatygo_shquote "")" "empty string quotes to ''"

# gatygo_http_url: an http(s) address without spaces or control characters, or nothing
for _u in https://example.com/sub HTTP://example.com https://t.me/example_support; do
    assert_eq "$_u" "$(gatygo_http_url "$_u")" "http_url accepts $_u"
done
_tab=$(printf 'https://example.com/a\tb')
for _u in 'javascript:alert(1)' 'tg://resolve?domain=x' ftp://example.com //example.com https:// 'https://exa mple.com' "$_tab" ''; do
    assert_eq "" "$(gatygo_http_url "$_u")" "http_url refuses '$_u'"
    assert_exit 1 "http_url exits 1 on '$_u'" gatygo_http_url "$_u"
done

# gatygo_uci_own: gatygo's settings are written whole or not at all; the changes of others wait as they did
tmp=$(mktemp -d); export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" UCI_STUB_DELTA="$tmp/delta" GATYGO_UCI_DELTA="$tmp/delta"
_disk() { sort "$UCI_STUB_FILE" | tr '\n' ' '; }
_new() { rm -rf "$tmp/delta" "$tmp/flash"; mkdir -p "$GATYGO_STATE" "$GATYGO_RUN"; printf 'gatygo.main=gatygo\ngatygo.main.sub_url=https://panel.example.com/s\n' > "$UCI_STUB_FILE"; uci set gatygo.main.mark=7; uci set gatygo_apps.b=device; }
_own() (PATH="$tmp/flash:$PATH"; gatygo_uci_own "$@" 2>/dev/null)
_two() { uci set gatygo.main.profile="$1"; uci set gatygo_apps.a=device; }
_big() { uci set gatygo.main.profile="$(printf '%09000d' 0)"; }
_was='gatygo.main.sub_url=https://panel.example.com/s gatygo.main=gatygo '
for _x in 'gatygo uci set gatygo.main.profile=A' '-n gatygo uci set gatygo.main.profile=A' 'gatygo _big' 'gatygo false'; do
    _new; _d=$(cat "$tmp"/delta/*); _n=0; [ "$_x" != 'gatygo _big' ] || _n=5
    [ "$_x" = 'gatygo false' ] || full_flash "$tmp/flash" "$_n"
    _own $_x; assert_eq "$([ "$_x" = 'gatygo false' ] && echo 1 || echo 6) $_was$_d" "$? $(_disk)$(cat "$tmp"/delta/*)" "nothing is written, nothing of ours waits: $_x"
done
_new; _own -n gatygo uci set gatygo.main.profile=A; assert_eq "0 $_was" "$? $(_disk)" "only asked: there is room, nothing is written"
_new; _own "gatygo gatygo_apps" _two 'A  "b" $c'; assert_eq "0 gatygo.main.mark=7 gatygo.main.profile=A  \"b\" \$c ${_was}gatygo_apps.a=device gatygo_apps.b=device  " "$? $(_disk) $(ls "$tmp/delta")" "both are written, with what waited for them, once"
_new; full_flash "$tmp/flash" 4; _own "gatygo gatygo_apps" _two A; assert_eq "6 $_was" "$? $(_disk)" "room for one of two: neither"
assert_eq "" "$(ls -A "$GATYGO_STATE" "$GATYGO_RUN" | grep uci)" "nothing is left behind"
# /tmp fills up while the changes are collected: uci loses the rest without a word
_new; mkdir "$tmp/flash"; printf '#!/bin/sh\ncase "$*" in *"of=%s/"*) [ ! -e "%s" ] || exit 1 ;; esac\nexec %s "$@"\n' "$GATYGO_RUN" "$tmp/filled" "$(command -v dd)" > "$tmp/flash/dd"; chmod +x "$tmp/flash/dd"
_half() { uci set gatygo.main.profile=A; : > "$tmp/filled"; echo all > "$UCI_STUB_FILE.lost"; uci set gatygo.main.enabled=1; }
_own gatygo _half; assert_eq "5 $_was" "$? $(_disk)" "a part of the changes is not written"; rm -f "$UCI_STUB_FILE.lost"
# a full /tmp: they are collected on the flash, each writer's apart; what a dead one left goes
_new; mkdir "$tmp/flash" "$GATYGO_STATE/.uci.1" "$GATYGO_STATE/.uci.99999999"; printf '#!/bin/sh\ncase "$*" in *"of=/tmp/.room"*) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v dd)" > "$tmp/flash/dd"; chmod +x "$tmp/flash/dd"
_slow() { uci set gatygo.main.profile=A; sleep 2; uci set gatygo.main.enabled=1; }
_own gatygo _slow & sleep 1; _own gatygo uci set gatygo.main.hwid=B; _x=$?; (PATH="$tmp/flash:$PATH"; echo 'set gatygo.main.ipv6_block=0' | gatygo_uci_write gatygo); _x="$_x$?"; wait $!
assert_eq "000 A 1 B 0" "$_x$? $(for _o in profile enabled hwid ipv6_block; do uci get gatygo.main.$_o; done | tr '\n' ' ' | sed 's/ $//')" "three writers at once: nothing is lost"
assert_eq ".uci.1" "$(ls -A "$GATYGO_STATE" | grep uci)" "a running process keeps its directory, a dead one's is gone"
rm -rf "$tmp"; unset UCI_STUB_DELTA GATYGO_UCI_DELTA

# no config of gatygo's is committed past that check
assert_eq "" "$(grep -rnE 'uci (-q )?commit' /src/gatygo/files | grep -v 'lib/common.sh:')" "no bare commit in the package"

# --- portability: OpenWrt's busybox sleep takes whole seconds only ("sleep: invalid number '0.5'")
assert_eq "" "$(grep -rn 'sleep [0-9]*\.[0-9]' /src/gatygo/files)" "no fractional sleep in the package"

report
