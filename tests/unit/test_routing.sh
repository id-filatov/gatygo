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

# --- the provider's routing beside its servers, a record for the apps (lib/record.jq): read into one form
_b64() { base64 | tr -d '\n'; }
# _read RECORD [FILTER] — FILTER of what is read from it, in base64 as it comes
_read() { printf '%s' "$1" | _b64 > "$tmp/in.rec"; gatygo_routing_read "$tmp/in.rec" > "$tmp/out.rec" 2>/dev/null; jq -c "${2:-.}" "$tmp/out.rec"; }
FLAT='{"Name":"Example","GlobalProxy":"true","UseChunkFiles":"true","RemoteDns":"8.8.8.8","DomesticDns":"77.88.8.8","RemoteDNSType":"DoH","RemoteDNSDomain":"https://cloudflare-dns.com/dns-query","RemoteDNSIP":"1.1.1.1",
  "DomesticDNSType":"DoU","DomesticDNSDomain":"","DomesticDNSIP":"9.9.9.9","Geoipurl":"https://geo.example.com/geoip.dat","Geositeurl":"https://geo.example.com/geosite.dat","LastUpdated":"1798366234",
  "DnsHosts":{"cloudflare-dns.com":"1.1.1.1","Pin.example":["192.0.2.1","2001:db8::1"]},"RouteOrder":"block-proxy-direct",
  "DirectSites":["geosite:private","geosite:CATEGORY-RU","domain:home.example"],"DirectIp":["geoip:private","geoip:direct","10.0.0.0/8","255.255.255.255","198.51.100.0/24"],
  "ProxySites":["geosite:youtube","tube.example"],"ProxyIp":[],"BlockSites":["geosite:win-spy"],"BlockIp":["203.0.113.9"],"DomainStrategy":"IPIfNonMatch","FakeDNS":"false"}'
assert_eq '{"state":"rules","geo":"https://geo.example.com/geosite.dat https://geo.example.com/geoip.dat","rest":"proxy","strategy":"IPIfNonMatch","rules":[{"to":"block","domain":["geosite:win-spy"]},{"to":"block","ip":["203.0.113.9"]},{"to":"proxy","domain":["geosite:youtube","tube.example"]},{"to":"direct","domain":["geosite:category-ru","domain:home.example"]},{"to":"direct","ip":["geoip:direct","198.51.100.0/24"]}],"dns":{"remote":"https://cloudflare-dns.com/dns-query","domestic":{"address":"9.9.9.9"},"hosts":{"cloudflare-dns.com":["1.1.1.1"],"pin.example":["192.0.2.1","2001:db8::1"]}},"notes":[]}' \
    "$(_read "$FLAT")" "a flat record (Happ, INCY): the order block, proxy, direct; the home network's own ranges are no rules"
ONE='"DirectSites":["a.example"],"BlockSites":["b.example"],"ProxySites":["c.example"]'
_order() { _read "{$ONE,$1}" '[.rules[].to] | join(" ")'; }
assert_eq '"direct proxy block"' "$(_order '"RouteOrder":"direct-proxy-block"')" "RouteOrder"
assert_eq '"proxy block direct"' "$(_order '"RouteOrder":["Proxy","Block","Direct"]')" "RouteOrder as a list"
for _v in '"block-proxy"' '"a-b-c"' '"block-block-direct"' 7 '{}'; do
    assert_eq '"block proxy direct"' "$(_order "\"RouteOrder\":$_v")" "RouteOrder $_v: block, proxy, direct"
done
assert_eq '"proxy" "direct" "direct" "proxy"' "$(for _v in '"true"' '"false"' false 3; do _read "{$ONE,\"GlobalProxy\":$_v}" .rest; done | tr '\n' ' ' | sed 's/ $//')" "GlobalProxy: a string or not"
assert_eq '"AsIs" "IPOnDemand" "IPIfNonMatch" "IPIfNonMatch"' "$(for _v in '"asis"' '"IPOnDemand"' '"x"' '[]'; do _read "{$ONE,\"DomainStrategy\":$_v}" .strategy; done | tr '\n' ' ' | sed 's/ $//')" "DomainStrategy, Happ's default for what is none"
assert_eq '["domain:a.example"]' "$(_read '{"directsites":["domain:a.example"]}' '.rules[0].domain')" "the names of the fields in any case"

