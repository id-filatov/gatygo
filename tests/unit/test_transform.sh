#!/bin/sh
. "$(dirname "$0")/../lib.sh"
. "$GATYGO_LIB/transform.sh"
tmp=$(mktemp -d)
FIX="$FIXTURES/subscription.json"

# jq: outbounds of the router config projected back to the subscription's shape
_STRIP_MARK='.outbounds[:-1] | map(del(.streamSettings.sockopt.mark) | if .streamSettings.sockopt == {} then del(.streamSettings.sockopt) else . end | if .streamSettings == {} then del(.streamSettings) else . end)'

i=0
while [ "$i" -lt 13 ]; do
    in="$tmp/in-$i.json"; out="$tmp/out-$i.json"
    jq ".[$i]" "$FIX" > "$in"
    name=$(jq -r .remarks "$in")

    gatygo_transform "$in" "$out" 12345 5353 255 warning 10808 s3cret
    assert_eq "0" "$?" "transform succeeds: $name"
    assert_exit 0 "xray run -test accepts the result: $name" xray run -test -c "$out"

    # inbounds are replaced
    assert_eq '["tproxy","dns-in","api","check"]' "$(jq -c '[.inbounds[].tag]' "$out")" "inbounds replaced: $name"
    # local only: the nft rule hands the LAN's packets to it, nothing can connect to it directly
    assert_exit 0 "tproxy inbound shape: $name" jq -e \
        '.inbounds[0] | .protocol == "dokodemo-door" and .listen == "127.0.0.1" and .port == 12345
            and .settings.network == "tcp,udp" and .settings.followRedirect == true
            and .streamSettings.sockopt.tproxy == "tproxy"' "$out"
    assert_eq "$(jq -c '.inbounds[] | select(.protocol == "socks") | .sniffing' "$in")" \
        "$(jq -c '.inbounds[0].sniffing' "$out")" "tproxy sniffing copied from the socks inbound: $name"
    assert_exit 0 "dns-in inbound shape: $name" jq -e \
        '.inbounds[1] | .protocol == "dokodemo-door" and .listen == "0.0.0.0" and .port == 5353
            and .settings.address == "1.1.1.1" and .settings.port == 53 and .settings.network == "tcp,udp"' "$out"
    assert_exit 0 "api inbound shape: $name" jq -e \
        '.inbounds[2] | .protocol == "dokodemo-door" and .listen == "127.0.0.1" and .port == 10085
            and .settings.address == "127.0.0.1"' "$out"
    # the router's own traffic bypasses the tunnel: `gatygo check` goes in through this one
    # and only with the router's own password: nothing else on the router gets a way into the tunnel
    assert_exit 0 "check inbound is a local-only socks behind a password: $name" jq -e \
        '.inbounds[3] | .protocol == "socks" and .listen == "127.0.0.1" and .port == 10808
            and .settings.udp == false and .settings.auth == "password"
            and .settings.accounts == [{"user": "gatygo", "pass": "s3cret"}]' "$out"

    # outbounds: untouched except sockopt.mark, plus gatygo's DNS outbound at the end
    assert_exit 0 "outbounds minus mark equal the original: $name" jq -e --slurpfile o "$in" \
        "($_STRIP_MARK) == \$o[0].outbounds" "$out"
    assert_exit 0 "gatygo-dns-out appended last: $name" jq -e \
        '.outbounds[-1] == {"tag": "gatygo-dns-out", "protocol": "dns"}' "$out"
    assert_exit 0 "every proxy/direct outbound carries the mark: $name" jq -e \
        '[.outbounds[] | select(.tag != "block" and .tag != "gatygo-dns-out") | .streamSettings.sockopt.mark] | length > 0 and all(. == 255)' "$out"
    assert_exit 0 "block outbound has no streamSettings: $name" jq -e \
        '[.outbounds[] | select(.tag == "block")] | all(has("streamSettings") | not)' "$out"

    # routing: two rules prepended, everything else byte-for-byte
    assert_exit 0 "prepended routing rules: $name" jq -e \
        '.routing.rules[0] == {"type": "field", "inboundTag": ["dns-in"], "outboundTag": "gatygo-dns-out"}
         and .routing.rules[1] == {"type": "field", "inboundTag": ["api"], "outboundTag": "gatygo-api"}' "$out"
    assert_exit 0 "original rules follow unchanged: $name" jq -e --slurpfile o "$in" \
        '.routing.rules[2:] == $o[0].routing.rules' "$out"
    assert_exit 0 "balancers, domainStrategy, dns, observatory unchanged: $name" jq -e --slurpfile o "$in" \
        '.routing.balancers == $o[0].routing.balancers and .routing.domainStrategy == $o[0].routing.domainStrategy
         and .dns == $o[0].dns and .burstObservatory == $o[0].burstObservatory' "$out"

    # service blocks
    assert_exit 0 "remarks and meta removed: $name" jq -e '(has("remarks") or has("meta")) | not' "$out"
    assert_exit 0 "log/stats/api/policy added: $name" jq -e \
        '.log == {"loglevel": "warning", "access": "none", "error": ""}
         and .stats == {}
         and .api == {"tag": "gatygo-api", "services": ["StatsService", "RoutingService"]}
         and .policy == {"system": {"statsOutboundUplink": true, "statsOutboundDownlink": true}}' "$out"

    i=$((i + 1))
