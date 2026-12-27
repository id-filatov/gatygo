#!/bin/sh
# The user's own routing: the section of the settings (lib/routing.sh) and the profile made of it
# (lib/routing.jq), as the running xray decides it (TestRoute, and its own DNS)
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" XRAY_LOCATION_ASSET="$tmp/geo"
mkdir -p "$GATYGO_STATE" "$GATYGO_RUN"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/subscription.sh"
. "$GATYGO_LIB/transform.sh"
. "$GATYGO_LIB/route.sh"
. "$GATYGO_LIB/routing.sh"

# the lists of the three authors in one pair of files, a site or two in each category, beside those
# the fixture's profile names in its dns
python3 - "$tmp/geo" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", "/src/tools/gen-geodat.py")
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
g.GEOSITE |= {c: [(2, d) for d in s.split()] for c, s in {
    "WIN-SPY": "spy.example", "CATEGORY-ADS": "ads.example",
    "YOUTUBE": "tube.example both.example", "TELEGRAM": "gram.example",
    "CATEGORY-RU": "home.example both.example", "WHITELIST": "white.example",
    "RUSSIA-INSIDE": "inside.example",
    "CATEGORY-GOV-RU": "gov.example", "CATEGORY-BANK-RU": "bank.example"}.items()}
g.GEOIP |= {"DIRECT": ["198.51.100.0/24"], "RU": ["198.51.100.0/24"]}
g.main()
PY

# the files of allow-domains alone: no geoip.dat, no private category
mkdir "$tmp/allow" && python3 - "$tmp/allow" <<'PY' && rm "$tmp/allow/geoip.dat"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", "/src/tools/gen-geodat.py")
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
g.GEOSITE = {"RUSSIA-INSIDE": [(2, "inside.example")]}
g.main()
PY

# --- the section of the settings
_uci() { : > "$UCI_STUB_FILE"; for _l; do uci add_list "gatygo.routing$_l"; done; }
_uci
assert_eq "" "$(gatygo_routing_own_json)" "no section: nothing printed"
assert_exit 1 "no section: exit 1" gatygo_routing_own_json
_uci =routing '.rest=direct' '.block=geosite:win-spy'
assert_eq "1:" "$(gatygo_routing_own_json; echo "$?:")" "no source: exit 1, nothing printed"
_uci =routing '.source=someone' '.block=geosite:win-spy'
assert_eq "1:" "$(gatygo_routing_own_json; echo "$?:")" "an unknown source: exit 1, nothing printed"
_uci =routing '.source=allow-domains'
assert_eq '{"source":"allow-domains","rest":"proxy","rules":[]}' "$(gatygo_routing_own_json)" "a source alone"
_uci =routing '.source=loyalsoldier' '.rest=direct' '.direct=geosite:cn' '.direct=geoip:ru' '.proxy=geosite:geolocation-!cn' \
    '.block=geosite:win-spy' '.block=geosite:a_b.c@ads'
assert_eq '{"source":"loyalsoldier","rest":"direct","rules":[{"cat":"geosite:win-spy","to":"block"},{"cat":"geosite:a_b.c@ads","to":"block"},{"cat":"geosite:geolocation-!cn","to":"proxy"},{"cat":"geosite:cn","to":"direct"},{"cat":"geoip:ru","to":"direct"}]}' \
    "$(gatygo_routing_own_json)" "blocks, then proxy, then direct, each in the order of the settings"
_uci =routing '.source=roscomvpn' '.rest=nowhere' '.block=geosite:win-spy' '.block=domain:example.org' '.block=geosite:' '.block=*' \
    '.block=geosite:A"b' '.proxy=geosite:win-spy' '.proxy=geosite:youtube' '.direct=geoip:youtube'
: > "$SYSLOG_STUB_FILE"
assert_eq '{"source":"roscomvpn","rest":"proxy","rules":[{"cat":"geosite:win-spy","to":"block"},{"cat":"geosite:youtube","to":"proxy"},{"cat":"geoip:youtube","to":"direct"}]}' \
    "$(gatygo_routing_own_json 2> "$tmp/log")" "what is no category or was listed before is left out; an unknown rest is the tunnel"
