# Turn one subscription profile config into the router's xray config.
#
# Only the entry points and service blocks change. outbounds, routing.rules,
# routing.balancers, routing.domainStrategy, dns and burstObservatory pass through
# unchanged (outbounds only gain streamSettings.sockopt.mark); the user's own rules go in
# among routing.rules (block_rules, own_mark, user_rules), and with block rules a blackhole of gatygo's own
# goes last among the outbounds.
#
# Arguments:
#   --argjson tproxy_port N   --argjson dns_port N   --argjson mark N
#   --arg loglevel S          --argjson check_port N   --arg check_pass S
#   --argjson user_rules [{domain or ip, to: "proxy"|"direct"|"block"}]   (lib/rules.sh)
#   --argjson made 0|1   1: the profile's routing is of gatygo's making (routing.jq): the user's categories or
#                        the record its provider sends beside the servers

# in_rule_order: the order of the user's rules
include "order";
# has_catch_all, tunnel_target, own_tag, has_tag: shared with routing.jq
include "profile";

def sniffing_from_socks:
  ([.inbounds[]? | select(.protocol == "socks") | .sniffing] | first)
  // {enabled: true, routeOnly: false, destOverride: ["http", "tls", "quic"]};

# Merge sockopt.mark into an outbound, keeping any existing streamSettings/sockopt keys.
# Traffic marked this way bypasses the tproxy rules.
def with_mark:
  if .tag == "block" then .
  else .streamSettings = ((.streamSettings // {}) | .sockopt = ((.sockopt // {}) | .mark = $mark))
  end;

def own_block_tag($cfg): own_tag($cfg; "gatygo-block");

# Without a catch-all under IPIfNonMatch, a domain rule at the end would match on xray's first,
# domain-only pass, ahead of the provider's address rules that only match on the second one: an
# address condition that takes any address keeps it out of the first pass.
def second_pass($cfg):
  (has_catch_all($cfg.routing.rules // []) | not) and (($cfg.routing.domainStrategy // "") | ascii_downcase) == "ipifnonmatch";

# The user's block rules as xray rules, to the blackhole $tag: they go ahead of every rule but our
# own service ones, the provider's address rules too, so no address condition; from the LAN and
# the services check only, as the other user rules.
# Where a block by address takes a site on the second pass only (second_pass), it answers the inbound tag
# gatygo-late too (no traffic has it): the statuses of the domain blocks need to know it (lib/route.sh).
def block_rules($tag; $cfg):
  [$user_rules[] | select(.to == "block")] | in_rule_order
  | (if second_pass($cfg) and any(.[]; .domain) then ["gatygo-late"] else [] end) as $late
  | map(if has("ip") then { type: "field", inboundTag: (["tproxy", "check"] + $late), ip: [.ip] }
        else { type: "field", inboundTag: ["tproxy", "check"], domain: ["domain:" + .domain] }
        end
        + { outboundTag: $tag });

# The user's tunnel and direct rules as xray rules, in_rule_order. The routing, the provider's or
# the user's categories, takes priority: these go after its explicit rules and before its
# catch-all, and only take traffic from the LAN and the services check (a TestRoute from another
# inbound tag sees the routing alone: lib/route.sh). "direct" goes to the first freedom outbound
# with a tag; a rule with nowhere to go is left out. A domain rule waits
# for the second pass where it has to (second_pass).
# With made 1 "proxy" is where the first tunnel rule of the profile goes: its catch-all may be direct.
def user_rules($cfg):
  ($cfg.routing.rules // []) as $rules
  | has_catch_all($rules) as $catch
  | tunnel_target($cfg; if $made == 1 then first($rules[] | select(leads_to_tunnel($cfg))) // null
      elif $catch then $rules[-1] else null end) as $proxy
  | ([($cfg.outbounds // [])[] | select(.protocol == "freedom" and has_tag) | {outboundTag: .tag}] | first) as $direct
  | second_pass($cfg) as $second
  | [$user_rules[] | select(.to != "block")] | in_rule_order
  | map((if .to == "proxy" then $proxy else $direct end) as $target
      | select($target != null)
      | if has("ip") then { type: "field", inboundTag: ["tproxy", "check"], ip: [.ip] }
        else { type: "field", inboundTag: ["tproxy", "check"], domain: ["domain:" + .domain] }
          + (if $second then { ip: ["0.0.0.0/0", "::/0"] } else {} end)
        end
        + $target);

# Asked from the inbound tag gatygo-own (no traffic has it), xray gives our API's tag when no rule of
# the routing comes before the user's: the statuses need to know it (lib/route.sh). Ahead of the user's
# tunnel and direct rules, met on the same pass; only when the rules go to different directions,
# else nothing depends on it.
def own_mark($cfg; $api):
  if ($user_rules | unique_by(.to) | length) > 1
  then [{ type: "field", inboundTag: ["gatygo-own"], outboundTag: $api }
        + (if second_pass($cfg) then { ip: ["0.0.0.0/0", "::/0"] } else {} end)]
  else [] end;

. as $in
| del(.remarks, .meta)
| own_block_tag($in) as $own
| own_tag($in; "gatygo-dns-out") as $dns
| own_tag($in; "gatygo-api") as $api
| block_rules($own; $in) as $blocks
# xray wants every rule tag unique; the tag names the rule in its log ("Hit route rule"). One
# numbering for all the user's rules, the blocks first, as they go in.
| ($blocks + user_rules($in) | to_entries | map(.value + { ruleTag: "gatygo-rule-\(.key + 1)" })) as $tagged
| ($blocks | length) as $nb
| .inbounds = [
    # 127.0.0.1: the nft rule delivers the LAN's packets here (firewall.sh); dns-in takes
    # redirected packets, whose destination is the router's LAN address
    { tag: "tproxy", protocol: "dokodemo-door", listen: "127.0.0.1", port: $tproxy_port,
      settings: { network: "tcp,udp", followRedirect: true },
      streamSettings: { sockopt: { tproxy: "tproxy" } },
      sniffing: ($in | sniffing_from_socks) },
    { tag: "dns-in", protocol: "dokodemo-door", listen: "0.0.0.0", port: $dns_port,
      settings: { address: "1.1.1.1", port: 53, network: "tcp,udp" } },
    { tag: "api", protocol: "dokodemo-door", listen: "127.0.0.1", port: 10085,
      settings: { address: "127.0.0.1" } },
    # The router's own traffic bypasses the tproxy rules, so `gatygo check` enters here:
    # local only, routed by the same rules as the LAN. The password keeps every other process
    # on the router out of the tunnel.
    { tag: "check", protocol: "socks", listen: "127.0.0.1", port: $check_port,
      settings: { auth: "password", accounts: [{ user: "gatygo", pass: $check_pass }], udp: false } }
  ]
# gatygo's blackhole last: the first outbound is where xray sends what no rule takes
| .outbounds = ((.outbounds // []) | map(with_mark)) + [{ tag: $dns, protocol: "dns" }]
    + (if $nb > 0 then [{ tag: $own, protocol: "blackhole" }] else [] end)
| .routing.rules = [
    { type: "field", inboundTag: ["dns-in"], outboundTag: $dns },
    { type: "field", inboundTag: ["api"], outboundTag: $api }
  ] + $tagged[:$nb] + ((.routing.rules // []) as $rules | $tagged[$nb:] as $mine
      | if ($mine | length) == 0 then $rules
        elif has_catch_all($rules) then $rules[:-1] + own_mark($in; $api) + $mine + [$rules[-1]]
        else $rules + own_mark($in; $api) + $mine
        end)
# error "" = console; procd relays it to the system log (bounded ring buffer, `logread -e xray`)
| .log = (.log // {}) + { loglevel: $loglevel, access: "none", error: "" }
| .stats = (.stats // {})
# no HandlerService: it hands the outbounds (server addresses and keys) to any local process
| .api = (.api // {}) + { tag: $api, services: ["StatsService", "RoutingService"] }
| .policy = (.policy // {})
| .policy.system = (.policy.system // {}) + { statsOutboundUplink: true, statsOutboundDownlink: true }
