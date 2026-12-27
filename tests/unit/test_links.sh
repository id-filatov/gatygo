#!/bin/sh
. "$(dirname "$0")/../lib.sh"
. "$GATYGO_LIB/subscription.sh"
. "$GATYGO_LIB/transform.sh"
. "$GATYGO_LIB/dns.sh"
. "$GATYGO_LIB/ping.sh"
tmp=$(mktemp -d)
U=11111111-2222-4333-8444-555555555555
PBK=TaZ1t7htFxYjbxXzkFQz_vdueb-SBrgL_-SEcvgMdEw
R="security=reality&sni=n.example&fp=firefox&pbk=$PBK&sid=ab12&spx=%2F"
PIN=$(printf 'ab%.0s' $(seq 32))

# _links TEXT — TEXT's links in $tmp/body and $tmp/links.json; exit as gatygo_sub_links
_links() { printf '%s' "$1" > "$tmp/in"; gatygo_sub_links "$tmp/in" "$tmp"; }
_get() { jq -r "$1" "$tmp/body"; }
_left() { jq -r '"\(.skipped) \(.insecure)"' "$tmp/links.json"; }

# --- what the settings take as a key
for _k in "vless://$U@h.example:443?type=tcp#a" "hysteria2://p@h.example" "hy2://p@h.example#My 🇩🇪 server" "trojan://p@h.example:443" \
    "vmess://eyJhIjoxfQ==#a b" "ss://YTpi@h.example:1" "ss://YTpiQGg6MQ"; do
    assert_exit 0 "a key: $_k" gatygo_is_key "$_k"
done
for _k in "https://a@b" "tuic://p@h.example:443" "trojan://p" "vmess://" "ss://a b" "ssconf://h.example/k" "vless://$U" "vless://a b@h.example" "vless://$U@h#a
b" ""; do assert_exit 1 "no key: $_k" gatygo_is_key "$_k"; done

# --- every kind of link gives a config xray accepts, after the router's own transform too
_xray() { # MESSAGE LINK
    if ! _links "$2"; then _t_bad "$1: not taken"; return; fi
    jq '.[0]' "$tmp/body" > "$tmp/one.json"
    gatygo_transform "$tmp/one.json" "$tmp/x.json" 12345 5353 255 warning 10808 pass 2>/dev/null
    _out=$(xray run -test -c "$tmp/x.json" 2>&1) && _t_ok || _t_bad "$1: $(printf '%s' "$_out" | tail -n 1)"
}
_xray "vless, tcp, reality, vision" "vless://$U@h.example:443?encryption=none&flow=xtls-rprx-vision&type=tcp&$R#A"
assert_eq "A h.example 443 $U xtls-rprx-vision n.example firefox $PBK ab12 /" \
    "$(_get '.[0] | [.remarks, (.outbounds[0] | (.settings.vnext[0] | .address, .port, (.users[0] | .id, .flow)), (.streamSettings.realitySettings | .serverName, .fingerprint, .publicKey, .shortId, .spiderX))] | join(" ")')" "its values"