assert_eq "5" "$(grep -c '\[warn\]' "$tmp/log")" "a warning for each"
assert_eq "" "$(gatygo_routing_own_json quiet 2>&1 >/dev/null)" "quiet: no warnings"

# --- whose routing it is: the provider's when a profile has rules of its own or names geo data, the
# local network and the last catch-all aside
_in() { jq -n "$1" > "$tmp/in.json"; if gatygo_routing_in_json "$tmp/in.json"; then echo provider; else echo own; fi; }
# _rules RULE... — a body of two profiles, the second with these rules before its catch-all
_rules() {
    _in 'def p($r): {remarks: "x", outbounds: [{tag: "proxy", protocol: "vless"}, {tag: "out", protocol: "freedom"}, {tag: "no", protocol: "blackhole"}],
        routing: {rules: ($r + [{type: "field", network: "tcp,udp", outboundTag: "proxy"}])}}; [p([]), p(['"$1"'])]'
}
assert_eq "own" "$(_rules '')" "a catch-all alone is no routing"
assert_eq "own" "$(_in '[{outbounds: [{protocol: "vless"}]}]')" "nor is none at all"
assert_eq "own" "$(_rules '{ip: ["geoip:private"], outboundTag: "out"}, {domain: ["geosite:private"], outboundTag: "out", type: "field"}')" "the private categories direct"
assert_eq "own" "$(_rules '{ip: ["10.0.0.0/8", "192.168.1.0/24", "127.0.0.1", "100.64.0.0/10", "224.0.0.0/3", "::1/128", "fc00::/7", "FE80::/10"], network: "tcp,udp", outboundTag: "out"}')" "local ranges and addresses direct"
assert_eq "provider" "$(_rules '{ip: ["10.0.0.0/8", "192.0.2.0/24"], outboundTag: "out"}')" "an address that is not local"
assert_eq "provider" "$(_rules '{ip: ["8.0.0.0/5"], outboundTag: "out"}')" "a range wider than the local one in it"
assert_eq "provider" "$(_rules '{ip: ["geoip:private"], outboundTag: "no"}')" "the local network blocked"
assert_eq "provider" "$(_rules '{ip: ["geoip:private"], outboundTag: "proxy"}')" "the local network to the tunnel"
assert_eq "provider" "$(_rules '{ip: ["geoip:private"], port: "53", outboundTag: "out"}')" "a condition more"
assert_eq "provider" "$(_rules '{domain: ["domain:example.com"], outboundTag: "out"}')" "a site"
assert_eq "provider" "$(_rules '{protocol: ["bittorrent"], outboundTag: "no"}')" "a protocol"
assert_eq "provider" "$(_in '[{outbounds: [{protocol: "vless"}], dns: {servers: [{address: "9.9.9.9", domains: ["geosite:cn"]}]}}]')" "a category in the dns"
assert_eq "provider" "$(_in '[{outbounds: [{protocol: "vless"}], dns: {hosts: {"geosite:ads": "127.0.0.1"}}}]')" "a category as a key"
assert_eq "own" "$(_in '[{outbounds: [{protocol: "vless"}], dns: {servers: [{address: "9.9.9.9", domains: ["geosite:private"]}]}}]')" "the private one in the dns"
printf 'vless://11111111-1111-1111-1111-111111111111@192.0.2.7:443?type=tcp&security=tls&sni=a.example#A' > "$tmp/key"
gatygo_sub_links "$tmp/key" "$tmp"
assert_eq "provider own" "$(gatygo_routing_mode "$FIXTURES/subscription.json" "$tmp/no.env") $(gatygo_routing_mode "$tmp/body" "$tmp/no.env")" "the mode: a subscription with rules, a key"
_uci =routing '.source=roscomvpn'
assert_exit 0 "a source and no routing of the provider's: the user's is in force" gatygo_routing_choice "$tmp/body" "$tmp/no.env"
assert_eq "1:" "$(gatygo_routing_choice "$FIXTURES/subscription.json" "$tmp/no.env"; echo "$?:")" "the provider's routing: the user's is not"
_uci =routing
assert_eq "1:" "$(gatygo_routing_choice "$tmp/body" "$tmp/no.env"; echo "$?:")" "no source: nothing is"

