#!/bin/sh
# The user's own routing, for a subscription whose provider gives none: categories of the geosite.dat
# and geoip.dat of one author, and where each goes. The section `config routing 'routing'` of
# /etc/config/gatygo: option source (the author), option rest (everything else: proxy or direct),
# list block, proxy and direct (geosite:NAME or geoip:NAME). The page checks what it saves; this
# checks again: the file can be edited by hand.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/addr.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/geo.sh"

# gatygo_routing_in_json SUB_BODY — exit 0 when a profile of the subscription has routing of its own: a
# rule besides the last catch-all and the local network going direct, or a geo category other than
# `private` named anywhere in it. jq prints `!` for one, and the addresses of the local rules it
# does not know: a single router's, a subnet.
gatygo_routing_in_json() {
    jq -r -L "${GATYGO_LIB:-/usr/lib/gatygo}" 'include "profile";
        def list: if type == "string" then split(",") else . // [] end;
        .[] | . as $cfg
        | ((.routing.rules // []) | if has_catch_all(.) then .[:-1] else . end | .[]
            | if protocol_of($cfg; .outboundTag) == "freedom" and (has("ip") or has("domain"))
                and (keys - ["type", "ruleTag", "outboundTag", "network", "ip", "domain"]) == []
                and ((.domain | list) - ["geosite:private"]) == []
              then (.ip | list)[] | select(IN("geoip:private", "::1", "::1/128", local_ranges[]) | not) else "!" end),
          (.. | strings, (objects | keys[]) | select(startswith("geosite:") or startswith("geoip:"))
            | select(IN("geosite:private", "geoip:private") | not) | "!")' "$1" 2>/dev/null | sort -u | {
        while read -r _gatygo_ra; do
            _gatygo_ra=$(gatygo_addr_norm "$_gatygo_ra") && gatygo_addr_local "$_gatygo_ra" || exit 0
        done
        exit 1
    }
}

# gatygo_routing_mode SUB_BODY HEADERS_ENV — print whose routing is in force: `provider`, or `own`, the
# user's to choose, when nothing the provider sends has any. HEADERS_ENV is not looked at yet.
gatygo_routing_mode() {
    if gatygo_routing_in_json "$1"; then echo provider; else echo own; fi
}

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

# gatygo_routing_choice SUB_BODY HEADERS_ENV [quiet] — print the user's choice (gatygo_routing_own_json)
# when it is in force; exit 1 and nothing printed when there is none or the provider gives routing
gatygo_routing_choice() {
    # quiet first: no warnings about a choice that is not in force
    gatygo_routing_own_json quiet >/dev/null && [ "$(gatygo_routing_mode "$1" "$2")" = own ] || return 1
    gatygo_routing_own_json "${3:-}"
}

# gatygo_routing_mark OWN_JSON — the mark of the geo files the choice needs (lib/geo.sh)
gatygo_routing_mark() {
    printf '%s' "$1" | jq -r '.source | if . == "loyalsoldier" then "default" else . end'
}

# gatygo_routing_geo_other SUB_BODY HEADERS_ENV — exit 0 when the settings and this subscription need geo
# files of another source than the installed ones: only an update brings them
gatygo_routing_geo_other() {
    [ -s "$1" ] || return 1
    if _gatygo_ro=$(gatygo_routing_choice "$1" "$2" quiet); then
        [ "$(gatygo_routing_mark "$_gatygo_ro")" != "$(gatygo_geo_mark)" ]
    else
        case $(gatygo_geo_mark) in '' | default) return 1 ;; esac
        gatygo_geo_named "$1"
    fi
}

# gatygo_routing_geo_none SUB_BODY HEADERS_ENV — exit 0 when they need none
gatygo_routing_geo_none() {
    [ -s "$1" ] && ! gatygo_geo_named "$1" && ! gatygo_routing_choice "$1" "$2" quiet >/dev/null
}

# gatygo_routing_known OWN_JSON STAGE ASSET_DIR — print OWN_JSON without the categories that the geo files
# in ASSET_DIR (made by gatygo_stage_assets of STAGE) do not have, one warning in the log names them.
# Exit 1: those are not the files of the chosen author, or not geo files at all.
gatygo_routing_known() {
    _gatygo_rk=$(gatygo_routing_mark "$1")
    if [ -f "$2/geosite.dat" ] || [ -f "$2/geoip.dat" ]; then _gatygo_rh=$(cat "$2/.mark" 2>/dev/null); else _gatygo_rh=$(gatygo_geo_mark); fi
    : > "$3.cats"
    for _gatygo_n in $(_gatygo_geo_files "$_gatygo_rk"); do
        if [ "$_gatygo_rh" != "$_gatygo_rk" ] || [ ! -s "$3/$_gatygo_n" ]; then
            gatygo_log error "routing: $(_gatygo_geo_whose "$_gatygo_rk") geo files are not here"
            return 1
        fi
        if ! ucode "${GATYGO_LIB:-/usr/lib/gatygo}/geocat.uc" "$3/$_gatygo_n" > "$3.names" 2>/dev/null; then
            # where the update looks for what failed
            mkdir -p "$GATYGO_RUN" && echo "$_gatygo_n is not a geo file" > "$GATYGO_RUN/xray-test.log"
            gatygo_log error "routing: $_gatygo_n of $(_gatygo_geo_whose "$_gatygo_rk") geo files is not a geo file"
            return 1
        fi
        sed "s/^/${_gatygo_n%.dat}:/" "$3.names" >> "$3.cats"
    done
    _gatygo_rl=$(printf '%s' "$1" | jq -r --rawfile have "$3.cats" '($have | split("\n")) as $h | [.rules[].cat | select(IN($h[]) | not)] | join(" ")')
    [ -z "$_gatygo_rl" ] || gatygo_log warn "routing: left out, $(_gatygo_geo_whose "$_gatygo_rk") geo files have no such category: $_gatygo_rl"
    printf '%s' "$1" | jq -c --arg gone "$_gatygo_rl" '($gone | split(" ")) as $g | .rules |= map(select(.cat | IN($g[]) | not))'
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
