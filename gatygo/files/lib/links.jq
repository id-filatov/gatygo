# Turn share links (one key, or the list a subscription may be: plain text or base64) into the
# Xray JSON list the rest of gatygo works with: one profile for every link.
#   jq -Rs -L LIB -f links.jq FILE  ->  {profiles, messages, skipped, insecure, routing}
# messages: the names of the links that point at no server, which is how a provider writes to the
# user in such a list; when there is nothing but them, they are the profiles. skipped: how many links
# gatygo cannot use; insecure: how many of these want a certificate nobody checks, which xray no
# longer does. routing: the first line with a routing record for the apps, and the first with the
# address of one, "" for none (gatygo_routing_sent reads them). No regex here: OpenWrt's jq has none.
#
# vless, vmess, trojan: github.com/XTLS/Xray-core/discussions/716; vmess in base64: v2rayN; ss:
# shadowsocks.org, SIP002, and the older form, all of it in base64; hysteria2: v2.hysteria.network,
# URI Scheme.

# local_ranges, own_dns_servers, json, b64, only
include "profile";

# %XX decoded; a text that is no escaped one stays as it is. @urid breaks what is not ASCII, and names
# often come half escaped: that is escaped first.
def unescape: . as $raw
  | if contains("%") then (explode | map([.] | implode as $c | if .[0] > 127 then $c | @uri else $c end) | join("")) as $e
      | try ($e | @urid) catch $raw
    else . end;
def filled: . != null and . != "";
# an object without its empty values
def compact: with_entries(select(.value | filled));

# "key=value&key=value", the first of a repeated key
def query:
  split("&") | reverse | map(split("=") | select(.[0] != "") | {(.[0]): (.[1:] | join("=") | unescape)}) | add // {};