# --- the profile
ROSCOM='{"source":"roscomvpn","rest":"proxy","rules":[{"cat":"geosite:win-spy","to":"block"},{"cat":"geosite:category-ads","to":"block"},{"cat":"geosite:youtube","to":"proxy"},{"cat":"geosite:telegram","to":"proxy"},{"cat":"geosite:category-ru","to":"direct"},{"cat":"geosite:whitelist","to":"direct"},{"cat":"geoip:direct","to":"direct"}]}'
ALLOW='{"source":"allow-domains","rest":"direct","rules":[{"cat":"geosite:russia-inside","to":"proxy"}]}'
LOYAL='{"source":"loyalsoldier","rest":"proxy","rules":[{"cat":"geosite:category-ru","to":"direct"},{"cat":"geosite:category-gov-ru","to":"direct"},{"cat":"geosite:category-bank-ru","to":"direct"},{"cat":"geoip:ru","to":"direct"}]}'
NONE='{"source":"roscomvpn","rest":"proxy","rules":[]}'
DNS=192.0.2.53

printf 'vless://11111111-1111-1111-1111-111111111111@192.0.2.7:443?type=tcp&security=tls&sni=a.example#A' > "$tmp/key"
gatygo_sub_links "$tmp/key" "$tmp"
jq '.[0]' "$tmp/body" > "$tmp/key.json"
jq '.[0] | .routing.rules |= .[-1:]' "$FIXTURES/subscription.json" > "$tmp/balancer.json"
jq 'del(.dns, .routing) | .outbounds |= .[:1]' "$tmp/key.json" > "$tmp/bare.json"

# _own NAME OUT OWN [RULES] — the profile NAME with the choice OWN and my rules
_own() { gatygo_routing_own "$tmp/$1.json" "$tmp/$2.json" "$3" "$DNS" ${4:+"$4"}; }
# _tr NAME OUT RULES — the router's config of it, my rules ahead of the categories
_tr() { gatygo_transform "$tmp/$1.json" "$tmp/$2.json" 12345 5353 255 none 10808 s3cret "$3" 1; }
MY='[{"domain":"mine.example","to":"direct"},{"domain":"tube.example","to":"block"},{"ip":"203.0.113.0/24","to":"proxy"}]'
for p in key balancer bare; do
    for s in ROSCOM ALLOW LOYAL NONE; do
        eval "_set=\$$s"
        assert_exit 0 "$p, $s: made" _own "$p" own "$_set" "$MY"
        assert_exit 0 "$p, $s: transformed" _tr own x "$MY"
        assert_exit 0 "$p, $s: xray run -test accepts it" xray run -test -c "$tmp/x.json"
    done
done

LAN='{"type":"field","ip":["10.0.0.0/8","100.64.0.0/10","127.0.0.0/8","169.254.0.0/16","172.16.0.0/12","192.168.0.0/16","224.0.0.0/3","fc00::/7","fe80::/10"],"outboundTag":"direct"}'
ASK='{"type":"field","inboundTag":["gatygo-dns-direct"],"outboundTag":"direct"},{"type":"field","inboundTag":["gatygo-dns"],"outboundTag":"proxy"}'
_own key k-ros "$ROSCOM"
assert_eq "[$LAN,$ASK"',{"type":"field","domain":["geosite:win-spy","geosite:category-ads"],"outboundTag":"block"},{"type":"field","domain":["geosite:youtube","geosite:telegram"],"outboundTag":"proxy"},{"type":"field","domain":["geosite:category-ru","geosite:whitelist"],"outboundTag":"direct"},{"type":"field","ip":["geoip:direct"],"outboundTag":"direct"},{"type":"field","network":"tcp,udp","outboundTag":"proxy"}]' \
    "$(jq -c .routing.rules "$tmp/k-ros.json")" "the rules: a rule for each direction and kind"
assert_eq "IPOnDemand" "$(jq -r .routing.domainStrategy "$tmp/k-ros.json")" "an address category: names are resolved for it"
assert_eq '["proxy","direct","block"]' "$(jq -c '[.outbounds[].tag]' "$tmp/k-ros.json")" "the missing blackhole is added last"
assert_eq '{"servers":[{"address":"https://1.1.1.1/dns-query","domains":["geosite:youtube","geosite:telegram"],"skipFallback":true},{"address":"https://8.8.8.8/dns-query","domains":["geosite:youtube","geosite:telegram"],"skipFallback":true,"finalQuery":true},{"address":"192.0.2.53","tag":"gatygo-dns-direct","domains":["geosite:category-ru","geosite:whitelist"],"skipFallback":true},"https://1.1.1.1/dns-query","https://8.8.8.8/dns-query"],"queryStrategy":"UseIPv4","tag":"gatygo-dns"}' \
    "$(jq -c .dns "$tmp/k-ros.json")" "the direct names are asked outside the tunnel, those of a tunnel category never; the profile's servers stay"

