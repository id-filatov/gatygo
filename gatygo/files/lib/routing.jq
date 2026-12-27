# Put the user's own routing (categories of geosite.dat and geoip.dat) into a profile whose provider
# gives none: the result is a profile with routing like any other, for transform.jq. Everything but
# routing.rules, routing.domainStrategy and dns stays, the outbounds only gain what is missing.
#
#   --argjson own {rest: "proxy"|"direct", rules: [{cat, to: "proxy"|"direct"|"block"}]}   (lib/routing.sh)
#   --arg direct_dns IPV4   the resolver outside the tunnel

include "profile";

# the user's categories for a direction, of a kind: "geosite:" or "geoip:"
def cats($to; $kind): [$own.rules[] | select(.to == $to) | .cat | select(startswith($kind))];

# A rule for each kind: one with both a domain and an ip would need both to match.
def rules($to; $target):
  (cats($to; "geosite:") | select(. != []) | {type: "field", domain: .} + $target),
  (cats($to; "geoip:") | select(. != []) | {type: "field", ip: .} + $target);

# the tag of the profile's own outbound of $protocol, else a free one to add it under
def outlet($protocol; $base):
  . as $cfg | first((.outbounds[] | select(.protocol == $protocol) | .tag | select((. // "") != "")), own_tag($cfg; $base));
def with_outlet($protocol; $tag):
  if any(.outbounds[]; .tag == $tag) then . else .outbounds += [{$tag, $protocol}] end;

# The names of the direct categories are asked of $direct_dns, or a site would give an address for
# the VPN's country. With the rest direct so is every name but those of the tunnel categories: these
# go to the servers the profile asks for any name, and to no other (finalQuery), ahead of the direct
# ones, as in the rules. Without a fallback xray would ask the first server, now ours, for the names
# of no category.
def with_dns($tag; $names):
  (.servers // []) as $servers
  | ([$servers[] | if type == "string" then {address: .} else . end | select(.skipFallback != true)
      | . + {domains: cats("proxy"; "geosite:"), skipFallback: true} | select(.domains != [])]
     | if . == [] then . else .[-1].finalQuery = true end) as $tunnel
  | del(.disableFallback)
  | .tag = $tag
  | .servers = (if $own.rest == "direct" then $tunnel else [] end)
      + (if $names == [] then [] else [{address: $direct_dns, domains: $names, skipFallback: true}] end)
      + (if $own.rest == "direct" then [$direct_dns] else [] end)
      + $servers;

. as $in
| (.routing.rules // []) as $old
| tunnel_target($in; if has_catch_all($old) then $old[-1] else null end) as $tunnel
| if ($tunnel // {} | .balancerTag // .outboundTag // "") == "" then error("no tunnel in the profile") else . end
| {outboundTag: outlet("freedom"; "direct")} as $direct
| {outboundTag: outlet("blackhole"; "block")} as $block
| cats("direct"; "geosite:") as $names
| ($names != [] or $own.rest == "direct") as $ask
| ([.dns.tag // "" | select(. != "")][0] // "gatygo-dns") as $tag
| with_outlet("freedom"; $direct.outboundTag)
| if any($own.rules[]; .to == "block") then with_outlet("blackhole"; $block.outboundTag) else . end
| if $ask then .dns |= (. // {} | with_dns($tag; $names)) else . end
# IPOnDemand: under IPIfNonMatch the catch-all takes a site by its name before any address rule is
# looked at
| .routing.domainStrategy = (if any($own.rules[]; .cat | startswith("geoip:")) then "IPOnDemand" else "AsIs" end)
| .routing.rules = [
    {type: "field", ip: local_ranges} + $direct,
    # the DNS module's own queries: to $direct_dns past the tunnel (port 53: the profile may ask the
    # same address over HTTPS); with the rest direct, to the profile's servers through it, as before
    (if $ask then {type: "field", inboundTag: [$tag], ip: [$direct_dns], port: "53"} + $direct else empty end),
    (if $own.rest == "direct" then {type: "field", inboundTag: [$tag]} + $tunnel else empty end),
    rules("block"; $block), rules("proxy"; $tunnel), rules("direct"; $direct),
    {type: "field", network: "tcp,udp"} + (if $own.rest == "direct" then $direct else $tunnel end)
  ]
