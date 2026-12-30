#!/bin/sh
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_SYSROOT="$FIXTURES/sysroot" GATYGO_STATE="$tmp/state" GATYGO_DNSMASQ_INIT=/src/tests/stubs/dnsmasq-init \
       GATYGO_DNSMASQ_LOG="$tmp/dnsmasq.log"
mkdir -p "$GATYGO_STATE"; : > "$UCI_STUB_FILE"; : > "$GATYGO_DNSMASQ_LOG"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/transform.sh"
. "$GATYGO_LIB/dns.sh"
jq '.[0]' "$FIXTURES/subscription.json" > "$tmp/in.json"
gatygo_transform "$tmp/in.json" "$tmp/xray.json" 12345 5353 255 warning 10808 s3cret
_expected_hosts=$(jq -r '[.outbounds[].settings.vnext[]?.address] | unique | .[]' "$tmp/in.json")

# --- relay hosts: every unique address of the profile (the fixture has host names only)
assert_eq "$_expected_hosts" "$(gatygo_relay_hosts "$tmp/xray.json")" "unique relay host names"
printf '{"outbounds":[{"settings":{"vnext":[{"address":"1.2.3.4"}]}},{"settings":{"vnext":[{"address":"2001:db8::1"}]}},{"settings":{"vnext":[{"address":"a.example.com"}]}},{"protocol":"freedom"}]}' > "$tmp/mixed.json"
assert_eq "a.example.com" "$(gatygo_relay_hosts "$tmp/mixed.json")" "IPv4/IPv6 literals and outbounds without vnext are skipped"

# --- direct resolver
gatygo_load_config
assert_eq "10.0.2.3" "$(gatygo_direct_dns)" "WAN DNS from resolv.conf.auto"
uci set gatygo.main.direct_dns=9.9.9.9; gatygo_load_config
assert_eq "9.9.9.9" "$(gatygo_direct_dns)" "UCI direct_dns wins"
uci delete gatygo.main.direct_dns; gatygo_load_config
assert_eq "1.1.1.1" "$(GATYGO_SYSROOT=/nonexistent gatygo_direct_dns)" "fallback when no WAN DNS"
# it goes into the firewall's ruleset (devices going direct): one IPv4 address of a resolver or none
mkdir -p "$tmp/sr6/tmp/resolv.conf.d"
printf '# Interface wan6\nnameserver 2a02:6b8::feed:ff\n# Interface wan\nnameserver 192.0.2.53\n' > "$tmp/sr6/tmp/resolv.conf.d/resolv.conf.auto"
assert_eq "192.0.2.53" "$(GATYGO_SYSROOT=$tmp/sr6 gatygo_direct_dns)" "the WAN's first IPv4 DNS, past an IPv6 one"
printf 'nameserver 2a02:6b8::feed:ff\n' > "$tmp/sr6/tmp/resolv.conf.d/resolv.conf.auto"
assert_eq "1.1.1.1" "$(GATYGO_SYSROOT=$tmp/sr6 gatygo_direct_dns)" "an IPv6-only WAN DNS: the fallback"
for bad in '8.8.8.8 1.1.1.1' dns.google 9.9.9.9/24 127.0.0.1 224.0.0.251 2001:db8::53; do
    : > "$SYSLOG_STUB_FILE"
    uci set "gatygo.main.direct_dns=$bad"; gatygo_load_config
    assert_eq "10.0.2.3" "$(gatygo_direct_dns)" "direct_dns '$bad' is not one resolver's IPv4 address: the WAN DNS"
    assert_eq "1" "$(grep -c "direct_dns '$bad' is not" "$SYSLOG_STUB_FILE")" "and the log says so: '$bad'"
done
uci set gatygo.main.direct_dns=9.9.9.9/32; gatygo_load_config
assert_eq "9.9.9.9" "$(gatygo_direct_dns)" "a /32 is one address"
uci delete gatygo.main.direct_dns; gatygo_load_config