_own key k-none "$NONE"
assert_exit 0 "no categories: the local network, the DNS, the rest; dns gains a tag, the outbounds stay" jq -e --argjson lan "$LAN" --slurpfile o "$tmp/key.json" \
    '.routing == {domainStrategy: "AsIs", rules: [$lan, {type: "field", inboundTag: ["gatygo-dns"], outboundTag: "proxy"}, {type: "field", network: "tcp,udp", outboundTag: "proxy"}]}
        and .dns == $o[0].dns + {tag: "gatygo-dns"} and .outbounds == $o[0].outbounds' "$tmp/k-none.json"
_own key k-block '{"source":"roscomvpn","rest":"proxy","rules":[{"cat":"geosite:win-spy","to":"block"},{"cat":"geosite:youtube","to":"proxy"},{"cat":"geoip:direct","to":"direct"}]}'
assert_exit 0 "no direct names and the rest to the tunnel: dns only gains a tag" jq -e --slurpfile o "$tmp/key.json" '.dns == $o[0].dns + {tag: "gatygo-dns"}' "$tmp/k-block.json"

# the DNS follows my rules: _asks FILE — the servers in order, "address: names"; the address of ours is "direct"
_asks() { jq -r '[.dns.servers[] | if type == "string" then {address: .} else . end | (if .tag == "gatygo-dns-direct" then "direct" else .address end) + ": " + (.domains // ["*"] | join(" "))] | join(", ")' "$1"; }
jq '.dns.servers = ["9.9.9.9"]' "$tmp/key.json" > "$tmp/one.json"
_own one m1 "$ALLOW" '[{"domain":"mine.example","to":"proxy"},{"domain":"inside.example","to":"direct"},{"domain":"a.mine.example","to":"direct"},{"domain":"bad.example","to":"block"},{"ip":"203.0.113.0/24","to":"proxy"}]'
assert_eq "direct: domain:a.mine.example domain:inside.example, 9.9.9.9: domain:mine.example geosite:russia-inside, direct: *, 9.9.9.9: *" \
    "$(_asks "$tmp/m1.json")" "my sites, the more specific first, then the categories, then the rest"
_own one m2 "$NONE" '[{"domain":"mine.example","to":"proxy"}]'
assert_eq "9.9.9.9: *" "$(_asks "$tmp/m2.json")" "all names go to the tunnel anyway: no entries"
_own one m3 "$NONE" '[{"domain":"mine.example","to":"direct"}]'
assert_eq "direct: domain:mine.example, 9.9.9.9: *" "$(_asks "$tmp/m3.json")" "my direct site alone"

# the profile's servers with names of their own, a tag of their own and a parallel query
jq '.dns = {tag: "gatygo-dns-direct", enableParallelQuery: true, servers: ["9.9.9.9", {address: "203.0.113.1", tag: "their", domains: ["domain:own.example"]}]}' "$tmp/key.json" > "$tmp/srv.json"
_own srv s-ros "$ROSCOM"
assert_eq '[["gatygo-dns-direct-2"],["gatygo-dns-direct","their"]]' "$(jq -c '[.routing.rules[1:3][].inboundTag]' "$tmp/s-ros.json")" \
    "our tag is one the profile has not; every tag of its servers goes to the tunnel"
assert_exit 0 "the rest to the tunnel: the profile's servers keep their names" jq -e --slurpfile o "$tmp/srv.json" '.dns.servers[-2:] == $o[0].dns.servers' "$tmp/s-ros.json"
assert_eq "null" "$(jq -c .dns.enableParallelQuery "$tmp/s-ros.json")" "no parallel query: it would ask them all"
_own srv s-dir "$ALLOW"
assert_eq '[]' "$(jq -c '[.dns.servers[] | objects | .domains // empty | select(. != ["geosite:russia-inside"])]' "$tmp/s-dir.json")" \
    "the rest direct: the profile's servers do not take names of no category"