done

# --- deterministic: the same input always yields the same bytes
gatygo_transform "$tmp/in-0.json" "$tmp/again.json" 12345 5353 255 warning 10808 s3cret
assert_eq "$(sha256sum < "$tmp/out-0.json")" "$(sha256sum < "$tmp/again.json")" "transform is deterministic"

# --- existing service blocks are merged, not clobbered
jq '.api = {"tag": "api", "services": ["HandlerService"], "listen": "127.0.0.1:1"}
    | .log = {"access": "/tmp/access.log", "error": "/tmp/panel.log", "dnsLog": true}
    | .policy = {"levels": {"0": {"handshake": 4}}}
    | .stats = {"x": 1}' "$tmp/in-12.json" > "$tmp/merge-in.json"
gatygo_transform "$tmp/merge-in.json" "$tmp/merge-out.json" 12345 5353 255 debug 10808 s3cret
# HandlerService would let any local process read the outbounds (server addresses and keys)
assert_exit 0 "api merged (ours wins: the panel's HandlerService is dropped, extra keys kept)" jq -e \
    '.api.listen == "127.0.0.1:1" and .api.tag == "gatygo-api" and .api.services == ["StatsService", "RoutingService"]' "$tmp/merge-out.json"
assert_exit 0 "log merged (access forced to none, error to console, dnsLog kept)" jq -e \
    '.log == {"access": "none", "dnsLog": true, "loglevel": "debug", "error": ""}' "$tmp/merge-out.json"
assert_exit 0 "policy merged (levels kept, system added)" jq -e \
    '.policy.levels["0"].handshake == 4 and .policy.system.statsOutboundDownlink == true' "$tmp/merge-out.json"
assert_exit 0 "stats kept" jq -e '.stats == {"x": 1}' "$tmp/merge-out.json"

# --- no socks inbound in the subscription -> default sniffing
jq '.inbounds = []' "$tmp/in-12.json" > "$tmp/nosocks-in.json"
gatygo_transform "$tmp/nosocks-in.json" "$tmp/nosocks-out.json" 12345 5353 255 warning 10808 s3cret
assert_eq '{"enabled":true,"routeOnly":false,"destOverride":["http","tls","quic"]}' \
    "$(jq -c '.inbounds[0].sniffing' "$tmp/nosocks-out.json")" "default sniffing when no socks inbound"

