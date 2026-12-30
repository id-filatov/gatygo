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

# --- /tmp is full: uci loses its changes without a word, and the commit after them succeeds. What was not put
#     back is not taken for put back: the copy stays, and it is tried again until it works
export GATYGO_RUN="$tmp/run" GATYGO_DNS_RETRY=1 GATYGO_PROCD_LOCK="$tmp/procd.lock" GATYGO_DNSMASQ_CONF="$tmp/dm/conf"
mkdir -p "$GATYGO_RUN" "$tmp/dm"
# dnsmasq's init script: the config from the settings, empty when /tmp is full (but for the room its old one gave)
cat > "$tmp/dm-init" <<'E'
#!/bin/sh
echo "$1" >> "$GATYGO_DNSMASQ_LOG"
if [ -e "$GATYGO_RUN/full" ] && [ -s "$GATYGO_DNSMASQ_CONF.cfg1" ]; then : > "$GATYGO_DNSMASQ_CONF.cfg1"; exit 0; fi
{ for s in $(uci -q get 'dhcp.@dnsmasq[0].server'); do echo "server=$s"; done
    [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] || echo resolv-file=/tmp/resolv.conf.d/resolv.conf.auto; } > "$GATYGO_DNSMASQ_CONF.cfg1"
E
chmod +x "$tmp/dm-init"; export GATYGO_DNSMASQ_INIT="$tmp/dm-init"
gatygo_room() { [ ! -e "$GATYGO_RUN/full" ] || [ -n "${ROOM:-}" ]; }
BK=$GATYGO_STATE/dnsmasq.backup
_dm() { echo "$(uci -q get 'dhcp.@dnsmasq[0].server')|$(uci -q get 'dhcp.@dnsmasq[0].noresolv')|$(tr '\n' ' ' < "$GATYGO_DNSMASQ_CONF.cfg1")"; }
_own() { rm -f "$GATYGO_RUN/full" "$UCI_STUB_FILE.lost" "$BK"; : > "$UCI_STUB_FILE"; for _s in $1; do uci add_list "dhcp.@dnsmasq[0].server=$_s"; done; [ -z "$2" ] || uci set "dhcp.@dnsmasq[0].noresolv=$2"; }
_full() { : > "$GATYGO_RUN/full"; echo "$1" > "$UCI_STUB_FILE.lost"; }
for _x in "192.0.2.53 /corp.example/192.0.2.54:1:server=192.0.2.53 server=/corp.example/192.0.2.54 " "::resolv-file=/tmp/resolv.conf.d/resolv.conf.auto "; do
    _u=${_x%%:*}; _nr=${_x#*:}; _c=${_nr#*:}; _nr=${_nr%%:*}
    _own "$_u" "$_nr"; gatygo_dns_apply "$tmp/xray.json"; _full tmp
    gatygo_dns_restore; assert_eq "0 $_u|$_nr|$_c" "$? $(_dm)" "a full /tmp: the user's DNS is back all the same (${_u:-default})"
    assert_exit 1 "and the copy is gone" test -e "$BK"
    assert_exit 1 "nothing of uci's is left on the flash" test -e "$GATYGO_STATE/.uci"
done
_own 192.0.2.53 1; gatygo_dns_apply "$tmp/xray.json"; _b=$(cat "$BK"); _full all; : > "$SYSLOG_STUB_FILE"
gatygo_dns_restore; assert_eq "1 $_b" "$? $(cat "$BK")" "not written at all: a failure, and the copy stays"
assert_exit 0 "the log says so" grep -q "DNS settings could not be put back" "$SYSLOG_STUB_FILE"
gatygo_dns_apply "$tmp/xray.json"; assert_eq "$_b" "$(cat "$BK")" "a Start meanwhile keeps the copy"
rm -f "$GATYGO_RUN/full" "$UCI_STUB_FILE.lost"; sleep 3
assert_eq "192.0.2.53|1|server=192.0.2.53 " "$(_dm)" "written once there is room"
assert_exit 1 "then the copy goes" test -e "$BK"
# the settings are back, dnsmasq's own config had no room
_own 192.0.2.53 1; gatygo_dns_apply "$tmp/xray.json"; printf '#!/bin/sh\n[ ! -e "$GATYGO_RUN/full" ] || { : > "$GATYGO_DNSMASQ_CONF.cfg1"; exit 0; }\nexec %s "$@"\n' "$tmp/dm-init" > "$tmp/dm-none"; chmod +x "$tmp/dm-none"
GATYGO_DNSMASQ_INIT="$tmp/dm-none"; _full tmp
gatygo_dns_restore; assert_eq "1 192.0.2.53|1|" "$? $(_dm)" "dnsmasq got no config: a failure too"
uci delete 'dhcp.@dnsmasq[0].server'; rm -f "$GATYGO_RUN/full" "$UCI_STUB_FILE.lost"; uci delete 'dhcp.@dnsmasq[0].server'; uci add_list 'dhcp.@dnsmasq[0].server=192.0.2.99'; sleep 3
assert_eq "192.0.2.99|1|server=192.0.2.99 " "$(_dm)" "it gets one once there is room, what the user changed meanwhile stays"
GATYGO_DNSMASQ_INIT="$tmp/dm-init"
# some room is kept while dnsmasq points at xray, and given back first
_own 192.0.2.53 1; gatygo_dns_apply "$tmp/xray.json"
assert_eq "65536" "$(wc -c < "$GATYGO_RUN/reserve" | tr -d ' ')" "room for the way back is kept"
gatygo_dns_restore; assert_exit 1 "and given back" test -e "$GATYGO_RUN/reserve"
# gatygo's own address is nobody's setting: what the version before left is dropped for OpenWrt's default
_left="127.0.0.1#5353 /relay.example/192.0.2.1"
_own "$_left" 1; printf "SERVER='%s'\nNORESOLV='1'\n" "$_left" > "$BK"
gatygo_dns_restore; assert_eq "0 ||resolv-file=/tmp/resolv.conf.d/resolv.conf.auto " "$? $(_dm)" "a copy with gatygo's address: the default"
_own "$_left" 1; gatygo_dns_restore; assert_eq "0 ||resolv-file=/tmp/resolv.conf.d/resolv.conf.auto " "$? $(_dm)" "no copy, dnsmasq left at xray: the default"
_own "$_left" 1; gatygo_dns_apply "$tmp/xray.json"; assert_eq "SERVER='' NORESOLV='' " "$(tr '\n' ' ' < "$BK")" "it never gets into the copy"
# the copy cannot be written: dnsmasq is left alone
_own 192.0.2.53 1; ln -s /dev/full "$BK.tmp"
gatygo_dns_apply "$tmp/xray.json" 2>/dev/null; assert_eq "1 192.0.2.53|1" "$? $(uci -q get 'dhcp.@dnsmasq[0].server')|$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" "no copy, no change"
rm -f "$BK.tmp"

rm -rf "$tmp"
report
