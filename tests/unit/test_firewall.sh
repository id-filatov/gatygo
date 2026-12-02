#!/bin/sh
. "$(dirname "$0")/../lib.sh"
: > "$UCI_STUB_FILE"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/firewall.sh"

gatygo_load_config
assert_eq "$(cat "$FIXTURES/nft-default.txt")" "$(gatygo_nft_ruleset)" "default ruleset"
# the VPN waits for its geo files with on_crash=block: no DNS for the home network either (the
# router's own lookups do not pass prerouting)
assert_eq "$(cat "$FIXTURES/nft-closed.txt")" "$(gatygo_nft_ruleset closed)" "closed: DNS from the home network refused too"

uci set gatygo.main.lan_ifaces="br-lan eth2"
uci set gatygo.main.mark=0x10
uci set gatygo.main.tproxy_port=7777
uci set gatygo.main.dns_port=5300
uci set gatygo.main.ipv6_block=0
uci set gatygo.main.conn_per_device=50
uci set gatygo.main.conn_total=80
gatygo_load_config
assert_eq "$(cat "$FIXTURES/nft-custom.txt")" "$(gatygo_nft_ruleset)" "custom ports and caps, two interfaces, no IPv6 block"

# --- devices that go direct: around tproxy and the caps, their DNS to the router goes to the WAN's
export GATYGO_SYSROOT="$FIXTURES/sysroot"
: > "$UCI_STUB_FILE"; : > "$SYSLOG_STUB_FILE"
uci set gatygo.main=gatygo
gatygo_load_config
assert_eq "$(cat "$FIXTURES/nft-default.txt")" "$(gatygo_nft_ruleset)" "no devices: the ruleset as before"
_d() { uci set "gatygo.@device[$1]=device"; uci set "gatygo.@device[$1].$2=$3"; }
_d 0 mac 8C:79:F5:1A:22:0B; _d 1 ip 192.168.1.60; _d 2 mac 00:1b:21:aa:01:60
assert_eq "$(cat "$FIXTURES/nft-devices.txt")" "$(gatygo_nft_ruleset)" "devices by MAC and by address"
_d 3 mac zz:79:f5:1a:22:0b
assert_eq "$(cat "$FIXTURES/nft-devices.txt")" "$(gatygo_nft_ruleset)" "a bad device section changes nothing"
_closed=$(gatygo_nft_ruleset closed)
_direct=$(printf '%s\n' "$_closed" | grep -n 'ether saddr @direct_mac counter return' | head -n 1 | cut -d: -f1)
_refuse=$(printf '%s\n' "$_closed" | grep -n 'th dport 53 counter jump conn_refuse' | cut -d: -f1)
assert_exit 0 "closed: the devices go out before the home network's DNS is refused ($_direct < $_refuse)" \
    test "${_direct:-99}" -lt "${_refuse:-0}"
uci set gatygo.main.direct_dns=9.9.9.9
gatygo_load_config
assert_eq "2" "$(gatygo_nft_ruleset | grep -c 'dnat ip to 9.9.9.9$')" "direct_dns answers the devices"
# a resolver at home (a Pi-hole): its answer must come back through the router, as the query went
assert_eq "1" "$(gatygo_nft_ruleset | grep -c 'oifname @lan_ifaces ct status dnat ip daddr 9.9.9.9 meta l4proto { tcp, udp } th dport 53 counter masquerade$')" \
    "a query sent back into the home network is masqueraded"
uci set gatygo.main.ipv6_block=0
gatygo_load_config
assert_eq "0 1" "$(gatygo_nft_ruleset | grep -c 'chain forward6') $(gatygo_nft_ruleset | grep -c 'set direct_mac')" \
    "IPv6 not blocked: no forward6 to exempt the devices from"
uci -q delete 'gatygo.@device[3]'; uci -q delete 'gatygo.@device[2]'; uci -q delete 'gatygo.@device[0]'
_d 0 ip 192.168.1.60
assert_eq "0 1" "$(gatygo_nft_ruleset | grep -c 'direct_mac') $(gatygo_nft_ruleset | grep -c 'set direct_ip')" \
    "devices by address only: no MAC set, no rule with it"

report
