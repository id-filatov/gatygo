# Read the routing a provider sends for the apps beside its servers (lib/routing.sh), one form for all.
#   jq -Rs -L LIB -f record.jq FILE  ->  {state, geo, rest, strategy, rules, dns, notes}
# FILE: JSON, its base64, or a link with it (gatygo_routing_sent, the file of an autorouting address).
# state: rules, none (nothing but the home network going direct and "everything else"), unreadable.
# geo: "GEOSITE_URL GEOIP_URL" or null. rest: where everything else goes, proxy, direct or block.
# rules: [{to, domain or ip, port, network, protocol}] in their order, to: proxy, direct or block.
# dns: {remote: an address or null, domestic: {address, pin: "IP:PORT"} or null, hosts: {name: [ip]}}.
# notes: what of it was left out, for the log; damaged: it is no record at all. The record is anybody's: everything that gets into the
# xray config is checked here, but the regular expressions (gatygo_routing_read asks xray). No regex.
#
# The flat form: happ.su, dev-docs/routing; docs.incy.cc, routing. The one with xray's rules:
# docs.v2raytun.com, supported-headers. The names of the fields are taken in any case.

include "profile";

def known: ["name", "globalproxy", "usechunkfiles", "remotedns", "remotednstype", "remotednsdomain", "remotednsip",
  "domesticdns", "domesticdnstype", "domesticdnsdomain", "domesticdnsip", "geoipurl", "geositeurl", "lastupdated",
  "dnshosts", "routeorder", "directsites", "directip", "proxysites", "proxyip", "blocksites", "blockip",
  "domainstrategy", "fakedns", "rules", "id", "domainmatcher", "balancers"];

def letters: "abcdefghijklmnopqrstuvwxyz0123456789";
def text: if type == "string" then ascii_downcase else "" end;
# a whole number up to $max, without leading zeros
def number($max): only("0123456789") and length <= 5 and (tonumber <= $max) and (tonumber | tostring) == .;

