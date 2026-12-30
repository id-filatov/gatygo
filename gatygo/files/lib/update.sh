#!/bin/sh
# The update cycle: core → fetch → validate → geo → select → transform → test → swap,
# plus the pieces the CLI reuses for `select`.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/hwid.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/headers.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/subscription.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/transform.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/check.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/fetch.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/geo.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/core.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/relay.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/rules.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/routing.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/suburl.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/dns.sh"

GATYGO_INIT=${GATYGO_INIT:-/etc/init.d/gatygo}

# _gatygo_record FILE RESULT CODE MESSAGE [PROFILE] [RESTARTED] [TEXT] — write an outcome file and log the message.
# Exit 1: it could not be written
_gatygo_record() {
    _gatygo_rf=$1; shift
    _gatygo_rt="RESULT=$(gatygo_shquote "$1")
CODE=$(gatygo_shquote "$2")
TIME=$(date +%s)
MESSAGE=$(gatygo_shquote "$3")
PROFILE=$(gatygo_shquote "${4:-}")
RESTARTED=$(gatygo_shquote "${5:-0}")
TEXT=$(gatygo_shquote "${6:-}")"
    _gatygo_rw=0
    { printf '%s\n' "$_gatygo_rt" > "$_gatygo_rf.tmp" && mv "$_gatygo_rf.tmp" "$_gatygo_rf"; } 2>/dev/null \
        || { _gatygo_rw=1; rm -f "$_gatygo_rf.tmp"; }
    case $1 in
        error) gatygo_log error "$3" ;;
        warning) gatygo_log warn "$3" ;;
        *) gatygo_log info "$3" ;;
    esac
    return "$_gatygo_rw"
}

# gatygo_result RESULT CODE MESSAGE [PROFILE] [RESTARTED] [TEXT] — record the outcome of an update for
# the UI and log it. CODE is a stable name of the cause (the page picks its wording by it); MESSAGE is
# for the log; TEXT is for the page: what the provider says, or the cause of core_failed (as
# gatygo_core_ensure prints it), or no_memory with write_failed when it was /tmp. One small file in the state dir, overwritten each time: the panel shows
# the last real result right after a reboot instead of nothing until the boot-time update has run.
# With a full flash it goes to the run dir, and counts there until one fits on the flash (gatygo_result_file).
gatygo_result() {
    mkdir -p "$GATYGO_STATE" "$GATYGO_RUN" && chmod 700 "$GATYGO_STATE"
    if _gatygo_record "$GATYGO_STATE/last-update.env" "$@"; then
        rm -f "$GATYGO_RUN/last-update.env"
    else
        GATYGO_LOG_QUIET=1 _gatygo_record "$GATYGO_RUN/last-update.env" "$@"
    fi
    return 0
}

# gatygo_select_result RESULT CODE MESSAGE [PROFILE] [RESTARTED] — the same for a switch of the
# profile, kept apart: a switch neither hides a failed update nor counts as one. In the run dir
# (tmpfs); the next update applies the saved profile again and drops it.
gatygo_select_result() {
    mkdir -p "$GATYGO_RUN"
    _gatygo_record "$GATYGO_RUN/last-select.env" "$@"
}

# gatygo_xray_test CONFIG ASSET_DIR — `xray run -test`; on failure log the tail of xray's output and
# keep the whole of it in $GATYGO_RUN/xray-test.log (the update looks there for what failed). exit 2: killed
# for want of memory
gatygo_xray_test() {
    _gatygo_out=$(XRAY_LOCATION_ASSET=$2 "$GATYGO_XRAY" run -test -c "$1" 2>&1)
    _gatygo_xrc=$?
    [ "$_gatygo_xrc" != 0 ] || return 0
    mkdir -p "$GATYGO_RUN" && printf '%s\n' "$_gatygo_out" > "$GATYGO_RUN/xray-test.log"
    if [ "$_gatygo_xrc" = 137 ]; then gatygo_log error "xray -test was killed: the router ran out of memory"; return 2; fi
    gatygo_log error "xray -test failed: $(printf '%s' "$_gatygo_out" | grep -v -e '^Xray ' -e '^A unified' | tail -n 3 | tr '\n' ' ')"
    return 1
}

# gatygo_stage_assets STAGE TESTDIR — TESTDIR gets the staged dats plus the current ones for the rest.
# A staged dat is hard-linked when it can be (both in /tmp), a current one that links to a dat in
# RAM is linked to it: the default ones are 28 MB of RAM. A geoip.dat that the staged source does
# not have (STAGE/.mark) is left out: it goes when that one is installed.
gatygo_stage_assets() {
    for _gatygo_n in $(_gatygo_geo_files "$(cat "$1/.mark" 2>/dev/null)"); do
        if [ -f "$1/$_gatygo_n" ]; then ln -f "$1/$_gatygo_n" "$2/$_gatygo_n" 2>/dev/null || cp -p "$1/$_gatygo_n" "$2/$_gatygo_n"
        elif [ -L "$GATYGO_ASSETS/$_gatygo_n" ]; then ln -s "$(readlink "$GATYGO_ASSETS/$_gatygo_n")" "$2/$_gatygo_n"
        elif [ -f "$GATYGO_ASSETS/$_gatygo_n" ]; then cp -p "$GATYGO_ASSETS/$_gatygo_n" "$2/$_gatygo_n"
        fi
    done
}

# _gatygo_install SRC DST MODE — copy then rename inside DST's directory (atomic on the same fs)
_gatygo_install() {
    cp -p "$1" "$2.tmp" && chmod "$3" "$2.tmp" && mv "$2.tmp" "$2"
}

# gatygo_swap NEW_XRAY STAGE [OWN_JSON] — install the config and any staged dat that differs; prints
# changed|unchanged. STAGE/.mark: the staged dats are not those an Xray JSON names (lib/geo.sh); one of
# these replaces a link to one in RAM, and that one goes. OWN_JSON: the routing the config is made with,
# the user's or the provider's record. exit 1: the config could not be written, 2: the dats could not,
# 3: no room in RAM for the ones in use; nothing is installed.
gatygo_swap() {
    if [ -n "${3:-}" ] || [ -s "$GATYGO_STATE/routing.json" ] || [ -f "$2/.mark" ]; then _gatygo_swap_own "$1" "$2" "${3:-}"; return; fi
    _gatygo_changed=0
    if [ ! -f "$GATYGO_STATE/xray.json" ] || [ "$(sha256sum < "$1")" != "$(sha256sum < "$GATYGO_STATE/xray.json")" ]; then
        cp -p "$1" "$GATYGO_STATE/xray.json.new" && chmod 600 "$GATYGO_STATE/xray.json.new" || { _gatygo_swap_undo; return 1; }
        _gatygo_changed=1
    fi
    mkdir -p "$GATYGO_ASSETS"
    # one after the other, there may be no room for both beside the old ones: those are kept in RAM
    # until the new ones are in
    _gatygo_so=$(mktemp -d) _gatygo_sn='' _gatygo_sr=2
    for _gatygo_n in geosite.dat geoip.dat; do
        [ -f "$2/$_gatygo_n" ] || continue
        _gatygo_as=$GATYGO_ASSETS/$_gatygo_n
        if [ -L "$_gatygo_as" ] || [ ! -f "$_gatygo_as" ] || [ "$(sha256sum < "$2/$_gatygo_n")" != "$(sha256sum < "$_gatygo_as")" ]; then
            if { { [ ! -e "$_gatygo_as" ] && [ ! -L "$_gatygo_as" ]; } || cp -dp "$_gatygo_as" "$_gatygo_so/" \
                || { gatygo_room "$_gatygo_so" || _gatygo_sr=3; false; }; } \
                && _gatygo_install "$2/$_gatygo_n" "$_gatygo_as" 644; then
                _gatygo_changed=1 _gatygo_sn="$_gatygo_sn $_gatygo_n"
                continue
            fi
            rm -f "$_gatygo_as.tmp"
            for _gatygo_n in $_gatygo_sn; do
                rm -f "$GATYGO_ASSETS/$_gatygo_n"
                if [ -e "$_gatygo_so/$_gatygo_n" ] || [ -L "$_gatygo_so/$_gatygo_n" ]; then
                    # (renamed: half a file under its own name would be taken for a good one)
                    cp -dp "$_gatygo_so/$_gatygo_n" "$GATYGO_ASSETS/$_gatygo_n.tmp" && mv "$GATYGO_ASSETS/$_gatygo_n.tmp" "$GATYGO_ASSETS/$_gatygo_n" \
                        || { rm -f "$GATYGO_ASSETS/$_gatygo_n.tmp"; gatygo_log error "geo: $_gatygo_n could not be put back"; }
                fi
            done
            rm -rf "$_gatygo_so"; _gatygo_swap_undo
            return "$_gatygo_sr"
        else
            touch "$_gatygo_as"
        fi
    done
    rm -rf "$_gatygo_so"
    for _gatygo_n in $_gatygo_sn; do rm -f "$GATYGO_GEO_TMP/$_gatygo_n"; done
    _gatygo_put "$GATYGO_STATE/xray.json" || return 1
    [ "$_gatygo_changed" = 1 ] && echo changed || echo unchanged
}