# --- outbound without streamSettings gets sockopt.mark; existing sockopt keys survive
jq '.outbounds = [{"tag": "proxy", "protocol": "freedom", "streamSettings": {"sockopt": {"tcpFastOpen": true}}},
                  {"tag": "direct", "protocol": "freedom"}, {"tag": "block", "protocol": "blackhole"}]' \
    "$tmp/in-12.json" > "$tmp/sockopt-in.json"
gatygo_transform "$tmp/sockopt-in.json" "$tmp/sockopt-out.json" 12345 5353 255 warning 10808 s3cret
assert_eq '{"tcpFastOpen":true,"mark":255}' "$(jq -c '.outbounds[0].streamSettings.sockopt' "$tmp/sockopt-out.json")" "existing sockopt keys kept"
assert_eq '{"sockopt":{"mark":255}}' "$(jq -c '.outbounds[1].streamSettings' "$tmp/sockopt-out.json")" "streamSettings created for direct"

# --- bad arguments: exit 1, OUT untouched
assert_exit 1 "non-numeric port is rejected" gatygo_transform "$tmp/in-0.json" "$tmp/bad.json" abc 5353 255 warning 10808 s3cret
assert_exit 1 "hex mark is rejected (caller converts)" gatygo_transform "$tmp/in-0.json" "$tmp/bad.json" 12345 5353 0xff warning 10808 s3cret
assert_exit 1 "empty port is rejected" gatygo_transform "$tmp/in-0.json" "$tmp/bad.json" "" 5353 255 warning 10808 s3cret
assert_exit 1 "a missing check port is rejected" gatygo_transform "$tmp/in-0.json" "$tmp/bad.json" 12345 5353 255 warning
assert_exit 1 "a missing check password is rejected" gatygo_transform "$tmp/in-0.json" "$tmp/bad.json" 12345 5353 255 warning 10808
assert_exit 1 "OUT is not created on bad arguments" test -e "$tmp/bad.json"
printf 'not json' > "$tmp/notjson.json"
assert_exit 1 "invalid JSON input is rejected" gatygo_transform "$tmp/notjson.json" "$tmp/bad.json" 12345 5353 255 warning 10808 s3cret
assert_exit 1 "OUT is not created on jq failure" test -e "$tmp/bad.json"

# --- the user's rules: after the provider's own, before its catch-all
UR='[{"domain":"example.org","to":"proxy"},{"domain":"rare.example","to":"direct"},{"domain":"sub.rare.example","to":"proxy"}]'
_t() { gatygo_transform "$1" "$2" 12345 5353 255 warning 10808 s3cret "${3:-$UR}"; }
_mine() { jq -c '[.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))]' "$1"; }
_mine_f() { jq -c "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\")) | $2]" "$1"; }
jq '.[13]' "$FIX" > "$tmp/r-13.json"
# ahead of the tunnel and direct rules: the rule for the statuses (lib/route.sh)
OWN='{"type":"field","inboundTag":["gatygo-own"],"outboundTag":"gatygo-api"}'
OWN2='{"type":"field","inboundTag":["gatygo-own"],"outboundTag":"gatygo-api","ip":["0.0.0.0/0","::/0"]}'

_t "$tmp/in-0.json" "$tmp/u0.json"; assert_eq "0" "$?" "transform with user rules succeeds"
assert_exit 0 "xray run -test accepts it" xray run -test -c "$tmp/u0.json"
assert_exit 0 "user rules before the catch-all" jq -e --slurpfile o "$tmp/in-0.json" \
    '.routing.rules == [.routing.rules[0], .routing.rules[1]] + $o[0].routing.rules[:-1] + ['"$OWN"']
        + [.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))] + [$o[0].routing.rules[-1]]' "$tmp/u0.json"
