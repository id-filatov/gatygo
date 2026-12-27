# Turn share links (one key, or the list a subscription may be: plain text or base64) into the
# Xray JSON list the rest of gatygo works with: one profile for every link.
#   jq -Rs -f links.jq FILE  ->  {profiles, messages, skipped, insecure}
# messages: the names of the links that point at no server, which is how a provider writes to the
# user in such a list; when there is nothing but them, they are the profiles. skipped: how many links
# gatygo cannot use; insecure: how many of these want a certificate nobody checks, which xray no
# longer does. No regex here: OpenWrt's jq has none.
#
# vless: github.com/XTLS/Xray-core/discussions/716; hysteria2: v2.hysteria.network, URI Scheme.

# %XX decoded; a text that is no escaped one stays as it is. @urid breaks what is not ASCII, and names
# often come half escaped: that is escaped first.
def unescape: . as $raw
  | if contains("%") then (explode | map([.] | implode as $c | if .[0] > 127 then $c | @uri else $c end) | join("")) as $e
      | try ($e | @urid) catch $raw
    else . end;
def json: try fromjson catch null;
def only($set): length > 0 and ((explode - ($set | explode)) | length) == 0;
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

def link:
  (split("#")) as $f | ($f[0] | split("?")) as $q | ($q[0] | split("://")) as $s
  | ($s[1:] | join("://") | split("@")) as $a
  | {scheme: ($s[0] | ascii_downcase), user: ($a[:-1] | join("@") | unescape),
     q: ($q[1:] | join("?") | query),
     name: ($f[1:] | join("#") | unescape | explode | map(if . < 32 or . == 127 then 32 else . end) | implode | ltrimstr(" ") | rtrimstr(" "))}
    + ($a[-1] // "" | split("/")[0] | hostport);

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

# the outbound of a link; nothing for one gatygo cannot use
def vless:
  .q as $q | . as $l
  | select((.user | filled) and ($q.flow // "" | IN("", "xtls-rprx-vision", "xtls-rprx-vision-udp443")))
  | (if $q.security // "" | IN("", "none") then {security: "none"}
     elif $q.security == "tls" then {security: "tls", tlsSettings: (tls($q.pcs) | .fingerprint //= "chrome")}
     elif $q.security == "reality" and ($q.pbk | filled) then
       {security: "reality", realitySettings: ({serverName: ([$q.sni, .host] | map(select(filled)) | first),
         fingerprint: ([$q.fp, "chrome"] | map(select(filled)) | first), publicKey: $q.pbk, shortId: $q.sid,
         spiderX: $q.spx, mldsa65Verify: $q.pqv} | compact)}
     else empty end) as $security
  | {tag: "proxy", protocol: "vless",
     settings: {vnext: [{address: .host, port, users: [{id: .user, encryption: ([$q.encryption, "none"] | map(select(filled)) | first), flow: ($q.flow // "")}]}]},
     streamSettings: (transport + $security + ($l | finalmask))};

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
   dns: {servers: ["https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"], queryStrategy: "UseIPv4"},
   outbounds: [$out, {tag: "direct", protocol: "freedom"}],
   routing: {domainStrategy: "AsIs", rules: [
     {type: "field", ip: ["10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/3", "fc00::/7", "fe80::/10"], outboundTag: "direct"},
     {type: "field", network: "tcp,udp", outboundTag: "proxy"}]}};

# a profile is chosen by its name: every one its own
def own_names:
  reduce .[] as $p ({seen: {}, out: []};
    .seen as $seen
    | (first($p.remarks, (range(2; infinite) | "\($p.remarks) (\(.))") | select($seen[.] | not))) as $n
    | .seen[$n] = true | .out += [$p + {remarks: $n}]) | .out;

(if contains("://") then . else
   (explode | map(if . == 45 then 43 elif . == 95 then 47 else . end | select(. > 32)) | implode | try @base64d catch "") end)
| [split("\n")[] | rtrimstr("\r") | ltrimstr(" ") | select(contains("://"))]
| map([link // empty | if .name == "" then .name = "\(.host):\(.port)" else . end] as $l
    | if $l == [] then {skip: 1}
      elif ($l[0].scheme | IN("vless", "hysteria2", "hy2") | not) then {skip: 1}
      elif ($l[0] | message) then {message: ($l[0] | profile({tag: "proxy", protocol: "vless", settings: {vnext: [{address: .host, port, users: [{id: .user, encryption: "none"}]}]}}))}
      elif ($l[0] | unchecked and (.q.security != "reality") and (.scheme != "vless" or .q.security == "tls")
            and ([.q.pcs, .q.pinSHA256] | any(filled) | not)) then {skip: 1, insecure: 1}
      else ($l[0] | [if .scheme == "vless" then vless else hysteria end]) as $o
        | if $o == [] then {skip: 1} else {profile: ($l[0] | profile($o[0]))} end
      end)
| map(.profile // empty) as $servers | map(.message // empty) as $told
| {profiles: ((if $servers == [] then $told else $servers end) | own_names),
   messages: (if $servers == [] then [] else $told | map(.remarks) end),
   skipped: (map(.skip // 0) | add // 0), insecure: (map(.insecure // 0) | add // 0)}
