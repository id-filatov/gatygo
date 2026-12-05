# The user's rules in the order the router's xray tries them, the first that matches winning
# (transform.jq): domains, more specific first, then addresses, IPv4 before IPv6, narrower subnets
# first (a single address is /32 or /128), an equal mask in the order of the settings: a domain rule
# wins over an address rule for the same connection. The gatygo app gets the user's rules in this
# order too (apps.sh). Included with `jq -L <gatygo's lib directory>`.
def in_rule_order:
  ([.[] | select(has("domain"))] | sort_by(-(.domain | split(".") | length)))
  + ([.[] | select(has("ip"))]
     | sort_by(.ip | contains(":") as $v6
         | [$v6, -(if contains("/") then split("/")[1] | tonumber elif $v6 then 128 else 32 end)]));