assert_eq '["domain:sub.rare.example","domain:example.org","domain:rare.example"]' "$(_mine_f "$tmp/u0.json" '.domain[0]')" "more specific first, then the order of the settings"
assert_eq '[{"balancerTag":"balancer"},{"balancerTag":"balancer"},{"outboundTag":"direct"}]' \
    "$(_mine_f "$tmp/u0.json" '{balancerTag, outboundTag} | with_entries(select(.value != null))')" "tunnel = the catch-all's balancer, direct = the freedom outbound"
assert_eq "false" "$(jq '[.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-")) | has("ip")] | any' "$tmp/u0.json")" "no address condition with a catch-all"
assert_exit 0 "rule shape" jq -e '[.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))][0]
    == {"type":"field","ruleTag":"gatygo-rule-1","inboundTag":["tproxy","check"],"domain":["domain:sub.rare.example"],"balancerTag":"balancer"}' "$tmp/u0.json"

_t "$tmp/r-13.json" "$tmp/u13.json"
assert_eq '["proxy","proxy","direct"]' "$(_mine_f "$tmp/u13.json" '.outboundTag')" "tunnel = the catch-all's outbound"
assert_exit 0 "xray run -test accepts it (no balancer)" xray run -test -c "$tmp/u13.json"

jq '.routing.rules[-1] = {"type":"field","network":"tcp,udp","outboundTag":"direct"}' "$tmp/in-0.json" > "$tmp/cd-in.json"
_t "$tmp/cd-in.json" "$tmp/cd.json"
assert_eq '["balancer","balancer",null]' "$(_mine_f "$tmp/cd.json" '.balancerTag')" "catch-all goes direct: tunnel = the first balancer"
assert_eq "$(jq -c '.routing.rules[-1]' "$tmp/cd-in.json")" "$(jq -c '.routing.rules[-1]' "$tmp/cd.json")" "the direct catch-all stays last"

jq '.routing.rules[-1] = {"type":"field","network":"tcp,udp","outboundTag":"direct"}' "$tmp/r-13.json" > "$tmp/cd13-in.json"
_t "$tmp/cd13-in.json" "$tmp/cd13.json"
assert_eq '["proxy","proxy","direct"]' "$(_mine_f "$tmp/cd13.json" '.outboundTag')" "no balancer, catch-all direct: tunnel = the first proxy outbound"

jq '.outbounds = [{"tag":"direct","protocol":"freedom"},{"tag":"block","protocol":"blackhole"}]
    | .routing.rules = [{"type":"field","network":"tcp,udp","outboundTag":"direct"}]' "$tmp/r-13.json" > "$tmp/nt-in.json"
_t "$tmp/nt-in.json" "$tmp/nt.json"
assert_eq '["domain:rare.example"]' "$(_mine_f "$tmp/nt.json" '.domain[0]')" "no tunnel at all: only the direct rule goes in"

jq '.outbounds |= map(select(.protocol != "freedom"))' "$tmp/r-13.json" > "$tmp/nf-in.json"
_t "$tmp/nf-in.json" "$tmp/nf.json"
assert_eq '["proxy","proxy"]' "$(_mine_f "$tmp/nf.json" '.outboundTag')" "no direct outbound: only the tunnel rules go in"

jq 'del(.routing.rules[-1])' "$tmp/in-0.json" > "$tmp/nc-in.json"
_t "$tmp/nc-in.json" "$tmp/nc.json"
assert_exit 0 "no catch-all: user rules at the end" jq -e --slurpfile o "$tmp/nc-in.json" \
    '.routing.rules[2:] == $o[0].routing.rules + ['"$OWN2"'] + [.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))]' "$tmp/nc.json"
assert_eq '[["0.0.0.0/0","::/0"],["0.0.0.0/0","::/0"],["0.0.0.0/0","::/0"]]' "$(_mine_f "$tmp/nc.json" '.ip')" \
    "no catch-all with IPIfNonMatch: they wait for the second pass, after the provider's address rules"
assert_exit 0 "xray run -test accepts it (address condition)" xray run -test -c "$tmp/nc.json"

