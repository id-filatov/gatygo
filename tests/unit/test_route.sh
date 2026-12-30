#!/bin/sh
# Where a domain goes, as the running xray answers it (RoutingService.TestRoute over h2c): a real
# xray with the router's config, minus the inbounds only the router can open (tproxy needs
# CAP_NET_ADMIN). The rules' inbound tags still count: TestRoute names the inbound itself.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" NSLOOKUP_STUB_FILE="$tmp/hosts"
mkdir -p "$GATYGO_STATE" "$GATYGO_RUN"; : > "$NSLOOKUP_STUB_FILE"
# the deadlines of the statuses go by a clock that stands: a lookup that takes time moves it on (_slow),
# a slow machine does not
export GATYGO_UPTIME="$tmp/uptime"; echo "100.00 1" > "$GATYGO_UPTIME"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/transform.sh"
. "$GATYGO_LIB/route.sh"
CLI=/src/gatygo/files/gatygo
jq '.[0]' "$FIXTURES/subscription.json" > "$tmp/p0.json"
# the fixture's lists (tools/gen-geodat.py): ads.example.com is an ad, example.org local (direct),
# video.example.com streaming (balancer); anything else takes the catch-all (balancer)
UR='[{"domain":"rare.example","to":"direct"},{"domain":"other.example","to":"proxy"},{"domain":"example.org","to":"proxy"},{"domain":"video.example.com","to":"direct"},{"domain":"ads.example.com","to":"direct"}]'

# _conf IN OUT RULES [FILTER] — the router's config for IN with RULES, then FILTER; OUT.run.json is what runs here
_conf() {
    gatygo_transform "$1" "$2.tmp" 12345 5353 255 none 10808 s3cret "$3" && jq "${4:-.}" "$2.tmp" > "$2" && rm -f "$2.tmp"
    jq '.inbounds |= map(select(.tag == "api"))' "$2" > "$2.run.json"
}
_up() {
    /usr/local/bin/xray run -c "$1.run.json" > "$tmp/xray.log" 2>&1 &
    _xray=$!
    for _ in $(seq 1 50); do nc -z 127.0.0.1 10085 2>/dev/null && return 0; sleep 0.1; done
    return 1
}
_down() { kill "$_xray" 2>/dev/null; wait "$_xray" 2>/dev/null; }
# _rs CONFIG RULES — the statuses. When the time they give xray for its answers is over goes to $tmp/given; it is not kept to
# (TILL=N: it is over once the first N requests are answered)
_rs() { (
    sleep() {
        echo "$(($(cut -d. -f1 "$GATYGO_UPTIME") + $1))" > "$tmp/given"
        [ -n "${TILL:-}" ] || exec sleep 60
        _i=0; until grep -qi grpc-status "$_gatygo_d/$TILL.hdr" 2>/dev/null || [ "$_i" -ge 300 ]; do _i=$((_i + 1)); command sleep 0.2; done
        command sleep 0.5
    }
    gatygo_rules_status "$@"
); }
_st() { _rs "$1" "$2" | jq -r '[.[].status | tostring] | join(" ")'; }

# --- the provider has a catch-all: each kind of status
_conf "$tmp/p0.json" "$tmp/c0.json" "$UR"
assert_exit 0 "xray answers on the API port" _up "$tmp/c0.json"
assert_eq "direct" "$(gatygo_route_ask tproxy rare.example)" "the outbound tag xray picks"
assert_eq "works nochange provider_direct provider_proxy provider_block" "$(_st "$tmp/c0.json" "$UR")" \
    "statuses: works, changes nothing, beaten by the provider's direct, tunnel and block"
assert_eq '{"domain":"rare.example","to":"direct","status":"works","by":null}' "$(gatygo_rules_status "$tmp/c0.json" "$UR" | jq -c '.[0]')" "a status line keeps the rule"
assert_eq "block" "$(gatygo_route_to "$tmp/c0.json" tproxy ads.example.com)" "route: a domain the provider blocks"
assert_eq "direct" "$(gatygo_route_to "$tmp/c0.json" tproxy rare.example)" "route: the user's direct rule"
assert_eq "proxy" "$(gatygo_route_to "$tmp/c0.json" gatygo-probe rare.example)" "route: the provider's alone from another inbound"
( GATYGO_API=127.0.0.1:1; gatygo_route_ask tproxy rare.example ); assert_eq "1" "$?" "no API: the call fails"
assert_eq "null null null null null" "$(GATYGO_API=127.0.0.1:1 _st "$tmp/c0.json" "$UR")" "no API: no statuses"
( gatygo_route_ask tproxy rare.example 999.1.1.1 ); assert_eq "1" "$?" "a bad address is not sent"
# the cost does not grow with the rules: one curl for all the calls, a fixed handful of jq
mkdir -p "$tmp/count"
for c in curl jq; do
    printf '#!/bin/sh\necho x >> %s/%s.n\nexec %s "$@"\n' "$tmp/count" "$c" "$(command -v "$c")" > "$tmp/count/$c"
    chmod +x "$tmp/count/$c"