# --- apply: backup once, server list, noresolv, reload
uci add_list 'dhcp.@dnsmasq[0].server=8.8.8.8'
uci add_list 'dhcp.@dnsmasq[0].server=/corp.example/10.1.1.1'
gatygo_dns_apply "$tmp/xray.json"
assert_exit 0 "backup written" test -s "$GATYGO_STATE/dnsmasq.backup"
assert_eq "SERVER='8.8.8.8 /corp.example/10.1.1.1'" "$(grep ^SERVER= "$GATYGO_STATE/dnsmasq.backup")" "previous server list saved"
assert_eq "NORESOLV=''" "$(grep ^NORESOLV= "$GATYGO_STATE/dnsmasq.backup")" "previous noresolv saved (unset)"
_servers=$(uci get 'dhcp.@dnsmasq[0].server')
assert_eq "127.0.0.1#5353" "${_servers%% *}" "xray dns-in is the first server"
assert_eq "$(printf '%s\n' "$_expected_hosts" | wc -l | tr -d ' ')" "$(printf '%s' "$_servers" | tr ' ' '\n' | grep -c '^/.*/10.0.2.3$')" "one direct entry per relay host"
assert_eq "1" "$(uci get 'dhcp.@dnsmasq[0].noresolv')" "noresolv set"
assert_eq "reload" "$(cat "$GATYGO_DNSMASQ_LOG")" "dnsmasq reloaded"

# --- apply again: backup untouched, list rebuilt (no duplicates)
gatygo_dns_apply "$tmp/xray.json"
assert_eq "SERVER='8.8.8.8 /corp.example/10.1.1.1'" "$(grep ^SERVER= "$GATYGO_STATE/dnsmasq.backup")" "backup not overwritten on re-apply"
assert_eq "1" "$(uci get 'dhcp.@dnsmasq[0].server' | tr ' ' '\n' | grep -c '^127.0.0.1#5353$')" "no duplicate entries"

# --- restore
: > "$GATYGO_DNSMASQ_LOG"
gatygo_dns_restore
assert_eq "8.8.8.8 /corp.example/10.1.1.1" "$(uci get 'dhcp.@dnsmasq[0].server')" "server list restored"
assert_exit 1 "noresolv removed again" uci -q get 'dhcp.@dnsmasq[0].noresolv'
assert_exit 1 "backup deleted" test -e "$GATYGO_STATE/dnsmasq.backup"
assert_eq "reload" "$(cat "$GATYGO_DNSMASQ_LOG")" "dnsmasq reloaded on restore"
: > "$GATYGO_DNSMASQ_LOG"
gatygo_dns_restore
assert_eq "" "$(cat "$GATYGO_DNSMASQ_LOG")" "restore without backup is a no-op"

# --- restore when noresolv had a value
uci set 'dhcp.@dnsmasq[0].noresolv=0'
gatygo_dns_apply "$tmp/xray.json"; gatygo_dns_restore
assert_eq "0" "$(uci get 'dhcp.@dnsmasq[0].noresolv')" "noresolv value restored"

# --- /tmp or the flash is full: uci loses its changes without a word, and the commit after them succeeds. What was
#     not put back is not taken for put back: the copy stays, and it is tried again until it works
export GATYGO_RUN="$tmp/run" GATYGO_DNS_RETRY=1 GATYGO_PROCD_LOCK="$tmp/procd.lock" GATYGO_DNSMASQ_CONF="$tmp/dm/conf" \
       UCI_STUB_DELTA="$tmp/delta" GATYGO_UCI_DELTA="$tmp/delta"
export UBUS_STUB_RUNNING_FILE="$tmp/xray-runs"; mkdir -p "$GATYGO_RUN" "$tmp/dm"
# dnsmasq's init script: the config from the settings, empty when /tmp is full (but for the room its old one gave)
cat > "$tmp/dm-init" <<'E'
#!/bin/sh
echo "$1" >> "$GATYGO_DNSMASQ_LOG"
if [ -e "$GATYGO_RUN/full" ] && { [ -e "$GATYGO_RUN/none" ] || [ -s "$GATYGO_DNSMASQ_CONF.cfg1" ]; }; then : > "$GATYGO_DNSMASQ_CONF.cfg1"; exit 0; fi
{ for s in $(uci -q get 'dhcp.@dnsmasq[0].server'); do echo "server=$s"; done
    [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] || echo resolv-file=/tmp/resolv.conf.d/resolv.conf.auto; } > "$GATYGO_DNSMASQ_CONF.cfg1"
