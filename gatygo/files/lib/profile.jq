# What a profile holds and where its traffic goes, shared by the programs that make one (links.jq,
# routing.jq) or turn it into the router's config (transform.jq). Included with
# `jq -L <gatygo's lib directory>`.

# the local network, always direct
def local_ranges: ["10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/3", "fc00::/7", "fe80::/10"];

# the DNS servers of a profile that has none, asked through the tunnel
def own_dns_servers: ["https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"];

def has_tag: (.tag // "") != "";

# The provider's catch-all: its last rule when that matches on nothing but the network.
def has_catch_all($rules):
  ($rules | length) > 0
  and (($rules[-1] | keys) - ["type", "network", "outboundTag", "balancerTag", "ruleTag"]) == [];

def protocol_of($cfg; $tag): [($cfg.outbounds // [])[] | select(.tag == $tag) | .protocol] | first;

# A rule that goes to a balancer or to an outbound that is neither freedom nor blackhole.
def leads_to_tunnel($cfg):
  .balancerTag != null or (.outboundTag != null
    and ((protocol_of($cfg; .outboundTag) // "") | IN("freedom", "blackhole") | not));

def is_server: .protocol | IN("freedom", "blackhole", "dns") | not;

# Where "proxy" goes: where the catch-all goes when that is a tunnel, else the first balancer,
# else the first outbound that is neither freedom, blackhole nor dns. null: nowhere.
def tunnel_target($cfg; $catch):
  if $catch != null and $catch.balancerTag then {balancerTag: $catch.balancerTag}
  elif $catch != null and $catch.outboundTag
    and ((protocol_of($cfg; $catch.outboundTag) // "") | IN("freedom", "blackhole") | not)
  then {outboundTag: $catch.outboundTag}
  elif (($cfg.routing.balancers // []) | length) > 0 then {balancerTag: $cfg.routing.balancers[0].tag}
  else [($cfg.outbounds // [])[] | select(is_server) | {outboundTag: .tag}] | first
  end;

# $base, or the first of $base-2, -3, ... that is not among $tags.
def free_tag($tags; $base): first(($base, (range(2; infinite) | "\($base)-\(.)")) | select(IN($tags[]) | not));

# A tag of gatygo's own among the outbounds: one the subscription does not use (a provider may have
# its own dns-out or api).
def own_tag($cfg; $base): free_tag([($cfg.outbounds // [])[] | .tag]; $base);

# Reading what comes from the network (links.jq, record.jq).
def json: try fromjson catch null;
# base64, the URL kind too, with line breaks or not; "" for what is none
def b64: explode | map(if . == 45 then 43 elif . == 95 then 47 else . end | select(. > 32)) | implode | try @base64d catch "";
def only($set): length > 0 and ((explode - ($set | explode)) | length) == 0;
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
# An address gatygo may ask for a file: http(s), and never the router or the home network by its number
# or as localhost. curl reads 127.1, 2130706433 and 0x7f.0.0.1 as numbers too: such a host has to be four
# plain ones. (A name that leads there is not looked up.)
def url:
  type == "string" and length <= 2048 and all(explode[]; . > 32 and . < 127)
  and (ascii_downcase | (startswith("http://") or startswith("https://"))
    and (split("://")[1:] | join("://") | split("/")[0] // "" | split("?")[0] // "" | split("#")[0] // "" | split("@")[-1] // ""
      | if startswith("[") then
          (split("]")[0][1:] | is_ip6 and (split(":")[0] | length == 4 and (startswith("2") or startswith("3"))))
        else split(":")[0] // "" | rtrimstr(".")
          | only(letters + ".-_") and (split(".") as $labels
            | if all($labels[]; only("0123456789") or (startswith("0x") and (.[2:] | . == "" or only("0123456789abcdef")))) then is_public4
              else $labels[-1] != "localhost" end)
        end));