# _gatygo_swap_own NEW_XRAY STAGE OWN_JSON — gatygo_swap for a config with the user's routing or the
# provider's record, for the first one after it (OWN_JSON empty), and for dats with a mark. Its
# categories and its geo files change together, and a config that names what its files lack would leave
# the home network without internet after a power cut: every new file is first put beside the one in
# use, and the record of the new files, geo-source.env.new, comes last; from then on the start finishes
# what was cut short (gatygo_geo_settle), before it nothing has changed. (Dats in RAM are lost with the
# power, and are downloaded again: by the record, for the new config.)
_gatygo_swap_own() {
    _gatygo_changed=0 _gatygo_dch=0 _gatygo_srec=''
    if [ ! -f "$GATYGO_STATE/xray.json" ] || [ "$(sha256sum < "$1")" != "$(sha256sum < "$GATYGO_STATE/xray.json")" ]; then
        cp -p "$1" "$GATYGO_STATE/xray.json.new" && chmod 600 "$GATYGO_STATE/xray.json.new" || { _gatygo_swap_undo; return 1; }
        _gatygo_changed=1
    fi
    if [ "$(cat "$GATYGO_STATE/routing.json" 2>/dev/null)" != "$3" ]; then
        # (empty: the choice goes)
        printf '%s' "$3" > "$GATYGO_STATE/routing.json.new" && chmod 600 "$GATYGO_STATE/routing.json.new" || { _gatygo_swap_undo; return 1; }
    fi
    if [ -f "$2/.urls" ]; then
        _gatygo_geo_prepare "$2" || { _gatygo_swap_undo; return 2; }
        _gatygo_su=$(cat "$2/.urls")
        _gatygo_srec=$(_gatygo_geo_record_text "${_gatygo_su% *}" "${_gatygo_su#* }" "$(cat "$2/.mark" 2>/dev/null)")
        [ "$_gatygo_dch" = 0 ] || _gatygo_changed=1
    fi
    if [ -n "$_gatygo_srec" ] && { [ "$_gatygo_dch" = 1 ] || [ "$_gatygo_srec" != "$(cat "$GATYGO_STATE/geo-source.env" 2>/dev/null)" ]; }; then
        # on the flash, all of them, before the one that says so
        printf '%s\n' "$_gatygo_srec" > "$GATYGO_STATE/geo-source.env.tmp" && sync \
            && mv "$GATYGO_STATE/geo-source.env.tmp" "$GATYGO_STATE/geo-source.env.new" || { _gatygo_swap_undo; return 1; }
        gatygo_geo_settle || return 1
    else
        _gatygo_put "$GATYGO_STATE/xray.json" && _gatygo_put "$GATYGO_STATE/routing.json" || return 1
    fi
    [ "$_gatygo_changed" = 1 ] && echo changed || echo unchanged
}

# _gatygo_swap_undo — drop the files of an installation that did not come to its record
_gatygo_swap_undo() {
    for _gatygo_n in "$GATYGO_STATE/xray.json" "$GATYGO_STATE/routing.json" "$GATYGO_ASSETS/geosite.dat" "$GATYGO_ASSETS/geoip.dat" \
        "$GATYGO_GEO_TMP/geosite.dat" "$GATYGO_GEO_TMP/geoip.dat"; do
        if [ -e "$_gatygo_n.new" ] || [ -L "$_gatygo_n.new" ]; then rm -f "$_gatygo_n.new"; fi
    done
    rm -f "$GATYGO_STATE/geo-source.env.tmp"
}

# gatygo_apply_profile SUB_JSON STAGE [HEADERS_ENV [fallback]] — select the UCI profile, put the provider's
# routing record in, or the user's own routing when the provider gives none (lib/routing.sh), transform,
# test with the dats that would be installed, swap. HEADERS_ENV: the headers SUB_JSON came with (an
# update: the choice of the settings, or a failure); by default the cached ones, and the routing the
# files at hand allow (gatygo_routing_in_force), as with `fallback` and with a record.
# Prints the profile used. exit 0, 3 = fallback profile used, 1 = failed, 4 = nothing is built until the
# geo files are here ($GATYGO_RUN/apply-wanted: their arrival builds it).
# The swap outcome (changed|unchanged) goes to GATYGO_SWAP_RESULT and to $GATYGO_RUN/swap-result,
# because callers usually run this inside a command substitution; `failed` when the tested config could
# not be written, `memory` when /tmp (RAM) had no room for it, `nogeo` when its dats could not, `record` when it
# could not be made with the provider's record, or xray does not take it: the caller tries without. With the cached headers that is done here,
# and the record is not used any more when that works.
gatygo_apply_profile() {
    rm -f "$GATYGO_RUN/xray-test.log" "$GATYGO_RUN/swap-result"
    # what a power cut left of the last one: finished, or dropped
    gatygo_geo_settle || return 1
    _gatygo_swap_undo
    _gatygo_noroom=0
    _gatygo_t=$(mktemp -d) || { _gatygo_apply_failed; return 1; }
    _gatygo_prof=$(gatygo_sub_select "$1" "$GATYGO_PROFILE" "$_gatygo_t/selected.json")
    _gatygo_sel=$?
    if [ "$_gatygo_sel" -eq 1 ]; then _gatygo_apply_failed; return 1; fi
    _gatygo_ur=$(gatygo_rules_json)
    mkdir -p "$_gatygo_t/assets"
    gatygo_stage_assets "$2" "$_gatygo_t/assets"
    _gatygo_made=0 _gatygo_ar=$(gatygo_routing_record "$1" "${3:-$GATYGO_STATE/headers.env}")
    if [ -n "${3:-}" ] && [ -z "${4:-}" ] && [ -z "$_gatygo_ar" ]; then
        _gatygo_ch=$(gatygo_routing_choice "$1" "$3")
    else
        _gatygo_ch=$(gatygo_routing_in_force "$1" "${3:-$GATYGO_STATE/headers.env}" "$2")
        if [ $? = 2 ]; then mkdir -p "$GATYGO_RUN" && : > "$GATYGO_RUN/apply-wanted"; rm -rf "$_gatygo_t"; return 4; fi
    fi
    # only the record that came last can be turned down
    [ -z "$_gatygo_ar" ] || [ "$_gatygo_ch" = "$(cat "$_gatygo_ar")" ] || _gatygo_ar=''
    if [ -n "$_gatygo_ch" ] && _gatygo_routing_is_record "$_gatygo_ch"; then
        _gatygo_made=1
        printf '%s\n' "$_gatygo_ch" > "$_gatygo_t/record"
        gatygo_routing_record_known "$_gatygo_t/record" "$_gatygo_t/assets" "$_gatygo_t/known"
        _gatygo_ak=$?
        [ "$_gatygo_ak" != 1 ] || gatygo_log warn "routing: the geo files have none of the categories of the provider's routing"
        if [ "$_gatygo_ak" != 0 ] || ! gatygo_routing_provider "$_gatygo_t/selected.json" "$_gatygo_t/selected.json" "$_gatygo_t/known" "$(gatygo_direct_dns)" "$_gatygo_ur"; then
            _gatygo_apply_failed || return 1
            _gatygo_apply_without "$@"; return
        fi
    elif [ -n "$_gatygo_ch" ]; then
        _gatygo_made=1
        if ! _gatygo_ok=$(gatygo_routing_known "$_gatygo_ch" "$2" "$_gatygo_t/assets") \
            || ! gatygo_routing_own "$_gatygo_t/selected.json" "$_gatygo_t/selected.json" "$_gatygo_ok" "$(gatygo_direct_dns)" "$_gatygo_ur"; then
            _gatygo_apply_failed; return 1
        fi
    fi
    if ! gatygo_transform "$_gatygo_t/selected.json" "$_gatygo_t/xray.json" "$GATYGO_TPROXY_PORT" "$GATYGO_DNS_PORT" \
            "$GATYGO_MARK_DEC" "$GATYGO_LOGLEVEL" "$GATYGO_CHECK_PORT" "$(gatygo_check_secret)" "$_gatygo_ur" "$_gatygo_made"; then
        _gatygo_apply_failed; return 1
    fi
    gatygo_xray_test "$_gatygo_t/xray.json" "$_gatygo_t/assets"
    case $? in
        0) ;;
        2) _gatygo_noroom=1; _gatygo_apply_failed; return 1 ;;
        *) _gatygo_apply_failed || return 1; _gatygo_apply_without "$@"; return ;;
    esac
    mkdir -p "$GATYGO_RUN"
    GATYGO_SWAP_RESULT=$(gatygo_swap "$_gatygo_t/xray.json" "$2" "$_gatygo_ch")
    case $? in
        0) ;;
        2)
            echo nogeo > "$GATYGO_RUN/swap-result"
            gatygo_log error "geo: the new geo files could not be written: is the router's flash full?"
            rm -rf "$_gatygo_t"; return 1 ;;
        3)
            rm -rf "$_gatygo_t"
            echo nogeo_memory > "$GATYGO_RUN/swap-result"
            gatygo_log error "geo: the geo files could not be replaced: the router ran out of memory (is /tmp full?)"
            return 1 ;;
        *)
            echo failed > "$GATYGO_RUN/swap-result"
            gatygo_log error "the new config could not be written: is the router's flash full?"
            rm -rf "$_gatygo_t"; return 1 ;;
    esac
    printf '%s\n' "$GATYGO_SWAP_RESULT" > "$GATYGO_RUN/swap-result"
    rm -f "$GATYGO_RUN/apply-wanted"
    # xray.json carries no profile name: keep it next to the config, so status knows the profile
    # in use whatever the later updates end with. Rewritten only when it changes (flash wear).
    if [ "$(cat "$GATYGO_STATE/profile" 2>/dev/null)" != "$_gatygo_prof" ]; then
        printf '%s\n' "$_gatygo_prof" > "$_gatygo_t/profile" && _gatygo_install "$_gatygo_t/profile" "$GATYGO_STATE/profile" 600
    fi
    # the user's rules the installed config was built with: `gatygo rules` holds the statuses back
    # until they match the settings (lib/route.sh)
    if [ "$(cat "$GATYGO_STATE/rules.json" 2>/dev/null)" != "$_gatygo_ur" ]; then
        printf '%s\n' "$_gatygo_ur" > "$_gatygo_t/rules.json" && _gatygo_install "$_gatygo_t/rules.json" "$GATYGO_STATE/rules.json" 600
    fi
    rm -rf "$_gatygo_t"
    printf '%s\n' "$_gatygo_prof"
    return "$_gatygo_sel"
}