jq '.dns = {tag: "check", servers: ["9.9.9.9"] + [("tproxy", "check", "dns-in", "api", "their") | {address: "203.0.113.1", tag: .}]}' "$tmp/key.json" > "$tmp/in-tags.json"
_own in-tags it "$ALLOW"
assert_eq '["gatygo-dns","their"]' "$(jq -c '.routing.rules[2].inboundTag' "$tmp/it.json")" "the tags of our inbounds are not the DNS's, another one stays"
jq '.dns.servers = [{address: "9.9.9.9", domains: ["domain:own.example"], skipFallback: true}]' "$tmp/key.json" > "$tmp/skip.json"
_own skip sk "$LOYAL"
assert_eq '{"address":"9.9.9.9","domains":["domain:own.example"]}' "$(jq -c '.dns.servers[-1]' "$tmp/sk.json")" "a profile without a fallback: its first server is asked, as xray did"
_own bare b-dns "$LOYAL"
assert_eq "https://1.1.1.1/dns-query: *, https://8.8.8.8/dns-query: *" "$(_asks "$tmp/b-dns.json" | sed 's/^direct: [^,]*, //')" \
    "a profile without DNS servers: those of a key, not the direct one for all names"

# the private categories in the profile, outside its rules: the author's files may not have them
jq '.dns = {hosts: {"geosite:private": "127.0.0.1", "domain:keep.example": "192.0.2.9"}, servers: ["9.9.9.9",
        {address: "203.0.113.1", domains: ["geosite:private"]}, {address: "203.0.113.2", domains: ["geosite:private"], expectIPs: ["geoip:private"]},
        {address: "203.0.113.3", domains: ["geosite:private", "domain:own.example"], expectIPs: ["geoip:private", "192.0.2.0/24"]}]}
    | .routing.rules = [{type: "field", ip: ["geoip:private"], domain: ["geosite:private"], outboundTag: "direct"}] + .routing.rules
    | (.outbounds[] | select(.protocol == "freedom") | .settings) = {finalRules: [{action: "allow", ip: ["geoip:private"]}]}' "$tmp/key.json" > "$tmp/priv.json"
_own priv pr "$ALLOW"; _own priv pn "$NONE"
assert_eq "0 0" "$(grep -c ':private"' "$tmp/pr.json") $(grep -c ':private"' "$tmp/pn.json")" "no private category is left for the files to have"
_lan=$(printf '%s' "$LAN" | jq -r '.ip | join(" ")')
assert_eq '["9.9.9.9","203.0.113.3 domain:own.example '"$_lan"' 192.0.2.0/24"]' "$(jq -c '[.dns.servers[] | if type == "string" then . else "\(.address) \(.domains | join(" ")) \(.expectIPs | join(" "))" end]' "$tmp/pn.json")" \
    "names: the entry goes, a server asked for nothing else too; addresses: the local ranges"
assert_eq '{"domain:keep.example":"192.0.2.9"}' "$(jq -c .dns.hosts "$tmp/pn.json")" "the hosts: the entry goes"
assert_eq "true" "$(jq --argjson lan "$LAN" 'any(.outbounds[]; .settings.finalRules[0].ip? == $lan.ip)' "$tmp/pn.json")" "an outbound: the local ranges"
jq '.dns = {servers: [{address: "203.0.113.1", domains: ["geosite:private"]}]}' "$tmp/key.json" > "$tmp/priv1.json"; _own priv1 p1 "$NONE"
assert_eq '["https://1.1.1.1/dns-query","https://8.8.8.8/dns-query"]' "$(jq -c .dns.servers "$tmp/p1.json")" "no server is left: those of a key"
for p in pr pn p1; do
    _tr "$p" "$p-x" '[]'
    assert_exit 0 "$p: xray accepts it without a private category in the files" env XRAY_LOCATION_ASSET="$tmp/allow" xray run -test -c "$tmp/$p-x.json"
done