jq 'del(.routing.rules[-1]) | .routing.domainStrategy = "AsIs"' "$tmp/in-0.json" > "$tmp/na-in.json"
_t "$tmp/na-in.json" "$tmp/na.json"
assert_eq '[null,null,null]' "$(_mine_f "$tmp/na.json" '.ip')" "no catch-all with AsIs: at the end, no address condition"
jq 'del(.routing.rules[-1]) | .routing.domainStrategy = "ipifnonmatch"' "$tmp/in-0.json" > "$tmp/nl-in.json"
_t "$tmp/nl-in.json" "$tmp/nl.json"
assert_eq "3" "$(jq '[.routing.rules[] | select(((.ruleTag // "") | startswith("gatygo-rule-")) and has("ip"))] | length' "$tmp/nl.json")" "the strategy is read in any case, as xray does"

# --- the user's address rules: after the domain ones, IPv4 narrow to wide, then IPv6
URI='[{"domain":"rare.example","to":"direct"},{"ip":"0.0.0.0/0","to":"direct"},{"ip":"203.0.113.0/24","to":"proxy"},{"ip":"2001:db8::/32","to":"proxy"},{"ip":"198.51.100.7","to":"direct"}]'
_t "$tmp/in-0.json" "$tmp/ui.json" "$URI"
assert_exit 0 "xray run -test accepts address rules" xray run -test -c "$tmp/ui.json"
assert_eq '[["domain:rare.example"],null,null,null,null]' "$(_mine_f "$tmp/ui.json" '.domain')" "domains first"
assert_eq '[null,["198.51.100.7"],["203.0.113.0/24"],["0.0.0.0/0"],["2001:db8::/32"]]' "$(_mine_f "$tmp/ui.json" '.ip')" "then addresses: IPv4 narrow to wide, then IPv6"
assert_eq '["gatygo-rule-1","gatygo-rule-2","gatygo-rule-3","gatygo-rule-4","gatygo-rule-5"]' "$(_mine_f "$tmp/ui.json" '.ruleTag')" "one numbering"
assert_eq "tcp,udp" "$(jq -r '.routing.rules[-1].network' "$tmp/ui.json")" "the catch-all stays last"
assert_eq '[{"outboundTag":"direct"},{"outboundTag":"direct"},{"balancerTag":"balancer"},{"outboundTag":"direct"},{"balancerTag":"balancer"}]' \
    "$(_mine_f "$tmp/ui.json" '{balancerTag, outboundTag} | with_entries(select(.value != null))')" "an address rule goes where a domain rule of its direction goes"
assert_exit 0 "address rule shape" jq -e '[.routing.rules[] | select(.ruleTag == "gatygo-rule-2")][0]
    == {"type":"field","ruleTag":"gatygo-rule-2","inboundTag":["tproxy","check"],"ip":["198.51.100.7"],"outboundTag":"direct"}' "$tmp/ui.json"
assert_exit 0 "user rules still before the catch-all" jq -e --slurpfile o "$tmp/in-0.json" \
    '.routing.rules == [.routing.rules[0], .routing.rules[1]] + $o[0].routing.rules[:-1] + ['"$OWN"']
        + [.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))] + [$o[0].routing.rules[-1]]' "$tmp/ui.json"
