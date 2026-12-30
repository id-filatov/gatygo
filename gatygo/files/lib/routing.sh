#!/bin/sh
# The user's own routing, for a subscription whose provider gives none: categories of the geosite.dat
# and geoip.dat of one author, and where each goes. The section `config routing 'routing'` of
# /etc/config/gatygo: option source (the author), option rest (everything else: proxy or direct),
# list block, proxy and direct (geosite:NAME or geoip:NAME). The page checks what it saves; this
# checks again: the file can be edited by hand. The choice the installed config was made with is kept
# beside it, in $GATYGO_STATE/routing.json: while the files of a new one are not here, the other settings
# are applied with that one.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/addr.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/geo.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/fetch.sh"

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

# gatygo_routing_read FILE — print the provider's routing record in FILE as lib/record.jq reads it.
# Whether xray takes a regular expression only xray knows: it is asked for all of them at once, and
# when there is a bad one, for each (more than 20: none of them is taken).
gatygo_routing_read() {
    _gatygo_rt=$(mktemp -d) || return 1
    jq -cRs -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/record.jq" "$1" > "$_gatygo_rt/record" 2>/dev/null \
        || echo '{"state":"unreadable","damaged":true,"rules":[],"notes":["it cannot be read"]}' > "$_gatygo_rt/record"
    jq -c '.rules[].domain[]? | select(startswith("regexp:"))' "$_gatygo_rt/record" > "$_gatygo_rt/all" 2>/dev/null
    if [ -s "$_gatygo_rt/all" ] && ! _gatygo_regexps_ok "$_gatygo_rt/all" "$_gatygo_rt/config.json"; then
        : > "$_gatygo_rt/good"
        if [ "$(wc -l < "$_gatygo_rt/all")" -le 20 ]; then
            while read -r _gatygo_re; do
                printf '%s\n' "$_gatygo_re" > "$_gatygo_rt/one"
                _gatygo_regexps_ok "$_gatygo_rt/one" "$_gatygo_rt/config.json" && cat "$_gatygo_rt/one" >> "$_gatygo_rt/good"
            done < "$_gatygo_rt/all"
        fi
        jq -c --slurpfile all "$_gatygo_rt/all" --slurpfile good "$_gatygo_rt/good" '($all - $good) as $bad
            | .rules |= map(if .domain then .domain -= $bad | select(.domain != []) else . end)
            | if .rules == [] then .state = "unreadable" else . end
            | .notes += ["\($bad | length) expressions of it that xray cannot read are left out"]' "$_gatygo_rt/record" > "$_gatygo_rt/one" \
            && mv "$_gatygo_rt/one" "$_gatygo_rt/record"
    fi
    cat "$_gatygo_rt/record"
    rm -rf "$_gatygo_rt"
}

# _gatygo_regexps_ok FILE CONFIG — exit 0 when xray takes the expressions in FILE; CONFIG is written
_gatygo_regexps_ok() {
    jq -sc '{outbounds: [{protocol: "freedom", tag: "x"}], routing: {rules: [{type: "field", domain: ., outboundTag: "x"}]}}' "$1" > "$2"
    "$GATYGO_XRAY" run -test -c "$2" >/dev/null 2>&1 </dev/null
}

# gatygo_routing_receive DIR LINKS — the routing sent beside the servers of the answer in DIR (body, hdr;
# LINKS 1: a list of links, links.json too) as DIR/provider-routing.json: what gatygo_routing_read makes of
# it, with the sha256 of its address (which may be a secret). No such file: none was sent, or rules in
# the Xray JSON win over it. A record of an address that cannot be downloaded, or is none at all: the one
# from there of the last time. What it lacks is logged when it changes.
gatygo_routing_receive() {
    _gatygo_rp=$1/provider-routing.json _gatygo_ro=$GATYGO_STATE/provider-routing.json _gatygo_rh='' _gatygo_rj=''
    rm -f "$_gatygo_rp"
    [ "$2" != 1 ] || _gatygo_rj=$1/links.json
    _gatygo_rs=$(gatygo_routing_sent "$1/hdr" "$_gatygo_rj") && [ "$_gatygo_rs" != off ] || return 0
    [ "$2" = 1 ] || ! gatygo_routing_in_json "$1/body" || return 0
    : > "$1/record.in"
    case $_gatygo_rs in
        url\ *)
            _gatygo_rh=$(printf '%s' "${_gatygo_rs#url }" | sha256sum | cut -d' ' -f1)
            _gatygo_routing_download "${_gatygo_rs#url }" "$1/record.in" || : > "$1/record.in" ;;
        *) printf '%s' "${_gatygo_rs#data }" > "$1/record.in" ;;
    esac
    gatygo_routing_read "$1/record.in" > "$1/record"
    if [ -n "$_gatygo_rh" ] && jq -e .damaged "$1/record" >/dev/null \
        && [ "$(jq -r .for "$_gatygo_ro" 2>/dev/null)" = "$_gatygo_rh" ]; then
        gatygo_log warn "routing: the provider's record could not be downloaded; the last one is kept"
        # (geo files without its categories made it unreadable: these may have them)
        jq -c 'if .rules != [] then .state = "rules" else . end' "$_gatygo_ro" > "$_gatygo_rp"
        return 0
    fi
    # nothing to use, and nothing wrong with it (a header with geo files alone)
    [ "$(jq -r .state "$1/record")" != none ] || return 0
    jq -c --arg for "$_gatygo_rh" '{$for} + del(.notes, .damaged)' "$1/record" > "$_gatygo_rp"
    if [ "$(cat "$_gatygo_rp")" != "$(cat "$_gatygo_ro" 2>/dev/null)" ]; then
        _gatygo_rl=$(jq -r '(if .state == "unreadable" then ["it cannot be used"] else [] end) + .notes | join("; ")' "$1/record")
        [ -z "$_gatygo_rl" ] || gatygo_log warn "routing: the provider's record: $_gatygo_rl"
    fi
}