done
( PATH="$tmp/count:$PATH"; gatygo_rules_status "$tmp/c0.json" "$UR" > "$tmp/count/out" )
assert_eq "works nochange provider_direct provider_proxy provider_block" "$(jq -r '[.[].status] | join(" ")' "$tmp/count/out")" "the same statuses, counted"
assert_eq "1" "$(wc -l < "$tmp/count/curl.n" | tr -d ' ')" "one curl for five rules"
assert_exit 0 "at most three jq for five rules" test "$(wc -l < "$tmp/count/jq.n")" -le 3
# address rules too: their statuses known without asking add no call, the others join the same curl
UM=$(printf '%s' "$UR" | jq -c '. + [{"ip":"203.0.113.0/24","to":"direct"},{"ip":"198.51.100.7","to":"proxy"},{"ip":"10.8.0.0/24","to":"proxy"},{"ip":"2001:db8::/32","to":"proxy"},{"ip":"0.0.0.0/0","to":"direct"}]')
rm -f "$tmp/count/curl.n" "$tmp/count/jq.n"
( PATH="$tmp/count:$PATH"; gatygo_rules_status "$tmp/c0.json" "$UM" > "$tmp/count/out" )
assert_eq "10" "$(jq '[.[].status | select(. != null)] | length' "$tmp/count/out")" "a status for each of ten rules, five of them addresses"
assert_eq "1" "$(wc -l < "$tmp/count/curl.n" | tr -d ' ')" "one curl for ten rules, five of them addresses"
assert_exit 0 "at most three jq for ten rules" test "$(wc -l < "$tmp/count/jq.n")" -le 3
_down

# --- the provider's inbound does not sniff (or not TLS): the LAN's connections carry no domain,
#     no domain rule takes them, and the status says what their address gets
UR4='[{"domain":"rare.example","to":"direct"},{"domain":"other.example","to":"proxy"}]'
printf 'rare.example 1.2.3.4\nother.example 1.2.3.5\n' > "$NSLOOKUP_STUB_FILE"
_conf "$tmp/p0.json" "$tmp/ns.json" "$UR4" '.inbounds[0].sniffing.enabled = false'
_up "$tmp/ns.json"
assert_eq "provider_proxy nochange" "$(_st "$tmp/ns.json" "$UR4")" "no sniffing: no rule can work"
assert_eq "proxy" "$(gatygo_route_where "$tmp/ns.json" rare.example)" "the site check asks as the LAN's connection would: by address"
assert_eq "direct" "$(gatygo_route_where "$tmp/c0.json" rare.example)" "with sniffing, by domain"
_down
_conf "$tmp/p0.json" "$tmp/nt.json" "$UR4" '.inbounds[0].sniffing.destOverride = ["http"]'
_up "$tmp/nt.json"
assert_eq "provider_proxy nochange" "$(_st "$tmp/nt.json" "$UR4")" "no TLS sniffing: HTTPS sites carry no domain"
_down
: > "$NSLOOKUP_STUB_FILE"

# --- no catch-all under IPIfNonMatch: the provider's address rule still wins over a user's domain
jq 'del(.routing.rules[-1]) | .dns.hosts += {"rare.example": "9.9.9.9", "far.example": "1.2.3.4"}' "$tmp/p0.json" > "$tmp/nc-in.json"
UR2='[{"domain":"rare.example","to":"proxy"},{"domain":"far.example","to":"direct"}]'
_conf "$tmp/nc-in.json" "$tmp/nc.json" "$UR2"
_up "$tmp/nc.json"
assert_eq "provider_direct works" "$(_st "$tmp/nc.json" "$UR2")" \
    "9.9.9.9 is the provider's direct address; far.example has no provider rule (no route = the first outbound)"
_down

# --- no route at all: the traffic takes the first outbound, and so does the answer
jq 'del(.routing.rules[-1]) | .routing.domainStrategy = "AsIs"' "$tmp/p0.json" > "$tmp/na-in.json"
_conf "$tmp/na-in.json" "$tmp/na.json" "$UR"
_up "$tmp/na.json"
( gatygo_route_ask gatygo-probe nowhere.example ); assert_eq "3" "$?" "xray finds no route"
assert_eq "proxy" "$(gatygo_route_to "$tmp/na.json" gatygo-probe nowhere.example)" "the first outbound's direction"
_down

# --- a balancer without a fallback, before any measurement
_conf "$tmp/p0.json" "$tmp/nf.json" "$UR" 'del(.routing.balancers[0].fallbackTag)'
_up "$tmp/nf.json"
assert_eq "proxy" "$(gatygo_route_to "$tmp/nf.json" tproxy other.example)" "a balancer that picks nothing still means the tunnel"
_down

# --- outbound tags with a space, one of them beginning with another's name
UT='[{"domain":"a.example","to":"proxy"},{"domain":"b.example","to":"direct"},{"domain":"rare.example","to":"direct"}]'
jq '(.outbounds[] | select(.protocol == "vless")) as $v | .outbounds += [{tag: "my direct", protocol: "freedom"}, ($v | .tag = "direct NL")]
    | .routing.rules = [{type: "field", domain: ["domain:a.example"], outboundTag: "my direct"}, {type: "field", domain: ["domain:b.example"], outboundTag: "direct NL"}] + .routing.rules' \
    "$tmp/p0.json" | jq -s '.[0]' > "$tmp/sp-in.json"
_conf "$tmp/sp-in.json" "$tmp/sp.json" "$UT"; _up "$tmp/sp.json"
assert_eq "my direct" "$(gatygo_route_ask tproxy a.example)" "a tag with a space, whole"
assert_eq "direct proxy direct" "$(for _d in a.example b.example rare.example; do gatygo_route_to "$tmp/sp.json" tproxy $_d; done | tr '\n' ' ' | sed 's/ $//')" "and its direction"
assert_eq "provider_direct provider_proxy works" "$(_st "$tmp/sp.json" "$UT")" "and the statuses"
_down

# --- routeOnly: the traffic keeps its address, and the provider's address rules see it first
UR3='[{"domain":"rare.example","to":"proxy"}]'
_conf "$tmp/p0.json" "$tmp/ro.json" "$UR3" '.inbounds[0].sniffing.routeOnly = true'
echo "rare.example 9.9.9.9" > "$NSLOOKUP_STUB_FILE"
assert_eq "9.9.9.9" "$(gatygo_route_ips rare.example)" "addresses from the router's DNS"
assert_eq "" "$(gatygo_route_ips nowhere.example)" "none for a name it cannot resolve"
_up "$tmp/ro.json"
assert_eq "direct" "$(gatygo_route_to "$tmp/ro.json" tproxy rare.example 9.9.9.9)" "with its address the provider's rule wins"
assert_eq "proxy" "$(gatygo_route_to "$tmp/ro.json" tproxy rare.example)" "without it the user's rule would"
assert_eq "provider_direct" "$(_st "$tmp/ro.json" "$UR3")" "so the status asks with the address"
assert_eq "provider_proxy" "$(_st "$tmp/c0.json" '[{"domain":"video.example.com","to":"direct"}]')" "no routeOnly: the domain alone (and no DNS asked)"
_down
: > "$NSLOOKUP_STUB_FILE"