_xray "vless, xhttp, reality" "vless://$U@h.example:443?type=xhttp&path=%2Fx%3Fa&mode=packet-up&extra=%7B%22xPaddingBytes%22%3A%22100-200%22%7D&$R#A"
assert_eq "/x?a packet-up 100-200" "$(_get '.[0].outbounds[0].streamSettings.xhttpSettings | "\(.path) \(.mode) \(.extra.xPaddingBytes)"')" "xhttp: path, mode, extra"
_xray "vless, splithttp is xhttp" "vless://$U@h.example:443?type=splithttp&security=tls#A"
_xray "vless, grpc, reality" "vless://$U@h.example:443?type=grpc&serviceName=a%2Fb&mode=multi&$R#A"
assert_eq "a/b true" "$(_get '.[0].outbounds[0].streamSettings.grpcSettings | "\(.serviceName) \(.multiMode)"')" "grpc: service, multi"
_xray "vless, ws, tls" "vless://$U@192.0.2.7:443?type=ws&path=%2Fw&host=cdn.example&security=tls&alpn=h2%2Chttp%2F1.1#A"
assert_eq "cdn.example chrome h2,http/1.1 /w cdn.example" "$(_get '.[0].outbounds[0].streamSettings | "\(.tlsSettings | "\(.serverName) \(.fingerprint) \(.alpn | join(","))") \(.wsSettings | "\(.path) \(.host)")"')" "ws: no sni, the host is the name"
_xray "vless, httpupgrade, tls" "vless://$U@h.example:443?type=httpupgrade&path=%2Fw&security=tls#A"
_xray "vless, tcp with an http header" "vless://$U@h.example:80?type=tcp&headerType=http&host=a.example&path=%2F#A"
_xray "vless, a fragment in fm" "vless://$U@h.example:443?type=tcp&fm=%7B%22tcp%22%3A%5B%7B%22type%22%3A%22fragment%22%2C%22settings%22%3A%7B%22packets%22%3A%22tlshello%22%2C%22length%22%3A%22100-200%22%2C%22delay%22%3A%2210-20%22%7D%7D%5D%7D&$R#A"
assert_eq "fragment" "$(_get '.[0].outbounds[0].streamSettings.finalmask.tcp[0].type')" "fm goes to finalmask"
_xray "vless, a pinned certificate" "vless://$U@h.example:443?type=tcp&security=tls&allowInsecure=1&pcs=$PIN#A"
_xray "hysteria2" "hysteria2://p%40ss@h.example/?sni=n.example#A"
assert_eq "h.example 443 p@ss n.example h3" "$(_get '.[0].outbounds[0] | "\(.settings.address) \(.settings.port) \(.streamSettings | "\(.hysteriaSettings.auth) \(.tlsSettings.serverName) \(.tlsSettings.alpn[0])")"')" "hysteria2: its values, port 443 when there is none"
_xray "hy2: IPv6, several ports, obfs, a pin" "hy2://user:pw@[2001:db8::1]:8443,5000-6000/?insecure=1&obfs=salamander&obfs-password=s3&pinSHA256=$(printf 'AB:%.0s' $(seq 31))AB#A"
assert_eq "2001:db8::1 8443 user:pw salamander s3 $PIN" "$(_get '.[0].outbounds[0] | "\(.settings.address) \(.settings.port) \(.streamSettings | "\(.hysteriaSettings.auth) \(.finalmask.udp[0] | "\(.type) \(.settings.password)") \(.tlsSettings.pinnedPeerCertSha256)")"')" "its values"

# trojan
_xray "trojan, tls when it does not say" "trojan://p%40s%3As@h.example:8443?sni=n.example#A"
assert_eq "h.example 8443 p@s:s tls n.example chrome" "$(_get '.[0].outbounds[0] | "\(.settings | "\(.address) \(.port) \(.password)") \(.streamSettings | "\(.security) \(.tlsSettings | "\(.serverName) \(.fingerprint)")")"')" "its values"
_xray "trojan, ws" "trojan://p@h.example?type=ws&path=%2Fw&host=cdn.example&security=tls#A"
_xray "trojan, grpc, reality" "trojan://p@h.example:443?type=grpc&serviceName=s&$R#A"
assert_eq "reality" "$(_get '.[0].outbounds[0].streamSettings.security')" "trojan keeps reality"
_xray "trojan, a pinned certificate" "trojan://p@h.example:443?allowInsecure=1&pcs=$PIN#A"

# ss: SIP002 with base64 or plain user info, and the older form
_ss() { _get '.[0] | "\(.remarks) \(.outbounds[0].settings | "\(.address) \(.port) \(.method) \(.password)")"'; }
_b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
_xray "ss, SIP002" "ss://$(_b64 'chacha20-ietf-poly1305:p>>>???:w@1' | tr '+/' '-_' | tr -d =)@h.example:8388/?outline=1#My%20server"
assert_eq "My server h.example 8388 chacha20-ietf-poly1305 p>>>???:w@1" "$(_ss)" "its values"
_K=$(_b64 1234567890123456)
_xray "ss, 2022, plain user info" "ss://2022-blake3-aes-128-gcm:$(printf '%s' "$_K" | sed 's/=/%3D/g')@[2001:db8::1]:8388#A"
assert_eq "A 2001:db8::1 8388 2022-blake3-aes-128-gcm $_K" "$(_ss)" "its values"
_xray "ss, 2022, a server's and a user's key" "ss://2022-blake3-aes-128-gcm:$_K%3A$_K@h.example:8388#A"
_xray "ss, the older form" "ss://$(_b64 'AES-256-GCM:p%40@/w@h.example:8388')#A"
assert_eq "A h.example 8388 aes-256-gcm p%40@/w" "$(_ss)" "its values, the password as it is"
_xray "ss, ws, tls" "ss://$(_b64 aes-128-gcm:p)@h.example:443?type=ws&security=tls&path=%2Fw#A"

