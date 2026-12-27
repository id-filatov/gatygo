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
