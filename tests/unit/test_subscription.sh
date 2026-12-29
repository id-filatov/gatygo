#!/bin/sh
. "$(dirname "$0")/../lib.sh"
. "$GATYGO_LIB/subscription.sh"
tmp=$(mktemp -d)
FIX="$FIXTURES/subscription.json"

# --- validate: any array with at least one config that has outbounds
assert_exit 0 "fixture validates" gatygo_sub_validate "$FIX"
printf 'dmxlc3M6Ly8xMjM0QGV4YW1wbGUuY29tOjQ0Mw==' > "$tmp/base64-body.txt"
assert_exit 1 "base64 link list (wrong UA) is rejected" gatygo_sub_validate "$tmp/base64-body.txt"
jq '.[13:]' "$FIX" > "$tmp/singles-only.json"
assert_eq "9" "$(jq length "$tmp/singles-only.json")" "sanity: 9 single-server configs"
assert_exit 0 "array without balancer configs is accepted" gatygo_sub_validate "$tmp/singles-only.json"
printf '[]' > "$tmp/empty.json"
assert_exit 1 "empty array is rejected" gatygo_sub_validate "$tmp/empty.json"
printf '[{"remarks":"x","routing":{"balancers":[{}]}}]' > "$tmp/no-outbounds.json"
assert_exit 1 "config without outbounds is rejected" gatygo_sub_validate "$tmp/no-outbounds.json"
printf '{"remarks":"x","outbounds":[{}]}' > "$tmp/object.json"
assert_exit 1 "single object (not an array) is rejected" gatygo_sub_validate "$tmp/object.json"
_reason=$(gatygo_sub_validate "$tmp/base64-body.txt" 2>&1)
assert_eq "1" "$(printf '%s\n' "$_reason" | grep -c .)" "rejection prints exactly one reason line"
case $_reason in *User-Agent*) _t_bad "the reason sends nobody to a User-Agent setting: $_reason" ;; *) _t_ok ;; esac

# --- what the servers of an answer are: many, one (with its host), or none: a message in their place
_srv() { # FILE REMARKS ADDRESS PORT [ID]: one more profile in FILE
    [ -s "$1" ] || echo '[]' > "$1"
    jq --arg r "$2" --arg a "$3" --argjson p "$4" --arg id "${5:-11111111-2222-4333-8444-555555555555}" \
        '. + [{remarks: $r, outbounds: [{protocol: "vless", settings: {vnext: [{address: $a, port: $p, users: [{id: $id}]}]}}, {protocol: "freedom"}, {protocol: "blackhole"}]}]' \
        "$1" > "$1.t" && mv "$1.t" "$1"
}
export NSLOOKUP_STUB_FILE="$tmp/names"; printf 'one.example.com 192.0.2.10\n' > "$tmp/names"
_kind() { gatygo_sub_kind "$tmp/$1.json" 9.9.9.9; }
assert_eq "many" "$(gatygo_sub_kind "$FIX" 9.9.9.9)" "the fixture: many servers"
_srv "$tmp/k1.json" "A" one.example.com 443; _srv "$tmp/k1.json" "B" one.example.com 443
assert_eq "one" "$(_kind k1)" "two profiles on one server: one"
_srv "$tmp/k1.json" "C" one.example.com 8443
assert_eq "many" "$(_kind k1)" "another port: many"
_srv "$tmp/k2.json" "Not supported" conn.ect 1234; _srv "$tmp/k2.json" "Install it" conn.ect 1234
assert_eq "none" "$(_kind k2)" "a name that does not exist: none"
for _a in '0.0.0.0 1' '0.0.0.0 443' '127.0.0.1 443' 'localhost 443' ':: 443' '192.0.2.7 1' '192.0.2.7 0'; do
    rm -f "$tmp/k3.json"; _srv "$tmp/k3.json" "x" "${_a% *}" "${_a#* }"
    assert_eq "none" "$(_kind k3)" "no server: $_a"