# --- address rules: a status by one address of the rule (no domain), IPv6 and the local network
#     told apart without asking. The fixture's geoip:local is the documentation ranges, sent direct
#     by the provider ahead of any user rule: these configs leave it out of the provider's rule.
NOLOCAL='.routing.rules |= map(if .ip == ["geoip:private","geoip:local"] then .ip = ["geoip:private"] else . end)'
URI='[{"ip":"203.0.113.0/24","to":"direct"},{"ip":"198.51.100.7","to":"proxy"},{"ip":"9.9.9.9","to":"proxy"},{"ip":"10.8.0.0/24","to":"proxy"},{"ip":"10.8.0.0/24","to":"direct"},{"ip":"2001:db8::/32","to":"proxy"},{"ip":"2001:db8::1","to":"direct"}]'
# (two rules on 10.8.0.0/24: for the statuses only, gatygo_rules_json would skip the second)
_conf "$tmp/p0.json" "$tmp/ci.json" "$URI" "$NOLOCAL"; _up "$tmp/ci.json"
assert_eq "works nochange provider_direct local nochange ipv6_blocked ipv6_blocked" "$(GATYGO_IPV6_BLOCK=1 _st "$tmp/ci.json" "$URI")" "address statuses, IPv6 blocked"
assert_eq "ipv6_bypass nochange" "$(GATYGO_IPV6_BLOCK=0 _st "$tmp/ci.json" "$URI" | cut -d' ' -f6-)" "IPv6 not blocked: tunnel goes around, direct changes nothing"
assert_eq '{"ip":"203.0.113.0/24","to":"direct","status":"works","by":null}' "$(gatygo_rules_status "$tmp/ci.json" "$URI" | jq -c '.[0]')" "a status line keeps an address rule"
assert_eq "local nochange" "$(GATYGO_IPV6_BLOCK=1 _st "$tmp/ci.json" '[{"ip":"fd00::/8","to":"proxy"},{"ip":"fe80::1","to":"direct"}]')" \
    "a local IPv6 network is not blocked with IPv6: always direct"
_down
_conf "$tmp/p0.json" "$tmp/cl.json" '[{"ip":"203.0.113.0/24","to":"proxy"}]'; _up "$tmp/cl.json"
assert_eq "provider_direct" "$(_st "$tmp/cl.json" '[{"ip":"203.0.113.0/24","to":"proxy"}]')" "the provider's geoip rule beats the user's address rule"
_down
U2='[{"ip":"203.0.113.0/25","to":"proxy"},{"ip":"203.0.113.128/25","to":"proxy"},{"ip":"203.0.113.0/24","to":"direct"},{"ip":"0.0.0.0/0","to":"direct"}]'
_conf "$tmp/p0.json" "$tmp/c2.json" "$U2" "$NOLOCAL"; _up "$tmp/c2.json"
# 0.0.0.0/0 direct is checked at 1.0.0.0 (not 0.0.0.0, a local one), outside the narrower rules
assert_eq "works works nochange works" "$(_st "$tmp/c2.json" "$U2")" "a subnet covered by narrower rules changes nothing; 0.0.0.0/0 checked outside the local ones"
_down

# --- one connection with a domain and an address (routeOnly: xray sees both): the domain rule decides
UD='[{"domain":"rare.example","to":"direct"},{"ip":"203.0.113.0/24","to":"proxy"}]'
echo "rare.example 203.0.113.10" > "$NSLOOKUP_STUB_FILE"
_conf "$tmp/p0.json" "$tmp/rd.json" "$UD" ".inbounds[0].sniffing.routeOnly = true | $NOLOCAL"; _up "$tmp/rd.json"
assert_eq "direct" "$(gatygo_route_to "$tmp/rd.json" tproxy rare.example 203.0.113.10)" "domain wins over an address rule"
assert_eq "works nochange" "$(_st "$tmp/rd.json" "$UD")" "and its status says it works"
_down

# --- no TLS sniffing: a domain rule is asked by its address, which the user's address rule may take;
#     the status blames the provider only when its rules alone send the address there
UA='[{"domain":"rare.example","to":"proxy"},{"ip":"203.0.113.0/24","to":"direct"}]'
_conf "$tmp/p0.json" "$tmp/ad.json" "$UA" ".inbounds[0].sniffing.destOverride = [\"http\"] | $NOLOCAL"; _up "$tmp/ad.json"
assert_eq "nochange works" "$(_st "$tmp/ad.json" "$UA")" "decided by the user's address rule, not the provider: nochange"
_down
UA2='[{"domain":"rare.example","to":"direct"},{"ip":"203.0.113.0/24","to":"proxy"}]'
_conf "$tmp/p0.json" "$tmp/ad2.json" "$UA2" ".inbounds[0].sniffing.destOverride = [\"http\"] | $NOLOCAL"; _up "$tmp/ad2.json"
assert_eq "provider_proxy nochange" "$(_st "$tmp/ad2.json" "$UA2")" "the provider's rules alone would send the address to the tunnel too: provider_proxy"
_down
: > "$NSLOOKUP_STUB_FILE"