# _gatygo_apply_failed — drop the files of a gatygo_apply_profile that failed; exit 1 when it was for want of
# memory (told in swap-result): the config is not to blame then, nor is the provider's record
_gatygo_apply_failed() {
    { [ "$_gatygo_noroom" = 0 ] && [ -n "$_gatygo_t" ] && gatygo_room "$_gatygo_t"; } || _gatygo_noroom=1
    [ -z "$_gatygo_t" ] || rm -rf "$_gatygo_t"
    [ "$_gatygo_noroom" = 1 ] || return 0
    mkdir -p "$GATYGO_RUN" && echo memory > "$GATYGO_RUN/swap-result"
    gatygo_log error "the config could not be built: the router ran out of memory (is /tmp full?)"
    return 1
}

# _gatygo_apply_without SUB_JSON STAGE [HEADERS_ENV [fallback]] — the end of a gatygo_apply_profile that did not
# work out: when it was with the provider's record (_gatygo_ar), without it
_gatygo_apply_without() {
    [ -n "$_gatygo_ar" ] || return 1
    if [ -n "${3:-}" ]; then
        mkdir -p "$GATYGO_RUN" && echo record > "$GATYGO_RUN/swap-result"
        return 1
    fi
    cp -p "$_gatygo_ar" "$_gatygo_ar.was" && gatygo_routing_reject "$_gatygo_ar" || return 1
    gatygo_apply_profile "$1" "$2"
    _gatygo_aw=$?
    case $_gatygo_aw in
        # the record is not to blame
        1 | 4) mv "$GATYGO_STATE/provider-routing.json.was" "$GATYGO_STATE/provider-routing.json" ;;
        *) rm -f "$GATYGO_STATE/provider-routing.json.was"; _gatygo_record_refused ;;
    esac
    return "$_gatygo_aw"
}
_gatygo_record_refused() { gatygo_log warn "routing: xray does not take the config with the provider's routing; it is not used"; }

# _gatygo_reload — re-submit the procd instance when the service runs: procd restarts xray only
# if xray.json or a geo file changed. `start` is used on purpose: `reload` is the settings-changed
# hook of the init script and would kick another update.
_gatygo_reload() {
    [ -x "$GATYGO_INIT" ] || return 0
    gatygo_update_to_init
    "$GATYGO_INIT" running xray >/dev/null 2>&1 || return 0
    "$GATYGO_INIT" start >/dev/null 2>&1
}

# _gatygo_sub_download SAVED_WAY HWID DIR [ADDRESS] — download the subscription into DIR/body, DIR/hdr
# and DIR/headers.env. The addresses: the link, then the spares kept for it (lib/suburl.sh); or
# ADDRESS alone ("<kind> <url>", as _gatygo_at gives it). On each,
# the ways of asking (lib/fetch.sh): gatygo's own name, SAVED_WAY, the rest. An answer is one of:
#   no 200 to gatygo's name            not a failure of the address (a server may refuse or drop
#                                      a name it does not know): the next way; nor is its 200
#                                      without Xray JSON an answer of the address (below)
#   none (curl failed)                 the address is down: the next address; to mixed-json maybe only
#                                      its /json is: the next way
#   not 200, to mixed-json             the server has no /json: the next way
#   5xx, 408, 429, to SAVED_WAY        an outage, maybe of that way alone: the next way
#   not 200, to another way            the address refused: the next address, unless it already
#                                      answered 200 (a refusal of a name: no other name is tried)
#   200, the device limit reached      stop: a refusal (_gatygo_refusal), whatever servers are beside it
#   200, a Xray JSON list              done, but for two cases (gatygo_sub_kind):
#     no server in it is one           it is a message in place of the subscription, kept in
#                                      _gatygo_told, its headers in DIR/told.env: the next way
#     one server, to gatygo's name     the same message may be on a real address: one more way is
#                                      asked, and its list is taken when its servers are others;
#                                      SAVED_WAY speaks for itself, that one server is dropped then
#   200, a list of links               kept (lib/links.jq) and the next way: it has no routing, Xray JSON
#                                      from any way goes first; done at once when SAVED_WAY brought
#                                      one the last time too (_gatygo_way_l)
#   200, anything else                 the next way; to SAVED_WAY a page in place of its answer, an outage
#                                      of it (but a word on the device ID in the headers is an answer)
# An address that answered 200 is the last one tried. Only the link's first request retries (the
# page stays locked while an update runs); gatygo's name is no such request unless it is
# SAVED_WAY, and is given 10 s at most. Sets _gatygo_used (the address), _gatygo_at (the address
# that answered, as "<kind> <url>"), _gatygo_got (the way), _gatygo_code (the status of
# the link's first request in a way other than gatygo's name and /json, else that of gatygo's name)
# and _gatygo_refused (1 when SAVED_WAY was refused: the next update starts over), _gatygo_outage (SAVED_WAY
# is out, and no address had an answer for it after that: the status, or none); _gatygo_links is 1 when the
# subscription is a list of links. exit 0 done, 1 no address answered 200 or SAVED_WAY is out
# (_gatygo_outage_holds), 2 the device limit, 5 the router is out of memory (whatever the answers were: they may
# have been cut short), 3 an address answered, but no way gave a subscription; with 1 and 3 _gatygo_told may say why (_gatygo_told_by: the way that got it), and
# DIR/nohwid.env has the headers of an answer to another name than gatygo's own that wants the device ID
# (x-hwid-not-supported; _gatygo_ownhwid is 1 when gatygo's name got one). With 2 and with _gatygo_told,
# DIR/rows.json has the rows. _gatygo_other is 1 when another name than gatygo's own was answered 200.
_gatygo_sub_download() {
    _gatygo_links=0 _gatygo_lkind=''
    rm -rf "$3/links"
    _gatygo_sub_ask "$@"
    _gatygo_sa=$?
    [ "$_gatygo_sa" = 0 ] || gatygo_room "$3" || return 5
    [ "$_gatygo_sa" != 5 ] || return 5
    # (the link itself may be up)
    if [ "$_gatygo_rest" = 1 ]; then
        case $_gatygo_sa in [13]) _gatygo_sub_rest "$@"; _gatygo_rc=$?; [ "$_gatygo_rc" = 1 ] || return "$_gatygo_rc" ;; esac
        # (nor do links to gatygo's own name, where Xray JSON is in use and no spare address has answered SAVED_WAY)
        [ -z "$_gatygo_outage" ] || [ "$_gatygo_way_l" = 1 ] || [ "${_gatygo_lgot:-}" != gatygo ] || _gatygo_lkind=''
    fi
    # the one place where an outage of SAVED_WAY is decided on: the servers in use stay, whatever the other
    # names got, but for the device limit, a Xray JSON list of several servers (one may be a message on a
    # real address), and links where links are in use
    # (a page to SAVED_WAY, and no word from the others: not_recognised, which keeps the servers too)
    if [ "$_gatygo_outage:$_gatygo_sa:$_gatygo_lkind:$_gatygo_told$_gatygo_ownhwid" = 200:3::0 ] && [ ! -f "$3/nohwid.env" ]; then
        _gatygo_outage=''
        _gatygo_outage_unsure
    fi
    if [ -n "$_gatygo_outage" ]; then
        case $_gatygo_sa:$_gatygo_jkind:$_gatygo_way_l$_gatygo_lkind:${_gatygo_told:+1}$_gatygo_ownhwid in
            2:* | 0:many:* | [13]:*:1many:*) ;;
            # (nobody else said a thing)
            1:*:[01]:0) _gatygo_outage_unsure ;;
            *) if _gatygo_outage_holds; then
                _gatygo_told='' _gatygo_told_by='' _gatygo_ownhwid=0 _gatygo_code=$_gatygo_outage
                rm -f "$3/nohwid.env"
                return 1
            fi ;;
        esac
    fi
    # SAVED_WAY got a message, another name one server: that is the message too
    case $1 in '' | gatygo) ;; *)
        [ "$_gatygo_sa:$_gatygo_jkind:$_gatygo_told_by" != "0:one:$1" ] || _gatygo_sa=3
        # (one server as a link: the same)
        case $_gatygo_sa:$_gatygo_lkind:$_gatygo_told_by in [13]:one:"$1") return "$_gatygo_sa" ;; esac ;;
    esac
    case $_gatygo_sa:$_gatygo_lkind in [13]:?*) ;; *) return "$_gatygo_sa" ;; esac
    _gatygo_links_take "$3"
}

