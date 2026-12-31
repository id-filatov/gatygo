#!/bin/sh
# Download the subscription: mandatory headers (x-hwid only when a hwid is given), TLS verified,
# no redirects, 3 retries (RETRIES when given). A server that does not answer the connection is
# given up on in 10 s a try, a request in MAX_TIME s (30 when not given): the countries on the page
# stay locked while an update runs. LEVEL (error when not given) is the log level of a failure: a
# probe that may fail says info.
#   gatygo_fetch URL UA HWID BODY_OUT HDR_OUT [RETRIES] [LEVEL] [MAX_TIME]   -> prints HTTP status; exit 0 iff 200, 1 other status, 2 curl error,
#   3 the router is out of memory: the answer could not be written (23), curl got none (27) or was killed for it (137)
# curl's stderr carries the host name, so it is discarded; only the exit code and status are logged.
# Below: the ways of asking for it (which User-Agent, which address) and the one that worked.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/dns.sh"

gatygo_fetch() {
    _gatygo_url=$1 _gatygo_ua=$2 _gatygo_hwid=$3 _gatygo_body=$4 _gatygo_hdr=$5 _gatygo_retries=${6:-3} _gatygo_lvl=${7:-error} _gatygo_maxt=${8:-30}
    set --
    [ -z "$_gatygo_hwid" ] || set -- -H "x-hwid: $_gatygo_hwid"
    _gatygo_code=$(gatygo_curl -sS --connect-timeout 10 --max-time "$_gatygo_maxt" --retry "$_gatygo_retries" --retry-delay 5 --retry-connrefused \
        --proto '=http,https' \
        -A "$_gatygo_ua" "$@" \
        -H "x-device-os: OpenWrt" \
        -H "x-ver-os: $(gatygo_os_version)" \
        -H "x-device-model: $(gatygo_device_model)" \
        -H "Accept: */*" \
        -H "Accept-Encoding: identity" \
        -D "$_gatygo_hdr" -o "$_gatygo_body" "$_gatygo_url")
    _gatygo_rc=$?
    if [ "$_gatygo_rc" -ne 0 ]; then
        gatygo_log "$_gatygo_lvl" "fetch: curl failed (exit $_gatygo_rc)"
        case $_gatygo_rc in 23 | 27 | 137) return 3 ;; esac
        return 2
    fi
    printf '%s\n' "$_gatygo_code"
    if [ "$_gatygo_code" != 200 ]; then
        gatygo_log "$_gatygo_lvl" "fetch: HTTP $_gatygo_code"
        return 1
    fi
}

# The ways of asking for the subscription, in the order they are tried. A provider's server picks
# the format of its answer by the request, and gatygo needs Xray JSON:
#   gatygo      gatygo's own name, for a server with a rule for it; asked first on every update,
#               so a provider who adds the rule is seen at once (any failure of it: the next way)
#   mixed       an app name servers commonly answer with Xray JSON and server descriptions, with
#               gatygo's own name in it, so the provider sees which client asks
#   mixed-json  the same name on <link>/json, where many servers give Xray JSON to any name
#   happ, v2rayng, v2rayn, streisand
#               names of apps that take Xray JSON, for servers that match them exactly
GATYGO_WAYS='gatygo mixed mixed-json happ v2rayng v2rayn streisand'

# gatygo_way_list [SAVED] — the ways, one per line: gatygo first, then SAVED (a known way), then
# the rest; none twice
gatygo_way_list() {
    _gatygo_wf=''
    for _gatygo_wk in $GATYGO_WAYS; do [ "$_gatygo_wk" = "${1:-}" ] && _gatygo_wf=$1; done
    printf '%s\n' gatygo
    [ -z "$_gatygo_wf" ] || [ "$_gatygo_wf" = gatygo ] || printf '%s\n' "$_gatygo_wf"
    for _gatygo_wk in $GATYGO_WAYS; do
        [ "$_gatygo_wk" = gatygo ] || [ "$_gatygo_wk" = "$_gatygo_wf" ] || printf '%s\n' "$_gatygo_wk"
    done
}

# gatygo_way_ua WAY — the User-Agent of WAY; exit 1 for an unknown one
gatygo_way_ua() {
    case $1 in
        mixed | mixed-json) printf '%s\n' "Happ/3.0.0 (gatygo/$GATYGO_VERSION)" ;;
        gatygo) printf '%s\n' "gatygo/$GATYGO_VERSION" ;;
        happ) printf '%s\n' "Happ/3.0.0" ;;
        v2rayng) printf '%s\n' "v2rayNG/1.10.5" ;;
        v2rayn) printf '%s\n' "v2rayN/7.13.2" ;;
        streisand) printf '%s\n' "Streisand/1.6.40" ;;
        *) return 1 ;;
    esac
}