# v2RayTun's: xray's rules; the sample of its documentation
printf '%s' eyJkb21haW5TdHJhdGVneSI6IkFzSXMiLCJpZCI6IjFFQUE4OEJCLUI1RjUtNEY2OS04MkQwLTlGRjQ0OTkwODc5NCIsImJhbGFuY2VycyI6W10sImRvbWFpbk1hdGNoZXIiOiJoeWJyaWQiLCJydWxlcyI6W3siZG9tYWluIjpbInJlZ2V4cDouKlxcXFwucnUkIiwiZ2Vvc2l0ZTpjYXRlZ29yeS1ydSJdLCJpZCI6IjlDQTYyQzY5LTNEN0EtNEZFNS05RTE5LTIxODlFMkU0ODUzRSIsIm91dGJvdW5kVGFnIjoiZGlyZWN0IiwidHlwZSI6ImZpZWxkIiwiX19uYW1lX18iOiJEaXJlY3QgUnVzc2lhIiwiaXAiOlsiZ2VvaXA6cnUiXX1dLCJuYW1lIjoiRXhhbXBsZSJ9 > "$tmp/v2.rec"
gatygo_routing_read "$tmp/v2.rec" > "$tmp/v2.json"
assert_eq '{"state":"rules","geo":null,"rest":"proxy","strategy":"AsIs","rules":[{"to":"direct","domain":["regexp:.*\\\\.ru$","geosite:category-ru"]},{"to":"direct","ip":["geoip:ru"]}],"dns":{"remote":null,"domestic":null,"hosts":{}},"notes":[]}' \
    "$(cat "$tmp/v2.json")" "an xray-style record: the names and the addresses of a rule are two rules"
assert_eq '[{"to":"block","port":"25,1000-2000"},{"to":"proxy","domain":["domain:a.example"],"port":"443","network":"tcp"},{"to":"direct","protocol":["bittorrent"]}]' \
    "$(_read '{"rules":[{"type":"field","port":"25,1000-2000","outboundTag":"block"},{"outboundTag":"proxy","domain":["domain:a.example"],"port":443,"network":"tcp","ip":[]},{"outboundTag":"direct","protocol":["bittorrent"],"ruleTag":"x"}]}' .rules)" "conditions, in the order they come"
for _v in proxy direct block; do
    assert_eq "[\"$_v\",1]" "$(_read '{"rules":[{"outboundTag":"direct","domain":["a.example"]},{"network":"udp,tcp","outboundTag":"'$_v'"}]}' '[.rest, (.rules | length)]')" "its last rule for all is the rest: $_v"
done
assert_eq '["direct",1]' "$(_read '{"rules":[{"outboundTag":"proxy","domain":["a.example"]},{"port":"0-65535","outboundTag":"direct"}]}' '[.rest, (.rules | length)]')" "all the ports, too"
assert_eq '[["domain:ok.example"],true]' "$(_read '{"rules":[{"outboundTag":"proxy","domain":["domain:ok.example"]},{"outboundTag":"elsewhere","domain":["b.example"]},{"outboundTag":"direct","domain":["c.example"],"source":["192.168.1.5"]},{"outboundTag":"direct","domain":["bad name"],"port":"53"},{"outboundTag":"direct","ip":["1.1.1.1"],"port":"99999"},{"outboundTag":"direct","ip":["1.1.1.1"],"network":"icmp"},{"balancerTag":"b","domain":["d.example"]},"x",null,{"enabled":false,"outboundTag":"direct","domain":["e.example"]}]}' \
    '[.rules[].domain, any(.notes[]; startswith("8 "))]')" "a rule with a condition that cannot be used is left out whole, not made wider"

# "everything else" is what says so: a rule of empty fields is none, and nothing comes after it
assert_eq '["proxy",1,["1 malformed entries of it are left out"]]' "$(_read '{"rules":[{"domain":["a.b"],"outboundTag":"proxy"},{"domain":[],"ip":[],"port":"","outboundTag":"direct"}]}' '[.rest, (.rules | length), .notes]')" "a last rule without a condition is not for everything"
for _v in '"network":"tcp,udp"' '"port":"0-65535"'; do
    assert_eq '["proxy",[["a.b"]],[]]' "$(_read '{"rules":[{"domain":["a.b"],"outboundTag":"direct"},{'"$_v"',"outboundTag":"proxy"},{"ip":["1.1.1.1"],"outboundTag":"direct"},{"network":"tcp,udp","outboundTag":"direct"}]}' '[.rest, [.rules[].domain], .notes]')" "nothing after the first rule for everything: $_v"
done