# --- block rules: ahead of every rule; a rule inside a blocked one names the block
UB='[{"domain":"video.example.com","to":"block"},{"domain":"ads.example.com","to":"block"},{"domain":"rare.example","to":"block"},{"domain":"sub.rare.example","to":"direct"},{"ip":"198.51.100.0/24","to":"block"},{"ip":"198.51.100.0/25","to":"proxy"},{"ip":"198.51.100.128/25","to":"proxy"},{"ip":"203.0.113.0/24","to":"block"},{"ip":"203.0.113.5","to":"direct"},{"ip":"10.8.0.0/24","to":"block"},{"ip":"2001:db8::/32","to":"block"}]'
_conf "$tmp/p0.json" "$tmp/cb.json" "$UB"; _up "$tmp/cb.json"
assert_eq "works nochange works blocked_by works blocked_by blocked_by works blocked_by local nochange" "$(_st "$tmp/cb.json" "$UB")" \
    "block beats the provider's streaming rule, changes nothing on its ad, a narrower rule inside a block is blocked by it"
assert_eq "rare.example 198.51.100.0/24 198.51.100.0/24 203.0.113.0/24" \
    "$(gatygo_rules_status "$tmp/cb.json" "$UB" | jq -r '[.[] | select(.status == "blocked_by") | .by] | join(" ")')" "by: the block as the table shows it"
assert_eq '{"domain":"video.example.com","to":"block","status":"works","by":null}' "$(gatygo_rules_status "$tmp/cb.json" "$UB" | jq -c '.[0]')" "every status line has a by"
assert_eq "ipv6_bypass" "$(GATYGO_IPV6_BLOCK=0 gatygo_rules_status "$tmp/cb.json" "$UB" | jq -r '.[10].status')" "IPv6 around the VPN: a block there does not work"
assert_eq "own_block proxy" "$(gatygo_route_to "$tmp/cb.json" tproxy video.example.com) $(gatygo_route_to "$tmp/cb.json" gatygo-probe video.example.com)" "route: ours from the LAN, the provider's alone from another inbound"
assert_eq "gatygo-block" "$(gatygo_route_ask check sub.rare.example)" "the services check sees the block"
rm -f "$tmp/count/curl.n" "$tmp/count/jq.n"
( PATH="$tmp/count:$PATH"; gatygo_rules_status "$tmp/cb.json" "$UB" > "$tmp/count/out" )
assert_eq "1" "$(wc -l < "$tmp/count/curl.n" | tr -d ' ')" "one curl with block rules too"
assert_exit 0 "at most three jq with block rules too" test "$(wc -l < "$tmp/count/jq.n")" -le 3
_down
# routeOnly: a domain rule blocked by an address block, found by the domain's address
UBR='[{"ip":"203.0.113.0/24","to":"block"},{"domain":"other.example","to":"direct"}]'
_conf "$tmp/p0.json" "$tmp/cbr.json" "$UBR" '.inbounds[0].sniffing.routeOnly = true'
echo "other.example 203.0.113.9" > "$NSLOOKUP_STUB_FILE"; _up "$tmp/cbr.json"
assert_eq "blocked_by 203.0.113.0/24" "$(gatygo_rules_status "$tmp/cbr.json" "$UBR" | jq -r '.[1] | "\(.status) \(.by)"')" "by: an address block found by the domain's address"
_down
: > "$NSLOOKUP_STUB_FILE"
# the subscription has a gatygo-block of its own: ours is told by the rules, not by the name
jq '.outbounds += [{"tag":"gatygo-block","protocol":"freedom"}]' "$tmp/p0.json" > "$tmp/p0t.json"
_conf "$tmp/p0t.json" "$tmp/cbt.json" '[{"domain":"rare.example","to":"block"},{"domain":"sub.rare.example","to":"proxy"}]'; _up "$tmp/cbt.json"
assert_eq "works blocked_by" "$(_st "$tmp/cbt.json" '[{"domain":"rare.example","to":"block"},{"domain":"sub.rare.example","to":"proxy"}]')" "tag taken: still our block"
_down
# no TLS sniffing: a domain block cannot act (no name), an address block takes the domain's address;
# the domain block changes nothing, a rule under it is blocked by the address block
UAB='[{"domain":"rare.example","to":"block"},{"ip":"203.0.113.0/24","to":"block"},{"domain":"sub.rare.example","to":"proxy"}]'
_conf "$tmp/p0.json" "$tmp/cab.json" "$UAB" '.inbounds[0].sniffing.destOverride = ["http"]'
printf 'rare.example 203.0.113.10\nsub.rare.example 203.0.113.11\n' > "$NSLOOKUP_STUB_FILE"; _up "$tmp/cab.json"
assert_eq "nochange works blocked_by 203.0.113.0/24" "$(gatygo_rules_status "$tmp/cab.json" "$UAB" | jq -r '[.[].status] + [.[2].by] | join(" ")')" \
    "no TLS sniffing: a domain block is never what cuts it, the address block is"
_down
: > "$NSLOOKUP_STUB_FILE"
# IPOnDemand: xray resolves the name itself for the address block ahead of every rule (the
# fixture's dns.hosts), and the status says so
UOD='[{"ip":"192.0.2.0/24","to":"block"},{"domain":"portal.example.org","to":"proxy"}]'
_conf "$tmp/p0.json" "$tmp/cod.json" "$UOD" '.routing.domainStrategy = "IPOnDemand"'
echo "portal.example.org 192.0.2.10" > "$NSLOOKUP_STUB_FILE"; _up "$tmp/cod.json"
assert_eq "own_block" "$(gatygo_route_to "$tmp/cod.json" tproxy portal.example.org)" "IPOnDemand: xray takes the name to the address block"
assert_eq "works blocked_by 192.0.2.0/24" "$(gatygo_rules_status "$tmp/cod.json" "$UOD" | jq -r '[.[0].status, .[1].status, .[1].by] | join(" ")')" \
    "IPOnDemand: the status says what xray does, by the name's address"