# _gatygo_outage_holds — exit 0 while an outage of the saved way is one: until updates that had another
# answer to pass over have seen it for 3 days; then the other answers count. sub-way.env has the seconds seen
# so far, 1 after a gap that was left out, and the time of the last such update; it goes when the saved way
# answers. The seconds are those between two such updates in a row. The first gap of 3 days or more is left
# out: two outages with nothing known between them, or a clock set right (so there are 3 such updates at
# least). The router's clock may be unset after a boot: in its first 10 minutes nothing is noted and nothing ends
_gatygo_outage_holds() {
    [ -n "$(gatygo_way_saved "$GATYGO_SUB_URL")" ] && _gatygo_clock_set || return 0
    _gatygo_now=$(date +%s)
    # shellcheck disable=SC2046
    set -- $(_gatygo_env_get "$(gatygo_way_file)" GATYGO_WAY_OUT)
    # (one number: the time of the first such update, as the version before noted it)
    [ $# != 1 ] || set -- 0 0 "$1"
    _gatygo_seen=${1:-0} _gatygo_left=${2:-0} _gatygo_gap=$((_gatygo_now - ${3:-$_gatygo_now}))
    if [ "$_gatygo_gap" -ge 259200 ] && [ "$_gatygo_left" = 0 ]; then
        _gatygo_left=1
    elif [ "$_gatygo_gap" -gt 0 ]; then
        _gatygo_seen=$((_gatygo_seen + _gatygo_gap))
    fi
    gatygo_way_out "$_gatygo_seen $_gatygo_left $_gatygo_now"
    [ "$_gatygo_seen" -lt 259200 ]
}

# _gatygo_outage_unsure — an update in which nobody else had an answer either: the link may be down, the time
# up to the next one that has does not count, and the first gap after it may be left out again
_gatygo_outage_unsure() {
    [ -n "$(gatygo_way_saved "$GATYGO_SUB_URL")" ] && _gatygo_clock_set || return 0
    # shellcheck disable=SC2046
    set -- $(_gatygo_env_get "$(gatygo_way_file)" GATYGO_WAY_OUT)
    case $# in
        1) gatygo_way_out "0 0" ;;
        3) gatygo_way_out "$1 0" ;;
    esac
}

# _gatygo_clock_set — exit 0 when the router has been up for 10 minutes
_gatygo_clock_set() {
    _gatygo_up=$(cut -d. -f1 "$GATYGO_SYSROOT/proc/uptime" 2>/dev/null)
    [ "${_gatygo_up:-0}" -ge 600 ]
}

# _gatygo_answers DIR — exit 0 when the 200 in DIR is the provider's answer, not some page: Xray JSON or
# links, servers or a message, or a word on the device in the headers
_gatygo_answers() {
    ! grep -qE "^GATYGO_HWID_(MAX_DEVICES|NOT_SUPPORTED|ALWAYS)='?1'?\$" "$1/headers.env" || return 0
    ! gatygo_sub_validate "$1/body" 2>/dev/null || return 0
    rm -rf "$1/try"; mkdir "$1/try"
    gatygo_sub_links "$1/body" "$1/try"
}

# _gatygo_links_keep DIR — the answer in DIR/body when it is a list of links: kept in DIR/links, one of
# several servers before one of a single server (that may be a message). exit 1: it is not kept
_gatygo_links_keep() {
    [ "$_gatygo_lkind" != many ] || return 1
    rm -rf "$1/try"; mkdir "$1/try"
    gatygo_sub_links "$1/body" "$1/try" || return 1
    _gatygo_lk=$(gatygo_sub_kind "$1/try/body" "$(gatygo_direct_dns)")
    if [ "$_gatygo_lk" = none ]; then _gatygo_told_keep "$1/try/body" "$1"; return 1; fi
    [ -z "$_gatygo_lkind" ] || [ "$_gatygo_lk" = many ] || return 1
    rm -rf "$1/links"; mv "$1/try" "$1/links"; cp "$1/headers.env" "$1/hdr" "$1/links/"
    _gatygo_lkind=$_gatygo_lk _gatygo_lgot=$_gatygo_k _gatygo_lused=$_gatygo_addr _gatygo_lat="$_gatygo_kind $_gatygo_addr"
}

# _gatygo_told_keep BODY DIR — the message in BODY, the answer in DIR as a Xray JSON list, is the provider's:
# the first one, but one to another name goes before one to gatygo's own
_gatygo_told_keep() {
    [ -z "$_gatygo_told" ] || { [ "$_gatygo_told_by" = gatygo ] && [ "$_gatygo_k" != gatygo ]; } || return 0
    _gatygo_tk=$(gatygo_sub_told "$1")
    [ -n "$_gatygo_tk" ] || return 0
    _gatygo_told=$_gatygo_tk _gatygo_told_by=$_gatygo_k
    _gatygo_rows_keep "$2"
}

# _gatygo_rows_keep DIR — the answer in DIR refuses: its headers in DIR/told.env, the names in its body,
# Xray JSON or links, in DIR/rows.json
_gatygo_rows_keep() {
    cp "$1/headers.env" "$1/told.env"
    if gatygo_sub_validate "$1/body" 2>/dev/null; then gatygo_sub_rows "$1/body" > "$1/rows.json"; return; fi
    rm -rf "$1/try"; mkdir "$1/try"
    gatygo_sub_links "$1/body" "$1/try"
    gatygo_sub_rows "$1/try/body" "$1/try/links.json" > "$1/rows.json"
}

# _gatygo_links_take DIR — the list kept in DIR/links is the subscription
_gatygo_links_take() {
    mv "$1/links/body" "$1/links/headers.env" "$1/links/hdr" "$1/links/links.json" "$1/"
    _gatygo_links_note "$1/links.json" "$1/headers.env"
    _gatygo_links=1 _gatygo_got=$_gatygo_lgot _gatygo_used=$_gatygo_lused _gatygo_at=$_gatygo_lat
    [ "${_gatygo_at%% *}" = link ] || gatygo_log info "subscription downloaded from the ${_gatygo_at%% *} address"
}

# _gatygo_links_note LINKS_JSON [HEADERS_ENV] — log how many links were left out; the messages among the
# links go to HEADERS_ENV, after the provider's announcement
_gatygo_links_note() {
    _gatygo_ln=$(jq -r 'if .skipped == 0 then empty else "links: \(.skipped) left out, gatygo cannot use them"
        + (if .insecure > 0 then " (\(.insecure) want a certificate that is not checked: xray has no such option any more)" else "" end) end' "$1")
    [ -z "$_gatygo_ln" ] || gatygo_log info "$_gatygo_ln"
    [ -n "${2:-}" ] || return 0
    _gatygo_ln=$(jq -r '.messages | .[0:10] | join("\n") | .[0:1000]' "$1")
    [ -n "$_gatygo_ln" ] || return 0
    _gatygo_la=$(. "$2" 2>/dev/null; printf '%s' "${GATYGO_ANNOUNCE:-}")
    [ -z "$_gatygo_la" ] || _gatygo_ln=$(printf '%s\n%s' "$_gatygo_la" "$_gatygo_ln")
    printf 'GATYGO_ANNOUNCE=%s\n' "$(gatygo_shquote "$_gatygo_ln")" >> "$2"
}

# _gatygo_sub_ask SAVED_WAY HWID DIR [ADDRESS] — the requests of _gatygo_sub_download
_gatygo_sub_ask() {
    _gatygo_code='' _gatygo_coded=0 _gatygo_pcode='' _gatygo_used='' _gatygo_at='' _gatygo_got='' _gatygo_refused=0 _gatygo_retry=1
    _gatygo_told='' _gatygo_told_by='' _gatygo_one='' _gatygo_other=0 _gatygo_ownhwid=0 _gatygo_outage='' _gatygo_jkind='' _gatygo_rest=0
    rm -f "$3/nohwid.env"
    if [ -n "${4:-}" ]; then
        _gatygo_addrs=$4
    else
        _gatygo_addrs=$(printf 'link %s\n' "$GATYGO_SUB_URL"; gatygo_suburl_spares "$GATYGO_SUB_URL")
    fi
    while read -r _gatygo_kind _gatygo_addr; do
        [ -n "$_gatygo_addr" ] || continue
        _gatygo_answered=0
        for _gatygo_k in $(gatygo_way_list "$1"); do
            # what the last answer was taken for may be for want of room
            gatygo_room "$3" || return 5
            # gatygo's name, not saved: a probe — no retries, and its failure is no error
            _gatygo_probe=0
            [ "$_gatygo_k" = gatygo ] && [ "$1" != gatygo ] && _gatygo_probe=1
            # a /json the server does not have is no error either
            _gatygo_lvl=error
            { [ "$_gatygo_k" != mixed-json ] && [ "$_gatygo_probe" = 0 ]; } || _gatygo_lvl=info
            _gatygo_tries=0
            if [ "$_gatygo_retry" = 1 ] && [ "$_gatygo_probe" = 0 ] && [ "$_gatygo_kind" = link ]; then
                _gatygo_tries=3 _gatygo_retry=0
            fi
            _gatygo_maxt=30
            [ "$_gatygo_probe" = 0 ] || _gatygo_maxt=10
            _gatygo_c=$(gatygo_fetch "$(gatygo_way_url "$_gatygo_k" "$_gatygo_addr")" "$(gatygo_way_ua "$_gatygo_k")" \
                "$2" "$3/body" "$3/hdr" "$_gatygo_tries" "$_gatygo_lvl" "$_gatygo_maxt")
            _gatygo_rc=$?
            [ "$_gatygo_rc" != 3 ] || return 5
            [ "$_gatygo_k" != "$1" ] || _gatygo_one=''
            if [ -n "$_gatygo_one" ]; then
                if [ "$_gatygo_rc" -eq 0 ]; then
                    gatygo_parse_headers "$3/hdr" > "$3/headers.env"
                    [ "$(_gatygo_env_get "$3/headers.env" GATYGO_HWID_MAX_DEVICES)" != 1 ] || { _gatygo_rows_keep "$3"; return 2; }
                fi
                # gatygo's name got one server, at this address: the other name's list, when its servers
                # are others, else that one
                if [ "$_gatygo_rc" -eq 0 ] && gatygo_sub_validate "$3/body" 2>/dev/null \
                    && [ "$(gatygo_sub_kind "$3/body" "$(gatygo_direct_dns)")" != none ] \
                    && [ "$(gatygo_sub_servers "$3/body")" != "$(gatygo_sub_servers "$3/one/body")" ]; then
                    _gatygo_got=$_gatygo_k
                else
                    _gatygo_got=gatygo
                    mv "$3/one/body" "$3/one/hdr" "$3/"
                fi
                gatygo_parse_headers "$3/hdr" > "$3/headers.env"
                _gatygo_used=$_gatygo_addr _gatygo_at="$_gatygo_kind $_gatygo_addr"
                return 0
            fi
            if [ "$_gatygo_kind" = link ]; then
                if [ "$_gatygo_k" = gatygo ]; then
                    [ -n "$_gatygo_pcode" ] || _gatygo_pcode=$_gatygo_c
                elif [ "$_gatygo_k" != mixed-json ] && [ "$_gatygo_coded" = 0 ]; then
                    _gatygo_code=$_gatygo_c _gatygo_coded=1
                fi
            fi
            if [ "$_gatygo_k" = "$1" ]; then
                case $_gatygo_rc:$_gatygo_c in
                    0:*) ;; # (looked at below)
                    2:*) _gatygo_outage=none ;;
                    1:5?? | 1:408 | 1:429) _gatygo_outage=$_gatygo_c ;;
                    # (a spare that turns away the way the link is out for says nothing of it)
                    *) [ -n "$_gatygo_outage" ] || _gatygo_refused=1 ;;
                esac
            fi
            # gatygo's name refused or dropped: the next way
            [ "$_gatygo_rc" -eq 0 ] || [ "$_gatygo_k" != gatygo ] || continue
            if [ "$_gatygo_rc" -eq 2 ]; then
                [ "$_gatygo_k" != mixed-json ] || continue
                [ "$_gatygo_k:$_gatygo_kind" != "$1:link" ] || _gatygo_rest=1
                break
            fi
            if [ "$_gatygo_rc" -ne 0 ]; then
                [ "$_gatygo_k" != mixed-json ] || continue
                [ "$_gatygo_k" != "$1" ] || case $_gatygo_c in 5?? | 408 | 429) continue ;; esac
                [ "$_gatygo_answered" = 0 ] || return 3
                break
            fi
            [ "$_gatygo_probe" = 1 ] || { _gatygo_answered=1; _gatygo_at="$_gatygo_kind $_gatygo_addr"; }
            gatygo_parse_headers "$3/hdr" > "$3/headers.env"
            if [ "$_gatygo_k" = "$1" ]; then
                if _gatygo_answers "$3"; then _gatygo_outage=''; gatygo_way_out; else _gatygo_outage=${_gatygo_outage:-200}; fi
            fi
            [ "$(_gatygo_env_get "$3/headers.env" GATYGO_HWID_MAX_DEVICES)" != 1 ] || { _gatygo_rows_keep "$3"; return 2; }
            [ "$_gatygo_k" = gatygo ] || _gatygo_other=1
            if [ "$(_gatygo_env_get "$3/headers.env" GATYGO_HWID_NOT_SUPPORTED)" = 1 ]; then
                if [ "$_gatygo_k" = gatygo ]; then _gatygo_ownhwid=1; else cp "$3/headers.env" "$3/nohwid.env"; fi
            fi
            if gatygo_sub_validate "$3/body" 2>/dev/null; then
                _gatygo_jkind=$(gatygo_sub_kind "$3/body" "$(gatygo_direct_dns)")
                case $_gatygo_k:$_gatygo_jkind in
                    *:none)
                        _gatygo_told_keep "$3/body" "$3"
                        gatygo_log info "subscription: a message in place of the servers to the $_gatygo_k request"
                        continue ;;
                    gatygo:one)
                        rm -rf "$3/one"; mkdir "$3/one" && mv "$3/body" "$3/hdr" "$3/one/" && _gatygo_one=1
                        continue ;;
                esac
                _gatygo_used=$_gatygo_addr _gatygo_got=$_gatygo_k _gatygo_at="$_gatygo_kind $_gatygo_addr"
                [ "$_gatygo_kind" = link ] || gatygo_log info "subscription downloaded from the $_gatygo_kind address"
                return 0
            fi
            if _gatygo_links_keep "$3" && [ "$_gatygo_way_l" = 1 ] && [ "$_gatygo_k" = "$1" ]; then
                _gatygo_links_take "$3"
                return 0
            fi
        done
        [ "$_gatygo_answered" = 0 ] || return 3
    done <<EOF