# malformed entries: left out one by one
assert_eq '[["domain:ok.example","full:ok.example","keyword:ok","regexp:^ok\\.example$","geosite:ok@ads"],["192.0.2.0/24","2001:db8::/32","geoip:!ok","198.51.100.7"]]' \
    "$(_read '{"ProxySites":["domain:ok.example","full:OK.example","keyword:ok","regexp:^ok\\.example$","geosite:ok@ads","a b","x\"y","x\ny","","geosite:","geosite:a b","ext:f:t","http://x/y","*.example",7,null,["z"],{"a":1}],
      "ProxyIp":["192.0.2.0/24","2001:DB8::/32","geoip:!ok","198.51.100.7","1.2.3","1.2.3.256","1.2.3.4/33","01.2.3.4","1:2:3","::1::2","2001:db8::/129","geoip:","geoip:a b","x",5]}' '[.rules[] | .domain // .ip]')" "malformed entries"
assert_eq '["24 malformed entries of it are left out"]' "$(jq -c '.notes[:1]' "$tmp/out.rec")" "they are counted"
# what xray would refuse, or knows with a "!"
assert_eq '[["geosite:geolocation-!cn","geosite:x@!cn","geosite:x@a@b"],["geoip:!ru"]]' "$(_read '{"ProxySites":["geosite:geolocation-!cn","geosite:x@!cn","geosite:x@a@b","geosite:ads@","geosite:@ads","geosite:a@@b"],"ProxyIp":["geoip:!ru","geoip:local@foo","geoip:!","geoip:@a","geoip:a@"]}' '[.rules[] | .domain // .ip]')" "categories with ! and @"
assert_eq '["ok.example","regexp:ok$"]' "$(_read '{"DirectSites":["ok.example","regexp:(bad","regexp:ok$","regexp:(?!x)y"]}' '.rules[0].domain')" "expressions xray cannot read"
assert_eq '["2 expressions of it that xray cannot read are left out"]' "$(jq -c '.notes[-1:]' "$tmp/out.rec")" "they are counted too"
assert_eq '["unreadable",[]]' "$(_read '{"DirectSites":["regexp:(bad"]}' '[.state, .rules]')" "nothing but one of these"

# none, off to the apps' own settings: no rules in it
for _v in '{"Name":"x","Geositeurl":"https://geo.example.com/geosite.dat","Geoipurl":"https://geo.example.com/geoip.dat","DirectSites":[],"DirectIp":[]}' \
    '{"GlobalProxy":"false"}' '{"DirectSites":["geosite:private"],"DirectIp":["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","169.254.0.0/16","224.0.0.0/4","255.255.255.255","fe80::/10","100.64.0.0/10","geoip:private"]}' \
    '{"rules":[]}' '{"rules":[{"network":"tcp,udp","outboundTag":"proxy"}]}'; do
    assert_eq '"none"' "$(_read "$_v" .state)" "no rules: $(printf '%.40s' "$_v")"
done
# unreadable
for _v in '' 'not json' '[]' '"x"' 7 null '{}' '{"error":"not found"}' '{"rules":{"a":1}}' '{"rules":[{"outboundTag":"nowhere"}]}' '{"DirectSites":"a b"}' '{"DirectSites":{"a":1},"ProxyIp":7}' '<html></html>'; do
    assert_eq '"unreadable"' "$(_read "$_v" .state)" "unreadable: $_v"
done
_raw() { printf '%s' "$1" > "$tmp/in.rec"; gatygo_routing_read "$tmp/in.rec" 2>/dev/null | jq -r .state; }
assert_eq "unreadable unreadable unreadable" "$(_raw 'not-base64!') $(_raw '') $(_raw "ftp://x/y")" "no base64"
_f=$(printf '{"DirectSites":["a.example?>~"],"ProxySites":["a.example"]}' | _b64)
assert_eq "rules rules rules rules rules" "$(_raw "{$ONE}") $(_raw "app://routing/onadd/$_f") $(_raw "$(printf '%s' "$_f" | tr '+/' '-_' | tr -d =)") $(_raw "$(printf '%s' "$_f" | fold -w 20)
") $(_raw " \"$_f\" ")" "JSON itself, a link in a file, the URL alphabet, lines, quotes"
# a huge one
python3 -c 'import json; print(json.dumps({"DirectSites": ["domain:n%06d.example" % i for i in range(20000)]}))' > "$tmp/huge"
assert_eq "unreadable" "$(_b64 < "$tmp/huge" > "$tmp/in.rec"; gatygo_routing_read "$tmp/in.rec" 2>/dev/null | jq -r '.state + (.notes[] | select(contains("too large")) | "")')" "more than 256 KB"
python3 -c 'print("[" * 100000)' > "$tmp/huge"
assert_eq "unreadable" "$(_b64 < "$tmp/huge" > "$tmp/in.rec"; gatygo_routing_read "$tmp/in.rec" 2>/dev/null | jq -r .state)" "nested without an end"

# the geo files' addresses
_geo() { _read "{\"DirectSites\":[\"geosite:a\"],\"Geositeurl\":$1,\"Geoipurl\":$2}" .geo; }
assert_eq 'null' "$(_geo '"https://geo.example.com/a.dat"' '""')" "one address of the two is none"
for _v in '"ftp://x/a.dat"' '"https://x/a b"' '"https://x/a\nb"' '"file:///etc/passwd"' 7 '"-o/etc/passwd"'; do assert_eq null "$(_geo '"https://geo.example.com/a.dat"' "$_v")" "no address: $_v"; done

# never the router or the home network, whatever way curl would read it
_refused() { [ "$(_geo '"https://geo.example.com/a.dat"' "\"$1\"")" = null ] && [ "$(_url "$1")" = "1 " ]; }
_url() { : > "$tmp/asked"; ( gatygo_curl() { for _a; do :; done; printf '%s' "$_a" > "$tmp/asked"; echo 200; }; : > "$tmp/r.in"; _gatygo_routing_download "$1" "$tmp/r.in" ); echo "$? $(cat "$tmp/asked")"; }
for _v in 127.0.0.1 127.0.0.1:8080 192.168.1.1 10.0.0.1 172.16.0.1 169.254.1.1 0.0.0.0 localhost LocalHost:80 localhost. a.localhost 127.0.0.1. 127.1 10.1 2130706433 0x7f000001 0x7f.1 0X7F.0.0.1 0177.0.0.1 192.168.257 \
    '[::1]' '[::]:80' '[0:0:0:0:0:0:0:1]' '[fe80::1]' '[fe80::1%25eth0]' '[fd00::1]' '[::ffff:127.0.0.1]' '[::ffff:7f00:1]' user@127.0.0.1 a.example@192.168.1.1 %31%32%37.0.0.1 '' '[::1'; do
    assert_exit 0 "no address to ask: $_v" _refused "http://$_v/a.dat"
done
assert_exit 0 "a fragment does not hide it" _refused 'http://127.0.0.1#@a.example/'
for _v in files.example 8.8.8.8:8080 '[2001:4860::1]:80' 10.example 0x7f.example u:p@files.example; do
    assert_eq "\"https://geo.example.com/a.dat http://$_v/a.dat\" 0 http://$_v/a.dat" "$(_geo '"https://geo.example.com/a.dat"' "\"http://$_v/a.dat\"") $(_url "http://$_v/a.dat")" "an address: $_v"
done

# its DNS
_dns() { _read "{$ONE,$1}" "${2:-.dns | [.remote, .domestic]}"; }
assert_eq '["https://8.8.8.8/dns-query",{"address":"https://77.88.8.8/dns-query"}]' \
    "$(_dns '"RemoteDNSType":"DoH","RemoteDNSDomain":"https://8.8.8.8/dns-query","DomesticDNSType":"doh","DomesticDNSDomain":"https://77.88.8.8/dns-query","DomesticDNSIP":"77.88.8.8"')" "DoH by address"
assert_eq '["https://dns.google/dns-query",{"address":"https://dns.example:8443/q?a=b","pin":"9.9.9.9:8443"}]' \
    "$(_dns '"RemoteDNSType":"DoH","RemoteDNSDomain":"dns.google/dns-query","DomesticDNSType":"DoH","DomesticDNSDomain":"https://dns.example:8443/q?a=b","DomesticDNSIP":"9.9.9.9"')" "DoH by name: the direct one is asked at its address"
assert_eq '["1.1.1.1",{"address":"9.9.9.9"}]' "$(_dns '"RemoteDns":"1.1.1.1","DomesticDNSType":"DoU","DomesticDNSDomain":"https://x.example/q","DomesticDns":"9.9.9.9"')" "the older fields; DoU"
assert_eq '[null,null]' "$(_dns '"RemoteDNSType":"","RemoteDns":""')" "none"
assert_eq '["its remote DNS is missing or cannot be used: gatygo'"'"'s own is asked","its domestic DNS is missing or cannot be used: gatygo'"'"'s own is asked"]' "$(jq -c .notes "$tmp/out.rec")" "the log says so"
# a resolver that would ask gatygo itself, or anything that is none
for _v in 127.0.0.1 192.168.1.1 10.0.0.53 0.0.0.0 169.254.1.1 224.0.0.1 localhost fakedns 1.1.1 '1.1.1.1\"' '::1'; do
    assert_eq '[null,null]' "$(_dns "\"RemoteDNSType\":\"DoU\",\"RemoteDNSIP\":\"$_v\",\"DomesticDNSIP\":\"$_v\"")" "no DNS server: $_v"
    assert_eq '[null,null]' "$(_dns "\"RemoteDNSType\":\"DoH\",\"RemoteDNSDomain\":\"https://$_v/q\",\"RemoteDNSIP\":\"1.1.1.1\",\"DomesticDNSDomain\":\"https://$_v/q\"")" "no DoH server: $_v"
done
for _v in 'http://dns.example/q' 'https+local://1.1.1.1/q' 'quic+local://1.1.1.1' 'https://dns.example/a b' 'https://u:p@dns.example/q' 'https://' 'https://dns.example:0/q' 'https://dns.example/%zz' 'https://dns.example/%4' 'https://dns.example/a%' 'https://dns.example:99999/q'; do
    assert_eq '[null,null]' "$(_dns "\"RemoteDNSType\":\"DoH\",\"RemoteDNSDomain\":\"$_v\",\"DomesticDNSType\":\"DoH\",\"DomesticDNSDomain\":\"$_v\",\"DomesticDNSIP\":\"9.9.9.9\"")" "no DoH server: $_v"
done
assert_eq '"https://dns.example/%2Fq"' "$(_dns '"RemoteDNSType":"DoH","RemoteDNSDomain":"https://dns.example/%2Fq"' .dns.remote)" "an escape that is one"
assert_eq 'null' "$(_dns '"DomesticDNSType":"DoH","DomesticDNSDomain":"https://dns.example/q"' .dns.domestic)" "a direct DoH server without its address: its name would be asked of itself"
assert_eq '{"a.example":["192.0.2.1"],"domain:b.example":["2001:db8::1"]}' \
    "$(_dns '"DnsHosts":{"a.example":"192.0.2.1","domain:b.example":"2001:db8::1","geosite:ads":"127.0.0.1","regexp:.*":"192.0.2.1","c d":"192.0.2.1","e.example":"f.example","g.example":7,"h.example":[],"i.example":"192.0.2.0/24"}' .dns.hosts)" "hosts: names and addresses only"
assert_eq '["7 entries of its DnsHosts are left out: a name and its IP addresses are wanted"]' "$(jq -c '[.notes[] | select(contains("DnsHosts"))]' "$tmp/out.rec")" "the log says how many"
assert_eq '{"a.example":["192.0.2.1"]} 1' "$(_dns '"DnsHosts":{"a.example":["192.0.2.1","x"]}' .dns.hosts) $(jq '[.notes[] | select(contains("DnsHosts"))] | length' "$tmp/out.rec")" "an address of two is none"
assert_eq '{} {}' "$(_dns '"DnsHosts":["a"]' .dns.hosts) $(_dns '"DnsHosts":"a"' .dns.hosts)" "hosts of another type"
# what gatygo does not do
assert_eq '["FakeDNS is not supported","unknown fields: More odd"]' "$(_dns '"RemoteDNSIP":"1.1.1.1","DomesticDNSIP":"9.9.9.9","FakeDNS":"true","More":1,"o\n\"d$(d)":2' .notes)" "FakeDNS and unknown fields are named, safe for the log"

# --- whose routing: the record is kept beside the headers of the subscription
mkdir "$tmp/h"; H=$tmp/h/headers.env R=$tmp/h/provider-routing.json
printf 'vless://11111111-1111-1111-1111-111111111111@192.0.2.7:443?type=tcp&security=tls&sni=a.example#A' > "$tmp/key"; gatygo_sub_links "$tmp/key" "$tmp"
_mode() { echo "$(gatygo_routing_mode "$1" "$H") $(gatygo_routing_record "$1" "$H") $(gatygo_routing_choice "$1" "$H" >/dev/null && echo choice)"; }
_uci =routing '.source=roscomvpn'
assert_eq "own  choice" "$(_mode "$tmp/body")" "no record: the user's"
_read "$FLAT" >/dev/null; cp "$tmp/out.rec" "$R"
assert_eq "provider $R " "$(_mode "$tmp/body")" "a record with rules: the provider's"
assert_eq "provider  " "$(_mode "$FIXTURES/subscription.json")" "the rules in the Xray JSON win over it"
_read 7 >/dev/null; cp "$tmp/out.rec" "$R"
assert_eq "unreadable  choice" "$(_mode "$tmp/body")" "an unreadable one: the user's, and the page is told"
assert_eq "provider  " "$(_mode "$FIXTURES/subscription.json")" "unreadable, with rules in the Xray JSON"
_uci

# --- where the file of an autorouting address is asked for
assert_eq "0 https://raw.githubusercontent.com/some/repo/main/a/blob/r.json" "$(_url https://github.com/some/repo/blob/main/a/blob/r.json)" "a page of GitHub: the file it shows"
assert_eq "0 https://panel.example/some/repo/blob/r.json" "$(_url https://panel.example/some/repo/blob/r.json)" "another address: as it is"

# --- the categories of it the geo files do not have
XRAY_LOCATION_ASSET="$tmp/geo"
_known() { printf '%s' "$1" > "$tmp/k.rec"; : > "$SYSLOG_STUB_FILE"; gatygo_routing_record_known "$tmp/k.rec" "$2" "$tmp/k.out" 2>/dev/null; echo "$? $(jq -c '[.rules[] | .domain // .ip]' "$tmp/k.out" 2>/dev/null)"; rm -f "$tmp/k.out"; }
K='{"rules":[{"to":"block","domain":["geosite:nowhere"]},{"to":"proxy","domain":["geosite:youtube@ads","geosite:gone","a.example"]},{"to":"direct","ip":["geoip:!ru","geoip:nobody","192.0.2.0/24"]}]}'
assert_eq '0 [["geosite:youtube@ads","a.example"],["geoip:!ru","192.0.2.0/24"]]' "$(_known "$K" "$tmp/geo")" "left out, a rule of nothing else too"
assert_eq "1" "$(grep -c "\[warn\] routing: left out, the geo files have no such category: geosite:nowhere geosite:gone geoip:nobody$" "$SYSLOG_STUB_FILE")" "one warning names them"
assert_eq "1 " "$(_known '{"rules":[{"to":"block","domain":["geosite:nowhere"]}]}' "$tmp/geo")" "nothing is left"
assert_eq "1 " "$(_known '{"rules":[{"to":"block","domain":["geosite:!youtube"]}]}' "$tmp/geo")" "geosite has no names but its own"
assert_eq "2 " "$(_known "$K" "$tmp/allow")" "a file it needs is not here"
assert_eq '0 [["geosite:russia-inside"]]' "$(_known '{"rules":[{"to":"block","domain":["geosite:russia-inside"]}]}' "$tmp/allow")" "one it does not need"
assert_eq '0 [["a.example"]]' "$(_known '{"rules":[{"to":"block","domain":["a.example"]}]}' "$tmp/none")" "no categories: no files"
mkdir "$tmp/bad"; echo damaged > "$tmp/bad/geosite.dat"
assert_eq "2 " "$(_known '{"rules":[{"to":"block","domain":["geosite:x"]}]}' "$tmp/bad")" "a damaged one is none"

# --- the profile made of it
DNS=192.0.2.53
# _prov NAME OUT RECORD [RULES] — the profile NAME with the record as gatygo_routing_read has it
_prov() { printf '%s' "$3" > "$tmp/p.rec"; gatygo_routing_provider "$tmp/$1.json" "$tmp/$2.json" "$tmp/p.rec" "$DNS" ${4:+"$4"}; }
_ptr() { gatygo_transform "$tmp/$1.json" "$tmp/$2.json" 12345 5353 255 none 10808 s3cret "$3" 2; }
NODNS='"dns":{"remote":null,"domestic":null,"hosts":{}}'
MY='[{"domain":"mine.example","to":"direct"},{"domain":"tube.example","to":"block"},{"ip":"203.0.113.0/24","to":"proxy"}]'
_read "$FLAT" >/dev/null; FULL=$(cat "$tmp/out.rec")
_read "$(printf '%s' "$FLAT" | jq -c '.DomesticDNSType = "DoH" | .DomesticDNSDomain = "https://dns.example:8443/q" | .GlobalProxy = "false"')" >/dev/null; PIN=$(cat "$tmp/out.rec")
XSTYLE='{"rest":"block","strategy":"AsIs","rules":[{"to":"block","port":"25"},{"to":"proxy","domain":["a.example"],"port":"443","network":"tcp"},{"to":"direct","protocol":["bittorrent"]}],'"$NODNS"'}'
for p in key balancer bare odd untagged; do
    for s in FULL PIN XSTYLE; do
        eval "_set=\$$s"
        assert_exit 0 "$p, $s: made" _prov "$p" pp "$_set" "$MY"
        assert_exit 0 "$p, $s: transformed" _ptr pp x "$MY"
        assert_exit 0 "$p, $s: xray run -test accepts it" xray run -test -c "$tmp/x.json"
    done
done
_prov key pf "$FULL"
assert_eq '[{"type":"field","inboundTag":["gatygo-dns-direct"],"outboundTag":"direct"},{"type":"field","inboundTag":["gatygo-dns"],"outboundTag":"proxy"},{"type":"field","domain":["geosite:win-spy"],"outboundTag":"block"},{"type":"field","domain":["geosite:youtube","tube.example"],"outboundTag":"proxy"},{"type":"field","domain":["geosite:category-ru","domain:home.example"],"outboundTag":"direct"},'"$LAN"',{"type":"field","ip":["203.0.113.9"],"outboundTag":"block"},{"type":"field","ip":["geoip:direct","198.51.100.0/24"],"outboundTag":"direct"},{"type":"field","network":"tcp,udp","outboundTag":"proxy"}]' \
    "$(jq -c .routing.rules "$tmp/pf.json")" "IPIfNonMatch: the names first, then the addresses, each in the order of the record"
assert_eq "IPOnDemand" "$(jq -r .routing.domainStrategy "$tmp/pf.json")" "and a rule for everything else that does not come before the addresses"
assert_eq '{"servers":[{"address":"https://cloudflare-dns.com/dns-query","domains":["geosite:youtube","tube.example"],"skipFallback":true,"finalQuery":true},{"address":"9.9.9.9","tag":"gatygo-dns-direct","domains":["geosite:category-ru","domain:home.example"],"skipFallback":true},"https://cloudflare-dns.com/dns-query"],"queryStrategy":"UseIPv4","hosts":{"cloudflare-dns.com":["1.1.1.1"],"pin.example":["192.0.2.1","2001:db8::1"]},"tag":"gatygo-dns"}' \
    "$(jq -c .dns "$tmp/pf.json")" "its DNS: the remote server for all names, the domestic one for the direct sites, the hosts"
_strategy() { _prov key ps '{"rest":"proxy","strategy":"'"$1"'","rules":['"$2"'],'"$NODNS"'}'; jq -r '"\(.routing.domainStrategy) \([.routing.rules[] | if .domain then "names" elif .ip then (if .ip == ["192.0.2.1"] then "ip" else "lan" end) else empty end] | join(" "))"' "$tmp/ps.json"; }
_dom='{"to":"direct","domain":["a.example"]}' _ip='{"to":"direct","ip":["192.0.2.1"]}'
assert_eq "AsIs lan ip names,IPOnDemand lan ip names,IPOnDemand names lan ip" "$(_strategy AsIs "$_ip,$_dom"),$(_strategy IPOnDemand "$_ip,$_dom"),$(_strategy IPIfNonMatch "$_ip,$_dom")" "the strategies"
assert_eq "AsIs lan names,AsIs names lan" "$(_strategy IPOnDemand "$_dom"),$(_strategy IPIfNonMatch "$_dom")" "no addresses: no name is looked up for them"
assert_eq "direct: a.example, https://1.1.1.1/dns-query: *, https://8.8.8.8/dns-query: *" "$(_asks "$tmp/ps.json")" "no DNS in it: gatygo's"
assert_eq "192.0.2.53" "$(jq -r '.dns.servers[0].address' "$tmp/ps.json")" "the direct one, too"
_prov key pn '{"rest":"proxy","strategy":"AsIs","rules":['"$_dom"'],'"$NODNS"'}' '[{"domain":"mine.example","to":"proxy"},{"domain":"my.example","to":"direct"},{"domain":"no.example","to":"block"}]'
assert_eq "direct: a.example domain:my.example, https://1.1.1.1/dns-query: *, https://8.8.8.8/dns-query: *" "$(_asks "$tmp/pn.json" | sed 's/, https[^,]*: domain:mine.example//g')" "my rules' names are asked of its servers, after its own"
_prov key px "$XSTYLE"
assert_eq '[{"type":"field","port":"25","outboundTag":"block"},{"type":"field","domain":["a.example"],"port":"443","network":"tcp","outboundTag":"proxy"},{"type":"field","protocol":["bittorrent"],"outboundTag":"direct"},{"type":"field","network":"tcp,udp","outboundTag":"block"}]' \
    "$(jq -c '.routing.rules[-4:]' "$tmp/px.json")" "xray's rules in their order, everything else blocked"
# a rule for a port goes before the addresses for a site alone: for an address the order is the record's
_prov key pq '{"rest":"proxy","strategy":"IPIfNonMatch","rules":['"$_ip"',{"to":"block","port":"443","network":"udp"},'"$_dom"'],'"$NODNS"'}'
assert_eq '[{"domain":["regexp:."],"port":"443"},{"domain":["a.example"]},{"ip":1},{"ip":1},{"port":"443"},{}]' \
    "$(jq -c '.routing.rules | .[-6:] | map({domain, ip: (if .ip then 1 else null end), port} | with_entries(select(.value != null)))' "$tmp/pq.json")" "IPIfNonMatch and a rule for a port"
_ptr pq x '[]'; assert_exit 0 "xray takes it" xray run -test -c "$tmp/x.json"
# my tunnel rules go where the record's do: the server of the profile's own catch-all, not its first
jq '(first(.outbounds[] | select(.protocol != "freedom" and .protocol != "blackhole" and .protocol != "dns"))) as $s | .outbounds += [$s + {tag: "second"}] | .routing.rules = [{type: "field", network: "tcp,udp", outboundTag: "second"}]' "$tmp/key.json" > "$tmp/two.json"
_prov two p2 '{"rest":"direct","strategy":"AsIs","rules":[{"to":"proxy","domain":["a.example"]}],'"$NODNS"'}' '[{"domain":"mine.example","to":"proxy"}]'; _ptr p2 x2 '[{"domain":"mine.example","to":"proxy"}]'
assert_eq "second second" "$(jq -r '[.routing.rules[] | select(.domain) | .outboundTag] | join(" ")' "$tmp/x2.json")" "my tunnel rule takes the record's tunnel"
echo keep > "$tmp/out.json"; assert_exit 1 "a profile without a tunnel is refused" _prov notunnel out "$FULL"
assert_eq "keep" "$(cat "$tmp/out.json")" "OUT is as it was (the provider's)"

# --- on a live xray
# _pup RECORD RULES [FILTER [PROFILE FILTER]] — _up for the provider's
_pup() {
    jq '.dns.hosts = ({"byaddr.example": "198.51.100.9", "tube.example": "198.51.100.10"}
        + ([("spy", "home", "mine", "other") | {"domain:\(.).example": "192.0.2.10"}] | add))' "$tmp/key.json" | jq "${4:-.}" > "$tmp/hosts.json"
    _prov hosts live-own "$1" "$2" || return 1
    _ptr live-own live "$2" || return 1
    jq '.inbounds |= map(select(.tag == "api" or .tag == "dns-in")) | '"${3:-.}" "$tmp/live.json" > "$tmp/run.json"
    /usr/local/bin/xray run -c "$tmp/run.json" > "$tmp/xray.log" 2>&1 & _xray=$!
    for _ in $(seq 1 50); do nc -z 127.0.0.1 10085 && nc -z 127.0.0.1 5353 && return 0; sleep 0.1; done 2>/dev/null
    return 1
}
_rec() { printf '{"rest":"%s","strategy":"%s","rules":[{"to":"direct","ip":["198.51.100.0/24"]},{"to":"block","domain":["domain:spy.example"]},{"to":"proxy","domain":["domain:tube.example"]},{"to":"direct","domain":["domain:home.example"]}],"dns":{"remote":"127.0.0.3","domestic":{"address":"127.0.0.2"},"hosts":{"pinned.example":["192.0.2.77"]}}}' "$1" "$2"; }
MY='[{"domain":"tube.example","to":"direct"},{"domain":"home.example","to":"block"},{"domain":"mine.example","to":"direct"}]'
assert_exit 0 "xray answers (IPIfNonMatch)" _pup "$(_rec proxy IPIfNonMatch)" "$MY"
assert_eq "proxy direct direct" "$(_to tube.example) $(_to byaddr.example) $(_to - 198.51.100.10)" "a site by its name before its address; one known by its address alone; the address"
assert_eq "block proxy" "$(_to spy.example) $(_to other.example)" "a blocked site; one of no rule"
assert_eq "own_block direct" "$(_to home.example) $(_to mine.example)" "my block goes before the provider's rules, my direct rule after them and before its catch-all"
_down
assert_exit 0 "xray answers (IPOnDemand)" _pup "$(_rec direct IPOnDemand)" '[{"domain":"mine.example","to":"proxy"}]'
assert_eq "direct direct proxy" "$(_to tube.example) $(_to other.example) $(_to mine.example)" "the address rule comes first and takes the site; the rest direct; my tunnel rule before it"
_down
python3 "$tmp/dns.py" serve 127.0.0.2 192.0.2.2 & _d1=$!
python3 "$tmp/dns.py" serve 127.0.0.3 192.0.2.3 & _d2=$!
# (the tunnel leads nowhere here: a direct outbound in its place)
OPEN='.outbounds |= map(if .tag == "proxy" then {tag, protocol: "freedom"} else . end)'
_pup "$(_rec proxy IPIfNonMatch)" "$MY" "$OPEN" 'del(.dns.hosts)'
assert_eq "192.0.2.2 192.0.2.3 192.0.2.3 192.0.2.2 192.0.2.77" "$(_ask home.example) $(_ask tube.example) $(_ask other.example) $(_ask mine.example) $(_ask pinned.example)" \
    "the direct sites, mine too, are asked of its domestic server, the rest of the remote one, a name of its hosts of nobody"
_down
_pup "$(_rec direct IPIfNonMatch)" '[]' "$OPEN" 'del(.dns.hosts)'
assert_eq "192.0.2.2 192.0.2.3 192.0.2.2" "$(_ask home.example) $(_ask tube.example) $(_ask other.example)" "the rest is direct: so are its names"
_down
kill "$_d1" "$_d2"
# a direct DoH server by name: asked at its address, without a lookup of the name, by the name in TLS
python3 - "$tmp/hello" <<'PY' &
import socket, sys
s = socket.create_server(("127.0.0.2", 8443)); s.settimeout(20); open(sys.argv[1] + ".up", "w")
c = s.accept()[0]; open(sys.argv[1], "wb").write(c.recv(2000))
PY
_d1=$!; for _ in $(seq 1 50); do [ -e "$tmp/hello.up" ] && break; sleep 0.1; done
_pup "$(_rec proxy AsIs | jq -c '.dns.domestic = {address: "https://dns.example:8443/q", pin: "127.0.0.2:8443"}')" '[]' . 'del(.dns.hosts)'
_ask home.example 2 >/dev/null; wait "$_d1"
assert_exit 0 "the direct DoH server gets the query" grep -q "dns.example" "$tmp/hello"
_down

rm -rf "$tmp"
report
