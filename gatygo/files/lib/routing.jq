# Put the user's own routing (categories of geosite.dat and geoip.dat) into a profile whose provider
# gives none: the result is a profile with routing like any other, for transform.jq. Everything but
# routing.rules, routing.domainStrategy and dns stays, the outbounds only gain what is missing (a tag too).
#
#   --argjson own {rest: "proxy"|"direct", rules: [{cat, to: "proxy"|"direct"|"block"}]}   (lib/routing.sh)
#   --arg direct_dns IPV4   the resolver outside the tunnel
#   --argjson user_rules [{domain or ip, to}]   (lib/rules.sh): only for the DNS, transform.jq puts them in

include "profile";

# the user's categories for a direction, of a kind: "geosite:" or "geoip:"
def cats($to; $kind): [$own.rules[] | select(.to == $to) | .cat | select(startswith($kind))];

# A rule for each kind: one with both a domain and an ip would need both to match.
def rules($to; $target):
  (cats($to; "geosite:") | select(. != []) | {type: "field", domain: .} + $target),
  (cats($to; "geoip:") | select(. != []) | {type: "field", ip: .} + $target);

# the tag of the profile's own outbound of $protocol, else a free one to add it under
def outlet($protocol; $base):
  . as $cfg | first((.outbounds[] | select(.protocol == $protocol and has_tag) | .tag), own_tag($cfg; $base));
def with_outlet($protocol; $tag):
  if any(.outbounds[]; .tag == $tag) then . else .outbounds += [{$tag, $protocol}] end;

# where the profile's traffic goes: tunnel_target as it came
def tunnel: (.routing.rules // []) as $rules | tunnel_target(.; if has_catch_all($rules) then $rules[-1] else null end);

# The names whose way is not that of the rest, [{to, domains}] in the order of the rules: the user's
# sites, the more specific first (transform.jq; two different ones of as many labels never match the
# same name, so these go by direction), the tunnel categories, the direct ones.
def names:
  [($user_rules | map(select(has("domain") and .to != "block")) | sort_by([-(.domain | split(".") | length), .to])[]
      | {to, domains: ["domain:" + .domain]}),
   (("proxy", "direct") as $to | {$to, domains: cats($to; "geosite:")} | select(.domains != []))]
  | reduce .[] as $n ([]; if length > 0 and .[-1].to == $n.to then .[-1].domains += $n.domains else . + [$n] end)
  | if length > 0 and .[-1].to == $own.rest then .[:-1] else . end;

# A name is asked where its traffic goes, or a site would give an address for the VPN's country, and
# the internet provider would see the names of the tunnel: the direct ones of $direct_dns, under the
# tag $ours; those of the tunnel of the servers the profile asks for any name, and of no other
# (finalQuery). With the rest direct the profile's servers only stand in for $direct_dns.
def with_dns($names; $ours):
  # xray's own rule for a name nobody takes is to ask the first server, which will be ours: the
  # profile's first takes them instead. No parallel query: it asks all of them at once.
  del(.disableFallback, .enableParallelQuery)
  | .servers |= (if (. // []) == [] then own_dns_servers else . end
      | if all(.[]; type == "object" and .skipFallback == true) then .[0] |= del(.skipFallback) else . end)
  | .servers as $servers
  | [$servers[] | if type == "string" then {address: .} else . end | select(.skipFallback != true)] as $any
  | .servers = [$names[] | {domains, skipFallback: true} as $for
        | if .to == "proxy" then ($any | map(. + $for) | .[-1].finalQuery = true)[]
          else {address: $direct_dns, tag: $ours} + $for end]
      + (if $own.rest == "direct"
         then [{address: $direct_dns, tag: $ours}] + ($servers | map(if type == "object" then del(.domains) else . end))
         else $servers end);

# The files of the user's author may not have the categories geosite:private and geoip:private, which
# the profile may name outside its rules (its dns): the local ranges stand for the addresses, the
# names go. A DNS server that was only for those names goes too, or it would be asked for every one.
def without_private:
  (.dns.servers // []) as $servers
  | del(.dns.servers[]? | objects | select((.domains // [] | if type == "string" then [.] else . end) | . != [] and all(.[]; . == "geosite:private")))
  | if $servers != [] and .dns.servers == [] then .dns.servers = own_dns_servers else . end
  | walk(if type == "array" then map(if . == "geoip:private" then local_ranges[] elif . == "geosite:private" then empty else . end)
         elif type == "object" then del(."geosite:private")
           | map_values(if . == "geoip:private" then local_ranges elif . == "geosite:private" then [] else . end)
         else . end);

without_private
# a tunnel without a tag: no rule could name it
| (if tunnel | . != null and (.balancerTag // .outboundTag // "") == "" then
   own_tag(.; "proxy") as $tag | (first(.outbounds[] | select(is_server)) | .tag) = $tag
 else . end)
| tunnel as $tunnel
| if $tunnel == null then error("no tunnel in the profile") else . end
| {outboundTag: outlet("freedom"; "direct")} as $direct
| {outboundTag: outlet("blackhole"; "block")} as $block
| with_outlet("freedom"; $direct.outboundTag)
| if any($own.rules[]; .to == "block") then with_outlet("blackhole"; $block.outboundTag) else . end
| names as $names
| ($names != [] or $own.rest == "direct") as $ask
# a DNS tag that is one of our inbounds' (transform.jq): the rule for it would take their traffic
| del(.dns | ., (.servers[]? | objects) | .tag | select(IN("tproxy", "dns-in", "api", "check")))
| .dns |= (. // {} | if has_tag then . else .tag = "gatygo-dns" end)
# the profile's DNS queries, by the tag they go under: the module's, or a server's own
| ([.dns | ., (.servers[]? | objects) | select(has_tag) | .tag] | unique) as $theirs
| free_tag($theirs; "gatygo-dns-direct") as $ours
| if $ask then .dns |= with_dns($names; $ours) else . end
# IPOnDemand: under IPIfNonMatch the catch-all takes a site by its name before any address rule is
# looked at
| .routing.domainStrategy = (if any($own.rules[]; .cat | startswith("geoip:")) then "IPOnDemand" else "AsIs" end)
| .routing.rules = [
    {type: "field", ip: local_ranges} + $direct,
    # ahead of the categories: an address category may hold a DNS server
    (if $ask then {type: "field", inboundTag: [$ours]} + $direct else empty end),
    {type: "field", inboundTag: $theirs} + $tunnel,
    rules("block"; $block), rules("proxy"; $tunnel), rules("direct"; $direct),
    {type: "field", network: "tcp,udp"} + (if $own.rest == "direct" then $direct else $tunnel end)
  ]