E
chmod +x "$tmp/dm-init"; export GATYGO_DNSMASQ_INIT="$tmp/dm-init"
gatygo_room() { case $1 in /tmp) [ ! -e "$GATYGO_RUN/full" ] ;; *) [ ! -e "$tmp/noflash" ] ;; esac; }
BK=$GATYGO_STATE/dnsmasq.backup
_auto=resolv-file=/tmp/resolv.conf.d/resolv.conf.auto
_dm() { echo "$(uci -q get 'dhcp.@dnsmasq[0].server')|$(uci -q get 'dhcp.@dnsmasq[0].noresolv')|$(tr '\n' ' ' < "$GATYGO_DNSMASQ_CONF.cfg1")"; }
_free() { rm -f "$GATYGO_RUN/full" "$GATYGO_RUN/none" "$UCI_STUB_FILE.lost" "$tmp/noflash"; }
_by_hand() { uci -q delete 'dhcp.@dnsmasq[0].server'; for _s in $1; do uci add_list "dhcp.@dnsmasq[0].server=$_s"; done; uci -q delete 'dhcp.@dnsmasq[0].noresolv'; [ -z "$2" ] || uci set "dhcp.@dnsmasq[0].noresolv=$2"; uci commit dhcp; }
# _tries — the processes at it in the background: they hold the lock
_tries() { for _p in /proc/[0-9]*; do ! ls -l "$_p/fd" 2>/dev/null | grep -q "$GATYGO_RUN/dns-retry" || echo "${_p#/proc/}"; done; }
# _done — wait (up to 30 s) until they are through
_done() { sleep 0.5; _i=0; while [ -n "$(_tries)" ] && [ "$_i" -lt 150 ]; do _i=$((_i + 1)); sleep 0.2; done; }
_own() { _free; rm -rf "$BK"; _done; rm -rf "$UCI_STUB_DELTA"; : > "$UCI_STUB_FILE"; _by_hand "$1" "$2"; }
_full() { : > "$GATYGO_RUN/full"; echo tmp > "$UCI_STUB_FILE.lost"; }
_noflash() { : > "$tmp/noflash"; echo flash > "$UCI_STUB_FILE.lost"; }
_apply() { gatygo_dns_apply "$tmp/xray.json" 2>/dev/null; }
for _x in "192.0.2.53 /corp.example/192.0.2.54:1:server=192.0.2.53 server=/corp.example/192.0.2.54 " "::$_auto "; do
    _u=${_x%%:*}; _nr=${_x#*:}; _c=${_nr#*:}; _nr=${_nr%%:*}
    _own "$_u" "$_nr"; _apply; _full
    gatygo_dns_restore; assert_eq "0 $_u|$_nr|$_c" "$? $(_dm)" "a full /tmp: the user's DNS is back all the same (${_u:-default})"
    assert_exit 1 "and the copy is gone" test -e "$BK"
    assert_exit 1 "nothing of uci's is left on the flash" eval 'ls -d "$GATYGO_STATE"/.uci*'
done
# others' changes that wait for a commit: they go in with the first one and are gone, with room in /tmp or without;
# none of them holds a Stop up
for _x in _free _full; do
    _own 192.0.2.53 1; uci add_list 'dhcp.@dnsmasq[0].address=/a.example/192.0.2.7'; uci set 'network.lan.mtu=1400'; uci add_list 'dhcp.@dnsmasq[0].server=192.0.2.8'; uci set 'dhcp.@dnsmasq[0].noresolv=0'
    $_x; _r=''; for _ in 1 2 3; do _apply; gatygo_dns_restore; _r="$_r$?"; done
    assert_eq "000 /a.example/192.0.2.7 network" "$_r $(uci -q get 'dhcp.@dnsmasq[0].address') $(ls "$UCI_STUB_DELTA")" "others' changes, three times Start and Stop ($_x)"
    assert_eq "192.0.2.53 192.0.2.8|0" "$(_dm | cut -d'|' -f1,2)" "one of the DNS itself too"
done
# /tmp fills up while the changes are collected: after the first of them uci loses the rest without a word (once:
# the tries in the background have this uci too)
_fills() { : > "$tmp/fills"; uci() { command uci "$@"; _x=$?; case "$*" in *'delete dhcp.@dnsmasq[0].server') ! rm "$tmp/fills" 2>/dev/null || $_on ;; esac; return $_x; }; "$@"; _x=$?; unset -f uci; return $_x; }
_both() { _full; : > "$tmp/noflash"; echo all > "$UCI_STUB_FILE.lost"; }
_own 192.0.2.53 1; _apply; _at=$(_dm)
for _on in _full _both; do
    _own 192.0.2.53 1; uci add_list 'dhcp.@dnsmasq[0].address=/a.example/192.0.2.7'; uci set 'network.lan.mtu=1400'; _w=$(cat "$UCI_STUB_DELTA/dhcp"); : > "$SYSLOG_STUB_FILE"
    _fills _apply
    if [ $_on = _full ]; then assert_eq "$_at" "$(_dm)" "/tmp fills up in a Start: at xray, all of it"
    else assert_eq "192.0.2.53|1 $_w 1" "$(_dm | cut -d'|' -f1,2) $(cat "$UCI_STUB_DELTA/dhcp") $(grep -c 'are left as they were' "$SYSLOG_STUB_FILE")" "the flash is full too: none of it, and the log says so"; fi
    assert_eq "/a.example/192.0.2.7 1400" "$(uci -q get 'dhcp.@dnsmasq[0].address') $(uci -q get network.lan.mtu)" "others' changes are kept ($_on)"
    _own 192.0.2.53 1; _apply; uci add_list 'dhcp.@dnsmasq[0].address=/a.example/192.0.2.7'
    _fills gatygo_dns_restore 2>/dev/null; _r=$?; _free; _done
    assert_eq "$([ $_on = _full ] && echo 0 || echo 1) 192.0.2.53|1|server=192.0.2.53  /a.example/192.0.2.7" "$_r $(_dm) $(uci -q get 'dhcp.@dnsmasq[0].address')" "in a Stop: the user's DNS is back ($_on)"
    assert_exit 1 "and the copy is gone" test -e "$BK"