_t "$tmp/in-0.json" "$tmp/one.json" '[{"ip":"203.0.113.0/24","to":"direct"},{"domain":"rare.example","to":"direct"}]'
assert_eq "false" "$(jq '[.routing.rules[].inboundTag[]?] | any(. == "gatygo-own")' "$tmp/one.json")" "all the rules to one direction: no rule for the statuses"
U3='[{"ip":"203.0.113.0/24","to":"proxy"},{"ip":"198.51.100.0/24","to":"direct"},{"ip":"192.0.2.0/24","to":"proxy"}]'
_t "$tmp/in-0.json" "$tmp/u3.json" "$U3"
assert_eq '["203.0.113.0/24","198.51.100.0/24","192.0.2.0/24"]' "$(_mine_f "$tmp/u3.json" '.ip[0]')" "an equal mask keeps the order of the settings"
# no catch-all under IPIfNonMatch: the domain rules wait for the second pass, the address rules after them, all last
_t "$tmp/nc-in.json" "$tmp/nci.json" "$URI"
assert_eq '[["0.0.0.0/0","::/0"],["198.51.100.7"],["203.0.113.0/24"],["0.0.0.0/0"],["2001:db8::/32"]]' "$(_mine_f "$tmp/nci.json" '.ip')" \
    "no catch-all with IPIfNonMatch: the domain rule takes any address, the address rules their own"
assert_exit 0 "no catch-all: domain and address rules at the end" jq -e --slurpfile o "$tmp/nc-in.json" \
    '.routing.rules[2:] == $o[0].routing.rules + ['"$OWN2"'] + [.routing.rules[] | select((.ruleTag // "") | startswith("gatygo-rule-"))]' "$tmp/nci.json"
assert_exit 0 "xray run -test accepts it (no catch-all, address rules)" xray run -test -c "$tmp/nci.json"

# --- block rules: right after our own, to a blackhole of our own, last among the outbounds
UB='[{"domain":"video.example.com","to":"block"},{"ip":"198.51.100.0/24","to":"block"},{"domain":"sub.video.example.com","to":"block"},{"domain":"rare.example","to":"direct"}]'
_t "$tmp/in-0.json" "$tmp/ub.json" "$UB"
assert_exit 0 "xray run -test accepts block rules" xray run -test -c "$tmp/ub.json"
assert_eq '{"tag":"gatygo-block","protocol":"blackhole"}' "$(jq -c '.outbounds[-1]' "$tmp/ub.json")" "our blackhole is the last outbound"
assert_eq "gatygo-dns-out" "$(jq -r '.outbounds[-2].tag' "$tmp/ub.json")" "after gatygo-dns-out"
assert_eq "$(jq -r '.outbounds[0].tag' "$tmp/in-0.json")" "$(jq -r '.outbounds[0].tag' "$tmp/ub.json")" "the first outbound (xray's default) stays first"
assert_eq '[["domain:sub.video.example.com"],["domain:video.example.com"],["198.51.100.0/24"]]' \
    "$(jq -c '[.routing.rules[2:5][] | (.domain // .ip)]' "$tmp/ub.json")" "blocks right after dns-in and api: domains more specific first, then addresses"
assert_eq '["gatygo-block","gatygo-block","gatygo-block"]' "$(jq -c '[.routing.rules[2:5][] | .outboundTag]' "$tmp/ub.json")" "to our blackhole"
assert_eq '["tproxy","check"]' "$(jq -c '.routing.rules[2].inboundTag' "$tmp/ub.json")" "the LAN and the services check only"
assert_eq '["gatygo-rule-1","gatygo-rule-2","gatygo-rule-3","gatygo-rule-4"]' "$(_mine_f "$tmp/ub.json" '.ruleTag')" "one numbering, blocks first"
assert_exit 0 "the provider's rules follow, then the other user rule, then the catch-all" jq -e --slurpfile o "$tmp/in-0.json" \
    '.routing.rules[5:] == $o[0].routing.rules[:-1] + ['"$OWN"'] + [.routing.rules[] | select(.ruleTag == "gatygo-rule-4")] + [$o[0].routing.rules[-1]]' "$tmp/ub.json"