# _gatygo_routing_download URL OUT — the file of an autorouting address, 1 MB at most; a page of GitHub
# stands for the file it shows, as in INCY. Not from the home network (lib/profile.jq).
_gatygo_routing_download() {
    printf '%s' "$1" | jq -Rse -L "${GATYGO_LIB:-/usr/lib/gatygo}" 'include "profile"; url' >/dev/null || return 1
    case $1 in https://github.com/*/*/blob/*) set -- "$(printf '%s' "$1" | sed 's|^https://github.com/\([^/]*/[^/]*\)/blob/|https://raw.githubusercontent.com/\1/|')" "$2" ;; esac
    _gatygo_rc=$(gatygo_curl -sS --connect-timeout 10 --max-time 30 --max-filesize 1048576 --proto '=http,https' \
        -L --max-redirs 3 --proto-redir '=https' -o "$2" "$1") && [ "$_gatygo_rc" = 200 ] && [ "$(wc -c < "$2")" -le 1048576 ]
}

# gatygo_routing_mode SUB_BODY HEADERS_ENV — print whose routing counts: `provider`, or `own`, the
# user's to choose, when nothing the provider sends has any; `unreadable` is `own` with a record of the
# provider's that gatygo cannot use. (Whether the config is made with it yet: gatygo_routing_pending.)
# The record (gatygo_routing_receive) is kept beside HEADERS_ENV, as provider-routing.json; rules in the
# Xray JSON win over it. The one the config is made with is in routing.json, as the user's choice is.
gatygo_routing_mode() {
    if gatygo_routing_in_json "$1"; then echo provider; return; fi
    case $(jq -r .state "${2%/*}/provider-routing.json" 2>/dev/null) in
        rules) echo provider ;;
        unreadable) echo unreadable ;;
        *) echo own ;;
    esac
}