$_gatygo_addrs
EOF
    [ "$_gatygo_coded" = 1 ] || _gatygo_code=$_gatygo_pcode
    return 1
}

# _gatygo_sub_rest SAVED_WAY HWID DIR — an app's name, SAVED_WAY, got no answer at the link, and no address had a
# list: maybe that name alone is dropped there. The names after it are asked at the link, for a list of several
# servers (links, where links are in use) or the device limit; whatever else they get says nothing, and is no
# reason to give up the servers in use. exit 0 a list, 2 the limit, 5 no memory, 1 none of it: DIR is as it was
_gatygo_sub_rest() {
    _gatygo_re=$3/rest _gatygo_rg='' _gatygo_rl=0 _gatygo_ra=0
    rm -rf "$_gatygo_re"; mkdir "$_gatygo_re"
    for _gatygo_k in $(gatygo_way_list "$1"); do
        if [ "$_gatygo_ra" = 0 ]; then [ "$_gatygo_k" != "$1" ] || _gatygo_ra=1; continue; fi
        gatygo_room "$_gatygo_re" || return 5
        gatygo_fetch "$(gatygo_way_url "$_gatygo_k" "$GATYGO_SUB_URL")" "$(gatygo_way_ua "$_gatygo_k")" \
            "$2" "$_gatygo_re/body" "$_gatygo_re/hdr" 0 info >/dev/null
        _gatygo_rc=$?
        [ "$_gatygo_rc" != 3 ] || return 5
        if [ "$_gatygo_rc" != 0 ]; then [ "$_gatygo_k" != mixed-json ] || continue; break; fi
        gatygo_parse_headers "$_gatygo_re/hdr" > "$_gatygo_re/headers.env"
        if [ "$(_gatygo_env_get "$_gatygo_re/headers.env" GATYGO_HWID_MAX_DEVICES)" = 1 ]; then
            _gatygo_rows_keep "$_gatygo_re"
            gatygo_room "$_gatygo_re" || return 5
            mv "$_gatygo_re/told.env" "$_gatygo_re/rows.json" "$3/"
            return 2
        fi
        if gatygo_sub_validate "$_gatygo_re/body" 2>/dev/null; then
            [ "$(gatygo_sub_kind "$_gatygo_re/body" "$(gatygo_direct_dns)")" = many ] || continue
            rm -rf "$_gatygo_re/got"; mkdir "$_gatygo_re/got"
            mv "$_gatygo_re/body" "$_gatygo_re/hdr" "$_gatygo_re/headers.env" "$_gatygo_re/got/"
            _gatygo_rg=$_gatygo_k _gatygo_rl=0
            break
        fi
        # (links are kept: Xray JSON to a later name goes before them)
        [ "$_gatygo_way_l" = 1 ] && [ -z "$_gatygo_rg" ] || continue
        rm -rf "$_gatygo_re/try"; mkdir "$_gatygo_re/try"
        gatygo_sub_links "$_gatygo_re/body" "$_gatygo_re/try" \
            && [ "$(gatygo_sub_kind "$_gatygo_re/try/body" "$(gatygo_direct_dns)")" = many ] || continue
        mv "$_gatygo_re/try" "$_gatygo_re/got"; cp "$_gatygo_re/hdr" "$_gatygo_re/headers.env" "$_gatygo_re/got/"
        _gatygo_rg=$_gatygo_k _gatygo_rl=1
    done
    if [ -z "$_gatygo_rg" ]; then gatygo_room "$_gatygo_re" || return 5; return 1; fi
    mv "$_gatygo_re/got/"* "$3/"
    _gatygo_links=$_gatygo_rl _gatygo_got=$_gatygo_rg _gatygo_used=$GATYGO_SUB_URL _gatygo_at="link $GATYGO_SUB_URL" _gatygo_told=''
    [ "$_gatygo_rl" = 0 ] || _gatygo_links_note "$3/links.json" "$3/headers.env"
}

# _gatygo_headers_keep FILE — FILE, the parsed headers of an answer, for the page and the next update,
# with the link they are of (its sha256: the link is a secret): the provider's flags hold for it alone.
# Written only when they change (flash wear)
_gatygo_headers_keep() {
    printf "GATYGO_HEADERS_FOR='%s'\n" "$(printf '%s' "$GATYGO_SUB_URL" | sha256sum | cut -d' ' -f1)" >> "$1"
    [ "$(cat "$1")" = "$(cat "$GATYGO_STATE/headers.env" 2>/dev/null)" ] || _gatygo_install "$1" "$GATYGO_STATE/headers.env" 600
}