_down
: > "$NSLOOKUP_STUB_FILE"

# --- a rule inside a wider rule of the user's own: judged by where its connections would go without it
#     alone. In every case the provider's catch-all goes to the tunnel, unless said otherwise.
# _nested RULES EXPECTED MESSAGE [IN] [FILTER]
_nested() {
    _conf "${4:-$tmp/p0.json}" "$tmp/nest.json" "$1" "${5:-$NOLOCAL}"; _up "$tmp/nest.json"
    assert_eq "$2" "$(_st "$tmp/nest.json" "$1")" "$3"
    _down
}
_nested '[{"ip":"203.0.113.0/24","to":"direct"},{"ip":"203.0.113.0/25","to":"proxy"},{"domain":"rare.example","to":"direct"},{"domain":"sub.rare.example","to":"proxy"}]' \
    "works works works works" "carved out of a wider own rule of another direction: works"
_nested '[{"ip":"203.0.113.0/24","to":"direct"},{"ip":"203.0.113.7","to":"direct"},{"domain":"rare.example","to":"direct"},{"domain":"sub.rare.example","to":"direct"}]' \
    "works nochange works nochange" "inside a wider own rule of the same direction: changes nothing"
_nested '[{"ip":"203.0.112.0/23","to":"proxy"},{"ip":"203.0.113.0/24","to":"direct"},{"ip":"203.0.113.0/25","to":"proxy"},{"ip":"203.0.113.7","to":"proxy"},{"domain":"rare.example","to":"direct"},{"domain":"a.rare.example","to":"proxy"},{"domain":"b.a.rare.example","to":"proxy"},{"domain":"c.a.rare.example","to":"direct"}]' \
    "nochange works works nochange works works nochange works" "several nested: the next one in xray's order counts"
_nested '[{"domain":"example.com","to":"direct"},{"domain":"video.example.com","to":"proxy"},{"ip":"9.9.9.0/24","to":"proxy"},{"ip":"9.9.9.9","to":"direct"}]' \
    "works nochange nochange nochange" "the provider's own rule sends it there first: changes nothing, the wider rule or not"
_nested '[{"ip":"203.0.113.0/24","to":"direct"},{"ip":"203.0.113.0/25","to":"proxy"},{"domain":"rare.example","to":"proxy"}]' \
    "works works nochange" "no TLS sniffing: the address rules as ever, a domain rule never works" "" "$NOLOCAL | .inbounds[0].sniffing.destOverride = [\"http\"]"
_nested '[{"ip":"203.0.113.0/24","to":"proxy"},{"ip":"203.0.113.0/25","to":"direct"}]' \
    "nochange works" "the wider rule goes to a balancer: not taken for direct because of a freedom outbound without a tag" \
    "" "$NOLOCAL | .outbounds += [{protocol: \"freedom\"}]"
# blocks: ahead of all, and only a block inside a block changes nothing
_nested '[{"domain":"rare.example","to":"block"},{"domain":"sub.rare.example","to":"block"},{"ip":"203.0.113.0/24","to":"block"},{"ip":"203.0.113.7","to":"block"},{"domain":"example.com","to":"direct"},{"domain":"ads.example.com","to":"block"},{"domain":"new.example.com","to":"block"}]' \
    "works nochange works nochange works nochange works" "a block inside an own block, inside an own direct rule, over the provider's block"
jq '.routing.rules[-1] = {type: "field", network: "tcp,udp", outboundTag: "block"}' "$tmp/p0.json" > "$tmp/cb-in.json"
_nested '[{"ip":"203.0.113.0/24","to":"proxy"},{"ip":"203.0.113.0/25","to":"block"},{"ip":"198.51.100.0/24","to":"block"}]' \
    "works works nochange" "everything else blocked: a block carved out of an own tunnel rule works" "$tmp/cb-in.json"
# a domain rule over an address rule: the next one only where xray sees the address
UDA='[{"domain":"rare.example","to":"proxy"},{"ip":"203.0.113.0/24","to":"direct"}]'
UDS='[{"domain":"rare.example","to":"direct"},{"ip":"203.0.113.0/24","to":"direct"}]'
echo "rare.example 203.0.113.10" > "$NSLOOKUP_STUB_FILE"
jq ".dns.hosts += {\"rare.example\": \"203.0.113.10\"} | $NOLOCAL" "$tmp/p0.json" > "$tmp/host.json"
_nested "$UDA" "works works" "routeOnly: a domain rule out of an address rule" "" "$NOLOCAL | .inbounds[0].sniffing.routeOnly = true"
_nested "$UDS" "nochange works" "routeOnly: the address rule does the same" "" "$NOLOCAL | .inbounds[0].sniffing.routeOnly = true"
_nested "$UDA" "nochange works" "the domain alone, a catch-all under IPIfNonMatch: no address rule would take it" "$tmp/host.json"
_nested "$UDS" "works works" "the same, one direction: the domain rule is what does it" "$tmp/host.json"
jq '.routing.domainStrategy = "IPOnDemand"' "$tmp/host.json" > "$tmp/hod.json"
_nested "$UDA" "works works" "IPOnDemand: xray finds the address itself" "$tmp/hod.json"
jq 'del(.routing.rules[-1])' "$tmp/host.json" > "$tmp/hnc.json"
_nested "$UDA" "works works" "IPIfNonMatch without a catch-all: the address rule on the second pass" "$tmp/hnc.json"
# (video.example.com: the provider's domain rule takes it on the first pass, ahead of the address block)
jq '.dns.hosts += {"video.example.com": "203.0.113.11", "other.example": "198.51.100.9"}' "$tmp/hnc.json" > "$tmp/hblk.json"
echo "video.example.com 203.0.113.11" >> "$NSLOOKUP_STUB_FILE"
_nested '[{"domain":"rare.example","to":"block"},{"domain":"video.example.com","to":"block"},{"ip":"203.0.113.0/24","to":"block"},{"domain":"other.example","to":"direct"}]' \
    "nochange works works works" "and a domain block in an address block: only where no rule of the provider comes first" "$tmp/hblk.json"