# an outbound without a tag
jq 'del(.outbounds[0].tag) | .routing.rules = [] | .outbounds += [{tag: "proxy", protocol: "blackhole"}]' "$tmp/key.json" > "$tmp/untagged.json"
assert_exit 0 "a tunnel without a tag: made" _own untagged ut "$ROSCOM"
assert_eq "proxy-2 proxy-2" "$(jq -r '"\(.outbounds[0].tag) \(.routing.rules[-1].outboundTag)"' "$tmp/ut.json")" "it gets a free one"
assert_exit 0 "transformed" _tr ut ut-x "$MY"
assert_exit 0 "xray run -test accepts it (no tag)" xray run -test -c "$tmp/ut-x.json"

_own balancer b-ros "$ROSCOM"
assert_exit 0 "the balancers and their observatory stay, the tunnel is the balancer" jq -e --slurpfile o "$tmp/balancer.json" \
    '.routing.balancers == $o[0].routing.balancers and .burstObservatory == $o[0].burstObservatory and .outbounds == $o[0].outbounds
        and ([.routing.rules[-1], (.routing.rules[] | select(.domain[0] == "geosite:youtube"))]
            | all(.balancerTag == $o[0].routing.rules[-1].balancerTag and (has("outboundTag") | not)))' "$tmp/b-ros.json"

# a tag the profile uses for something else, and a dns tag and server of its own
jq '.outbounds = [.outbounds[0], (.outbounds[0] | .tag = "direct"), (.outbounds[0] | .tag = "block")]
    | .routing.rules = [{type: "field", network: "tcp,udp", outboundTag: "block"}]
    | .dns = {tag: "asks", disableFallback: true, servers: ["1.1.1.1", {address: "9.9.9.9", domains: ["domain:own.example"], skipFallback: true}]}' "$tmp/key.json" > "$tmp/odd.json"
_own odd o-ros "$ROSCOM"
assert_eq '["proxy","direct","block","direct-2","block-2"]' "$(jq -c '[.outbounds[].tag]' "$tmp/o-ros.json")" "a taken tag is not used again"
assert_eq '["direct-2","direct-2","block","block-2","block","direct-2","direct-2","block"]' "$(jq -c '[.routing.rules[].outboundTag]' "$tmp/o-ros.json")" \
    "the tunnel is where the profile's last rule went"
assert_eq '["asks"]' "$(jq -c '.routing.rules[2].inboundTag' "$tmp/o-ros.json")" "the profile's dns tag is kept"
# without its fallback xray asks the first server for a name of none: that would be ours
assert_eq '["asks",null]' "$(jq -c '[.dns.tag, .dns.disableFallback]' "$tmp/o-ros.json")" "names in no category still get to the profile's servers"
_own odd o-dir "$ALLOW"
_tr o-dir o-dir-x '[{"domain":"mine.example","to":"proxy"}]'
assert_eq "block" "$(jq -r '.routing.rules[] | select(.ruleTag == "gatygo-rule-1") | .outboundTag' "$tmp/o-dir-x.json")" \
    "the rest is direct: my tunnel rule goes where the tunnel categories go"

# --- failures: exit 1, OUT untouched
echo keep > "$tmp/out.json"
jq '.outbounds |= .[1:] | .routing.rules = []' "$tmp/key.json" > "$tmp/notunnel.json"
printf 'not json' > "$tmp/notjson.json"
: > "$tmp/empty.json"
for p in notunnel notjson empty missing; do
    assert_exit 1 "$p: refused" _own "$p" out "$ROSCOM"
done
assert_exit 1 "a bad choice is refused" _own key out 'not json'
assert_eq "keep" "$(cat "$tmp/out.json")" "OUT is as it was"
assert_eq "" "$(ls "$tmp" | grep '\.tmp')" "nothing left behind"

# --- on a live xray. Every name is in dns.hosts; the profile's server and the direct one are stubs
# on the loopback that answer with an address of their own.
cat > "$tmp/dns.py" <<'PY'
# dns.py serve IP ANSWER | ask PORT NAME SECONDS
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
if sys.argv[1] == "serve":
    s.bind((sys.argv[2], 53))
    while True:
        q, a = s.recvfrom(1500)
        end = q.index(b"\0", 12) + 5
        yes = q[end - 4:end - 2] == b"\0\1"
        s.sendto(q[:2] + b"\x81\x80\0\1" + (b"\0\1" if yes else b"\0\0") + b"\0\0\0\0" + q[12:end]
                 + (b"\xc0\x0c\0\1\0\1\0\0\0\x3c\0\4" + socket.inet_aton(sys.argv[3]) if yes else b""), a)
