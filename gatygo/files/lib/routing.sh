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
# settings, is not what the installed config was made with
gatygo_routing_pending() {
    _gatygo_rw=$(_gatygo_routing_wanted "$1" "$2") && [ "$_gatygo_rw" != "$(cat "$GATYGO_STATE/routing.json" 2>/dev/null)" ]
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
# gatygo_transform with USER_FIRST; DIRECT_DNS as gatygo_direct_dns prints it. USER_RULES, as
# gatygo_rules_json prints them, none by default: the names of the user's sites are asked where these
# go. On any failure (a profile without a tunnel too) exit 1 and leave OUT untouched.
gatygo_routing_own() { _gatygo_routing_build "$1" "$2" --argjson "$3" "$4" "${5:-[]}"; }

# gatygo_routing_provider IN OUT RECORD DIRECT_DNS [USER_RULES] — the same with the provider's record in the
# file RECORD, for gatygo_transform with USER_FIRST 2; DIRECT_DNS: when it gives none of its own
gatygo_routing_provider() { _gatygo_routing_build "$1" "$2" --slurpfile "$3" "$4" "${5:-[]}"; }

# _gatygo_routing_build IN OUT OPTION OWN DIRECT_DNS USER_RULES — OPTION: how jq is given OWN
_gatygo_routing_build() {
    # -e: an empty IN gives no output, which is a failure too
    if jq -e "$3" own "$4" --arg direct_dns "$5" --argjson user_rules "$6" \
          -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/routing.jq" "$1" > "$2.tmp.$$" 2>/dev/null; then
        mv "$2.tmp.$$" "$2"
    else
        rm -f "$2.tmp.$$"
        gatygo_log error "routing: jq failed on the selected config"
        return 1
    fi
}