_nested '[{"domain":"rare.example","to":"block"},{"domain":"video.example.com","to":"block"},{"ip":"203.0.113.0/24","to":"block"}]' \
    "nochange works works" "the same with block rules only" "$tmp/hblk.json"
jq '.routing.domainStrategy = "AsIs"' "$tmp/hnc.json" > "$tmp/has.json"
_nested "$UDA" "nochange works" "AsIs: the address is never seen" "$tmp/has.json"
echo "far.example 9.9.9.9" > "$NSLOOKUP_STUB_FILE"
jq '.dns.hosts += {"far.example": "9.9.9.9", "other.example": "1.2.3.4"}' "$tmp/hnc.json" > "$tmp/hfar.json"
_nested '[{"domain":"far.example","to":"direct"},{"ip":"9.9.9.0/24","to":"proxy"}]' "nochange nochange" \
    "IPIfNonMatch without a catch-all: the provider's address rule on the second pass comes before both" "$tmp/hfar.json"
for _x in '' ',{"domain":"other.example","to":"direct"}'; do
    _nested '[{"domain":"far.example","to":"block"},{"ip":"9.9.9.0/24","to":"block"}'"$_x]" "nochange works${_x:+ works}" \
        "a domain block in an address block: that one comes before the provider's address rule on the second pass${_x:+, with a direct rule beside}" "$tmp/hfar.json"
done
: > "$NSLOOKUP_STUB_FILE"

# --- the router's DNS does not answer: each lookup waits, the page does not wait for them all. After
#     4 s of lookups the rest have no status.
mkdir -p "$tmp/slow"
# _slow SECONDS COMMAND — nslookup is counted, takes so long by the clock, then runs COMMAND
_slow() {
    printf '#!/bin/sh\necho x >> %s/slow/n\nawk "{ print \\$1 + %s, 1 }" "$GATYGO_UPTIME" > "$GATYGO_UPTIME.n" && mv "$GATYGO_UPTIME.n" "$GATYGO_UPTIME"\n%s\n' \
        "$tmp" "$1" "$2" > "$tmp/slow/nslookup"; chmod +x "$tmp/slow/nslookup"
}
_real="exec $(command -v nslookup) \"\$@\""
_slow 2.5 'exit 1'
jq '.routing.domainStrategy = "IPOnDemand" | .dns.hosts += {"a.example": "198.51.100.1", "b.example": "198.51.100.2", "c.example": "198.51.100.3"}' "$tmp/host.json" > "$tmp/slow.json"
USL='[{"ip":"203.0.113.0/24","to":"block"},{"domain":"rare.example","to":"proxy"},{"domain":"a.example","to":"direct"},{"domain":"b.example","to":"proxy"},{"domain":"c.example","to":"direct"}]'
_conf "$tmp/slow.json" "$tmp/csl.json" "$USL"; _up "$tmp/csl.json"
assert_eq "works null null null null" "$(PATH="$tmp/slow:$PATH" _st "$tmp/csl.json" "$USL")" "no DNS on the router: no status for a site, looked up or not"
assert_eq "2" "$(wc -l < "$tmp/slow/n" | tr -d ' ')" "two lookups of 2.5 s, no more"
_down
# a slow one that answers is waited for: without the address the last status would be a wrong one
_slow 1.4 "$_real"
USA='[{"domain":"a.example","to":"proxy"},{"domain":"b.example","to":"proxy"},{"domain":"c.example","to":"proxy"}]'
printf 'a.example 9.9.9.9\nb.example 9.9.9.9\nc.example 9.9.9.9\n' > "$NSLOOKUP_STUB_FILE"
_conf "$tmp/p0.json" "$tmp/csa.json" "$USA" '.inbounds[0].sniffing.routeOnly = true'; _up "$tmp/csa.json"
assert_eq "provider_direct provider_direct provider_direct" "$(PATH="$tmp/slow:$PATH" _st "$tmp/csa.json" "$USA")" "a slow DNS: every name is asked with its address"
# a name that does not exist is asked as it is; one the DNS could not tell about is not such a name
: > "$NSLOOKUP_STUB_FILE"; mkdir -p "$tmp/fail"
_none=$(_st "$tmp/csa.json" "$USA"); case $_none in *null*) _t_bad "no such name: a status all the same: $_none" ;; *) _t_ok ;; esac
for _x in "** server can't find a.example: SERVFAIL" "** server can't find a.example: REFUSED" ";; connection timed out; no servers could be reached"; do
    printf '#!/bin/sh\necho "%s"\nexit 1\n' "$_x" > "$tmp/fail/nslookup"; chmod +x "$tmp/fail/nslookup"
    assert_eq "null null null" "$(PATH="$tmp/fail:$PATH" _st "$tmp/csa.json" "$USA")" "not told by the DNS: no status ($_x)"