# "host", "host:port", "[v6]:port", hysteria2's "host:port,from-to" (the first port): {host, port},
# or nothing. The host goes to dnsmasq's settings: no character that a name or an address has not.
def hostport:
  (if startswith("[") then (.[1:] | split("]")) else split(":") | [.[0], (.[1:] | map(":" + .) | join(""))] end) as $h
  | ($h[1] // "") as $p
  | {host: $h[0],
     port: (if $p == "" then 443 else $p | ltrimstr(":") | split(",")[0] | split("-")[0] | select(only("0123456789")) | tonumber end)}
  | select((.host | only("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")) and (.host | startswith("-") | not) and .port <= 65535);

# v2rayN's vmess: the settings as JSON, under names of its own
def vmess_json:
  json | select(type == "object") | with_entries(select(.value != null) | .value |= tostring)
  | {scheme: "vmess", user: (.id // ""), name: (.ps // ""),
     q: (. + {type: .net, headerType: .type, security: .tls, encryption: .scy, serviceName: .path,
              authority: (.authority // .host), mode: (.mode // .type | if . == "none" then null else . end)})}
    + ((.add // "" | if contains(":") and (startswith("[") | not) then "[\(.)]" else . end) + ":" + (.port // "") | hostport);

def link:
  (split("#")) as $f | ($f[0] | split("?")) as $q | ($q[0] | split("://")) as $s
  | ($s[0] | ascii_downcase) as $scheme | ($s[1:] | join("://")) as $rest
  | (if $scheme == "vmess" and ($rest | contains("@") | not) then $rest | b64 | vmess_json
     else
       ($scheme == "ss" and ($rest | contains("@") | not)) as $old
       | ($rest | if $old then rtrimstr("/") | b64 else . end | split("@")) as $a
       | {$scheme, user: ($a[:-1] | join("@") | if $old then . else unescape end
            | if $scheme == "ss" and (contains(":") | not) then b64 else . end),
          q: ($q[1:] | join("?") | query), name: ($f[1:] | join("#") | unescape)}
         + ($a[-1] // "" | split("/")[0] | hostport)
     end)
  | .name |= (explode | map(if . < 32 or . == 127 then 32 else . end) | implode | ltrimstr(" ") | rtrimstr(" "))
  # hysteria2 is always TLS, trojan when the link does not say
  | if (.scheme | IN("hysteria2", "hy2")) or (.scheme == "trojan" and (.q.security | filled | not)) then .q.security = "tls" else . end;

def message:
  .port <= 1 or .user == "00000000-0000-0000-0000-000000000000"
  or (.host | startswith("127.") or IN("0.0.0.0", "::", "::1", "localhost"));

def unchecked: [.q.insecure, .q.allowInsecure] | any(IN("1", "true"));

def transport:
  .q as $q
  | ($q.type // "" | if . == "" or . == "raw" then "tcp" elif . == "splithttp" then "xhttp" else . end) as $net
  | {path: ($q.path // "/"), host: $q.host} as $http
  | if $net == "tcp" then
      {network: "tcp"} + (if $q.headerType == "http" then
        {tcpSettings: {header: {type: "http", request: ({path: [$http.path]}
          + (if $q.host | filled then {headers: {Host: ($q.host | split(","))}} else {} end))}}} else {} end)
    elif $net == "ws" then {network: "ws", wsSettings: ($http | compact)}
    elif $net == "httpupgrade" then {network: "httpupgrade", httpupgradeSettings: ($http | compact)}
    elif $net == "xhttp" then
      {network: "xhttp", xhttpSettings: ($http + {mode: $q.mode, extra: ($q.extra // "" | json)} | compact)}
    elif $net == "grpc" then
      {network: "grpc", grpcSettings: ({serviceName: $q.serviceName, authority: $q.authority, multiMode: ($q.mode == "multi")} | compact)}
    else empty end;

# the certificate: a name to expect, or its fingerprint
def tls($pin):
  .q as $q
  | {serverName: ([$q.sni, $q.host, .host] | map(select(filled)) | first), fingerprint: $q.fp,
     alpn: ($q.alpn // "" | split(",") | if . == [] then null else . end), echConfigList: $q.ech,
     pinnedPeerCertSha256: $pin, verifyPeerCertByName: $q.vcn} | compact;

def finalmask: .q.fm // "" | json | if type == "object" then {finalmask: .} else {} end;

# the transport and what protects it; nothing for one gatygo cannot use
def stream:
  .q as $q
  | (if $q.security // "" | IN("", "none") then {security: "none"}
     elif $q.security == "tls" then {security: "tls", tlsSettings: (tls($q.pcs) | .fingerprint //= "chrome")}
     elif $q.security == "reality" and ($q.pbk | filled) then
       {security: "reality", realitySettings: ({serverName: ([$q.sni, .host] | map(select(filled)) | first),
         fingerprint: ([$q.fp, "chrome"] | map(select(filled)) | first), publicKey: $q.pbk, shortId: $q.sid,
         spiderX: $q.spx, mldsa65Verify: $q.pqv} | compact)}
     else empty end) as $security
  | transport + $security + finalmask;

# the outbound of a link; nothing for one gatygo cannot use
def vless:
  .q as $q
  | select((.user | filled) and ($q.flow // "" | IN("", "xtls-rprx-vision", "xtls-rprx-vision-udp443")))
  | {tag: "proxy", protocol: "vless",
     settings: {vnext: [{address: .host, port, users: [{id: .user, encryption: ([$q.encryption, "none"] | map(select(filled)) | first), flow: ($q.flow // "")}]}]},
     streamSettings: stream};

# alterId above 0 is the old handshake, which xray no longer has
def vmess:
  select((.user | filled) and (.q.aid // "" | IN("", "0")))
  | {tag: "proxy", protocol: "vmess",
     settings: {address: .host, port, id: .user,
       security: (.q.encryption // "" | if IN("aes-128-gcm", "chacha20-poly1305", "none", "zero") then . else "auto" end)},
     streamSettings: stream};

def trojan:
  select(.user | filled)
  | {tag: "proxy", protocol: "trojan", settings: {address: .host, port, password: .user}, streamSettings: stream};

# the ciphers xray has; no plugins
def ss:
  (.user | split(":")) as $u | ($u[0] // "" | ascii_downcase) as $method | ($u[1:] | join(":")) as $password
  | select(($password | filled) and (.q.plugin | filled | not)
      and ($method | IN("aes-128-gcm", "aes-256-gcm", "chacha20-poly1305", "chacha20-ietf-poly1305", "xchacha20-poly1305",
        "xchacha20-ietf-poly1305", "2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm", "2022-blake3-chacha20-poly1305")))
  | {tag: "proxy", protocol: "shadowsocks", settings: {address: .host, port, $method, $password}, streamSettings: stream};

def hysteria:
  .q as $q
  | (finalmask.finalmask // {}) as $fm
  | ($q.obfs // "" | if IN("", "none") then [] elif . == "salamander" then [{type: "salamander", settings: {password: ($q["obfs-password"] // "")}}] else empty end) as $obfs
  | {tag: "proxy", protocol: "hysteria", settings: {version: 2, address: .host, port},
     streamSettings: ({network: "hysteria", security: "tls",
       tlsSettings: (tls($q.pinSHA256 // "" | ascii_downcase | split(":") | join("")) | del(.fingerprint) | .alpn //= ["h3"]),
       hysteriaSettings: {version: 2, auth: .user}}
       + ($fm + (if $obfs == [] then {} else {udp: $obfs} end) | if . == {} then {} else {finalmask: .} end))};

# everything through the server but the local network: a link brings no rules. The names are looked
# up through the server too.
def profile($out):
  {remarks: .name,
   dns: {servers: own_dns_servers, queryStrategy: "UseIPv4"},
   outbounds: [$out, {tag: "direct", protocol: "freedom"}],
   routing: {domainStrategy: "AsIs", rules: [
     {type: "field", ip: local_ranges, outboundTag: "direct"},
     {type: "field", network: "tcp,udp", outboundTag: "proxy"}]}};

# a profile is chosen by its name: every one its own
def own_names:
  reduce .[] as $p ({seen: {}, out: []};
    .seen as $seen
    | (first($p.remarks, (range(2; infinite) | "\($p.remarks) (\(.))") | select($seen[.] | not))) as $n
    | .seen[$n] = true | .out += [$p + {remarks: $n}]) | .out;

# <any scheme>://routing/... or ://autorouting/..., the part after the scheme
def routing_line: split("://") | .[1:] | join("://") | select(startswith("routing/") or startswith("autorouting/"));
def routing_payload: ltrimstr("auto") | ltrimstr("routing/") | if startswith("add/") then .[4:] elif startswith("onadd/") then .[6:] else empty end;

(if contains("://") then . else b64 end)
| [split("\n")[] | rtrimstr("\r") | ltrimstr(" ")]
| (map(select(any(routing_line | routing_payload; startswith("http://") or startswith("https://")))) | first // "") as $url
| (map(select(. != "" and (if contains("://") then any(routing_line; . == "routing/off" or any(routing_payload; startswith("http://") or startswith("https://") | not))
    else (b64 | json | type) == "object" end))) | first // "") as $line
| map(select(contains("://") and (any(routing_line; true) | not)))
| map([link // empty | if .name == "" then .name = "\(.host):\(.port)" else . end] as $l
    | if $l == [] then {skip: 1}
      elif ($l[0].scheme | IN("vless", "vmess", "trojan", "ss", "hysteria2", "hy2") | not) then {skip: 1}
      elif ($l[0] | message) then {message: ($l[0] | profile({tag: "proxy", protocol: "vless", settings: {vnext: [{address: .host, port, users: [{id: .user, encryption: "none"}]}]}}))}
      elif ($l[0] | unchecked and .q.security == "tls" and ([.q.pcs, .q.pinSHA256] | any(filled) | not)) then {skip: 1, insecure: 1}
      else ($l[0] | [if .scheme == "vless" then vless elif .scheme == "vmess" then vmess elif .scheme == "trojan" then trojan
                       elif .scheme == "ss" then ss else hysteria end]) as $o
        | if $o == [] then {skip: 1} else {profile: ($l[0] | profile($o[0]))} end
      end)
| map(.profile // empty) as $servers | map(.message // empty) as $told
| {profiles: ((if $servers == [] then $told else $servers end) | own_names),
   messages: (if $servers == [] then [] else $told | map(.remarks) end),
   routing: {$url, $line},
   skipped: (map(.skip // 0) | add // 0), insecure: (map(.insecure // 0) | add // 0)}
