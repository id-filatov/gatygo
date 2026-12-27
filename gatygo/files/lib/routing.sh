#!/bin/sh
# The user's own routing, for a subscription whose provider gives none: categories of the geosite.dat
# and geoip.dat of one author, and where each goes. The section `config routing 'routing'` of
# /etc/config/gatygo: option source (the author), option rest (everything else: proxy or direct),
# list block, proxy and direct (geosite:NAME or geoip:NAME). The page checks what it saves; this
# checks again: the file can be edited by hand.

. "${GATYGO_LIB:-/usr/lib/gatygo}/common.sh"

# gatygo_routing_own_json [quiet] — print the section as {"source", "rest", "rules": [{"cat", "to"}]}:
# the blocks first, then proxy, then direct, each in the order of the settings. A category that is
# malformed or was listed before is skipped, with a warning in the log unless `quiet` (the page asks
# often). Exit 1 and nothing printed: no section, or no source gatygo knows.
gatygo_routing_own_json() {
    _gatygo_src=$(uci -q get gatygo.routing.source 2>/dev/null)
    case $_gatygo_src in roscomvpn | allow-domains | loyalsoldier) ;; *) return 1 ;; esac
    _gatygo_rest=proxy
    [ "$(uci -q get gatygo.routing.rest 2>/dev/null)" != direct ] || _gatygo_rest=direct
    for _gatygo_to in block proxy direct; do
        uci -q get "gatygo.routing.$_gatygo_to" 2>/dev/null | tr ' ' '\n' | sed "s/^/$_gatygo_to /"
    done | {
        _gatygo_seen=' '
        while read -r _gatygo_to _gatygo_cat; do
            _gatygo_why=''
            case $_gatygo_cat in
                geosite: | geoip: | geosite:*[!a-z0-9_.!@-]* | geoip:*[!a-z0-9_.!@-]*) _gatygo_why='not a category' ;;
                geosite:* | geoip:*) ;;
                *) _gatygo_why='not a category' ;;
            esac
            case $_gatygo_seen in *" $_gatygo_cat "*) _gatygo_why='listed twice' ;; esac
            if [ -n "$_gatygo_why" ]; then
                [ "${1:-}" = quiet ] || gatygo_log warn "routing: '$_gatygo_cat' skipped: $_gatygo_why"
                continue
            fi
            _gatygo_seen="$_gatygo_seen$_gatygo_cat "
            printf '%s %s\n' "$_gatygo_to" "$_gatygo_cat"
        done
    } | jq -Rnc --arg source "$_gatygo_src" --arg rest "$_gatygo_rest" \
        '{$source, $rest, rules: [inputs | split(" ") | {cat: .[1], to: .[0]}]}'
}

# gatygo_routing_own IN OUT OWN_JSON DIRECT_DNS [USER_RULES] — the selected profile IN with its
# routing replaced by the user's choice (OWN_JSON, as gatygo_routing_own_json prints it), to OUT, for
# gatygo_transform with USER_FIRST; DIRECT_DNS as gatygo_direct_dns prints it. USER_RULES, as
# gatygo_rules_json prints them, none by default: the names of the user's sites are asked where these
# go. On any failure (a profile without a tunnel too) exit 1 and leave OUT untouched.
gatygo_routing_own() {
    # -e: an empty IN gives no output, which is a failure too
    if jq -e --argjson own "$3" --arg direct_dns "$4" --argjson user_rules "${5:-[]}" \
          -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/routing.jq" "$1" > "$2.tmp.$$" 2>/dev/null; then
        mv "$2.tmp.$$" "$2"
    else
        rm -f "$2.tmp.$$"
        gatygo_log error "routing: jq failed on the selected config"
        return 1
    fi
}