# gatygo_routing_record SUB_BODY HEADERS_ENV — print the file of the provider's record when that is what
# counts; exit 1 and nothing printed: it is not
gatygo_routing_record() {
    [ "$(jq -r .state "${2%/*}/provider-routing.json" 2>/dev/null)" = rules ] && ! gatygo_routing_in_json "$1" || return 1
    printf '%s\n' "${2%/*}/provider-routing.json"
}

# gatygo_routing_reject RECORD — the file RECORD is not used from now on
gatygo_routing_reject() {
    jq -c '.state = "unreadable"' "$1" > "$1.tmp" && chmod 600 "$1.tmp" && mv "$1.tmp" "$1"
}

# _gatygo_routing_is_record JSON — exit 0 when it is a record of the provider's, not a choice of the user's
_gatygo_routing_is_record() { printf '%s' "$1" | jq -e 'has("strategy")' >/dev/null 2>&1; }

# gatygo_routing_record_geo JSON — print "MARK GEOSITE_URL GEOIP_URL" of the geo files the record JSON needs
# (lib/geo.sh): its own, or the default ones when it gives none. Exit 1: it names no category.
gatygo_routing_record_geo() {
    printf '%s' "$1" | jq -er --arg base "$GATYGO_GEO_DEFAULT_BASE" '
        if any(.rules[] | (.domain // .ip // [])[]; startswith("geosite:") or startswith("geoip:")) then
            .geo // "\($base)/geosite.dat \($base)/geoip.dat"
            | (if startswith("\($base)/geosite.dat ") then "default " else "record " end) + .
        else empty end'
}

# gatygo_routing_record_known RECORD ASSET_DIR OUT — RECORD without the categories that the geo files
# in ASSET_DIR do not have, to OUT; one warning in the log names them. Exit 1: nothing of it is
# left; 2: a file it needs is not there, or is not a geo file. No OUT then.
gatygo_routing_record_known() {
    : > "$3.cats"
    for _gatygo_n in geosite geoip; do
        grep -q "\"$_gatygo_n:" "$1" || continue
        if ! ucode "${GATYGO_LIB:-/usr/lib/gatygo}/geocat.uc" "$2/$_gatygo_n.dat" > "$3.names" 2>/dev/null; then
            rm -f "$3.cats" "$3.names"
            return 2
        fi
        sed "s/^/$_gatygo_n:/" "$3.names" >> "$3.cats"
    done
    # geosite:NAME@ATTRIBUTE, geoip:!NAME
    jq -c --rawfile have "$3.cats" '($have | split("\n") | INDEX(.)) as $h
        | def gone: (startswith("geosite:") or startswith("geoip:"))
            and (split(":") | .[0] as $kind | $h["\($kind):\(.[1] | if $kind == "geoip" then ltrimstr("!") else split("@")[0] end)"] == null);
        .gone = [.rules[] | (.domain // .ip // [])[] | select(gone)]
        | .rules |= map(if .domain then .domain |= map(select(gone | not)) elif .ip then .ip |= map(select(gone | not)) else . end
            | select(.domain != [] and .ip != []))' "$1" > "$3"
    rm -f "$3.cats" "$3.names"
    _gatygo_rl=$(jq -r '.gone[:20] | join(" ")' "$3")
    [ -z "$_gatygo_rl" ] || gatygo_log warn "routing: left out, the geo files have no such category: $_gatygo_rl"
    [ "$(jq '.rules | length' "$3")" != 0 ] || { rm -f "$3"; return 1; }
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
    gatygo_routing_own_json quiet >/dev/null && [ "$(gatygo_routing_mode "$1" "$2")" != provider ] || return 1
    gatygo_routing_own_json "${3:-}"
}

# gatygo_routing_mark OWN_JSON — the mark of the geo files the choice needs (lib/geo.sh)
gatygo_routing_mark() {
    printf '%s' "$1" | jq -r '.source | if . == "loyalsoldier" then "default" else . end'
}

# _gatygo_routing_whose STAGE — the mark of the geo files at hand: those staged in STAGE when their
# download went through (the installed ones confirmed by it too), else the installed ones
_gatygo_routing_whose() { if [ -f "$1/.urls" ]; then cat "$1/.mark" 2>/dev/null; else gatygo_geo_mark; fi; }

# _gatygo_routing_at_hand JSON STAGE — exit 0 when the choice, or the provider's record, JSON can be built
# now: the files at hand are its author's (the record's: from its addresses), or it names no category
# and needs none
_gatygo_routing_at_hand() {
    if _gatygo_routing_is_record "$1"; then
        _gatygo_rg=$(gatygo_routing_record_geo "$1") || return 0
        [ "$(_gatygo_routing_whose "$2")" = "${_gatygo_rg%% *}" ] || return 1
        if [ -f "$2/.urls" ]; then [ "$(cat "$2/.urls")" = "${_gatygo_rg#* }" ] || return 1
        else
            _gatygo_rg=${_gatygo_rg#* }
            gatygo_geo_source_matches "${_gatygo_rg% *}" "${_gatygo_rg#* }" || return 1
        fi
        for _gatygo_n in geosite.dat geoip.dat; do [ -s "$2/$_gatygo_n" ] || [ -s "$GATYGO_ASSETS/$_gatygo_n" ] || return 1; done
        return 0
    fi
    [ "$(printf '%s' "$1" | jq '.rules | length')" != 0 ] || return 0
    _gatygo_rk=$(gatygo_routing_mark "$1")
    [ "$(_gatygo_routing_whose "$2")" = "$_gatygo_rk" ] || return 1
    for _gatygo_n in $(_gatygo_geo_files "$_gatygo_rk"); do
        [ -s "$2/$_gatygo_n" ] || [ -s "$GATYGO_ASSETS/$_gatygo_n" ] || return 1
    done
}

# _gatygo_routing_wanted SUB_BODY HEADERS_ENV — print the routing the config should have besides the rules in
# the Xray JSON: the provider's record, else the user's choice; exit 1 and nothing printed: none
_gatygo_routing_wanted() {
    if _gatygo_rq=$(gatygo_routing_record "$1" "$2"); then cat "$_gatygo_rq"; else gatygo_routing_choice "$1" "$2" quiet; fi
}

# gatygo_routing_in_force SUB_BODY HEADERS_ENV STAGE — print the routing to build a config with from the
# files at hand: the one wanted (_gatygo_routing_wanted); while its files are not here (or, with none
# wanted any more, those the subscription needs) the one of the installed config. Exit 1 and nothing
# printed: none; 2: there is one, and its files are not here either (RAM after a reboot): no config can
# be built.
gatygo_routing_in_force() {
    _gatygo_rx=0
    if _gatygo_rw=$(_gatygo_routing_wanted "$1" "$2"); then
        _gatygo_rx=1
        # (the choice once more: what is wrong with it goes to the log)
        if _gatygo_routing_at_hand "$_gatygo_rw" "$3"; then gatygo_routing_choice "$1" "$2" || printf '%s\n' "$_gatygo_rw"; return 0; fi
    elif [ "$(gatygo_routing_mode "$1" "$2")" = provider ] || ! gatygo_routing_geo_other "$1" "$2"; then
        return 1
    fi
    _gatygo_rw=$(cat "$GATYGO_STATE/routing.json" 2>/dev/null)
    # not the record that turned out to be of no use (gatygo_routing_reject)
    [ "$(printf '%s' "$_gatygo_rw" | jq -c '.state = "unreadable"' 2>/dev/null)" != "$(cat "${2%/*}/provider-routing.json" 2>/dev/null)" ] || _gatygo_rw=''
    [ -z "$_gatygo_rw" ] || _gatygo_routing_at_hand "$_gatygo_rw" "$3" || return 2
    [ "$_gatygo_rx" = 0 ] || gatygo_log info "routing: the new one waits for its geo files; the config keeps the routing of before"
    [ -n "$_gatygo_rw" ] || return 1
    printf '%s\n' "$_gatygo_rw"
}

# gatygo_routing_pending SUB_BODY HEADERS_ENV — exit 0 when the provider's record, or the choice of the
# settings, is not what the installed config was made with, or it was made with one that is gone
gatygo_routing_pending() {
    _gatygo_rw=$(_gatygo_routing_wanted "$1" "$2") || _gatygo_rw=''
    [ "$_gatygo_rw" != "$(cat "$GATYGO_STATE/routing.json" 2>/dev/null)" ]
}

# _gatygo_routing_theirs SUB_BODY HEADERS_ENV — exit 0 when an update without a choice of the user's
# would have geo files for this subscription (links name no geo data, the record beside them may)
_gatygo_routing_theirs() {
    if _gatygo_rw=$(gatygo_routing_record "$1" "$2"); then gatygo_routing_record_geo "$(cat "$_gatygo_rw")" >/dev/null; return; fi
    ! gatygo_is_key "$GATYGO_SUB_URL" && ! gatygo_way_links "$GATYGO_SUB_URL" && gatygo_geo_urls "$2" "$1" >/dev/null
}

# gatygo_routing_geo_other SUB_BODY HEADERS_ENV — exit 0 when the settings and this subscription need geo
# files of another source than the installed ones: only an update brings them
gatygo_routing_geo_other() {
    [ -s "$1" ] || return 1
    if _gatygo_ro=$(gatygo_routing_choice "$1" "$2" quiet); then
        [ "$(gatygo_routing_mark "$_gatygo_ro")" != "$(gatygo_geo_mark)" ]
    elif _gatygo_ro=$(gatygo_routing_record "$1" "$2"); then
        _gatygo_ro=$(gatygo_routing_record_geo "$(cat "$_gatygo_ro")") || return 1
        [ "${_gatygo_ro%% *}" = "$(gatygo_geo_mark)" ] || return 0
        _gatygo_ro=${_gatygo_ro#* }
        ! gatygo_geo_source_matches "${_gatygo_ro% *}" "${_gatygo_ro#* }"
    else
        case $(gatygo_geo_mark) in '' | default) return 1 ;; esac
        _gatygo_routing_theirs "$1" "$2"
    fi
}

# gatygo_routing_geo_none SUB_BODY HEADERS_ENV — exit 0 when they need none
gatygo_routing_geo_none() {
    [ -s "$1" ] && ! gatygo_routing_choice "$1" "$2" quiet >/dev/null && ! _gatygo_routing_theirs "$1" "$2"
}

# gatygo_routing_known OWN_JSON STAGE ASSET_DIR — print OWN_JSON without the categories that the geo files
# in ASSET_DIR (made by gatygo_stage_assets of STAGE) do not have, one warning in the log names them.
# Exit 1: those are not the files of the chosen author, or not geo files at all.
gatygo_routing_known() {
    if [ "$(printf '%s' "$1" | jq '.rules | length')" = 0 ]; then printf '%s\n' "$1"; return 0; fi
    _gatygo_rk=$(gatygo_routing_mark "$1") _gatygo_rh=$(_gatygo_routing_whose "$2")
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
# gatygo_transform with MADE 1; DIRECT_DNS as gatygo_direct_dns prints it. USER_RULES, as
# gatygo_rules_json prints them, none by default: the names of the user's sites are asked where these
# go. On any failure (a profile without a tunnel too) exit 1 and leave OUT untouched.
gatygo_routing_own() { _gatygo_routing_build "$1" "$2" --argjson "$3" "$4" "${5:-[]}"; }

# gatygo_routing_provider IN OUT RECORD DIRECT_DNS [USER_RULES] — the same with the provider's record in the
# file RECORD, for gatygo_transform with MADE 1; DIRECT_DNS: when it gives none of its own
gatygo_routing_provider() { _gatygo_routing_build "$1" "$2" --slurpfile "$3" "$4" "${5:-[]}"; }

# _gatygo_routing_build IN OUT OPTION OWN DIRECT_DNS USER_RULES — OPTION: how jq is given OWN
_gatygo_routing_build() {
    # -e: an empty IN gives no output, which is a failure too
    if jq -e "$3" own "$4" --arg direct_dns "$5" --argjson user_rules "$6" \
          -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/routing.jq" "$1" > "$2.tmp.$$" 2>/dev/null; then
        mv "$2.tmp.$$" "$2"
    else
        gatygo_room "${2%/*}" || _gatygo_noroom=1
        rm -f "$2.tmp.$$"
        gatygo_log error "routing: jq failed on the selected config"
        return 1
    fi
}

# _gatygo_routing_categories DIR MARK — print the categories of the geo files marked so in DIR,
# [{name, count}]; Loyalsoldier's are not counted (null), that takes half a minute. Exit 1: a file is not
# there, or is no geo file.
_gatygo_routing_categories() {
    _gatygo_lw=count; [ "$2" != default ] || _gatygo_lw=''
    _gatygo_ln=$(for _gatygo_n in $(_gatygo_geo_files "$2"); do
        _gatygo_lx=$(ucode "${GATYGO_LIB:-/usr/lib/gatygo}/geocat.uc" "$1/$_gatygo_n" $_gatygo_lw 2>/dev/null) || exit 1
        printf '%s\n' "$_gatygo_lx" | sed "s/^/${_gatygo_n%.dat}:/"
    done) || return 1
    printf '%s\n' "$_gatygo_ln" | jq -Rnc '[inputs | split(" ") | {name: .[0], count: (.[1] | if . then tonumber else null end)}]'
}

# _gatygo_routing_installed MARK — the same of the installed files, marked so. Kept in
# $GATYGO_RUN/geo-names, with what `ls` says of the files below it: the page asks often, and they are read
# when they changed.
_gatygo_routing_installed() {
    # shellcheck disable=SC2046
    _gatygo_lk="$1 $(cd "$GATYGO_ASSETS" && ls -linL $(_gatygo_geo_files "$1") 2>/dev/null)"
    if [ "$(sed 1d "$GATYGO_RUN/geo-names" 2>/dev/null)" != "$_gatygo_lk" ]; then
        _gatygo_lc=$(_gatygo_routing_categories "$GATYGO_ASSETS" "$1") || return 1
        mkdir -p "$GATYGO_RUN" && printf '%s\n%s\n' "$_gatygo_lc" "$_gatygo_lk" > "$GATYGO_RUN/geo-names.$$" \
            && mv "$GATYGO_RUN/geo-names.$$" "$GATYGO_RUN/geo-names"
    fi
    head -n 1 "$GATYGO_RUN/geo-names"
}

# _gatygo_routing_files MARK — print "WHERE SIZE TIME" of the installed files marked so: flash or ram, the
# bytes of all, the date of the newest (the author's, or when the
# router last found that he has the same); exit 1: they are not there
_gatygo_routing_files() {
    gatygo_geo_in_place "$1" || return 1
    _gatygo_fw=flash _gatygo_fs=0 _gatygo_ft=0
    for _gatygo_n in $(_gatygo_geo_files "$1"); do
        [ ! -L "$GATYGO_ASSETS/$_gatygo_n" ] || _gatygo_fw=ram
        _gatygo_fs=$((_gatygo_fs + $(ls -lnL "$GATYGO_ASSETS/$_gatygo_n" | awk '{ print $5 }')))
        _gatygo_fm=$(date -r "$GATYGO_ASSETS/$_gatygo_n" +%s)
        [ "$_gatygo_fm" -le "$_gatygo_ft" ] || _gatygo_ft=$_gatygo_fm
    done
    echo "$_gatygo_fw $_gatygo_fs $_gatygo_ft"
}

# gatygo_routing_json — the routing for the page:
#   mode     provider, own, unreadable (gatygo_routing_mode), or none: no subscription
#   source, rest, groups   the user's choice as saved, no source when there is none: {block, proxy, direct}
#            of geosite:NAME and geoip:NAME. mode provider: the rules of the chosen country instead
#            (lib/view.jq), without my rules; more: how many of each group are not in it; mixed
#   missing  categories of the choice that the files here do not have; none while they are not here
#   files    {where: flash, ram or null, size, time}: the geo files of the choice, or of the provider
#   saved    mode provider: the settings hold a choice, which is not in force
#   pending  the installed config is not made with this routing yet
gatygo_routing_json() {
    _gatygo_js=$GATYGO_STATE/subscription.json _gatygo_jh=$GATYGO_STATE/headers.env
    _gatygo_jm=none _gatygo_jp=false _gatygo_jk=false _gatygo_jf='' _gatygo_jx=''
    _gatygo_jo=$(gatygo_routing_own_json quiet)
    if [ -n "$GATYGO_SUB_URL" ] && [ -s "$_gatygo_js" ]; then
        _gatygo_jm=$(gatygo_routing_mode "$_gatygo_js" "$_gatygo_jh")
        ! gatygo_routing_pending "$_gatygo_js" "$_gatygo_jh" || _gatygo_jp=true
    fi
    if [ "$_gatygo_jm" = provider ]; then
        [ -z "$_gatygo_jo" ] || _gatygo_jk=true
        _gatygo_jf=$(_gatygo_routing_files "$(gatygo_geo_mark)")
    elif [ -n "$_gatygo_jo" ]; then
        _gatygo_ja=$(gatygo_routing_mark "$_gatygo_jo")
        if [ "$(gatygo_geo_mark)" = "$_gatygo_ja" ] && _gatygo_jf=$(_gatygo_routing_files "$_gatygo_ja"); then
            _gatygo_jx=$(_gatygo_routing_installed "$_gatygo_ja" \
                | jq -c --argjson own "$_gatygo_jo" 'INDEX(.name) as $have | [$own.rules[].cat | select($have[.] == null)]')
        fi
    fi
    if [ "$_gatygo_jm" != provider ]; then
        printf '%s' "${_gatygo_jo:-null}" | jq -c '(. // {source: null, rest: "proxy", rules: []}) as $own | ["block", "proxy", "direct"] as $all
            | $own + {mixed: false, more: ($all | map({(.): 0}) | add), groups: ($all | map(. as $to | {($to): [$own.rules[] | select(.to == $to) | .cat]}) | add)}'
    elif _gatygo_jr=$(gatygo_routing_record "$_gatygo_js" "$_gatygo_jh"); then
        jq -c -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/view.jq" "$_gatygo_jr"
    else
        _gatygo_jt=$(mktemp) || return 1
        gatygo_sub_select "$_gatygo_js" "$GATYGO_PROFILE" "$_gatygo_jt" >/dev/null
        jq -c -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/view.jq" "$_gatygo_jt"
        rm -f "$_gatygo_jt"
    fi | jq -c --arg mode "$_gatygo_jm" --argjson missing "${_gatygo_jx:-[]}" --arg files "$_gatygo_jf" \
        --argjson saved "$_gatygo_jk" --argjson pending "$_gatygo_jp" \
        '($files | split(" ")) as $f | {$mode, source: (.source // null), rest, groups, more, mixed, $missing,
            files: {where: ($f[0] // null), size: ($f[1] // "0" | tonumber), time: ($f[2] // "0" | tonumber)}, $saved, $pending}'
}

# The lists of an author for the page to choose from: his geo files are downloaded in the background, to
# $GATYGO_RUN/geo-lists (RAM), and wait there for Save: the update that follows takes them
# (gatygo_routing_lists_take). One author's at a time. In there: .mark (whose), the files and .urls
# (gatygo_geo_fetch), and at the end names.json (the categories) or .code (why it failed). The lock
# `lists` is the download's. The process that downloaded them stays (.pid) and takes them away when nobody
# asked for them for an hour (GATYGO_LISTS_KEEP seconds).
# What looks at all this and changes it goes one at a time, under flock of the directory $GATYGO_RUN: the
# kernel lets go of it whatever happens to the process. The one in the background does not hold it.

# _gatygo_lists_alone CMD [ARG...] — run CMD so; its exit status
_gatygo_lists_alone() {
    mkdir -p "$GATYGO_RUN"
    ( flock 9; "$@" ) 9< "$GATYGO_RUN"
}

# _gatygo_lists_is PID — exit 0 when that is a process of `gatygo routing lists` (what is left of a dead one
# may be the number of another program by now)
_gatygo_lists_is() { [ -n "$1" ] && tr '\0' ' ' 2>/dev/null < "/proc/$1/cmdline" | grep -q 'gatygo routing lists'; }

# _gatygo_lists_runs — exit 0 when the download runs
_gatygo_lists_runs() { _gatygo_lists_is "$(cat "$GATYGO_RUN/lists.lock/pid" 2>/dev/null)"; }

# _gatygo_lists_kill PID — the process PID of `gatygo routing lists` goes, with its curl or its sleep
_gatygo_lists_kill() {
    _gatygo_lists_is "$1" || return 0
    # shellcheck disable=SC2046
    kill $(cat /proc/[0-9]*/stat 2>/dev/null | awk -v top="$1" '{ up[$1] = $4 }
        END { for (p in up) { for (i = p; i in up && i != top; i = up[i]); if (i == top) print p } }') 2>/dev/null
}

# gatygo_routing_lists_drop [MARK] — the files that wait go, and a download that runs; with MARK only
# those marked so
gatygo_routing_lists_drop() { _gatygo_lists_alone _gatygo_lists_drop "$@"; }
_gatygo_lists_drop() {
    [ -z "${1:-}" ] || [ "$(cat "$GATYGO_RUN/geo-lists/.mark" 2>/dev/null)" = "$1" ] || return 0
    # the lock first: a download that ends right now leaves .pid before it lets go of the lock
    _gatygo_lp=$(cat "$GATYGO_RUN/lists.lock/pid" 2>/dev/null)
    _gatygo_lists_kill "${_gatygo_lp:-$(cat "$GATYGO_RUN/geo-lists/.pid" 2>/dev/null)}"
    gatygo_unlock lists
    rm -rf "$GATYGO_RUN/geo-lists"
}

# gatygo_routing_lists_expire — they go when nobody asked for them for an hour: for the page, when the
# process that would have done it was killed
gatygo_routing_lists_expire() { [ ! -e "$GATYGO_RUN/geo-lists" ] || _gatygo_lists_alone _gatygo_lists_expire; }
_gatygo_lists_expire() {
    [ "$(_gatygo_lists_left)" -gt 0 ] || _gatygo_lists_runs || _gatygo_lists_drop
}

# _gatygo_lists_left — print how many seconds they have left (0: a clock that was set back, too)
_gatygo_lists_left() {
    _gatygo_lt=$(date -r "$GATYGO_RUN/geo-lists" +%s 2>/dev/null) || { echo 0; return; }
    _gatygo_lt=$(($(date +%s) - _gatygo_lt)) _gatygo_lh=${GATYGO_LISTS_KEEP:-3600}
    [ "$_gatygo_lt" -ge 0 ] && [ "$_gatygo_lt" -lt "$_gatygo_lh" ] && echo $((_gatygo_lh - _gatygo_lt)) || echo 0
}

# gatygo_routing_lists_take MARK STAGE [URLS] — the files that wait, marked so (and from URLS, as in .urls),
# to STAGE as gatygo_geo_fetch leaves them there. Exit 1: there are none; a caller that downloads them itself
# then calls gatygo_routing_lists_drop MARK first: not two downloads of the same files at the same time.
gatygo_routing_lists_take() { _gatygo_lists_alone _gatygo_lists_take "$@"; }
_gatygo_lists_take() {
    _gatygo_ld=$GATYGO_RUN/geo-lists
    [ -s "$_gatygo_ld/names.json" ] && [ "$(cat "$_gatygo_ld/.mark")" = "$1" ] \
        && { [ -z "${3:-}" ] || [ "$(cat "$_gatygo_ld/.urls")" = "$3" ]; } && mv "$_gatygo_ld" "$2/.lists" || return 1
    _gatygo_lists_kill "$(cat "$2/.lists/.pid" 2>/dev/null)"
    mv "$2/.lists"/*.dat "$2/.lists/.urls" "$2/"
    rm -rf "$2/.lists"
}

_gatygo_lists_say() { jq -nc --arg state "$1" --arg code "${2:-}" '{$state} + (if $code == "" then {} else {$code} end) + {categories: []}'; }

# _gatygo_lists_in_use MARK — exit 0 when the installed files are those marked so, whoever wanted them;
# sets _gatygo_lu, the URLs of the author's
_gatygo_lists_in_use() {
    _gatygo_lu=$(gatygo_geo_author_urls "$1")
    { [ "$(gatygo_geo_mark)" = "$1" ] || gatygo_geo_source_matches "${_gatygo_lu% *}" "${_gatygo_lu#* }"; } && gatygo_geo_in_place "$1"
}

# gatygo_routing_lists SOURCE — print {state, categories: [{name, count}]} at once: ready (the author's files
# are in use, or wait), downloading (it was started, now or before), or error with a code:
# unknown_source, download_failed, no_room, damaged. An error is told once, the next call tries again.
gatygo_routing_lists() {
    case $1 in roscomvpn | allow-domains | loyalsoldier) ;; *) _gatygo_lists_say error unknown_source; return 1 ;; esac
    _gatygo_lists_alone _gatygo_lists_answer "$1"
}
_gatygo_lists_answer() {
    _gatygo_ld=$GATYGO_RUN/geo-lists _gatygo_lq=$1
    [ "$1" != loyalsoldier ] || _gatygo_lq=default
    if [ -d "$_gatygo_ld" ]; then
        _gatygo_lists_expire
        [ "$(cat "$_gatygo_ld/.mark" 2>/dev/null)" = "$_gatygo_lq" ] || _gatygo_lists_drop
    fi
    # those in use, whoever wanted them
    if _gatygo_lists_in_use "$_gatygo_lq" && _gatygo_lc=$(_gatygo_routing_installed "$_gatygo_lq"); then
        _gatygo_lists_drop
        printf '%s' "$_gatygo_lc" | jq -c '{state: "ready", categories: .}'
        return 0
    fi
    # the lock before the outcome: the download leaves it last
    if _gatygo_lists_runs; then _gatygo_lists_say downloading; return 0; fi
    if [ -s "$_gatygo_ld/names.json" ] && jq -c '{state: "ready", categories: .}' "$_gatygo_ld/names.json" 2>/dev/null; then
        touch -c "$_gatygo_ld"
        return 0
    fi
    if [ -d "$_gatygo_ld" ]; then
        _gatygo_lc=$(cat "$_gatygo_ld/.code" 2>/dev/null)
        _gatygo_lists_drop
        # (no code: it was killed)
        _gatygo_lists_say error "${_gatygo_lc:-download_failed}"
        return 0
    fi
    # the same files are on their way: the choice is saved and an update runs, or they come again after a
    # reboot
    if { gatygo_updating && [ "$(uci -q get gatygo.routing.source 2>/dev/null)" = "$1" ]; } \
        || { [ "$(gatygo_geo_mark)" = "$_gatygo_lq" ] && gatygo_geo_restoring && [ ! -e "$GATYGO_RUN/geo-pause" ]; }; then
        _gatygo_lists_say downloading
        return 0
    fi
    # (what is there is of a dead one)
    gatygo_unlock lists
    if mkdir -p "$_gatygo_ld" "$GATYGO_RUN/lists.lock" && echo "$_gatygo_lq" > "$_gatygo_ld/.mark"; then
        # (a subshell: a function with redirections keeps the old stdout open, and rpcd would wait for it)
        (_gatygo_lists_download "$_gatygo_ld" "$_gatygo_lq" "$_gatygo_lu") </dev/null >/dev/null 2>&1 9<&- &
        echo "$!" > "$GATYGO_RUN/lists.lock/pid"
    fi
    _gatygo_lists_say downloading
}

# _gatygo_lists_leave — the files go, unless asked for at this very moment (the process that waits for it does
# not stop itself, as _gatygo_lists_drop would)
_gatygo_lists_leave() { [ "$(_gatygo_lists_left)" -gt 0 ] || rm -rf "$GATYGO_RUN/geo-lists"; }

# _gatygo_lists_download DIR MARK URLS — the download, in a subshell in the background, and what becomes of
# the files. Whoever takes them or drops them stops it.
_gatygo_lists_download() {
    read -r _gatygo_lp _gatygo_x < /proc/self/stat
    # all of the files are wanted, not what is newer than the installed ones
    GATYGO_ASSETS=$1
    if ! gatygo_geo_fetch "${3% *}" "${3#* }" "$1"; then _gatygo_lr=$_gatygo_gx
    elif gatygo_geo_damaged "$1" || ! _gatygo_routing_categories "$1" "$2" > "$1/names.tmp"; then _gatygo_lr=damaged
    else _gatygo_lr=''
    fi
    rm -f "$GATYGO_RUN/direct-names"
    if [ -z "$_gatygo_lr" ]; then echo "$_gatygo_lp" > "$1/.pid"; mv "$1/names.tmp" "$1/names.json"
    else rm -f "$1"/*.dat "$1/names.tmp"; echo "$_gatygo_lr" > "$1/.code"
    fi
    gatygo_unlock lists
    while [ "$(cat "$1/.pid" 2>/dev/null)" = "$_gatygo_lp" ]; do
        _gatygo_ls=$(_gatygo_lists_left)
        if [ "$_gatygo_ls" -gt 0 ]; then sleep "$_gatygo_ls"
        else _gatygo_lists_alone _gatygo_lists_leave
        fi
    done
}

# gatygo_routing_find SOURCE TEXT — print {state: ready, categories: [NAME]}: those of the author's that hold
# the site TEXT (as gatygo_rule_domain_ok takes it, lib/rules.sh) or the address TEXT; or {state: error} with a code:
# unknown_source, bad_text (exit 1), no_lists (gatygo_routing_lists downloads them, this does not),
# damaged. The files may go while they are read: the search holds them open, not the lock.
gatygo_routing_find() {
    case $1 in roscomvpn | allow-domains) _gatygo_lq=$1 ;; loyalsoldier) _gatygo_lq=default ;; *) _gatygo_lists_say error unknown_source; return 1 ;; esac
    _gatygo_lx=$2 _gatygo_ln=geosite
    if ! gatygo_rule_domain_ok "$2"; then
        _gatygo_ln=geoip
        _gatygo_lx=$(gatygo_addr_norm "$2") && [ "$_gatygo_lx" = "${_gatygo_lx%/*}" ] || { _gatygo_lists_say error bad_text; return 1; }
    fi
    mkdir -p "$GATYGO_RUN"
    (
        flock 9
        _gatygo_ld=$GATYGO_RUN/geo-lists
        if ! { [ -s "$_gatygo_ld/names.json" ] && [ "$(cat "$_gatygo_ld/.mark")" = "$_gatygo_lq" ]; }; then
            _gatygo_ld=$GATYGO_ASSETS
            _gatygo_lists_in_use "$_gatygo_lq" || { _gatygo_lists_say error no_lists; exit; }
        fi
        # allow-domains has no addresses
        case " $(_gatygo_geo_files "$_gatygo_lq") " in *" $_gatygo_ln.dat "*) ;; *) echo '{"state":"ready","categories":[]}'; exit ;; esac
        if _gatygo_lc=$({ flock -u 9; ucode "${GATYGO_LIB:-/usr/lib/gatygo}/geocat.uc" /proc/self/fd/8 find "$_gatygo_lx"; } 8< "$_gatygo_ld/$_gatygo_ln.dat" 2>/dev/null); then
            printf '%s' "$_gatygo_lc" | jq -Rnc --arg kind "$_gatygo_ln" '{state: "ready", categories: [inputs | "\($kind):\(.)"]}'
        else _gatygo_lists_say error damaged
        fi
    ) 9< "$GATYGO_RUN"
}