# _gatygo_headers_add FILE [all] — of FILE, the parsed headers of an answer without servers, the traffic with
# the term and the announcements (all: every header) take the place of the stored ones; what it lacks stays
# as stored
_gatygo_headers_add() {
    if [ ! -f "$GATYGO_STATE/headers.env" ]; then _gatygo_headers_keep "$1"; return; fi
    (
        . "$1"
        _gatygo_ht='' _gatygo_hs=ANNOUNCE
        if [ "${2:-}" = all ]; then
            # (the limit and the wish for the device ID are what the last answer says)
            _gatygo_ht='HWID_MAX_DEVICES HWID_NOT_SUPPORTED'
            _gatygo_hs="$_gatygo_hs CONTENT_TYPE PROFILE_TITLE UPDATE_INTERVAL GEOSITE_URL GEOIP_URL ROUTING_OFF HWID_ALWAYS"
            _gatygo_hs="$_gatygo_hs SITE_URL SUPPORT_URL NEW_URL NEW_DOMAIN FALLBACK_URL"
        fi
        for _gatygo_hn in $_gatygo_hs; do
            eval "_gatygo_hv=\$GATYGO_$_gatygo_hn"
            # (0: a flag the answer lacks)
            case $_gatygo_hv in '' | 0) ;; *) _gatygo_ht="$_gatygo_ht $_gatygo_hn" ;; esac
        done
        [ -z "$GATYGO_USERINFO_UPLOAD$GATYGO_USERINFO_DOWNLOAD$GATYGO_USERINFO_TOTAL$GATYGO_USERINFO_EXPIRE" ] \
            || _gatygo_ht="$_gatygo_ht USERINFO_UPLOAD USERINFO_DOWNLOAD USERINFO_TOTAL USERINFO_EXPIRE"
        [ -z "$GATYGO_INFO_TEXT" ] || _gatygo_ht="$_gatygo_ht INFO_TEXT INFO_COLOR INFO_BUTTON_TEXT INFO_BUTTON_LINK"
        [ "$GATYGO_EXPIRE_NOTICE" != 1 ] || _gatygo_ht="$_gatygo_ht EXPIRE_NOTICE EXPIRE_LINK"
        for _gatygo_hn in $_gatygo_ht; do
            eval "_gatygo_hv=\$GATYGO_$_gatygo_hn"
            echo "GATYGO_$_gatygo_hn=$(gatygo_shquote "$_gatygo_hv")"
        done > "$1.add"
        . "$GATYGO_STATE/headers.env"
        . "$1.add"
        for _gatygo_hn in $(gatygo_parse_headers /dev/null | cut -d= -f1) GATYGO_HEADERS_FOR; do
            eval "_gatygo_hv=\$$_gatygo_hn"
            echo "$_gatygo_hn=$(gatygo_shquote "$_gatygo_hv")"
        done > "$1.all"
    )
    [ "$(cat "$1.all")" = "$(cat "$GATYGO_STATE/headers.env")" ] || _gatygo_install "$1.all" "$GATYGO_STATE/headers.env" 600
}

# _gatygo_headers_ours — exit 0 when the stored headers, if any, are of this link's provider: another
# link's go with its servers, while those are in use
_gatygo_headers_ours() {
    [ ! -f "$GATYGO_STATE/headers.env" ] || [ "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_HEADERS_FOR 2>/dev/null)" \
        = "$(printf '%s' "$GATYGO_SUB_URL" | sha256sum | cut -d' ' -f1)" ]
}

# _gatygo_headers_told FILE — all of them, of a provider that says why it gives no servers; of the headers
# of another link's provider nothing stays
_gatygo_headers_told() {
    if _gatygo_headers_ours; then
        _gatygo_headers_add "$1" all
    else
        _gatygo_headers_keep "$1"
    fi
}

# _gatygo_refusal CODE MESSAGE [TEXT] — the provider gives no servers, and says so: the update in $_gatygo_w
# ends with that (its headers in told.env, its rows in rows.json). The servers of before are not used any
# more: they go with their config, refused.json tells the page and the init script (gatygo_sub_refused).
# What is the user's stays, the country chosen too. xray stops and the home network goes as on_crash says
# (the init script), unless the VPN is stopped by hand, or a start runs this update and goes on by itself.
_gatygo_refusal() {
    # first: nothing was set up when the provider began to refuse (the page shows the form then)
    _gatygo_before=0 _gatygo_first=false
    if gatygo_sub_refused; then
        _gatygo_before=1
        [ "$(jq .first "$GATYGO_STATE/refused.json" 2>/dev/null)" != true ] || _gatygo_first=true
    elif [ ! -s "$GATYGO_STATE/xray.json" ]; then
        _gatygo_first=true
    fi
    # refused.json goes first: it goes before the config everywhere, should the power go in between
    # (-s: jq exits 0 and prints nothing for an empty rows.json)
    if ! jq -c --arg code "$1" --argjson first "$_gatygo_first" '{$code, rows: ., $first}' "$_gatygo_w/rows.json" > "$_gatygo_w/refused.json" \
        || [ ! -s "$_gatygo_w/refused.json" ]; then
        gatygo_result error write_failed "$2; that could not be written, keeping the current config: the router ran out of memory (is /tmp full?)" "" 0 no_memory
        rm -rf "$_gatygo_w"; return
    fi
    if [ "$(cat "$_gatygo_w/refused.json")" != "$(cat "$GATYGO_STATE/refused.json" 2>/dev/null)" ] \
        && ! _gatygo_install "$_gatygo_w/refused.json" "$GATYGO_STATE/refused.json" 600; then
        rm -f "$GATYGO_STATE/refused.json.tmp"
        gatygo_result error write_failed "$2; that could not be written, keeping the current config: is the router's flash full?"
        rm -rf "$_gatygo_w"; return
    fi
    rm -f "$GATYGO_STATE/xray.json" "$GATYGO_STATE/xray.json.new" "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/profile" \
        "$GATYGO_RUN/last-select.env"
    _gatygo_headers_told "$_gatygo_w/told.env"
    gatygo_fetched_note "$GATYGO_SUB_URL" "$(gatygo_hwid_send)"
    gatygo_result error "$1" "$2; no VPN until it gives servers again" "" 0 "${3:-}"
    rm -rf "$_gatygo_w"
    [ "${GATYGO_STARTING:-}" != 1 ] && [ ! -f "$GATYGO_RUN/stopped" ] && [ -x "$GATYGO_INIT" ] || return 0
    if [ "$_gatygo_before" = 1 ] && [ -f "$GATYGO_RUN/refused" ]; then
        # refused before, all is in place; but the provider's interval may be another
        gatygo_procd_locked "the time of the updates" _gatygo_refused_cron
    else
        gatygo_update_to_init
        GATYGO_SELF_START=1 GATYGO_REFUSED=1 "$GATYGO_INIT" start >/dev/null 2>&1
    fi
}
_gatygo_refused_cron() { [ ! -f "$GATYGO_RUN/refused" ] || gatygo_cron_sync "$(gatygo_update_schedule)"; }