def is_ip4: split(".") | length == 4 and all(.[]; number(255));
def is_ip6: contains(":") and (split("::") as $h | ($h | map(split(":")) | add // []) as $g
  | ($h | length) <= 2 and all($g[]; length <= 4 and only("0123456789abcdef"))
    and (if ($h | length) == 2 then ($g | length) <= 7 else ($g | length) == 8 end));
def is_net: split("/") as $p | ($p | length) <= 2 and ($p | length) > 0
  and (if $p[0] | is_ip4 then ($p[1] // "32" | number(32)) else ($p[0] | is_ip6) and ($p[1] // "128" | number(128)) end);
# an address or a subnet of the home network, or of none: never one of the internet
def is_local: split("/") as $p
  | if contains(":") then (. == "::1" or . == "::1/128" or . == "::" or ($p[0] | split(":")[0] | length == 4 and (startswith("fc") or startswith("fd") or (.[:3] | IN("fe8", "fe9", "fea", "feb")))))
    else ($p[0] | split(".") | map(tonumber)) as [$a, $b] | ($p[1] // "32" | tonumber) as $m
      | ($m >= 8 and ($a | IN(0, 10, 127))) or ($m >= 3 and $a >= 224) or ($m >= 10 and $a == 100 and $b >= 64 and $b < 128)
        or ($m >= 12 and $a == 172 and $b >= 16 and $b < 32) or ($m >= 16 and (($a == 192 and $b == 168) or ($a == 169 and $b == 254)))
    end;
def is_public4: is_ip4 and (is_local | not);

# an entry as xray takes it, null for a malformed one. A name without a kind is a part of a name for
# xray, and so for the apps.
def site:
  if type != "string" then null
  elif startswith("regexp:") then (if length > 7 and length <= 1000 and all(explode[]; . > 31 and . != 127) then . else null end)
  else ascii_downcase | (split(":") | if length == 1 then [""] + . else [.[0], (.[1:] | join(":"))] end) as [$kind, $name]
    | if ($name | length) <= 253 and (($kind | IN("", "domain", "full", "keyword")) and ($name | only(letters + "._-"))
        or $kind == "geosite" and ($name | only(letters + "_.@-"))) then . else null end
  end;
def address:
  if type != "string" then null
  else ascii_downcase | if (if startswith("geoip:") then .[6:] | ltrimstr("!") | only(letters + "_.@-") else is_net end) then . else null end
  end;
# a list of these: {ok, bad: how many were left out, any: there were some}
def entries(f): (if type == "array" then . elif . == null or . == "" then [] elif type == "string" then split(",") else [null] end)
  | {any: (. != []), all: length} + {ok: map(f | select(. != null))} | .bad = .all - (.ok | length);

# {to, sites, ips, if: {port, network, protocol}} -> the rules of it and what was left out. The names and
# the addresses are two rules, one or the other, as the apps have them: one rule would want both. The
# home network going direct is not one of the provider's: gatygo has it first anyway.
def made:
  (.sites | entries(site)) as $s | (.ips | entries(address)) as $i | .to as $to | (.if // {}) as $if
  | (if $to == "direct" and $if == {} then {s: ($s.ok - ["geosite:private"]), i: ($i.ok | map(select(. != "geoip:private" and (startswith("geoip:") or (is_local | not)))))}
     else {s: $s.ok, i: $i.ok} end) as $ok
  | {bad: ($s.bad + $i.bad),
     rules: [($ok.s | select(. != []) | {$to, domain: .} + $if), ($ok.i | select(. != []) | {$to, ip: .} + $if),
       (if ($s.any or $i.any | not) and $if != {} then {$to} + $if else empty end)]};

# the conditions of an xray rule gatygo passes on, each in xray's form or null
def port: (if type == "number" then tostring else . end) | if type != "string" then null
  elif (split(",") | length > 0 and all(.[]; split("-") | (length == 1 or length == 2) and all(.[]; number(65535)) and (.[0] | tonumber) <= (.[-1] | tonumber))) then . else null end;
def network: (if type == "string" then split(",") else . end) | if type != "array" then null
  else map(text) | unique | if . == ["tcp", "udp"] or . == ["tcp"] or . == ["udp"] then join(",") else null end end;
def protocol: (if type == "string" then [.] else . end) | if type != "array" then null
  else map(text) | if all(.[]; IN("http", "tls", "quic", "bittorrent")) then . else null end end;

# an xray rule as `made` takes it, null when it goes nowhere gatygo knows or has a condition of another
# kind: without it the rule would take more than it should
def xray_rule:
  if type != "object" then null
  else with_entries(select(.value | . != null and . != "" and . != []))
    | ({proxy: "proxy", direct: "direct", block: "block"}[.outboundTag | text]) as $to
    | {to: $to, sites: .domain, ips: .ip,
       if: ((if has("port") then {port: (.port | port)} else {} end) + (if has("network") then {network: (.network | network)} else {} end)
         + (if has("protocol") then {protocol: (.protocol | protocol)} else {} end))}
      + (if $to == null or keys - ["type", "id", "name", "remarks", "__name__", "ruleTag", "domainMatcher", "enabled", "outboundTag", "domain", "ip", "port", "network", "protocol"] != [] then {if: {no: null}} else {} end)
    | if any(.if[]; . == null) then null
      # tcp and udp is no condition, all the ports neither
      else .if |= with_entries(select(.value | IN("tcp,udp", "0-65535", "1-65535") | not)) end
  end;

# where the names are asked: $who is remote or domestic. {address, pin}, null when it is missing or
# cannot be used. Never an address at home, which would ask gatygo itself. DoH by name: the direct one
# needs its address too (pin), or the name would be asked of itself.
def server($r; $who):
  ([$r[$who + "dnsip"], $r[$who + "dns"]] | map(select(type == "string" and is_public4)) | first) as $ip
  | ($r[$who + "dnsdomain"] | if type == "string" and . != "" and (contains("://") | not) then "https://" + . else . end) as $url
  | ($r[$who + "dnstype"] | text) as $type
  | if $type == "dou" or ($type == "" and ($url // "") == "") then (if $ip then {address: $ip} else null end)
    elif $type == "doh" or $type == "" then
      ($url | if type == "string" and startswith("https://") and length <= 2048 and only(letters + "ABCDEFGHIJKLMNOPQRSTUVWXYZ.:/-_~?=&%") then
          (.[8:] | split("/")[0] // "" | split("?")[0] // "" | ascii_downcase | split(":")) as $h
          | ($h[1] // "443") as $port
          | if ($h | length | IN(1, 2)) and ($port | number(65535) and . != "0") then
              if $h[0] | is_public4 then {address: $url}
              elif $h[0] | contains(".") and only(letters + ".-") and (only("0123456789.") | not) then
                if $who == "remote" then {address: $url} elif $ip then {address: $url, pin: "\($ip):\($port)"} else null end
              else null end
            else null end
        else null end)
    else null end;

def hosts:
  (if type == "object" then to_entries else [] end)
  | map((.key | site | if . == null or startswith("geosite:") or startswith("regexp:") or startswith("keyword:") then null else . end) as $name
      | (.value | if type == "string" then [.] elif type == "array" then . else [] end | map(select(type == "string") | ascii_downcase | select(is_ip4 or is_ip6))) as $ips
      | select($name != null and $ips != []) | {($name): $ips}) | add // {};

def url: type == "string" and (startswith("http://") or startswith("https://")) and length <= 2048 and all(explode[]; . > 32 and . < 127);

# the record of the apps: {rules, bad, rest, strategy}
def flat:
  . as $r
  | (.routeorder | if type == "string" then split("-") elif type == "array" then . else [] end | map(text)
      | if (. | sort) == ["block", "direct", "proxy"] then . else ["block", "proxy", "direct"] end) as $order
  | [$order[] as $to | {$to, sites: $r[$to + "sites"], ips: $r[$to + "ip"]} | made]
  | {rules: (map(.rules[])), bad: (map(.bad) | add), rest: (if $r.globalproxy | tostring | ascii_downcase == "false" then "direct" else "proxy" end), strategy: "IPIfNonMatch"};
def xray_style:
  (.rules | if type == "array" then map(select(type != "object" or .enabled != false) | xray_rule) else [null] end) as $x
  | ($x[-1] | if . != null and .sites == null and .ips == null and .if == {} then .to else null end) as $rest
  | (if $rest then $x[:-1] else $x end) | map(if . == null then {rules: [], bad: 1} else made end)
  | {rules: (map(.rules[])), bad: (map(.bad) | add // 0), rest: ($rest // "proxy"), strategy: "AsIs"};

def unreadable($why): {state: "unreadable", damaged: true, geo: null, rest: "proxy", strategy: "AsIs", rules: [], dns: {remote: null, domestic: null, hosts: {}}, notes: [$why]};

ltrimstr("\ufeff") | trim | ltrimstr("\"") | rtrimstr("\"")
| (if startswith("{") then .
   elif contains("://") then split("://")[1:] | join("://") | ltrimstr("routing/") | ltrimstr("onadd/") | ltrimstr("add/") | b64
   else b64 end) as $text
| if ($text | utf8bytelength) > 262144 then unreadable("it is too large")
  else ($text | json) as $sent
    | (if $sent | type == "object" then $sent | with_entries(.key |= ascii_downcase) else {} end) as $r
    | if ($r | keys | any(IN(known[]))) | not then unreadable("it is not a routing record")
      else ($r | if has("rules") then xray_style else flat end) as $it
        | (["asis", "ipifnonmatch", "ipondemand"] | index($r.domainstrategy | text)) as $n
        | {remote: server($r; "remote"), domestic: server($r; "domestic")} as $dns
        | ([$r.geositeurl, $r.geoipurl] | map(select(url))) as $geo
        | ($r | has("rules") | not) as $flat
        | {state: (if $it.rules != [] then "rules" elif $it.bad > 0 then "unreadable" else "none" end),
           geo: (if ($geo | length) == 2 then $geo | join(" ") else null end),
           rest: $it.rest, strategy: (if $n then ["AsIs", "IPIfNonMatch", "IPOnDemand"][$n] else $it.strategy end), rules: $it.rules,
           dns: {remote: ($dns.remote.address // null), domestic: $dns.domestic, hosts: ($r.dnshosts | hosts)},
           notes: [(if $it.bad > 0 then "\($it.bad) malformed entries of it are left out" else empty end),
             (if $geo | length == 1 then "it gives one geo file of the two: the default ones are used" else empty end),
             (if $flat then (("remote", "domestic") as $w | if $dns[$w] == null then "its \($w) DNS is missing or cannot be used: gatygo's own is asked" else empty end) else empty end),
             (if $r.fakedns | tostring | ascii_downcase == "true" then "FakeDNS is not supported" else empty end),
             ($sent | keys | map(select(ascii_downcase | IN(known[]) | not) | explode | map([.] | implode | select(only(letters + "ABCDEFGHIJKLMNOPQRSTUVWXYZ_-"))) | join("") | .[:40]) | .[:10]
               | select(. != []) | "unknown fields: " + join(" "))]}
      end
  end