done
rm -f "$tmp/k3.json"; _srv "$tmp/k3.json" "x" 192.0.2.7 443 00000000-0000-0000-0000-000000000000
assert_eq "none" "$(_kind k3)" "the zero id: none"
rm -f "$tmp/k3.json"; _srv "$tmp/k3.json" "x" 192.0.2.7 443
assert_eq "one" "$(_kind k3)" "an address is not asked of the DNS: one"
_srv "$tmp/k3.json" "Ends soon" 0.0.0.0 1
assert_eq "one" "$(_kind k3)" "a message next to a server: one"
printf '[{"remarks":"s","outbounds":[{"protocol":"shadowsocks","settings":{"servers":[{"address":"conn.ect","port":1234}]}}]}]' > "$tmp/k4.json"
assert_eq "none" "$(_kind k4)" "shadowsocks: its servers are looked at"
printf '[{"remarks":"w","outbounds":[{"protocol":"wireguard","settings":{"peers":[{"endpoint":"wg.example:51820"}]}}]}]' > "$tmp/k5.json"
assert_eq "one" "$(_kind k5)" "wireguard: an endpoint is not a name to look up"
printf '[{"remarks":"v","outbounds":[{"protocol":"vless","settings":{"address":"conn.ect","port":1234,"id":"a"}}]}]' > "$tmp/k6.json"
assert_eq "none" "$(_kind k6)" "the short form of vless"
printf '[{"remarks":"d","outbounds":[{"protocol":"freedom"}]}]' > "$tmp/k7.json"
assert_eq "many" "$(_kind k7)" "a profile that names no server at all is no message"
# the DNS did not answer (no NXDOMAIN): nothing is known of the name, the answer is taken
nslookup() { printf ';; connection timed out; no servers could be reached\n'; return 1; }
assert_eq "one" "$(_kind k2)" "the DNS is silent: one, not none"
# a name of the router's own (its hosts file, a dnsmasq entry): the resolver outside does not know it
nslookup() {
    if [ $# -gt 1 ]; then printf "** server can't find %s: NXDOMAIN\n" "$1"; return 1; fi
    printf 'Server:\t\t127.0.0.1\nAddress:\t127.0.0.1:53\n\nName:\t%s\nAddress: 192.0.2.9\n' "$1"
}
assert_eq "one" "$(_kind k2)" "a name only the router itself knows: one"
unset -f nslookup
assert_eq "Not supported / Install it" "$(gatygo_sub_told "$tmp/k2.json")" "the message: the names of the profiles"
jq -n '[range(9) | {remarks: "line \(.)\nnext", outbounds: [{}]}]' > "$tmp/k8.json"
assert_eq "line 0 next / line 1 next / line 2 next / line 3 next / line 4 next" "$(gatygo_sub_told "$tmp/k8.json")" "in one line, five of them at most"
assert_eq '9 "line 0 next" "line 8 next"' "$(gatygo_sub_rows "$tmp/k8.json" | jq -r '"\(length) \(.[0] | tojson) \(.[-1] | tojson)"')" "the rows of a refusal: all of them"
jq -n '[range(300) | {remarks: ("é" * 300), outbounds: [{}]}]' > "$tmp/k9.json"
assert_eq "200 200" "$(gatygo_sub_rows "$tmp/k9.json" | jq -r '"\(length) \(.[0] | length)"')" "within bounds"
echo '<html>' > "$tmp/k9.json"; assert_eq "[]" "$(gatygo_sub_rows "$tmp/k9.json")" "none in a web page"

# --- profiles: everything, balancer configs first
_p=$(gatygo_sub_profiles "$FIX")
assert_eq "22" "$(printf '%s' "$_p" | jq length)" "all 22 configs are listed"
assert_eq "🌐 Auto" "$(printf '%s' "$_p" | jq -r '.[0].remarks')" "first profile is the auto tile"
assert_eq "📍 Juliett" "$(printf '%s' "$_p" | jq -r '.[12].remarks')" "last balancer profile is Juliett"
assert_eq "⬇️ Router profiles" "$(printf '%s' "$_p" | jq -r '.[13].remarks')" "single-server configs follow"
assert_eq "13" "$(printf '%s' "$_p" | jq '[.[] | select(.balanced)] | length')" "13 flagged balanced"
assert_eq "true" "$(printf '%s' "$_p" | jq '[.[:13][] | .balanced] | all')" "the first 13 are the balanced ones"
assert_eq "false" "$(printf '%s' "$_p" | jq '[.[13:][] | .balanced] | any')" "the rest are not"
assert_eq "Best server across all locations" "$(printf '%s' "$_p" | jq -r '.[0].description')" "description from meta.serverDescription"
assert_eq '["balanced","description","remarks"]' "$(printf '%s' "$_p" | jq -c '.[0] | keys')" "profile entries carry remarks, description and balanced"
assert_eq "9" "$(gatygo_sub_profiles "$tmp/singles-only.json" | jq length)" "single-server subscription lists all of them"

# --- select: exact match, balanced
_chosen=$(gatygo_sub_select "$FIX" "📍 Bravo" "$tmp/de.json")
_rc=$?
assert_eq "0" "$_rc" "exact match exits 0"
assert_eq "📍 Bravo" "$_chosen" "exact match prints the remarks"
assert_eq "📍 Bravo" "$(jq -r .remarks "$tmp/de.json")" "OUT holds the matching config"
assert_eq "10" "$(jq '.outbounds | length' "$tmp/de.json")" "Bravo config has 10 outbounds"

# --- select: exact match, single server
_chosen=$(gatygo_sub_select "$FIX" "📍 Bravo | Router" "$tmp/single.json")
_rc=$?
assert_eq "0" "$_rc" "single-server profile is selectable"
assert_eq "📍 Bravo | Router" "$(jq -r .remarks "$tmp/single.json")" "OUT holds the single-server config"

# --- select: unknown profile -> fallback to the first listed, exit 3
_chosen=$(gatygo_sub_select "$FIX" "📍 Missing" "$tmp/fb.json")
_rc=$?
assert_eq "3" "$_rc" "unknown profile exits 3"
assert_eq "🌐 Auto" "$_chosen" "fallback is the first balancer config"
assert_eq "🌐 Auto" "$(jq -r .remarks "$tmp/fb.json")" "OUT holds the fallback config"
_chosen=$(gatygo_sub_select "$tmp/singles-only.json" "🌐 Auto" "$tmp/fb2.json")
_rc=$?
assert_eq "3" "$_rc" "unknown profile in a single-server subscription exits 3"
assert_eq "⬇️ Router profiles" "$_chosen" "fallback is the first config when nothing is balanced"

# --- select: empty profile -> first listed, exit 0
_chosen=$(gatygo_sub_select "$FIX" "" "$tmp/empty-profile.json")
_rc=$?
assert_eq "0" "$_rc" "empty profile exits 0"
assert_eq "🌐 Auto" "$_chosen" "empty profile selects the first balancer config"

# --- select: nothing runnable
_chosen=$(gatygo_sub_select "$tmp/no-outbounds.json" "x" "$tmp/none.json")
_rc=$?
assert_eq "1" "$_rc" "no runnable config exits 1"
assert_exit 1 "OUT is not created when nothing is selectable" test -e "$tmp/none.json"

rm -rf "$tmp"
report