s.settimeout(int(sys.argv[4]))
s.sendto(b"\0\1\1\0\0\1\0\0\0\0\0\0" + b"".join(bytes([len(p)]) + p.encode() for p in sys.argv[3].split(".")) + b"\0\0\1\0\1",
         ("127.0.0.1", int(sys.argv[2])))
r = s.recv(1500)
sys.exit(1) if r[7] == 0 else print(socket.inet_ntoa(r[-4:]))
PY
python3 "$tmp/dns.py" serve 127.0.0.2 192.0.2.2 & _d1=$!
python3 "$tmp/dns.py" serve 127.0.0.3 192.0.2.3 & _d2=$!
_ask() { python3 "$tmp/dns.py" ask 5353 "$1" "${2:-5}" 2>/dev/null; }

# _up OWN RULES [FILTER [PROFILE FILTER]] — xray with the config of the key's profile, the choice OWN and
# my RULES, in $tmp/live.json; what runs is that after FILTER, with its connections in $tmp/access
_up() {
    jq '.dns.servers = ["127.0.0.3"] | .dns.hosts = ({"byaddr.example": "198.51.100.9"}
        + ([("spy", "ads", "tube", "gram", "home", "white", "inside", "mine", "other") | {"domain:\(.).example": "192.0.2.10"}] | add))' \
        "$tmp/key.json" | jq "${4:-.}" > "$tmp/hosts.json"
    DNS=${LIVE_DNS:-127.0.0.2}
    _own hosts live-own "$1" "$2" || return 1
    _tr live-own live "$2" || return 1
    jq '.inbounds |= map(select(.tag == "api" or .tag == "dns-in")) | .log = {loglevel: "warning", access: "'"$tmp/access"'"} | '"${3:-.}" "$tmp/live.json" > "$tmp/run.json"
    : > "$tmp/access"
    /usr/local/bin/xray run -c "$tmp/run.json" > "$tmp/xray.log" 2>&1 & _xray=$!
    # not gatygo_route_api: under IPOnDemand an answer waits for the DNS, which some of these have not
    for _ in $(seq 1 50); do nc -z 127.0.0.1 10085 && nc -z 127.0.0.1 5353 && return 0; sleep 0.1; done 2>/dev/null
    return 1
}
_down() { kill "$_xray" 2>/dev/null; wait "$_xray" 2>/dev/null; }
_to() { gatygo_route_to "$tmp/live.json" tproxy "$@"; }

MY='[{"domain":"mine.example","to":"direct"},{"domain":"gram.example","to":"direct"},{"domain":"white.example","to":"proxy"},{"domain":"ads.example","to":"proxy"},{"domain":"home.example","to":"block"}]'
assert_exit 0 "xray answers (RoscomVPN)" _up "$ROSCOM" "$MY"
assert_eq "block" "$(_to spy.example)" "a blocked site"
assert_eq "proxy" "$(_to tube.example)" "a tunnel site"
assert_eq "proxy" "$(_to both.example)" "a site of a tunnel and a direct category goes to the tunnel"
assert_eq "direct" "$(_to byaddr.example)" "a site known by its address alone, opened by name"
assert_eq "direct" "$(_to - 198.51.100.9)" "its address"
assert_eq "direct" "$(_to - 192.168.1.5)" "the local network"
assert_eq "proxy" "$(_to other.example)" "a site in no category"
assert_eq "direct" "$(_to mine.example)" "my rule over the rest"
assert_eq "direct proxy proxy" "$(_to gram.example) $(_to white.example) $(_to ads.example)" "my rules over a tunnel, a direct and a block category"
assert_eq "own_block" "$(_to home.example)" "my block over a direct category"
assert_eq "direct" "$(gatygo_route_to "$tmp/live.json" gatygo-probe home.example)" "a direct site"
_down