# vmess: v2rayN's JSON in base64, and the plain link
_vm() { _b64 "$(jq -nc --arg id $U "{v: \"2\", ps: \"📍 A\", add: \"h.example\", port: \"443\", id: \$id, aid: \"0\", scy: \"auto\", net: \"tcp\", type: \"none\", host: \"\", path: \"\", tls: \"\"} + $1")"; }
_xray "vmess, tcp" "vmess://$(_vm '{}')"
assert_eq "📍 A h.example 443 $U auto none" "$(_get '.[0] | "\(.remarks) \(.outbounds[0] | "\(.settings | "\(.address) \(.port) \(.id) \(.security)") \(.streamSettings.security)")"')" "its values"
_xray "vmess, ws, tls; numbers, no padding" "vmess://$(_vm '{port: 8443, aid: 0, v: 2, net: "ws", path: "/w?ed=1", host: "cdn.example", tls: "tls", sni: "n.example", alpn: "h2,http/1.1", fp: "firefox", type: null}' | tr -d =)"
assert_eq "8443 /w?ed=1 cdn.example n.example firefox 2" "$(_get '.[0].outbounds[0] | "\(.settings.port) \(.streamSettings | "\(.wsSettings | "\(.path) \(.host)") \(.tlsSettings | "\(.serverName) \(.fingerprint) \(.alpn | length)")")"')" "its values"
_xray "vmess, grpc" "vmess://$(_vm '{net: "grpc", type: "multi", path: "svc", host: "au.example", tls: "tls"}')"
assert_eq "svc au.example true" "$(_get '.[0].outbounds[0].streamSettings.grpcSettings | "\(.serviceName) \(.authority) \(.multiMode)"')" "grpc: path, host and type are its settings"
_xray "vmess, xhttp" "vmess://$(_vm '{net: "xhttp", type: "packet-up", path: "/x", tls: "tls"}')"
assert_eq "/x packet-up" "$(_get '.[0].outbounds[0].streamSettings.xhttpSettings | "\(.path) \(.mode)"')" "xhttp: type is the mode"
_xray "vmess, xhttp without a mode" "vmess://$(_vm '{net: "xhttp"}')"
_xray "vmess, tcp with an http header, IPv6" "vmess://$(_vm '{add: "2001:db8::1", type: "http", host: "a.example", path: "/"}')"
assert_eq "2001:db8::1 http" "$(_get '.[0].outbounds[0] | "\(.settings.address) \(.streamSettings.tcpSettings.header.type)"')" "its values"
_xray "vmess, a plain link" "vmess://$U@h.example:443?encryption=aes-128-gcm&type=ws&security=tls#A"
assert_eq "$U aes-128-gcm" "$(_get '.[0].outbounds[0].settings | "\(.id) \(.security)"')" "its values"
_links "vmess://$(_vm '{ps: "Old", aid: "64"}')
vmess://$(_vm '{net: "h2"}')
vmess://$(_vm '{net: "kcp"}')
vmess://$(_vm '{tls: "tls", insecure: "1"}')
vmess://$(_vm '{add: "h$x"}')
vmess://$(_vm '{port: "x"}')
vmess://$(_b64 '[1]')
vmess://nonsense
ss://$(_b64 aes-256-cfb:p)@h.example:8388
ss://$(_b64 aes-128-gcm:p)@h.example:8388?plugin=obfs-local%3Bobfs%3Dhttp
ss://$(_b64 aes-128-gcm)@h.example:8388
ss://nonsense
trojan://@h.example:443
trojan://p@h.example:443?insecure=1
vmess://$(_vm '{ps: "Ends soon", add: "127.0.0.1", port: 1}')
trojan://p@h.example:443?allowInsecure=0#T
ss://$(_b64 aes-128-gcm:p)@h.example:8388?insecure=1#S
vmess://$(_vm '{ps: "V", insecure: "1"}')"
assert_eq "T S V" "$(_get 'map(.remarks) | join(" ")')" "vmess, ss, trojan: the ones gatygo can use, a certificate matters with TLS alone"
assert_eq "14 2" "$(_left)" "the rest is counted"
assert_eq "Ends soon" "$(jq -r '.messages | join("|")' "$tmp/links.json")" "a message in vmess's form"

# --- the routing of a link: the local network direct, the rest through the server
_xray "routing" "hysteria2://p@h.example#A"
assert_eq '["direct","proxy"]' "$(_get '.[0].routing.rules | map(.outboundTag) | tojson')" "local addresses direct, then everything to the server"
assert_eq "h.example" "$(gatygo_relay_hosts "$tmp/x.json")" "a hysteria2 server's name is looked up outside the tunnel"

# --- names
_links "vless://$U@h.example:443?type=tcp#%F0%9F%93%8D%20One
vless://$U@h.example:444?type=tcp#📍 One
vless://$U@h.example:445?type=tcp#📍 One (2)
vless://$U@h.example:446?type=tcp
vless://$U@h.example:447?type=tcp#50%"
assert_eq "📍 One|📍 One (2)|📍 One (2) (2)|h.example:446|50%" "$(_get 'map(.remarks) | join("|")')" "names: decoded or not, each its own, the address for none"

# --- the forms a list comes in
_list="vless://$U@a.example:443?type=tcp#A\r\nhy2://p>>>???@b.example#B\r\n"
_b=$(printf "$_list" | base64 | tr -d '\n')
for _f in "$_list" "$_b" "$(printf '%s' "$_b" | tr '+/' '-_' | tr -d =)" "$(printf '%s' "$_b" | fold -w 20)"; do
    _links "$(printf '%b' "$_f")"
    assert_eq "A" "$(_get '.[0].remarks')" "a list as $(printf '%.12s' "$_f")..."
done

# --- what is left out, and the provider's messages in the list
_links "vless://$U@192.0.2.0:1?type=tcp#Ends%20soon
vless://$U@a.example:443?type=tcp#A
hysteria2://p@b.example?insecure=1#B
vless://$U@c.example:443?type=ws&security=tls&allowInsecure=1#C
vless://$U@d.example:443?type=tcp&allowInsecure=1&$R#D
tuic://p@e.example:443#E
vless://$U@f.example:443?type=tcp&flow=xtls-rprx-direct#F
vless://$U@g.example:443?type=kcp#G
vless://$U@h.example:443?type=tcp&security=reality#H
hy2://p@i.example?obfs=gecko#I
vless://$U@j.example:4x3?type=tcp#J
vless://$U@k'\$.example:443?type=tcp#K
not a link"
assert_eq "A D" "$(_get 'map(.remarks) | join(" ")')" "the links gatygo can use"
assert_eq "9 2" "$(_left)" "the rest is counted, a certificate nobody checks apart"
assert_eq "Ends soon" "$(jq -r '.messages | join("|")' "$tmp/links.json")" "a link to no server is a message"
_links "vless://$U@192.0.2.0:1?type=tcp#Too%20old
vless://$U@0.0.0.0:443?type=tcp#Update"
assert_eq "none Too old / Update" "$(gatygo_sub_kind "$tmp/body" 9.9.9.9) $(gatygo_sub_told "$tmp/body")" "nothing but messages: the list is one"
assert_exit 1 "no link gatygo can use" _links "tuic://p@e.example:443#E"
assert_exit 1 "no links" _links "<html>https</html>"
assert_exit 1 "an empty answer" _links ""

# --- the provider's routing among the links: no server, nothing left out
_routing() { jq -r '.routing | "\(.url)|\(.line)"' "$tmp/links.json"; }
_rb=$(_b64 '{"DirectSites":["a.example"]}')
_links "vless://$U@a.example:443?type=tcp#A
app://routing/onadd/$_rb
://routing/add/second
://autorouting/onadd/https://conf.example/r.json
app://autorouting/add/https://conf.example/second"
assert_eq "A 0 0 ://autorouting/onadd/https://conf.example/r.json|app://routing/onadd/$_rb" "$(_get 'map(.remarks) | join(" ")') $(_left) $(_routing)" "the first of each kind"
_links "$(_b64 "://routing/onadd/https://conf.example/r.json
vless://$U@a.example:443?type=tcp#A://routing/onadd/x
$_rb")"
assert_eq "0 0 ://routing/onadd/https://conf.example/r.json|$_rb" "$(_left) $(_routing)" "a link in a routing line; bare base64; a server's name is no such line"
_links "vless://$U@a.example:443?type=tcp#A
app://routing/off
://routing/add/$_rb"
assert_eq "|app://routing/off" "$(_routing)" "off"
_links "vless://$U@a.example:443?type=tcp#A
bm90IGpzb24=
#announce: x"
assert_eq "0 0 |" "$(_left) $(_routing)" "none"
assert_exit 1 "routing alone is no subscription" _links "://routing/add/$_rb"

# --- a hysteria2 server has no TCP port to time
curl() { echo "0 0.05"; }
_links "vless://$U@192.0.2.7:443?type=tcp#A
hy2://p@192.0.2.8#B"
assert_eq '[{"remarks":"A","ms":50}]' "$(gatygo_ping_run "$tmp/body")" "the response time: hysteria2 is left out"
unset -f curl

rm -rf "$tmp"
report