# gatygo_way_url WAY URL — the address WAY asks: URL as is, or for mixed-json URL with /json at
# the end of its path (before a query string or a fragment, without a double slash)
gatygo_way_url() {
    [ "$1" = mixed-json ] || { printf '%s\n' "$2"; return 0; }
    _gatygo_wb=${2%%[?#]*}
    printf '%s/json%s\n' "${_gatygo_wb%/}" "${2#"$_gatygo_wb"}"
}

# _gatygo_way_for URL — the fingerprint sub-way.env keeps instead of the link (a secret)
_gatygo_way_for() {
    printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

# gatygo_way_file — where the way is kept: on the flash, or, what did not fit there, in the run dir
gatygo_way_file() {
    if [ -s "$GATYGO_RUN/sub-way.env" ]; then echo "$GATYGO_RUN/sub-way.env"; else echo "$GATYGO_STATE/sub-way.env"; fi
}

# gatygo_way_saved URL — the way that worked last time for the link URL, or nothing
gatygo_way_saved() {
    _gatygo_wfile=$(gatygo_way_file)
    [ -f "$_gatygo_wfile" ] || return 0
    [ "$(_gatygo_env_get "$_gatygo_wfile" GATYGO_WAY_FOR)" = "$(_gatygo_way_for "$1")" ] || return 0
    _gatygo_env_get "$_gatygo_wfile" GATYGO_WAY
}

# gatygo_way_links URL — exit 0 when that way brought a list of links, no way having Xray JSON
gatygo_way_links() {
    [ -n "$(gatygo_way_saved "$1")" ] && [ "$(_gatygo_env_get "$(gatygo_way_file)" GATYGO_WAY_LINKS)" = 1 ]
}

# gatygo_way_save WAY URL [1] — keep WAY for the link URL, 1: it brought a list of links (0600, atomic); a file that already says so
# is left alone: the router's flash is not written on every update
gatygo_way_save() {
    _gatygo_wnew=$(printf 'GATYGO_WAY=%s\nGATYGO_WAY_FOR=%s' "$(gatygo_shquote "$1")" "$(gatygo_shquote "$(_gatygo_way_for "$2")")")
    [ "${3:-}" != 1 ] || _gatygo_wnew=$(printf "%s\nGATYGO_WAY_LINKS='1'" "$_gatygo_wnew")
    _gatygo_way_write
}

# gatygo_way_out [NOTE] — note in the file that the way is out (_gatygo_outage_holds), or that it is not any more
gatygo_way_out() {
    [ -f "$(gatygo_way_file)" ] || return 0
    _gatygo_wnew=$(grep -v '^GATYGO_WAY_OUT=' "$(gatygo_way_file)")
    [ -z "${1:-}" ] || _gatygo_wnew=$(printf "%s\nGATYGO_WAY_OUT='%s'" "$_gatygo_wnew" "$1")
    _gatygo_way_write
}
_gatygo_way_write() {
    _gatygo_wfile="$GATYGO_STATE/sub-way.env"
    if [ "$(cat "$_gatygo_wfile" 2>/dev/null)" = "$_gatygo_wnew" ] || { printf '%s\n' "$_gatygo_wnew" > "$_gatygo_wfile.tmp" \
        && chmod 600 "$_gatygo_wfile.tmp" && mv "$_gatygo_wfile.tmp" "$_gatygo_wfile"; } 2>/dev/null; then
        rm -f "$GATYGO_RUN/sub-way.env"
    else
        # a full flash: an outage that is over must not go on in the file there, nor after a reboot, which loses
        # what is in the run dir. Its note is the last line: it is cut off, which needs no room
        rm -f "$_gatygo_wfile.tmp"
        _gatygo_wold=$(cat "$_gatygo_wfile" 2>/dev/null)
        _gatygo_wcut=${_gatygo_wold%%?GATYGO_WAY_OUT=*}
        case $_gatygo_wnew in *GATYGO_WAY_OUT=*) ;; *)
            [ "$_gatygo_wcut" = "$_gatygo_wold" ] || dd if=/dev/null of="$_gatygo_wfile" bs=1 seek=$((${#_gatygo_wcut} + 1)) 2>/dev/null
            if [ "$(cat "$_gatygo_wfile" 2>/dev/null)" = "$_gatygo_wnew" ]; then rm -f "$GATYGO_RUN/sub-way.env"; return; fi ;;
        esac
        _gatygo_wfile="$GATYGO_RUN/sub-way.env"
        { mkdir -p "$GATYGO_RUN" && printf '%s\n' "$_gatygo_wnew" > "$_gatygo_wfile.tmp" \
            && mv "$_gatygo_wfile.tmp" "$_gatygo_wfile"; } 2>/dev/null || rm -f "$_gatygo_wfile.tmp"
    fi
}