done
_down
_slow 2.5 "$_real"
# one deadline for the whole of it, however many the rules: what it does not reach has no status
_late() { _t0=$(cut -d. -f1 "$GATYGO_UPTIME"); _r=$("$@"); _t1=$(cut -d. -f1 "$GATYGO_UPTIME"); _g=$(cat "$tmp/given"); [ "$_t1" -ge "$_g" ] || _t1=$_g; echo "$_r $([ $((_t1 - _t0)) -le 12 ] && echo "in time" || echo "in $((_t1 - _t0)) s")"; }
USM=$(jq -nc '[range(8) | {domain: "s\(.).example", to: "proxy"}]')
for _n in 0 1 2 3 4 5 6 7; do echo "s$_n.example 9.9.9.9"; done > "$NSLOOKUP_STUB_FILE"; : > "$tmp/slow/n"
_conf "$tmp/p0.json" "$tmp/csm.json" "$USM" '.inbounds[0].sniffing.routeOnly = true'; _up "$tmp/csm.json"
assert_eq "provider_direct provider_direct null null null null null null in time" "$(PATH="$tmp/slow:$PATH"; _late _st "$tmp/csm.json" "$USM")" "a slow DNS and many names"
assert_eq "2" "$(wc -l < "$tmp/slow/n" | tr -d ' ')" "no lookup is begun that may outlast it"
_down
# xray's own lookups: IPOnDemand and a dead tunnel, about 4 s a request
: > "$NSLOOKUP_STUB_FILE"
jq '.routing.domainStrategy = "IPOnDemand" | .dns = {servers: ["udp+local://10.255.255.1:53"]}' "$tmp/p0.json" > "$tmp/dead.json"
USD=$(jq -nc '[{ip: "203.0.113.0/24", to: "direct"}, (range(6) | {domain: "s\(.).example", to: "direct"})]')
_conf "$tmp/dead.json" "$tmp/cdt.json" "$USD" "$NOLOCAL"; _up "$tmp/cdt.json"
_r=$(TILL=4 _late _st "$tmp/cdt.json" "$USD")
case $_r in "works works "*" null null in time") _t_ok ;; *) _t_bad "a dead tunnel: what xray answered in time is kept: $_r" ;; esac
assert_eq "" "$(echo "$_r" | tr ' ' '\n' | grep -vxE 'works|null|in|time')" "and none is wrong"
_down
# IPIfNonMatch without a catch-all and no direct outbound with a tag: the direct rules are not in the
# config, the address block still takes their sites on the second pass
jq '.outbounds |= map(if .protocol == "freedom" then del(.tag) else . end)' "$tmp/hnc.json" > "$tmp/hnf.json"
UNF='[{"ip":"203.0.113.0/24","to":"block"},{"domain":"other.example","to":"block"},{"domain":"rare.example","to":"direct"},{"domain":"sub.other.example","to":"direct"}]'
echo "rare.example 203.0.113.10" > "$NSLOOKUP_STUB_FILE"; : > "$tmp/slow/n"
_conf "$tmp/hnf.json" "$tmp/cnf.json" "$UNF"; _up "$tmp/cnf.json"
assert_eq "works works blocked_by blocked_by 203.0.113.0/24 other.example" \
    "$(PATH="$tmp/slow:$PATH" _rs "$tmp/cnf.json" "$UNF" | jq -r '[.[].status, .[2:][].by] | join(" ")')" "no direct outbound: the block by address is named"
assert_eq "1" "$(wc -l < "$tmp/slow/n" | tr -d ' ')" "one lookup, none for the site under a blocked domain"
_down
# the names of the blocks: under the same deadline
UNM=$(jq -nc '[{ip: "203.0.113.0/24", to: "block"}, (range(6) | {domain: "s\(.).example", to: "direct"})]')
jq '.dns.hosts += ([range(6) | {key: "s\(.).example", value: "203.0.113.10"}] | from_entries)' "$tmp/hnf.json" > "$tmp/hnm.json"
for _n in 0 1 2 3 4 5; do echo "s$_n.example 203.0.113.10"; done > "$NSLOOKUP_STUB_FILE"
_conf "$tmp/hnm.json" "$tmp/cnm.json" "$UNM"; _up "$tmp/cnm.json"
assert_eq "works blocked_by blocked_by null null null null in time" "$(PATH="$tmp/slow:$PATH"; _late _st "$tmp/cnm.json" "$UNM")" "a slow DNS: the blocks that could not be named in time"
_down
: > "$NSLOOKUP_STUB_FILE"

# --- the commands
assert_eq '{"error":"not a domain or an address"}' "$(sh "$CLI" route bad..domain)" "route: not a domain"
assert_exit 1 "route: not a domain fails" sh "$CLI" route bad..domain
cp "$tmp/c0.json" "$GATYGO_STATE/xray.json"; echo "🌐 Auto" > "$GATYGO_STATE/profile"
printf '%s' "$UR" | jq -r 'to_entries[] | "\(.key) \(.value.domain) \(.value.to)"' | while read -r i d to; do
    uci set "gatygo.@rule[$i]=rule"; uci set "gatygo.@rule[$i].domain=$d"; uci set "gatygo.@rule[$i].to=$to"