done
# a full flash: a commit would leave an empty file, there is none. The changes wait in RAM, where dnsmasq's init
# script sees them: there is DNS, and they are written once there is room
_own 192.0.2.53 1; _apply; _b=$(cat "$BK"); _f=$(cat "$UCI_STUB_FILE"); _noflash; : > "$SYSLOG_STUB_FILE"
gatygo_dns_restore; assert_eq "0 192.0.2.53|1|server=192.0.2.53 $_b" "$? $(_dm)$(cat "$BK")" "a full flash: the DNS is back, the copy stays"
sleep 3; assert_eq "$_f $_b" "$(cat "$UCI_STUB_FILE") $(cat "$BK")" "the settings on the flash are not touched, nor by the tries after it"
assert_eq "1" "$(grep -c "DNS settings could not be" "$SYSLOG_STUB_FILE")" "the log says so, once"
: > "$tmp/xray-runs"; gatygo_procd_locked x _apply; assert_eq "127.0.0.1#5353 1 $_b $_f" "$(_dm | cut -d' ' -f1) $(_dm | cut -d'|' -f2) $(cat "$BK") $(cat "$UCI_STUB_FILE")" "a Start: at xray, in RAM too"
_done; rm "$tmp/xray-runs"; gatygo_dns_restore; _free; _done
assert_eq "192.0.2.53|1|server=192.0.2.53 " "$(_dm)" "a Stop, and then there is room"
assert_eq "192.0.2.53 1 " "$(UCI_STUB_DELTA='' uci get 'dhcp.@dnsmasq[0].server') $(UCI_STUB_DELTA='' uci get 'dhcp.@dnsmasq[0].noresolv') $(ls "$UCI_STUB_DELTA")" "written"
assert_exit 1 "then the copy goes" test -e "$BK"
# the same and the power went: what waited in RAM is lost, the copy is not
_own 192.0.2.53 1; _apply; _noflash; gatygo_dns_restore; rm -rf "$UCI_STUB_DELTA"; _free; gatygo_dns_restore; assert_eq "0 192.0.2.53|1" "$? $(_dm | cut -d'|' -f1,2)" "a boot after it"
# both full
_own 192.0.2.53 1; _apply; _b=$(cat "$BK"); _f=$(cat "$UCI_STUB_FILE"); _full; : > "$tmp/noflash"; echo all > "$UCI_STUB_FILE.lost"
gatygo_dns_restore; assert_eq "1 $_b $_f" "$? $(cat "$BK") $(cat "$UCI_STUB_FILE")" "both full: a failure, and nothing is lost"
_free; _done; assert_eq "192.0.2.53|1|server=192.0.2.53 " "$(_dm)" "put back once there is room"
# the settings are back, dnsmasq's own config had no room; the user sets others meanwhile
_own 192.0.2.53 1; _apply; _full; : > "$GATYGO_RUN/none"
gatygo_dns_restore; assert_eq "1 192.0.2.53|1|" "$? $(_dm)" "dnsmasq got no config: a failure too"
rm -f "$UCI_STUB_FILE.lost"; _by_hand 192.0.2.99 1; _free; _done
assert_eq "192.0.2.99|1|server=192.0.2.99 " "$(_dm)" "it gets one once there is room, with what the user has set meanwhile"
_own 192.0.2.53 1; _apply; _full; : > "$tmp/noflash"; GATYGO_DNS_RETRY=4 gatygo_dns_restore; _free; _by_hand 127.0.0.1#5053 1; _done
assert_eq "127.0.0.1#5053|1|server=127.0.0.1#5053 " "$(_dm)" "so it is when not even the settings were back"
_own '' ''; _apply; _by_hand '' 1; gatygo_dns_restore; assert_eq "0 ||$_auto " "$? $(_dm)" "xray's address taken out alone, noresolv left: that is no DNS of the user's"
# the same with the direct entries of the relays left in the list: a Stop at once, and with an update before it
_rest() { uci get 'dhcp.@dnsmasq[0].server' | cut -d' ' -f2-; }
for _x in "192.0.2.53 /corp.example/192.0.2.54:0" ":" "/corp.example/192.0.2.54:1"; do
    for _y in : _apply; do
        _own "${_x%:*}" "${_x##*:}"; _apply; _by_hand "$(_rest)" 1; $_y; gatygo_dns_restore
        assert_eq "0 ${_x%:*}|${_x##*:}" "$? $(_dm | cut -d'|' -f1,2)" "the relays' entries left alone: the user's DNS is back ($_x, $_y)"
        assert_exit 1 "and the copy is gone" test -e "$BK"
    done
