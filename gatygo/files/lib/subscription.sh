#!/bin/sh
# Subscription body: validation and profile selection.
# The body is only ever parsed by jq; nothing from it is executed.

. "${GATYGO_LIB:-/usr/lib/gatygo}/common.sh"

# jq filter: every config that can run (has outbounds), balancer configs first, original order
# inside each group. This is the order the user sees and the fallback order.
_GATYGO_JQ_PROFILES='map(select((.outbounds // []) | length > 0))
    | (map(select((.routing.balancers // []) | length > 0)) + map(select((.routing.balancers // []) | length == 0)))'

# gatygo_sub_validate FILE — exit 0 iff FILE is a JSON array with at least one runnable config.
# Anything else (a base64 link list, an empty array) exits 1 with a reason on stderr.
gatygo_sub_validate() {
    if jq -e "type == \"array\" and ($_GATYGO_JQ_PROFILES | length > 0)" "$1" >/dev/null 2>&1; then
        return 0
    fi
    echo "subscription body is not a Xray JSON array with at least one config" >&2
    return 1
}

# gatygo_sub_links FILE DIR — FILE as share links, a key or a list (lib/links.jq): DIR/body is the Xray
# JSON list made of them, DIR/links.json the counts of what was left out and the provider's messages.
# exit 1: no link in it that gatygo can use (DIR/links.json says why). The links are secrets: the log
# never has them.
gatygo_sub_links() {
    jq -Rs -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/links.jq" "$1" > "$2/links.all" 2>/dev/null \
        && jq -c .profiles "$2/links.all" > "$2/body" && jq -c 'del(.profiles)' "$2/links.all" > "$2/links.json"
    _gatygo_slrc=$?
    rm -f "$2/links.all"
    [ "$_gatygo_slrc" = 0 ] && gatygo_sub_validate "$2/body" 2>/dev/null
}

# jq filter: the servers a body names, [{a: address, p: port, id}], whatever the protocol
_GATYGO_JQ_SERVERS='[.[] | .outbounds[]? | select((.protocol // "") | IN("freedom", "blackhole", "dns", "loopback") | not)
    | (.settings // {}) | (.vnext // .servers // .peers // [.])[]?
    | { a: ((.address // .endpoint // "") | tostring), p: ((.port // 1024) | tonumber? // 1024), id: ((.users // [{}])[0].id // .id // "") }]'

# gatygo_sub_servers FILE — the addresses and ports in it, each once, to compare two answers
gatygo_sub_servers() {
    jq -c "$_GATYGO_JQ_SERVERS | map({a, p}) | unique" "$1"
}

# gatygo_sub_kind FILE RESOLVER — what the servers of a valid body are. A panel may answer an app it
# does not serve (or a plan that has ended) with Xray JSON that is a message: profiles named by its
# lines, on a server that is none (Remnawave's 0.0.0.0:1, or one the provider made up).
#   none  no server in it is one: 0.0.0.0 or the loopback, port 0 or 1, the zero id, or the only name
#         there is does not exist: NXDOMAIN from RESOLVER, outside the tunnel (one that does not
#         answer tells nothing), and the router has no address of its own for it (a hosts file)
#   one   one address and port in all the profiles
#   many  anything else, a shape this does not know too
gatygo_sub_kind() {
    _gatygo_sk=$(jq -r "$_GATYGO_JQ_SERVERS"'
        | if length == 0 or any(.a == "") then "many"
          else map(select((.p <= 1 or .id == "00000000-0000-0000-0000-000000000000" or (.a | startswith("127."))
                  or (.a | IN("0.0.0.0", "::", "::1", "localhost"))) | not) | "\(.a) \(.p)") | unique
            | if length == 0 then "none" elif length == 1 then "one " + .[0] else "many" end
          end' "$1" 2>/dev/null)
    case $_gatygo_sk in
        none) echo none ;;
        'one '*)
            _gatygo_sk=${_gatygo_sk#one }
            case ${_gatygo_sk%% *} in
                *[!A-Za-z0-9._-]*) ;;
                *[!0-9.]*)
                    if nslookup "${_gatygo_sk%% *}" "$2" 2>/dev/null </dev/null | grep -q NXDOMAIN \
                        && ! nslookup "${_gatygo_sk%% *}" 2>/dev/null </dev/null | grep -q '^Name:'; then echo none; return 0; fi ;;
            esac
            echo one ;;
        *) echo many ;;
    esac
}

# gatygo_sub_told FILE — the message a body with no servers carries: the names of its first five
# profiles in one line, as the provider wrote them
gatygo_sub_told() {
    jq -r "$_GATYGO_JQ_PROFILES"' | [.[0:5][] | .remarks // "" | tostring | split("\n") | join(" ") | select(. != "")] | join(" / ") | .[0:300]' "$1"
}

# gatygo_sub_rows FILE [LINKS_JSON] — the names in a refusal's body, in order, as a JSON array: the messages
# a list of links has beside its servers (gatygo_sub_links), then the profiles of FILE. The provider's
# text: 200 names of 200 characters at most, no control characters
gatygo_sub_rows() {
    jq -c --slurpfile l "${2:-/dev/null}" "(\$l[0].messages // []) + ($_GATYGO_JQ_PROFILES | map(.remarks // \"\"))
        | map(tostring | explode | map(if . < 32 or . == 127 then 32 else . end) | implode | .[0:200] | select(. != \"\")) | .[0:200]" "$1" 2>/dev/null || echo '[]'
}

# gatygo_sub_profiles FILE — compact JSON [{remarks, description, balanced}] in display order.
gatygo_sub_profiles() {
    jq -c "$_GATYGO_JQ_PROFILES | map({remarks, description: (.meta.serverDescription // \"\"),
        balanced: ((.routing.balancers // []) | length > 0)})" "$1"
}

# gatygo_sub_select FILE PROFILE OUT — write the config with remarks == PROFILE to OUT and print
# its remarks. Falls back to the first config in display order when PROFILE is empty (exit 0)
# or not present (exit 3). Exit 1 and no OUT when nothing is runnable.
gatygo_sub_select() {
    _gatygo_chosen=$(jq -r --arg p "$2" \
        "$_GATYGO_JQ_PROFILES | (map(select(.remarks == \$p)) + .)[0] | .remarks // empty" "$1" 2>/dev/null)
    [ -n "$_gatygo_chosen" ] || return 1
    jq --arg r "$_gatygo_chosen" "$_GATYGO_JQ_PROFILES | map(select(.remarks == \$r))[0]" "$1" > "$3" || return 1
    printf '%s\n' "$_gatygo_chosen"
    [ -z "$2" ] || [ "$_gatygo_chosen" = "$2" ] || return 3
}