_t "$tmp/in-0.json" "$tmp/nb.json" "$UR"
assert_eq "0" "$(jq '[.outbounds[] | select(.tag | startswith("gatygo-block"))] | length' "$tmp/nb.json")" "no block rule: no blackhole of ours"
_t "$tmp/nc-in.json" "$tmp/ncb.json" "$UB"
assert_eq '["tproxy","check"] ["tproxy","check","gatygo-late"] ["tproxy","check"]' "$(jq -r '[.routing.rules[2,4].inboundTag | tojson] | join(" ")' "$tmp/ncb.json") $(jq -c '.routing.rules[4].inboundTag' "$tmp/ub.json")" \
    "no catch-all with IPIfNonMatch: an address block answers the statuses' question about the second pass"
_t "$tmp/nc-in.json" "$tmp/nca.json" '[{"ip":"198.51.100.0/24","to":"block"}]'
assert_eq '["tproxy","check"]' "$(jq -c '.routing.rules[2].inboundTag' "$tmp/nca.json")" "no domain block: nobody asks"
assert_eq 'null' "$(jq -c '.routing.rules[2].ip' "$tmp/ncb.json")" "no catch-all with IPIfNonMatch: a domain block takes no address condition"
assert_exit 0 "xray run -test accepts it (no catch-all)" xray run -test -c "$tmp/ncb.json"
assert_exit 0 "no catch-all: blocks first, the provider's rules, the other user rule last" jq -e --slurpfile o "$tmp/nc-in.json" \
    '.routing.rules[2:5] == [.routing.rules[] | select(.outboundTag == "gatygo-block")]
        and .routing.rules[5:] == $o[0].routing.rules + ['"$OWN2"'] + [.routing.rules[] | select(.ruleTag == "gatygo-rule-4")]' "$tmp/ncb.json"
jq '.routing.domainStrategy = "AsIs"' "$tmp/in-0.json" > "$tmp/as-in.json"
_t "$tmp/as-in.json" "$tmp/asb.json" "$UB"
assert_exit 0 "AsIs: blocks first, the provider's rules, the other user rule, the catch-all" jq -e --slurpfile o "$tmp/as-in.json" \
    '.routing.rules[2:5] == [.routing.rules[] | select(.outboundTag == "gatygo-block")]
        and .routing.rules[5:] == $o[0].routing.rules[:-1] + ['"$OWN"'] + [.routing.rules[] | select(.ruleTag == "gatygo-rule-4")] + [$o[0].routing.rules[-1]]' "$tmp/asb.json"
jq '.outbounds += [{"tag":"gatygo-block","protocol":"freedom"}]' "$tmp/in-0.json" > "$tmp/tk-in.json"
_t "$tmp/tk-in.json" "$tmp/tk.json" "$UB"
assert_eq "gatygo-block-2 gatygo-block-2" "$(jq -r '"\(.outbounds[-1].tag) \(.routing.rules[2].outboundTag)"' "$tmp/tk.json")" "a tag the subscription has is not reused"
assert_exit 0 "xray run -test accepts it (tag taken)" xray run -test -c "$tmp/tk.json"
jq '.routing.domainStrategy = "IPOnDemand"' "$tmp/in-0.json" > "$tmp/od-in.json"
_t "$tmp/od-in.json" "$tmp/od.json" "$UB"
assert_exit 0 "xray run -test accepts it (IPOnDemand)" xray run -test -c "$tmp/od.json"

# --- the provider's own dns-out and api: gatygo's names never clash with an outbound of its
jq '.outbounds += [{"tag":"dns-out","protocol":"dns"},{"tag":"api","protocol":"freedom"},{"tag":"gatygo-dns-out","protocol":"freedom"}]
    | .routing.rules = [{"type":"field","port":"53","outboundTag":"dns-out"}] + .routing.rules' "$tmp/in-0.json" > "$tmp/pt-in.json"