done
# what is a DNS of the user's, set by hand while the VPN is on: it stays, with a Start before the Stop too
for _x in "192.0.2.99 /relay.example/192.0.2.1:1" "/relay.example/192.0.2.1 192.0.2.99:1" "/#/192.0.2.99:1" "/relay.example/192.0.2.1:0" "/relay.example/192.0.2.1:" ":0" ":"; do
    for _y in : _apply; do
        _own 192.0.2.53 1; _apply; _by_hand "${_x%:*}" "${_x##*:}"; $_y; gatygo_dns_restore
        assert_eq "0 ${_x%:*}|${_x##*:}" "$? $(_dm | cut -d'|' -f1,2)" "set by hand: stays ($_x, $_y)"
    done
done
# another port for xray's DNS is saved: dnsmasq is still at the one it was given
_own 192.0.2.53 1; _apply; GATYGO_DNS_PORT=5454; gatygo_dns_restore; assert_eq "0 192.0.2.53|1" "$? $(_dm | cut -d'|' -f1,2)" "a Stop after the port was changed"
# the new port's copy is written and the settings are not: the power went, or the flash was full until a reboot
_own 192.0.2.53 1; GATYGO_DNS_PORT=5353; _apply; GATYGO_DNS_PORT=5454; _noflash; _apply; rm -rf "$UCI_STUB_DELTA"; _free
assert_eq "127.0.0.1#5353" "$(_dm | cut -d' ' -f1)" "dnsmasq is at the port before"
_b=$(cat "$BK"); _apply; assert_eq "127.0.0.1#5454 $_b" "$(_dm | cut -d' ' -f1) $(cat "$BK")" "a Start after it: at the new one, the copy is the same"
gatygo_dns_restore; assert_eq "0 192.0.2.53|1" "$? $(_dm | cut -d'|' -f1,2)" "and a Stop brings the user's DNS"
_own 192.0.2.53 1; GATYGO_DNS_PORT=5353; _apply; GATYGO_DNS_PORT=5454; _noflash; _apply; rm -rf "$UCI_STUB_DELTA"; _free
gatygo_dns_restore; assert_eq "0 192.0.2.53|1" "$? $(_dm | cut -d'|' -f1,2)" "a Stop right after it too"
GATYGO_DNS_PORT=5353
# the background tries were killed: the next failure has them again, and there is one at a time
_own 192.0.2.53 1; _apply; _noflash; GATYGO_DNS_RETRY=30 gatygo_dns_restore; GATYGO_DNS_RETRY=30 gatygo_dns_restore; sleep 1
assert_eq "1" "$(_tries | wc -l | tr -d ' ')" "two failures, one at it"
kill -9 $(_tries); sleep 1; gatygo_dns_restore; _free; _done
assert_eq "192.0.2.53|1" "$(_dm | cut -d'|' -f1,2)" "one that was killed is in nobody's way"
# some room is kept while dnsmasq points at xray, and given back first
_own 192.0.2.53 1; _apply
assert_eq "65536" "$(wc -c < "$GATYGO_RUN/reserve" | tr -d ' ')" "room for the way back is kept"
gatygo_dns_restore; assert_exit 1 "and given back" test -e "$GATYGO_RUN/reserve"
# xray's own address is nobody's setting: a copy the version before spoiled gives OpenWrt's default
_left="127.0.0.1#5353 /relay.example/192.0.2.1"
_own "$_left" 1; printf "SERVER='%s'\nNORESOLV='1'\n" "$_left" > "$BK"
gatygo_dns_restore; assert_eq "0 ||$_auto " "$? $(_dm)" "a copy with xray's address: the default"
_own "$_left" 1; _apply; gatygo_dns_restore; assert_eq "0 ||$_auto " "$? $(_dm)" "no copy, dnsmasq left at xray: a Start and a Stop bring the default"
# a resolver of the user's at the same address, the VPN never set up: not gatygo's to touch
_own 127.0.0.1#5353 1; _dm0=$(cat "$UCI_STUB_FILE"); gatygo_dns_restore; assert_eq "0 $_dm0" "$? $(cat "$UCI_STUB_FILE")" "no copy: nothing to put back"
mkdir "$tmp/ns"; printf '#!/bin/sh\necho "tcp        0      0 127.0.0.1:5353          0.0.0.0:*               LISTEN      321/resolver"\n' > "$tmp/ns/netstat"; chmod +x "$tmp/ns/netstat"
(PATH="$tmp/ns:$PATH"; _apply); gatygo_dns_restore; assert_eq "0 127.0.0.1#5353|1" "$? $(_dm | cut -d'|' -f1,2)" "nor is it lost when a Start with the port taken ends in a crash"
# a copy of 1710's, written before the upgrade
_own "$_left" 1; printf "SERVER='192.0.2.53'\nNORESOLV=''\n" > "$BK"; _apply; gatygo_dns_restore; assert_eq "0 192.0.2.53|" "$? $(_dm | cut -d'|' -f1,2)" "a copy of the version before"
# the copy cannot be written: dnsmasq is left alone
_own 192.0.2.53 1; ln -s /dev/full "$BK.tmp"
_apply; assert_eq "1 192.0.2.53|1" "$? $(_dm | cut -d'|' -f1,2)" "no copy, no change"
rm -f "$BK.tmp"
# the copy is on the flash for good before dnsmasq is touched; only when it has changed
printf '#!/bin/sh\necho "$(grep ^SERVER= "%s") $(uci get "dhcp.@dnsmasq[0].server")" >> "%s"\n' "$BK" "$tmp/synced" > "$tmp/ns/sync"; chmod +x "$tmp/ns/sync"; rm "$tmp/ns/netstat"
_own 192.0.2.53 1; (PATH="$tmp/ns:$PATH"; _apply; _apply); assert_eq "SERVER='192.0.2.53' 192.0.2.53" "$(cat "$tmp/synced")" "the copy is synced first, once"
# the log tells whether the settings wait in RAM or are lost
_own 192.0.2.53 1; _noflash; : > "$SYSLOG_STUB_FILE"; _apply; assert_eq "1 127.0.0.1#5353" "$(grep -c 'they hold until a reboot' "$SYSLOG_STUB_FILE") $(_dm | cut -d' ' -f1)" "a full flash: in RAM"
_own 192.0.2.53 1; _full; : > "$tmp/noflash"; : > "$SYSLOG_STUB_FILE"; _apply
assert_eq "0 1 192.0.2.53" "$(grep -c 'they hold until a reboot' "$SYSLOG_STUB_FILE") $(grep -c 'are left as they were' "$SYSLOG_STUB_FILE") $(_dm | cut -d'|' -f1)" "/tmp full too: they are not there"
_free; gatygo_dns_restore

rm -rf "$tmp"
report
