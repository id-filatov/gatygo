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
# a device's answer on a connection that came from outside (a port forward, UPnP) cannot go through
# the tunnel: it leaves prerouting before tproxy, the caps and the closed DNS, and passes the IPv6
# block
_closed=$(gatygo_nft_ruleset closed)
_reply=$(printf '%s\n' "$_closed" | grep -n 'ct direction reply ct status dnat counter return' | cut -d: -f1)
_refuse=$(printf '%s\n' "$_closed" | grep -n 'th dport 53 counter jump conn_refuse' | cut -d: -f1)
assert_exit 0 "closed: an answer on a forwarded port goes out before anything else ($_reply < $_refuse)" \
    test "${_reply:-99}" -lt "${_refuse:-0}"
assert_eq "1" "$(gatygo_nft_ruleset | sed -n '/chain forward6/,/^	}/p' | grep -c 'iifname @lan_ifaces ct direction reply counter return')" \
    "an answer over IPv6 passes the IPv6 block"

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

# --- the resolver outside the tunnel follows the WAN's DNS (gatygo resolver-check, run when a
#     network interface comes up or changes): what is in place and names another resolver is put
#     in place again, nothing else
tmp=$(mktemp -d)
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" GATYGO_SYSROOT="$tmp/sr" \
       GATYGO_DNSMASQ_INIT=/src/tests/stubs/dnsmasq-init GATYGO_DNSMASQ_LOG="$tmp/dnsmasq.log"
mkdir -p "$GATYGO_STATE" "$GATYGO_RUN" "$tmp/sr/tmp/resolv.conf.d"
_wan() { printf '# Interface wan\nnameserver %s\n' "$1" > "$tmp/sr/tmp/resolv.conf.d/resolv.conf.auto"; }
# the table in place: $tmp/live as nft lists it (none: no table); a ruleset loaded: $tmp/loaded
_live() { printf '\t\tether saddr @direct_mac meta nfproto ipv4 fib daddr type local meta l4proto { tcp, udp } th dport 53 counter packets 3 bytes 180 dnat ip to %s\n' "$1" > "$tmp/live"; }
nft() {
    case "$*" in
        'list chain inet gatygo dns_redirect') [ -f "$tmp/live" ] && cat "$tmp/live" ;;
        '-f -') cat > "$tmp/loaded" ;;
    esac
}
ip() { :; }
_reset() { rm -f "$tmp/loaded"; : > "$GATYGO_DNSMASQ_LOG"; : > "$SYSLOG_STUB_FILE"; }
: > "$UCI_STUB_FILE"
uci set gatygo.main=gatygo
_d 0 mac 8C:79:F5:1A:22:0B
gatygo_load_config
_wan 10.0.2.3; _live 1.1.1.1; _reset
gatygo_direct_dns_follow
assert_eq "1 0" "$(grep -c 'dnat ip to 10.0.2.3$' "$tmp/loaded" 2>/dev/null) $(grep -c 'th dport 53 counter jump conn_refuse' "$tmp/loaded" 2>/dev/null)" \
    "a WAN DNS after the boot's fallback: the ruleset again, with it"
assert_eq "1" "$(grep -c 'the resolver outside the tunnel is now 10.0.2.3 (was 1.1.1.1)' "$SYSLOG_STUB_FILE")" "and the log says so"
_live 10.0.2.3; _reset
gatygo_direct_dns_follow
assert_exit 1 "the same resolver: the ruleset stays" test -e "$tmp/loaded"
assert_eq "" "$(cat "$SYSLOG_STUB_FILE")" "and nothing is logged"
rm -f "$tmp/live"; _reset
gatygo_direct_dns_follow
assert_exit 1 "no table (the VPN stopped): none is made" test -e "$tmp/loaded"
_live 1.1.1.1; touch "$GATYGO_RUN/geo-wait"; _reset
gatygo_direct_dns_follow
assert_eq "1" "$(grep -c 'th dport 53 counter jump conn_refuse' "$tmp/loaded" 2>/dev/null)" "the VPN waits for its geo files: the ruleset stays closed"
rm -f "$GATYGO_RUN/geo-wait" "$tmp/live"
# dnsmasq's entries for the relay names, when gatygo's are in place (its backup of the user's)
printf '{"outbounds":[{"settings":{"vnext":[{"address":"relay.example.com"}]}}]}' > "$GATYGO_STATE/xray.json"
uci add_list 'dhcp.@dnsmasq[0].server=/corp.example/10.1.1.1'
_reset
gatygo_direct_dns_follow
assert_eq "/corp.example/10.1.1.1" "$(uci get 'dhcp.@dnsmasq[0].server')" "gatygo's DNS not in place: the user's own entries stay"
assert_eq "" "$(cat "$GATYGO_DNSMASQ_LOG")" "and dnsmasq is not reloaded"
_wan 1.1.1.1; gatygo_dns_apply "$GATYGO_STATE/xray.json"
_wan 10.0.2.3; _reset
gatygo_direct_dns_follow
assert_eq "127.0.0.1#5353 /relay.example.com/10.0.2.3" "$(uci get 'dhcp.@dnsmasq[0].server')" "a new WAN DNS: the relay names go to it"
assert_eq "reload" "$(cat "$GATYGO_DNSMASQ_LOG")" "dnsmasq reloaded"
_reset
gatygo_direct_dns_follow
assert_eq "" "$(cat "$GATYGO_DNSMASQ_LOG")" "the same resolver: dnsmasq left alone"
gatygo_dns_restore
rm -rf "$tmp"

report