gatygo_transform "$tmp/pt-in.json" "$tmp/pt.json" 12345 5353 255 warning 10808 s3cret
assert_eq "0" "$?" "transform succeeds with the provider's dns-out and api"
assert_exit 0 "every outbound tag is unique" jq -e '[.outbounds[].tag] | length == (unique | length)' "$tmp/pt.json"
assert_eq '{"tag":"gatygo-dns-out-2","protocol":"dns"}' "$(jq -c '.outbounds[-1]' "$tmp/pt.json")" "our DNS outbound takes the first free name"
assert_eq '{"type":"field","inboundTag":["dns-in"],"outboundTag":"gatygo-dns-out-2"}' "$(jq -c '.routing.rules[0]' "$tmp/pt.json")" "dns-in goes to it"
assert_eq "gatygo-api gatygo-api" "$(jq -r '"\(.api.tag) \(.routing.rules[1].outboundTag)"' "$tmp/pt.json")" "the API service and its rule use our own name"
assert_eq '{"type":"field","port":"53","outboundTag":"dns-out"}' "$(jq -c '.routing.rules[2]' "$tmp/pt.json")" "the provider's port 53 rule is untouched"
assert_exit 0 "xray run -test accepts it (the provider's dns-out and api)" xray run -test -c "$tmp/pt.json"
jq '.outbounds += [{"tag":"gatygo-api","protocol":"freedom"}]' "$tmp/in-0.json" > "$tmp/pa-in.json"
gatygo_transform "$tmp/pa-in.json" "$tmp/pa.json" 12345 5353 255 warning 10808 s3cret
assert_eq "gatygo-api-2 gatygo-api-2" "$(jq -r '"\(.api.tag) \(.routing.rules[1].outboundTag)"' "$tmp/pa.json")" "gatygo-api taken: the next free name"
assert_exit 0 "xray run -test accepts it (gatygo-api taken)" xray run -test -c "$tmp/pa.json"

# --- a freedom outbound without a tag is nowhere to send a rule: the next one with a tag
jq '.outbounds = [.outbounds[0], {protocol: "freedom"}] + .outbounds[1:]' "$tmp/in-0.json" > "$tmp/ntg-in.json"
_t "$tmp/ntg-in.json" "$tmp/ntg.json"
assert_eq "direct" "$(jq -r '.routing.rules[] | select(.domain == ["domain:rare.example"]) | .outboundTag' "$tmp/ntg.json")" "a direct rule goes to the first freedom outbound with a tag"
assert_exit 0 "xray run -test accepts it (a freedom outbound without a tag)" xray run -test -c "$tmp/ntg.json"

# --- the routing is one of gatygo's making (lib/routing.sh): the same order
gatygo_transform "$tmp/in-0.json" "$tmp/uf.json" 12345 5353 255 warning 10808 s3cret "$UB" 1
assert_eq "$(jq -c .routing.rules "$tmp/ub.json")" "$(jq -c .routing.rules "$tmp/uf.json")" "made by gatygo: blocks, the routing, the other user rule, the catch-all"
gatygo_transform "$tmp/in-0.json" "$tmp/uf0.json" 12345 5353 255 warning 10808 s3cret "$UB" 0
assert_eq "$(sha256sum < "$tmp/ub.json")" "$(sha256sum < "$tmp/uf0.json")" "0 is the default"

gatygo_transform "$tmp/in-0.json" "$tmp/none-a.json" 12345 5353 255 warning 10808 s3cret '[]'
gatygo_transform "$tmp/in-0.json" "$tmp/none-b.json" 12345 5353 255 warning 10808 s3cret
assert_eq "$(sha256sum < "$tmp/none-b.json")" "$(sha256sum < "$tmp/none-a.json")" "no user rules: the same bytes as without them"
assert_eq "$(sha256sum < "$tmp/out-0.json")" "$(sha256sum < "$tmp/none-b.json")" "and as before user rules existed"
assert_exit 1 "bad user rules are rejected" gatygo_transform "$tmp/in-0.json" "$tmp/bad-ur.json" 12345 5353 255 warning 10808 s3cret 'not json'
assert_exit 1 "OUT is not created on bad user rules" test -e "$tmp/bad-ur.json"

rm -rf "$tmp"
report