done
printf '%s\n' "$UR" > "$GATYGO_STATE/rules.json"
assert_eq '{"available":false,"to":null,"why":null}' "$(sh "$CLI" route rare.example)" "route: no VPN"
assert_eq "false false null" "$(sh "$CLI" rules | jq -r '"\(.available) \(.pending) \(.rules[0].status)"')" "rules: no VPN, no statuses"
assert_eq "true" "$(sh "$CLI" rules | jq '[.rules[] | has("by")] | all')" "rules: no statuses, every line still has a by"
export UBUS_STUB_RUNNING=1
_up "$tmp/c0.json"
assert_eq '{"available":true,"to":"direct","why":null}' "$(sh "$CLI" route rare.example)" "route: the answer"
assert_eq '{"available":true,"api":true,"pending":false,"profile":"🌐 Auto"}' "$(sh "$CLI" rules | jq -c 'del(.rules)')" "rules: VPN on, all applied"
assert_eq "works nochange provider_direct provider_proxy provider_block" "$(sh "$CLI" rules | jq -r '[.rules[].status] | join(" ")')" "rules: every status"
uci set 'gatygo.@rule[0].to=proxy'
assert_eq "true null" "$(sh "$CLI" rules | jq -r '"\(.pending) \(.rules[0].status)"')" "a saved change the config does not have yet: pending"
uci set 'gatygo.@rule[0].to=direct'
mkdir -p "$GATYGO_RUN/update.lock"; sleep 30 & _upd=$!; echo "$_upd" > "$GATYGO_RUN/update.lock/pid"
assert_eq "true" "$(sh "$CLI" rules | jq -r .pending)" "an update running: pending"
kill "$_upd" 2>/dev/null; wait "$_upd" 2>/dev/null; rm -rf "$GATYGO_RUN/update.lock"
_down
assert_eq '{"available":true,"to":null,"why":null}' "$(sh "$CLI" route rare.example)" "route: the API does not answer"
: > "$SYSLOG_STUB_FILE"
assert_eq "false null" "$(sh "$CLI" rules | jq -r '"\(.api) \(.rules[0].status)"')" "rules: the API does not answer"
sh "$CLI" rules >/dev/null; sh "$CLI" rules >/dev/null
assert_eq "1" "$(grep -c '\[warn\] the xray API does not answer' "$SYSLOG_STUB_FILE")" "the API down is logged, once"
_up "$tmp/c0.json"; sh "$CLI" rules >/dev/null; _down; : > "$SYSLOG_STUB_FILE"; sh "$CLI" rules >/dev/null
assert_eq "1" "$(grep -c '\[warn\] the xray API does not answer' "$SYSLOG_STUB_FILE")" "and again after it came back and went"
# no catch-all under IPIfNonMatch and a DNS server that never answers (xray gives up after 4 s):
# the API check must not wait on it, that is, ask it
python3 -c 'import socket, sys
s = socket.create_server(("127.0.0.1", 5399)); open(sys.argv[1], "w").close(); held = []
while True: held.append(s.accept()); open(sys.argv[1], "a").write("x")' "$tmp/asked" & _mute=$!
until [ -e "$tmp/asked" ]; do sleep 0.1; done
jq 'del(.routing.rules[-1]) | .dns = {servers: ["tcp+local://127.0.0.1:5399"]}' "$tmp/p0.json" > "$tmp/sd-in.json"
_conf "$tmp/sd-in.json" "$tmp/sd.json" '[]'
cp "$tmp/sd.json" "$GATYGO_STATE/xray.json"; cp "$UCI_STUB_FILE" "$tmp/uci.keep"; : > "$UCI_STUB_FILE"; echo '[]' > "$GATYGO_STATE/rules.json"
_up "$tmp/sd.json"
assert_eq "true " "$(sh "$CLI" rules | jq -r .api) $(cat "$tmp/asked")" "the API check does not wait on DNS"
gatygo_route_ask tproxy rare.example >/dev/null; assert_exit 0 "a site does" test -s "$tmp/asked"; kill "$_mute"
_down
cp "$tmp/uci.keep" "$UCI_STUB_FILE"; printf '%s\n' "$UR" > "$GATYGO_STATE/rules.json"
jq '.inbounds |= map(select(.tag != "api"))' "$tmp/c0.json" > "$GATYGO_STATE/xray.json"
assert_eq '{"available":true,"to":null,"why":null}' "$(sh "$CLI" route rare.example)" "route: a config without the API: xray runs, cannot tell"
assert_eq "true false" "$(sh "$CLI" rules | jq -r '"\(.available) \(.api)"')" "rules: a config without the API: xray runs, cannot tell"

# --- the site check takes an address or a subnet
cp "$tmp/ci.json" "$GATYGO_STATE/xray.json"; _up "$tmp/ci.json"
assert_eq '{"available":true,"to":"direct","why":null}' "$(sh "$CLI" route 203.0.113.5)" "route: an address, by the user's rule"
assert_eq '{"available":true,"to":"block","why":"ipv6_blocked"}' "$(sh "$CLI" route 2001:db8::5)" "route: IPv6 is blocked by default"
uci set gatygo.main.ipv6_block=0
assert_eq '{"available":true,"to":"direct","why":"ipv6_bypass"}' "$(sh "$CLI" route 2001:DB8::5)" "route: IPv6 not blocked goes around the VPN"
uci delete gatygo.main.ipv6_block
assert_eq '{"available":true,"to":"direct","why":"local"}' "$(sh "$CLI" route 10.8.0.5)" "route: the local network"
# a subnet is asked at the address its status would be: outside the user's narrower rules that xray
# runs with (a rule saved but not applied yet is not one of them)
uci set 'gatygo.@rule[5]=rule'; uci set 'gatygo.@rule[5].ip=203.0.112.0/24'; uci set 'gatygo.@rule[5].to=direct'
assert_eq '{"available":true,"to":"proxy","why":null}' "$(sh "$CLI" route 203.0.112.0/23)" "route: a narrower rule saved, not applied yet, does not count"
printf '%s\n' '[{"domain":"rare.example","to":"direct"},{"ip":"203.0.112.0/24","to":"direct"}]' > "$GATYGO_STATE/rules.json"
assert_eq '{"available":true,"to":"direct","why":null}' "$(sh "$CLI" route 203.0.112.0/23)" "route: a subnet, outside a narrower applied rule (203.0.113.0)"
assert_eq '{"available":true,"to":"proxy","why":null}' "$(sh "$CLI" route 203.0.112.0/24)" "route: a subnet, at its first address"
assert_eq '{"error":"not a domain or an address"}' "$(sh "$CLI" route not..valid)" "route: neither a domain nor an address"
assert_exit 1 "route: neither fails" sh "$CLI" route not..valid
# a site inside a blocked domain: blocked, as the provider's block reads
_down; cp "$tmp/cb.json" "$GATYGO_STATE/xray.json"; _up "$tmp/cb.json"
assert_eq '{"available":true,"to":"block","why":null}' "$(sh "$CLI" route sub.rare.example)" "route: a site inside a blocked domain"
_down
unset UBUS_STUB_RUNNING

rm -rf "$tmp"
report
