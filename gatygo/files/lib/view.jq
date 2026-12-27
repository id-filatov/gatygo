# The provider's rules as the page shows them (`gatygo routing`), in groups by where they go.
#   jq -L LIB -f view.jq PROFILE|RECORD  ->  {rest, mixed, groups: {block, proxy, direct}, more}
# PROFILE: the profile of the chosen country with its xray rules; RECORD: what lib/record.jq made of the
# record sent beside the servers. groups: [{kind, name}], the plain names and addresses last, 500 at
# most, more: how many are not in them. rest: where everything else goes. mixed: a direction comes back
# after another one (the home network going direct aside): the order says more than the groups do.
# A rule that leads to neither a tunnel, nor direct, nor block (an outbound that is a dns or a loopback, a
# tag that is no outbound or balancer: xray's API) is the config's own plumbing: not shown, not in mixed.

include "profile";

def list: if type == "string" then split(",") | map(trim) elif type == "array" then . elif . == null then [] else [.] end | map(tostring);

# what a rule asks for, without the fields that say nothing about the traffic
def conditions:
  del(.to, .type, .ruleTag, .outboundTag, .balancerTag, .domainMatcher) | with_entries(select(.value | . != null and . != "" and . != []))
  | if (.network | list | map(ascii_downcase) | sort) == ["tcp", "udp"] then del(.network) else . end;

def item($kind): {$kind, name: (if length > 100 then .[:99] + "…" else . end)};
def external: startswith("ext:") or startswith("ext-domain:") or startswith("ext-ip:");
# (geosite:x is a site, domain:x a domain; the other forms as they are)
def site: if startswith("geosite:") then .[8:] | item("site") elif external then item("other")
  else ltrimstr("domain:") | item("domain") end;
def address: if startswith("geoip:") then .[6:] | item("address") elif external then item("other") else item("ip") end;

# the items of a rule; one of several conditions is one item, in words: all of them have to be met
def items:
  conditions as $c | ($c | keys) as $k
  | if $k == ["domain"] or $k == ["domains"] then $c[$k[0]] | list[] | site
    elif $k == ["ip"] then $c.ip | list[] | address
    elif $k == ["protocol"] then $c.protocol | list[] | item("protocol")
    elif $k == ["port"] or $k == ["network", "port"] then [$c.port, $c.network | list | join(",") | select(. != "")] | join("/") | item("port")
    elif $k == [] then "*" | item("other")
    else [$k[] as $n | $c[$n] | list | "\($n): " + (.[:5] | join(", ")) + (if length > 5 then " (+\(length - 5))" else "" end)] | join("; ") | item("other") end;

# the home network going direct
def home: .to == "direct" and (conditions | (keys | . == ["ip"] or . == ["domain"])
  and all((.domain | list[] | . == "geosite:private"), (.ip | list[] | . == "geoip:private" or (is_net and is_local)); .));

(if has("strategy") then {rules, rest}
 else . as $cfg | (.routing.rules // []) as $rules
   | def side: .balancerTag as $b | protocol_of($cfg; .outboundTag) as $p
       | if $b != null then (if any($cfg.routing.balancers[]?; .tag == $b) then "proxy" else null end)
         elif $p == null or $p == "dns" or $p == "loopback" then null
         elif $p == "blackhole" then "block" elif $p == "freedom" then "direct" else "proxy" end;
     (has_catch_all($rules) and ($rules[-1] | conditions) == {}) as $all
   | {rules: [($rules | if $all then .[:-1] else . end)[] | .to = side | select(.to != null)],
      # what no rule takes goes to the first outbound
      rest: (if $all then $rules[-1] | side // "proxy"
             else .outbounds[0].protocol | if . == "freedom" then "direct" elif . == "blackhole" then "block" else "proxy" end end)} end)
| .rules as $rules
| ([("block", "proxy", "direct") as $to | {key: $to, value: ([$rules[] | select(.to == $to) | items]
      | map(select(.kind | IN("domain", "ip") | not)) + map(select(.kind | IN("domain", "ip"))))}] | from_entries) as $groups
| {rest,
   mixed: ([$rules[] | select(home | not) | .to] | [foreach .[] as $to (null; [.[1], $to]; select(.[0] != .[1]) | $to)] | length != (unique | length)),
   groups: ($groups | map_values(.[:500])), more: ($groups | map_values([length - 500, 0] | max))}