# _gatygo_update_geo — the geo step of an update, for the answer in $_gatygo_w (at most daily while the
# subscription and the URLs are unchanged): the files of the author the user chose, when the provider
# gives no routing (lib/routing.sh), else those of its record beside the servers, else the subscription's
# files, or the default ones when it names geo rules but gives no files (lib/geo.sh). Default
# files the config failed the test with are not downloaded again for this subscription for a day,
# unless they are the user's choice. Sets _gatygo_own (the user's choice) or _gatygo_rec (the file of the
# provider's record) when that is what counts, _gatygo_urls, _gatygo_mark (whose files they are),
# _gatygo_had (whose the installed ones are) and _gatygo_geo_ok, _gatygo_geo_fail, _gatygo_geo_dl.
_gatygo_update_geo() {
    _gatygo_geo_ok=0 _gatygo_geo_fail=0 _gatygo_geo_dl=0 _gatygo_mark='' _gatygo_had=$(gatygo_geo_mark)
    _gatygo_body_sha=$(cat "$_gatygo_w/body" "$_gatygo_w/provider-routing.json" 2>/dev/null | sha256sum | cut -d' ' -f1)
    _gatygo_urls='' _gatygo_rec=''
    if _gatygo_own=$(gatygo_routing_choice "$_gatygo_w/body" "$_gatygo_w/headers.env" quiet); then
        _gatygo_mark=$(gatygo_routing_mark "$_gatygo_own")
        _gatygo_urls=$(gatygo_geo_author_urls "$_gatygo_mark")
    elif _gatygo_rec=$(gatygo_routing_record "$_gatygo_w/body" "$_gatygo_w/headers.env"); then
        if _gatygo_urls=$(gatygo_routing_record_geo "$(cat "$_gatygo_rec")"); then _gatygo_mark=${_gatygo_urls%% *} _gatygo_urls=${_gatygo_urls#* }; fi
    # Links name no geo data.
    elif [ "$_gatygo_links" = 0 ] && _gatygo_urls=$(gatygo_geo_urls "$_gatygo_w/headers.env" "$_gatygo_w/body") \
        && gatygo_geo_is_default "${_gatygo_urls% *}"; then
        _gatygo_mark=default
    fi
    # the same URLs, but the user's files now or until now: their place on the router may be another
    _gatygo_geo_moved=0
    [ "$_gatygo_mark" = "$_gatygo_had" ] || [ "$_gatygo_mark$_gatygo_had" = default ] || _gatygo_geo_moved=1
    if [ -n "$_gatygo_urls" ] \
        && { [ "$_gatygo_sub_changed" = 1 ] || [ "$_gatygo_geo_moved" = 1 ] || gatygo_geo_due \
            || ! gatygo_geo_source_matches "${_gatygo_urls% *}" "${_gatygo_urls#* }"; }; then
        [ -z "$_gatygo_mark" ] || echo "$_gatygo_mark" > "$_gatygo_w/geo/.mark"
        if [ -n "$_gatygo_own" ] && gatygo_routing_lists_take "$_gatygo_mark" "$_gatygo_w/geo"; then
            # the page downloaded them for the choice, a moment before it was saved
            _gatygo_geo_ok=1 _gatygo_geo_dl=1
        elif [ -n "$_gatygo_mark" ] && [ "$_gatygo_mark" = "$_gatygo_had" ] && gatygo_geo_restoring; then
            # the download after a reboot runs: not a second 28 MB at the same time
            _gatygo_geo_fail=3
        elif [ -z "$_gatygo_own" ] && [ "$_gatygo_mark" = default ] && gatygo_geo_failed_recently "$_gatygo_body_sha" "${_gatygo_urls% *}"; then
            _gatygo_geo_fail=2
        else
            # the page may be downloading them for the choice right now: one download, not two
            [ -z "$_gatygo_own" ] || gatygo_routing_lists_drop "$_gatygo_mark"
            gatygo_geo_fetch "${_gatygo_urls% *}" "${_gatygo_urls#* }" "$_gatygo_w/geo"
            _gatygo_gf=$?
            # damaged ones of the author in use, or for the provider's record: as if they did not come, the
            # ones there are good
            if [ "$_gatygo_gf" = 0 ] && { [ -n "$_gatygo_rec" ] || { [ -n "$_gatygo_own" ] && [ "$_gatygo_mark" = "$_gatygo_had" ]; }; } \
                && gatygo_geo_damaged "$_gatygo_w/geo"; then
                rm -f "$_gatygo_w/geo"/*.dat "$_gatygo_w/geo/.urls"
                _gatygo_gf=1
            fi
            case $_gatygo_gf in
                1) _gatygo_geo_fail=1; gatygo_log warn "geo download failed; keeping the current geo files" ;;
                0) _gatygo_geo_ok=1 _gatygo_geo_dl=1
                   if [ -n "$_gatygo_own" ] || [ "$_gatygo_mark" = record ]; then gatygo_log info "geo: $(_gatygo_geo_whose "$_gatygo_mark") geo files downloaded"
                   elif [ "$_gatygo_mark" = default ]; then
                       gatygo_log info "geo: the subscription names geo rules but gives no geo files; using Loyalsoldier's"
                   fi ;;
                *) _gatygo_geo_ok=1 ;;
            esac
        fi
    fi
}

# gatygo_update — exit 0 on ok/warning, 1 on error (the current config is never touched then,
# but for the provider's refusal: _gatygo_refusal)
gatygo_update() {
    rm -f "$GATYGO_RUN/direct-names"
    _gatygo_update
    _gatygo_urc=$?
    rm -f "$GATYGO_RUN/direct-names" "$GATYGO_STATE/subscription.json.new"
    return "$_gatygo_urc"
}
_gatygo_update() {
    gatygo_load_config
    # no link (never connected, or deleted by `gatygo forget`): nothing to update and nothing to
    # record — an update scheduled before a delete must not leave a result behind. 1: nothing was
    # updated, so start_service still refuses to start without a config.
    if [ -z "$GATYGO_SUB_URL" ]; then gatygo_log info "update skipped: no subscription link"; return 1; fi
    mkdir -p "$GATYGO_STATE" && chmod 700 "$GATYGO_STATE"
    gatygo_geo_settle
    # 0. the xray core: the pinned one, or at least the one in place (the config test needs it)
    _gatygo_core=$(gatygo_core_ensure) || {
        case $_gatygo_core in
            download) _gatygo_why='it could not be downloaded' ;;
            damaged) _gatygo_why='the downloaded file is damaged or does not run on this router' ;;
            no_room) _gatygo_why="it could not be written, is the router's flash full? It takes about 35 MB" ;;
            no_memory) _gatygo_why='the router ran out of memory (is /tmp full?)' ;;
            no_build) _gatygo_why="there is no build of it for this router's processor" ;;
        esac
        gatygo_result error core_failed "the xray core is not installed: $_gatygo_why" "" 0 "$_gatygo_core"
        return 1
    }
    _gatygo_hwid=''
    [ "$(gatygo_hwid_send)" = 1 ] && _gatygo_hwid=$(gatygo_hwid_ensure)
    _gatygo_w=$(mktemp -d) && mkdir -p "$_gatygo_w/geo" || {
        gatygo_result error write_failed "the subscription cannot be updated: the router ran out of memory (is /tmp full?)" "" 0 no_memory
        return 1
    }

    # 1–2. fetch and validate: the link, then its spare addresses, each asked in the ways of
    # lib/fetch.sh, the one that worked last time first
    _gatygo_way=$(gatygo_way_saved "$GATYGO_SUB_URL")
    _gatygo_way_l=0
    ! gatygo_way_links "$GATYGO_SUB_URL" || _gatygo_way_l=1
    _gatygo_asked=$_gatygo_way
    if gatygo_is_key "$GATYGO_SUB_URL"; then
        # the key of one server: nothing to download
        _gatygo_told='' _gatygo_told_by='' _gatygo_refused=0 _gatygo_outage='' _gatygo_links=1 _gatygo_got='' _gatygo_way='' _gatygo_used=$GATYGO_SUB_URL
        printf '%s' "$GATYGO_SUB_URL" > "$_gatygo_w/key"
        if gatygo_sub_links "$_gatygo_w/key" "$_gatygo_w"; then _gatygo_dl=0; elif gatygo_room "$_gatygo_w"; then _gatygo_dl=4; else _gatygo_dl=5; fi
        : > "$_gatygo_w/hdr"
        gatygo_parse_headers "$_gatygo_w/hdr" > "$_gatygo_w/headers.env"
    else
        _gatygo_sub_download "$_gatygo_asked" "$_gatygo_hwid" "$_gatygo_w"
        _gatygo_dl=$?
    fi
    # the provider wants the device ID on every request and this one went without it: at once again
    # with it (the subscription may be given only to it, the device limit counts it from now on)
    if [ -z "$_gatygo_hwid" ] && { [ "$_gatygo_dl" = 0 ] || [ "$_gatygo_dl" = 3 ]; } \
        && [ "$(_gatygo_env_get "$_gatygo_w/headers.env" GATYGO_HWID_ALWAYS 2>/dev/null)" = 1 ]; then
        gatygo_log info "subscription: the provider wants the device ID on every request; asking again with it"
        _gatygo_hwid=$(gatygo_hwid_ensure)
        # the address that answered alone: a dead link before it is not waited for twice
        _gatygo_asked=${_gatygo_got:-$_gatygo_way} _gatygo_way_l=$_gatygo_links
        _gatygo_sub_download "$_gatygo_asked" "$_gatygo_hwid" "$_gatygo_w" "$_gatygo_at"
        _gatygo_dl=$?
    fi
    if [ "$_gatygo_dl" = 5 ]; then
        gatygo_result error write_failed "the subscription could not be downloaded: the router ran out of memory (is /tmp full?); keeping the current config" "" 0 no_memory
        rm -rf "$_gatygo_w"; return 1
    fi
    # a saved way that failed is not kept: with no settings to change, it would stay stuck
    if [ "$_gatygo_dl" != 0 ] && [ "$_gatygo_refused" = 1 ]; then
        rm -f "$GATYGO_STATE/sub-way.env" "$GATYGO_RUN/sub-way.env"
        gatygo_log info "subscription: the $_gatygo_asked request failed; the next update tries every way again"
    fi
    case $_gatygo_dl:$_gatygo_told_by in
        [13]: | [13]:gatygo)
            if [ -f "$_gatygo_w/nohwid.env" ]; then
                mv "$_gatygo_w/nohwid.env" "$_gatygo_w/told.env"; echo '[]' > "$_gatygo_w/rows.json"
                _gatygo_refusal hwid_required "the provider's server gives the subscription only with a device ID it accepts"
                return 1
            fi
            # gatygo's own name alone got a message or was asked for the device ID: the provider may not serve
            # that name, it is no refusal. The outcome is what the other names' requests ended with; a message
            # is told when they were turned away
            if [ -n "$_gatygo_told_by" ] || [ "$_gatygo_ownhwid" = 1 ]; then
                [ "$_gatygo_coded" = 1 ] || _gatygo_code=''
                case $_gatygo_other:$_gatygo_code in
                    1:*) _gatygo_dl=3 _gatygo_told='' ;;
                    0:4[013-9]? | 0:42[0-8]) _gatygo_dl=1 ;;
                    *) _gatygo_dl=1 _gatygo_told='' ;;
                esac
            fi ;;
        [13]:*)
            _gatygo_refusal provider_message "the provider's server sent a message in place of the subscription: $_gatygo_told" "$_gatygo_told"
            return 1 ;;
    esac
    case $_gatygo_dl:$_gatygo_told in
        1:?*)
            ! _gatygo_headers_ours || _gatygo_headers_told "$_gatygo_w/told.env"
            gatygo_result error provider_message "the provider's server sent a message in place of the subscription: $_gatygo_told; keeping the current config" "" 0 "$_gatygo_told"
            rm -rf "$_gatygo_w"; return 1 ;;
        1:*)
            gatygo_result error fetch_failed "subscription download failed (HTTP ${_gatygo_code:-none}); keeping the current config"
            rm -rf "$_gatygo_w"; return 1 ;;
        2:*)
            _gatygo_refusal device_limit "panel reports the device limit reached for this subscription"
            return 1 ;;
        3:*)
            ! _gatygo_headers_ours || _gatygo_headers_add "$_gatygo_w/headers.env"
            gatygo_result error not_recognised "the panel answered, but none of the ways gatygo asks gave a Xray JSON list or links it can use; keeping the current config"
            rm -rf "$_gatygo_w"; return 1 ;;
        4:*)
            _gatygo_why=''
            [ "$(jq .insecure "$_gatygo_w/links.json" 2>/dev/null)" != 1 ] \
                || _gatygo_why=': it wants a certificate that is not checked, xray has no such option any more'
            gatygo_result error key_unsupported "gatygo cannot use this key$_gatygo_why; keeping the current config"
            rm -rf "$_gatygo_w"; return 1 ;;
    esac
    if [ -n "$_gatygo_got" ]; then
        _gatygo_form='a Xray JSON list'
        [ "$_gatygo_links" = 0 ] || _gatygo_form='a list of links'
        [ "$_gatygo_got" = "$_gatygo_way" ] \
            || gatygo_log info "subscription: the panel gives $_gatygo_form to the $_gatygo_got request"
        gatygo_way_save "$_gatygo_got" "$GATYGO_SUB_URL" "$_gatygo_links"
    fi
    _gatygo_sub_changed=1
    [ -f "$GATYGO_STATE/subscription.json" ] \
        && [ "$(sha256sum < "$_gatygo_w/body")" = "$(sha256sum < "$GATYGO_STATE/subscription.json")" ] && _gatygo_sub_changed=0
    # beside the old one, before the config is changed: the two go in together or not at all
    if [ "$_gatygo_sub_changed" = 1 ] && ! _gatygo_install "$_gatygo_w/body" "$GATYGO_STATE/subscription.json.new" 600; then
        rm -f "$GATYGO_STATE/subscription.json.new.tmp"
        gatygo_result error write_failed "the subscription could not be written; keeping the current config: is the router's flash full?"
        rm -rf "$_gatygo_w"; return 1
    fi
    # 3. the provider's routing beside its servers, and geo
    gatygo_routing_receive "$_gatygo_w" "$_gatygo_links"
    _gatygo_update_geo
    # 4–7. select, transform, test, swap
    _gatygo_prof=$(gatygo_apply_profile "$_gatygo_w/body" "$_gatygo_w/geo" "$_gatygo_w/headers.env")
    _gatygo_apply=$? _gatygo_late='' _gatygo_refused=0
    # not with the provider's record: the user's choice is in force then, with files of its own
    if [ "$_gatygo_apply" -eq 1 ] && [ "$(cat "$GATYGO_RUN/swap-result" 2>/dev/null)" = record ]; then
        gatygo_routing_reject "$_gatygo_rec"
        rm -rf "$_gatygo_w/geo"; mkdir "$_gatygo_w/geo"
        _gatygo_update_geo
        _gatygo_refused=1
        _gatygo_prof=$(gatygo_apply_profile "$_gatygo_w/body" "$_gatygo_w/geo" "$_gatygo_w/headers.env")
        _gatygo_apply=$?
    fi
    # no room for the geo files: they count as not downloaded
    _gatygo_why=$(cat "$GATYGO_RUN/swap-result" 2>/dev/null) _gatygo_nogeo=' (the geo files could not be downloaded)'
    [ "$_gatygo_why" != nogeo_memory ] || _gatygo_nogeo=' (no memory for the geo files)'
    if [ "$_gatygo_apply" -eq 1 ] && [ "${_gatygo_why%_memory}" = nogeo ]; then
        _gatygo_geo_ok=0 _gatygo_geo_dl=0 _gatygo_geo_fail=1
        rm -rf "$_gatygo_w/geo"; mkdir "$_gatygo_w/geo"
        _gatygo_prof=$(gatygo_apply_profile "$_gatygo_w/body" "$_gatygo_w/geo" "$_gatygo_w/headers.env")
        _gatygo_apply=$?
    fi
    _gatygo_why=$(cat "$GATYGO_RUN/swap-result" 2>/dev/null)
    if [ "$_gatygo_apply" -eq 1 ] && [ "$_gatygo_why" != failed ] && [ "$_gatygo_why" != memory ]; then
        _gatygo_why=''
        if [ "$_gatygo_geo_fail" = 1 ]; then
            _gatygo_why=$_gatygo_nogeo
        elif [ "$_gatygo_geo_fail" = 3 ]; then
            _gatygo_why=' (the geo files are being downloaded)'
        elif [ "$_gatygo_geo_fail" = 2 ] || { [ "$_gatygo_geo_dl" = 1 ] && [ -n "$_gatygo_mark" ] \
            && grep -qiE 'geosite|geoip' "$GATYGO_RUN/xray-test.log" 2>/dev/null; }; then
            _gatygo_why=" (with $(_gatygo_geo_whose "$_gatygo_mark") geo files)"
            [ "$_gatygo_mark$_gatygo_own" != default ] \
                || _gatygo_why=" (with Loyalsoldier's geo files; they are downloaded again tomorrow or when the subscription changes)"
            [ "$_gatygo_mark$_gatygo_own$_gatygo_geo_fail" != default0 ] || { mkdir -p "$GATYGO_RUN" && printf '%s %s\n' "$_gatygo_body_sha" "${_gatygo_urls% *}" > "$GATYGO_RUN/geo-failed"; }
        fi
        # another author than until now: his files are for a later update to bring, the subscription is not
        # held up by them, and goes in with the choice in force
        if [ -n "$_gatygo_own" ] && [ "$_gatygo_mark" != "$_gatygo_had" ]; then
            mkdir "$_gatygo_w/nogeo"
            _gatygo_prof=$(gatygo_apply_profile "$_gatygo_w/body" "$_gatygo_w/nogeo" "$_gatygo_w/headers.env" fallback)
            _gatygo_apply=$?
            case $_gatygo_apply in
                0 | 3) _gatygo_geo_ok=0
                       _gatygo_late="$(_gatygo_geo_whose "$_gatygo_mark") geo files do not fit the config"
                       [ "$_gatygo_geo_fail" != 1 ] || _gatygo_late="$(_gatygo_geo_whose "$_gatygo_mark") geo files could not be downloaded" ;;
            esac
        fi
    fi
    case $_gatygo_apply in 1 | 4)
        if [ "$(cat "$GATYGO_RUN/swap-result" 2>/dev/null)" = failed ]; then
            gatygo_result error write_failed "the new config could not be written; keeping the current config"
        elif [ "$(cat "$GATYGO_RUN/swap-result" 2>/dev/null)" = memory ]; then
            gatygo_result error write_failed "the new config could not be built: the router ran out of memory (is /tmp full?); keeping the current config" "" 0 no_memory
        # (the author in force, his files gone and not downloaded: no test was run either)
        elif [ "$_gatygo_apply" = 4 ] || { [ -n "$_gatygo_own" ] && [ "$_gatygo_geo_fail" != 0 ] && gatygo_geo_gone; }; then
            gatygo_result error geo_wait "nothing can be built until the geo files are here; keeping the current config"
        else
            gatygo_result error test_failed "new config failed the xray test$_gatygo_why; keeping the current config"
        fi
        rm -rf "$_gatygo_w"; return 1 ;;
    esac
    rm -f "$GATYGO_RUN/geo-failed"
    [ "$_gatygo_refused" = 0 ] || _gatygo_record_refused
    _gatygo_stays="the routing stays as it was"
    if [ -n "$_gatygo_rec" ] && [ "$(cat "$_gatygo_rec")" != "$(cat "$GATYGO_STATE/routing.json" 2>/dev/null)" ]; then
        _gatygo_late="the geo files of the provider's routing could not be downloaded"
        [ -s "$GATYGO_STATE/routing.json" ] || _gatygo_stays="everything goes through the VPN until they are here"
    fi
    GATYGO_SWAP_RESULT=$(cat "$GATYGO_RUN/swap-result" 2>/dev/null)
    # the dats now installed (fetched or confirmed by 304) came from these URLs: next time conditional
    if [ "$_gatygo_geo_ok" = 1 ]; then
        gatygo_geo_record "${_gatygo_urls% *}" "${_gatygo_urls#* }" "$_gatygo_mark"
    fi
    # neither the subscription nor the user's choice needs geo files any more: the ones there go, but
    # for the provider's
    [ -n "$_gatygo_urls" ] || [ -z "$_gatygo_had" ] || gatygo_geo_drop
    [ "$_gatygo_sub_changed" = 0 ] || mv "$GATYGO_STATE/subscription.json.new" "$GATYGO_STATE/subscription.json"
    _gatygo_headers_keep "$_gatygo_w/headers.env"
    rm -f "$GATYGO_STATE/refused.json"
    if [ ! -f "$_gatygo_w/provider-routing.json" ]; then rm -f "$GATYGO_STATE/provider-routing.json"
    elif [ "$(cat "$_gatygo_w/provider-routing.json")" != "$(cat "$GATYGO_STATE/provider-routing.json" 2>/dev/null)" ]; then
        _gatygo_install "$_gatygo_w/provider-routing.json" "$GATYGO_STATE/provider-routing.json" 600
    fi
    rm -rf "$_gatygo_w"
    # the spares for next time, and a move of the subscription to a new address
    gatygo_fetched_note "$GATYGO_SUB_URL" "$(gatygo_hwid_send)"
    gatygo_suburl_record "$GATYGO_SUB_URL" "$_gatygo_used" "$GATYGO_STATE/headers.env"
    _gatygo_restarted=0
    # a replaced core restarts xray too: the init script makes the core a part of the instance
    if [ "$GATYGO_SWAP_RESULT" = changed ] || [ "$_gatygo_core" = installed ]; then _gatygo_restarted=1; _gatygo_reload
    # so does a relay that moved while xray stays on its old address (lib/relay.sh)
    elif gatygo_relay_moved "$GATYGO_STATE/xray.json"; then gatygo_relay_reconnect; _gatygo_restarted=1; _gatygo_reload
    fi
    rm -f "$GATYGO_RUN/last-select.env"
    if [ -n "$_gatygo_late" ]; then
        [ "$_gatygo_apply" != 3 ] || gatygo_log warn "profile '$GATYGO_PROFILE' is not in the subscription; using '$_gatygo_prof'"
        gatygo_result warning lists_pending "subscription updated, but $_gatygo_late; $_gatygo_stays, the next update tries again" "$_gatygo_prof" "$_gatygo_restarted"
    elif [ "$_gatygo_apply" -eq 3 ]; then
        gatygo_result warning profile_missing "profile '$GATYGO_PROFILE' is not in the subscription; using '$_gatygo_prof'" "$_gatygo_prof" "$_gatygo_restarted"
    else
        gatygo_result ok updated "subscription updated" "$_gatygo_prof" "$_gatygo_restarted"
    fi
    return 0
}