assert_exit 0 "xray answers (allow-domains)" _up "$ALLOW" '[{"domain":"mine.example","to":"proxy"}]'
assert_eq "proxy" "$(_to inside.example)" "the rest is direct: a tunnel site"
assert_eq "direct" "$(_to other.example)" "the rest is direct: a site in no category"
assert_eq "proxy" "$(_to mine.example)" "the rest is direct: my rule over it"
assert_eq "proxy" "$(gatygo_route_to "$tmp/live.json" gatygo-dns - 8.8.8.8)" "the rest is direct: the profile's own DNS servers are asked through the tunnel"
_down

# the profile's DNS under the tag of an inbound of ours: the rule for its queries would take the LAN's traffic
for _f in '.dns.tag = "tproxy"' '.dns.servers += [{address: "127.0.0.3", tag: "tproxy"}]'; do
    assert_exit 0 "xray answers ($_f)" _up "$ALLOW" '[]' . "$_f"
    assert_eq "direct" "$(_to - 8.8.8.8)" "the rest is direct, for the LAN too: $_f"
    _down
done
# which server is asked: the names without the hosts
_up "$ROSCOM" '[]' 'del(.dns.hosts)'
assert_eq "192.0.2.2 192.0.2.3 192.0.2.3" "$(_ask home.example) $(_ask tube.example) $(_ask other.example)" \
    "the direct names of the direct DNS, a tunnel name and one in no category of the profile's"
assert_eq "192.0.2.3" "$(_ask both.example)" "a name of a tunnel and a direct category is asked as it goes, through the tunnel"
_down
_up "$ALLOW" '[{"domain":"mine.example","to":"proxy"},{"domain":"a.mine.example","to":"direct"},{"domain":"my.inside.example","to":"direct"}]' 'del(.dns.hosts)' \
    '.dns.enableParallelQuery = true | .dns.servers += [{address: "127.0.0.3", domains: ["domain:own.example"]}]'
assert_eq "192.0.2.3 192.0.2.2 192.0.2.2" "$(_ask mine.example) $(_ask a.mine.example) $(_ask my.inside.example)" \
    "the rest is direct: my tunnel site, my direct one under it, my direct one in a tunnel category"
assert_eq "192.0.2.2 192.0.2.2 192.0.2.2 192.0.2.2" "$(_ask own.example) $(_ask n1.example) $(_ask n2.example) $(_ask n3.example)" \
    "the rest is direct: neither the names of the profile's server nor a parallel query change it"
assert_eq "192.0.2.3 192.0.2.2" "$(_ask inside.example) $(_ask other.example)" \
    "the rest is direct: a tunnel name of the profile's DNS, one in no category of the direct one"
kill "$_d2"; wait "$_d2" 2>/dev/null
assert_exit 1 "a tunnel name is not asked of the direct DNS when the profile's is silent" _ask www.inside.example
_down
kill "$_d1"

# the way of the queries themselves, by xray's access log: the profile asks the same server as the
# direct DNS, and one with a tag of its own; both are in a direct and a block category. No one answers.
_ways() { _ask "$1" 2 >/dev/null; sed -n '/\[dns-in /d; s/.*accepted udp:\([0-9.]*\):53 \[\(.*\)\].*/\1 \2/p' "$tmp/access" | sort -u | tr '\n' ',' | sed 's/,$//'; : > "$tmp/access"; }
LIVE_DNS=198.51.100.53
for _to in direct block; do
    for _rest in proxy direct; do
        assert_exit 0 "xray answers (geoip to $_to, the rest $_rest)" _up \
            '{"source":"roscomvpn","rest":"'"$_rest"'","rules":[{"cat":"geosite:youtube","to":"proxy"},{"cat":"geosite:category-ru","to":"direct"},{"cat":"geoip:direct","to":"'"$_to"'"}]}' \
            '[]' 'del(.dns.hosts)' '.dns.servers = [{address: "198.51.100.53", timeoutMs: 300}, {address: "198.51.100.54", tag: "their", timeoutMs: 300}]'
        assert_eq "198.51.100.53 gatygo-dns -> proxy,198.51.100.54 their -> proxy" "$(_ways tube.example)" "a tunnel name is asked through the tunnel alone (geoip to $_to, the rest $_rest)"
        assert_exit 0 "a direct name outside it (geoip to $_to, the rest $_rest)" test "$(_ways home.example | grep -c 'gatygo-dns-direct -> direct')" = 1
        _down
    done
done

rm -rf "$tmp"
report
