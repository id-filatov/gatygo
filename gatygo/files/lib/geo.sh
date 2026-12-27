#!/bin/sh
# Geo files for xray: where the URLs come from, conditional download,
# staging so that new files are installed only after `xray run -test` accepted them.
#
# Files that are not the provider's have a mark, kept in geo-source.env next to their URLs:
#   default                    Loyalsoldier's: for a subscription that names geo data but gives no
#                              files, or as the user's choice (routing.sh). 28 MB, always in RAM
#   roscomvpn, allow-domains   the user's choice: on the flash when they are small, else in RAM
#   record                     the provider's, of the routing it sends beside its servers (routing.sh):
#                              the same
# In RAM the flash only links to them, and after a reboot they are downloaded again.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/service.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/dns.sh"

_gatygo_is_url() { case $1 in http://?* | https://?*) return 0 ;; *) return 1 ;; esac; }

# gatygo_geo_named FILE — exit 0 when FILE (a subscription body or a config) names geo data
gatygo_geo_named() { grep -qE '"(geosite|geoip):' "$1" 2>/dev/null || return 1; }

# gatygo_geo_urls HEADERS_ENV [SUB_BODY] — print "GEOSITE_URL GEOIP_URL" from the routing header,
# else from the cache of the last header that carried them, else, when SUB_BODY names geo data
# (in any profile: `gatygo select` may pick another one) and the provider's own files are not in
# place, the default files (Loyalsoldier's): the provider's always win. exit 1 (nothing printed)
# when there are none. The default URLs are never cached. A provider that switched routing off has
# no geo files to give: the cache goes too, and the files it gave before stay.
gatygo_geo_urls() {
    _gatygo_gs='' _gatygo_gi=''
    if [ -f "$1" ] && [ "$(_gatygo_env_get "$1" GATYGO_ROUTING_OFF)" = 1 ]; then
        rm -f "$GATYGO_STATE/geo-urls.env"
    elif [ -f "$1" ]; then
        _gatygo_gs=$(_gatygo_env_get "$1" GATYGO_GEOSITE_URL)
        _gatygo_gi=$(_gatygo_env_get "$1" GATYGO_GEOIP_URL)
    fi
    if _gatygo_is_url "$_gatygo_gs" && _gatygo_is_url "$_gatygo_gi"; then
        # written only when they change: the router's flash is not written on every update
        _gatygo_gnew=$(printf 'GATYGO_GEOSITE_URL=%s\nGATYGO_GEOIP_URL=%s' "$(gatygo_shquote "$_gatygo_gs")" "$(gatygo_shquote "$_gatygo_gi")")
        [ "$(cat "$GATYGO_STATE/geo-urls.env" 2>/dev/null)" = "$_gatygo_gnew" ] \
            || { printf '%s\n' "$_gatygo_gnew" > "$GATYGO_STATE/geo-urls.env.tmp" \
                && mv "$GATYGO_STATE/geo-urls.env.tmp" "$GATYGO_STATE/geo-urls.env"; }
    elif [ -f "$GATYGO_STATE/geo-urls.env" ]; then
        _gatygo_gs=$(_gatygo_env_get "$GATYGO_STATE/geo-urls.env" GATYGO_GEOSITE_URL)
        _gatygo_gi=$(_gatygo_env_get "$GATYGO_STATE/geo-urls.env" GATYGO_GEOIP_URL)
    elif [ -n "$2" ] && gatygo_geo_named "$2" && ! gatygo_geo_provider_kept; then
        _gatygo_gs=$GATYGO_GEO_DEFAULT_BASE/geosite.dat _gatygo_gi=$GATYGO_GEO_DEFAULT_BASE/geoip.dat
    else
        return 1
    fi
    printf '%s %s\n' "$_gatygo_gs" "$_gatygo_gi"
}

# gatygo_geo_author_urls MARK — print "GEOSITE_URL GEOIP_URL" of the files marked so; allow-domains has
# no geoip.dat, its second URL is empty
gatygo_geo_author_urls() {
    case $1 in
        default) echo "$GATYGO_GEO_DEFAULT_BASE/geosite.dat $GATYGO_GEO_DEFAULT_BASE/geoip.dat" ;;
        roscomvpn) echo "$GATYGO_GITHUB/hydraponique/roscomvpn-geosite/releases/latest/download/geosite.dat" \
            "$GATYGO_GITHUB/hydraponique/roscomvpn-geoip/releases/latest/download/geoip.dat" ;;
        allow-domains) echo "$GATYGO_GITHUB/itdoginfo/allow-domains/releases/latest/download/geosite.dat " ;;
    esac
}

# _gatygo_geo_whose MARK — whose files they are, for the log
_gatygo_geo_whose() {
    case $1 in roscomvpn) echo "RoscomVPN's" ;; allow-domains) echo "allow-domains'" ;; record) echo "the provider's" ;; *) echo "Loyalsoldier's" ;; esac
}

# _gatygo_geo_files MARK — the names of the files marked so
_gatygo_geo_files() { [ "$1" = allow-domains ] && echo geosite.dat || echo geosite.dat geoip.dat; }

# gatygo_geo_is_default GEOSITE_URL — exit 0 when it is the default geosite URL
gatygo_geo_is_default() { [ "$1" = "$GATYGO_GEO_DEFAULT_BASE/geosite.dat" ]; }

# gatygo_geo_source_default — exit 0 when the installed dats are recorded as the default files
# (a mark of its own: a later release may take them from elsewhere)
gatygo_geo_source_default() {
    [ "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEO_DEFAULT)" = 1 ]
}

# gatygo_geo_mark — print the mark of the installed dats; nothing: the provider's, or of unknown origin
gatygo_geo_mark() {
    if gatygo_geo_source_default; then echo default; else _gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEO_AUTHOR; fi
}

# gatygo_geo_in_place MARK — exit 0 when the files such a mark stands for are there
gatygo_geo_in_place() {
    for _gatygo_n in $(_gatygo_geo_files "$1"); do [ -s "$GATYGO_ASSETS/$_gatygo_n" ] || return 1; done
}

# gatygo_geo_gone — exit 0 when the installed dats are marked, and are not there (RAM after a reboot)
gatygo_geo_gone() {
    _gatygo_gm=$(gatygo_geo_mark)
    [ -n "$_gatygo_gm" ] && ! gatygo_geo_in_place "$_gatygo_gm"
}

# gatygo_geo_provider_kept — exit 0 when both dats in place are the provider's: recorded as
# downloaded from its URLs, files of their own (not links to the ones in RAM)
gatygo_geo_provider_kept() {
    [ -f "$GATYGO_STATE/geo-source.env" ] && [ -z "$(gatygo_geo_mark)" ] || return 1
    for _gatygo_n in geosite.dat geoip.dat; do
        [ -s "$GATYGO_ASSETS/$_gatygo_n" ] && [ ! -L "$GATYGO_ASSETS/$_gatygo_n" ] || return 1
    done
}

# gatygo_geo_due — exit 0 when a dat of the installed source is missing or older than 24 hours
gatygo_geo_due() {
    for _gatygo_n in $(_gatygo_geo_files "$(gatygo_geo_mark)"); do
        [ -f "$GATYGO_ASSETS/$_gatygo_n" ] || return 0
        [ $(( $(date +%s) - $(date -r "$GATYGO_ASSETS/$_gatygo_n" +%s) )) -lt 86400 ] || return 0
    done
    return 1
}

# gatygo_geo_missing CONFIG — exit 0 when CONFIG names geo data and a dat file is not there: the
# state dir with the config survives a sysupgrade, the dats do not, and xray would only crash.
gatygo_geo_missing() {
    for _gatygo_n in geosite geoip; do
        grep -q "\"$_gatygo_n:" "$1" 2>/dev/null || continue
        [ -s "$GATYGO_ASSETS/$_gatygo_n.dat" ] || return 0
    done
    return 1
}

# _gatygo_geo_record_text GEOSITE_URL GEOIP_URL [MARK] — what geo-source.env says of such dats
_gatygo_geo_record_text() {
    echo "GATYGO_GEOSITE_URL=$(gatygo_shquote "$1")"
    echo "GATYGO_GEOIP_URL=$(gatygo_shquote "$2")"
    if [ "${3:-}" = default ]; then echo "GATYGO_GEO_DEFAULT='1'"
    elif [ -n "${3:-}" ]; then echo "GATYGO_GEO_AUTHOR=$(gatygo_shquote "$3")"
    fi
}

# gatygo_geo_record GEOSITE_URL GEOIP_URL [MARK] — remember where the installed dats came from, and
# their mark. Written by the update cycle once the files passed `xray run -test` and were installed.
gatygo_geo_record() {
    _gatygo_grec=$(_gatygo_geo_record_text "$@")
    # written only when it changes: the router's flash is not written on every check
    [ "$(cat "$GATYGO_STATE/geo-source.env" 2>/dev/null)" = "$_gatygo_grec" ] && return 0
    printf '%s\n' "$_gatygo_grec" > "$GATYGO_STATE/geo-source.env.tmp" && mv "$GATYGO_STATE/geo-source.env.tmp" "$GATYGO_STATE/geo-source.env"
}

# gatygo_geo_source_matches GEOSITE_URL GEOIP_URL — exit 0 when the installed dats are recorded as
# fetched from exactly these URLs. Only then is their mtime a valid If-Modified-Since: a file from
# anywhere else (feed package, another panel, a wiped state dir) with a newer mtime would get 304
# from the server and stay forever, failing `xray run -test` on every update.
gatygo_geo_source_matches() {
    [ -f "$GATYGO_STATE/geo-source.env" ] || return 1
    [ "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOSITE_URL)" = "$1" ] \
        && [ "$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOIP_URL)" = "$2" ]
}

# _gatygo_geo_on_flash STAGE MARK — exit 0 when the dats marked so (staged in STAGE, else the installed
# ones) go on the flash: 2 MB at most together, and 5 MB stay free after them there (256 KB while the
# old ones are there, too)
_gatygo_geo_on_flash() {
    [ "$2" != default ] || return 1
    _gatygo_ft=0 _gatygo_fh=0
    for _gatygo_n in $(_gatygo_geo_files "$2"); do
        _gatygo_ff=$1/$_gatygo_n
        [ -f "$_gatygo_ff" ] || _gatygo_ff=$GATYGO_ASSETS/$_gatygo_n
        [ -f "$_gatygo_ff" ] || return 1
        _gatygo_ft=$((_gatygo_ft + $(wc -c < "$_gatygo_ff")))
    done
    [ "$_gatygo_ft" -le 2097152 ] || return 1
    # what the installed ones take there comes free (gatygo_geo_install); the new one of each is
    # written beside the old one first
    for _gatygo_n in geosite.dat geoip.dat; do
        [ -f "$GATYGO_ASSETS/$_gatygo_n" ] && [ ! -L "$GATYGO_ASSETS/$_gatygo_n" ] && _gatygo_geo_replaces "$2" "$_gatygo_n" || continue
        _gatygo_fh=$((_gatygo_fh + $(wc -c < "$GATYGO_ASSETS/$_gatygo_n")))
    done
    _gatygo_fk=$(df -k "$GATYGO_ASSETS" 2>/dev/null | awk 'END { print $(NF - 2) }')
    case $_gatygo_fk in '' | *[!0-9]*) return 1 ;; esac
    _gatygo_ft=$(((_gatygo_ft + 1023) / 1024))
    [ "$_gatygo_fk" -ge $((_gatygo_ft + 256)) ] && [ $((_gatygo_fk + _gatygo_fh / 1024 - _gatygo_ft)) -ge 5120 ]
}

# gatygo_geo_ours NAME — exit 0 when gatygo downloaded the installed NAME: there is a record, and its
# source has such a file (allow-domains has no geoip.dat: the one there is from elsewhere)
gatygo_geo_ours() {
    [ -f "$GATYGO_STATE/geo-source.env" ] || return 1
    [ "$1" != geoip.dat ] || ! grep -q "^GATYGO_GEOIP_URL=''\$" "$GATYGO_STATE/geo-source.env"
}

# _gatygo_geo_replaces MARK NAME — exit 0 when files marked so take the place of the installed NAME: a
# file of theirs has that name, or gatygo downloaded the installed one (else it is not ours to delete)
_gatygo_geo_replaces() {
    case " $(_gatygo_geo_files "$1") " in *" $2 "*) return 0 ;; esac
    gatygo_geo_ours "$2"
}

# _gatygo_geo_prepare STAGE — put the dats staged in STAGE beside the installed ones, as NAME.new, for
# _gatygo_geo_place; nothing in use changes. STAGE/.mark: whose they are (none: the provider's, always
# on the flash). On the flash (_gatygo_geo_on_flash), or in $GATYGO_GEO_TMP (RAM; moved, not copied:
# 28 MB) with $GATYGO_ASSETS/<name> a link to each, so xray finds them where it always looks. One
# that is not staged stays, but moves when its place is the other one now; a geoip.dat the source does
# not have goes: an empty file stands for that. Sets _gatygo_dch to 1 when anything will change.
# exit 1: there is no room for them.
_gatygo_geo_prepare() {
    _gatygo_dch=0 _gatygo_im=$(cat "$1/.mark" 2>/dev/null) _gatygo_if=1
    mkdir -p "$GATYGO_GEO_TMP" "$GATYGO_ASSETS"
    [ -z "$_gatygo_im" ] || _gatygo_geo_on_flash "$1" "$_gatygo_im" || _gatygo_if=0
    for _gatygo_n in geosite.dat geoip.dat; do
        _gatygo_ram=$GATYGO_GEO_TMP/$_gatygo_n _gatygo_as=$GATYGO_ASSETS/$_gatygo_n
        case " $(_gatygo_geo_files "$_gatygo_im") " in
            *" $_gatygo_n "*) ;;
            *)
                if _gatygo_geo_replaces "$_gatygo_im" "$_gatygo_n" && { [ -e "$_gatygo_as" ] || [ -L "$_gatygo_as" ]; }; then
                    : > "$_gatygo_as.new" || return 1
                    _gatygo_dch=1
                fi
                continue ;;
        esac
        [ -n "$_gatygo_im" ] || [ -f "$1/$_gatygo_n" ] || continue
        if [ "$_gatygo_if" = 1 ]; then
            _gatygo_is=$1/$_gatygo_n
            [ -f "$_gatygo_is" ] || _gatygo_is=$_gatygo_as
            if [ ! -L "$_gatygo_as" ] && [ -f "$_gatygo_as" ] \
                && { [ "$_gatygo_is" = "$_gatygo_as" ] || [ "$(sha256sum < "$_gatygo_is")" = "$(sha256sum < "$_gatygo_as")" ]; }; then
                [ "$_gatygo_is" = "$_gatygo_as" ] || touch "$_gatygo_as"
                continue
            fi
            if cp -p "$_gatygo_is" "$_gatygo_as.new" && chmod 644 "$_gatygo_as.new"; then
                _gatygo_dch=1
                continue
            fi
            # the flash did not take it after all: RAM, but for the provider's
            rm -f "$_gatygo_as.new"
            [ -n "$_gatygo_im" ] || return 1
        fi
        if [ -f "$1/$_gatygo_n" ]; then
            if [ ! -f "$_gatygo_ram" ] || [ "$(sha256sum < "$1/$_gatygo_n")" != "$(sha256sum < "$_gatygo_ram")" ]; then
                chmod 644 "$1/$_gatygo_n" && mv -f "$1/$_gatygo_n" "$_gatygo_ram.new" || return 1
                _gatygo_dch=1
            else
                touch "$_gatygo_ram"
            fi
        elif [ "$_gatygo_im" != default ] && [ ! -L "$_gatygo_as" ] && [ -f "$_gatygo_as" ]; then
            cp -p "$_gatygo_as" "$_gatygo_ram.new" || return 1
        fi
        if { [ -f "$_gatygo_ram.new" ] || [ -f "$_gatygo_ram" ]; } && [ "$(readlink "$_gatygo_as" 2>/dev/null)" != "$_gatygo_ram" ]; then
            ln -sf "$_gatygo_ram" "$_gatygo_as.new" || return 1
            _gatygo_dch=1
        fi
    done
}

# _gatygo_put FILE — FILE.new, when there is one, takes the place of FILE; an empty one: FILE goes
_gatygo_put() {
    [ -e "$1.new" ] || [ -L "$1.new" ] || return 0
    # a start may do the same at the same time (gatygo_geo_settle): one that is gone by now is in place
    if [ -s "$1.new" ] || [ -L "$1.new" ]; then mv -f "$1.new" "$1"
    elif [ -e "$1.new" ]; then rm -f "$1" && rm -f "$1.new"
    fi 2>/dev/null
    [ ! -e "$1.new" ] && [ ! -L "$1.new" ]
}

# _gatygo_geo_place — the dats _gatygo_geo_prepare put beside the installed ones take their place
_gatygo_geo_place() {
    for _gatygo_n in geosite.dat geoip.dat; do
        _gatygo_ram=$GATYGO_GEO_TMP/$_gatygo_n _gatygo_as=$GATYGO_ASSETS/$_gatygo_n
        _gatygo_put "$_gatygo_ram" && _gatygo_put "$_gatygo_as" || return 1
        [ "$(readlink "$_gatygo_as" 2>/dev/null)" = "$_gatygo_ram" ] || rm -f "$_gatygo_ram"
    done
}

# gatygo_geo_install STAGE — install the dats staged in STAGE with their mark, STAGE/.mark, on a config
# that fits them already. Prints changed|unchanged.
gatygo_geo_install() {
    _gatygo_geo_prepare "$1"
    _gatygo_geo_place
    [ "$_gatygo_dch" = 1 ] && echo changed || echo unchanged
}

# gatygo_geo_settle — finish an installation of a config with its dats that the power cut short
# (gatygo_swap): every new file lies beside the one in use, as NAME.new, when geo-source.env.new
# appears, and that one is the last to take its place. Nothing to do without it. exit 1: a file could
# not be renamed; the next call goes on.
gatygo_geo_settle() {
    [ -f "$GATYGO_STATE/geo-source.env.new" ] || return 0
    _gatygo_put "$GATYGO_STATE/xray.json" && _gatygo_put "$GATYGO_STATE/routing.json" && _gatygo_geo_place \
        && _gatygo_put "$GATYGO_STATE/geo-source.env"
}

# gatygo_geo_drop — the marked dats go: from the flash or from RAM with the links, and their record
gatygo_geo_drop() {
    _gatygo_dm=$(gatygo_geo_mark)
    for _gatygo_n in geosite.dat geoip.dat; do
        gatygo_geo_ours "$_gatygo_n" || continue
        if [ "$_gatygo_dm" != default ] || [ "$(readlink "$GATYGO_ASSETS/$_gatygo_n" 2>/dev/null)" = "$GATYGO_GEO_TMP/$_gatygo_n" ]; then
            rm -f "$GATYGO_ASSETS/$_gatygo_n"
        fi
        rm -f "$GATYGO_GEO_TMP/$_gatygo_n"
    done
    rm -f "$GATYGO_STATE/geo-source.env"
    # the subscription until now: no geo rules in it, so the files were the user's choice
    if [ "$_gatygo_dm" = default ] && gatygo_geo_named "$GATYGO_STATE/subscription.json"; then
        gatygo_log info "geo: the subscription names no geo rules any more; Loyalsoldier's geo files removed"
    else
        gatygo_log info "geo: $(_gatygo_geo_whose "$_gatygo_dm") geo files are not needed any more; removed"
    fi
}

# gatygo_geo_failed_recently BODY_SHA GEOSITE_URL — exit 0 when a config of this subscription body
# failed the test with default dats freshly downloaded from there less than a day ago
# ($GATYGO_RUN/geo-failed)
gatygo_geo_failed_recently() {
    [ "$(cat "$GATYGO_RUN/geo-failed" 2>/dev/null)" = "$1 $2" ] || return 1
    [ $(( $(date +%s) - $(date -r "$GATYGO_RUN/geo-failed" +%s) )) -lt 86400 ]
}

# _gatygo_geo_room — how many bytes a geo file may have: 64 MB, and 32 MB of memory stay free (they are
# downloaded to RAM), but 2 MB always: a small one, or no newer one, needs no more
_gatygo_geo_room() {
    _gatygo_gk=$(awk '/^MemAvailable:/ { print $2 }' "$GATYGO_SYSROOT/proc/meminfo" 2>/dev/null)
    [ "${_gatygo_gk:=98304}" -lt 98304 ] || _gatygo_gk=98304
    [ "$_gatygo_gk" -gt 34816 ] || _gatygo_gk=34816
    echo $(((_gatygo_gk - 32768) * 1024))
}

# gatygo_geo_fetch GEOSITE_URL GEOIP_URL STAGE_DIR — download changed files into STAGE_DIR. An empty
# GEOIP_URL: the source has no geoip.dat. Conditional (If-Modified-Since = the installed file's
# mtime) only when the installed files are recorded as coming from these URLs; unconditional
# otherwise, and for the Xray JSON provider's (no STAGE_DIR/.mark) when the same ones are in RAM:
# its files go on the flash. Keeps the server's Last-Modified as mtime. Redirects are followed to
# https only (GitHub release URLs redirect; no credentials are sent here). The default files are 16
# MB: a slow link gets 5 minutes, and only a stalled one (under 1 KB/s for a minute) is cut off
# early, or a file there is no room for (_gatygo_geo_room). A transfer cut short still reports 200:
# curl's own exit status decides. exit 0 = at least one file staged, 3 = nothing new (304), 1 =
# error (STAGE_DIR emptied). With 0 and 3 the staged files, and the installed ones for the rest, are
# those of these URLs: STAGE_DIR/.urls, the two of them, says so. Sets _gatygo_gx, why it failed:
# no_room or download_failed.
gatygo_geo_fetch() {
    _gatygo_stage=$3 _gatygo_staged=0 _gatygo_cond=0
    rm -f "$_gatygo_stage/.urls"
    _gatygo_gx=download_failed
    gatygo_geo_source_matches "$1" "$2" && _gatygo_cond=1
    for _gatygo_pair in "geosite.dat $1" ${2:+"geoip.dat $2"}; do
        _gatygo_n=${_gatygo_pair%% *} _gatygo_u=${_gatygo_pair#* }
        _gatygo_cur=$GATYGO_ASSETS/$_gatygo_n
        _gatygo_crc=0 _gatygo_gr=$(_gatygo_geo_room)
        if [ "$_gatygo_cond" = 1 ] && [ -f "$_gatygo_cur" ] && { [ ! -L "$_gatygo_cur" ] || [ -f "$_gatygo_stage/.mark" ]; }; then
            _gatygo_code=$(gatygo_curl -sS --connect-timeout 20 --max-time 300 --speed-limit 1024 --speed-time 60 \
                --retry 2 --retry-delay 5 --proto '=http,https' \
                -L --max-redirs 3 --proto-redir '=https' -R -z "$_gatygo_cur" --max-filesize "$_gatygo_gr" \
                -o "$_gatygo_stage/$_gatygo_n" "$_gatygo_u") || _gatygo_crc=$?
        else
            _gatygo_code=$(gatygo_curl -sS --connect-timeout 20 --max-time 300 --speed-limit 1024 --speed-time 60 \
                --retry 2 --retry-delay 5 --proto '=http,https' \
                -L --max-redirs 3 --proto-redir '=https' -R --max-filesize "$_gatygo_gr" \
                -o "$_gatygo_stage/$_gatygo_n" "$_gatygo_u") || _gatygo_crc=$?
        fi
        # (23: it could not be written)
        case $_gatygo_crc in 23 | 63) _gatygo_gx=no_room ;; esac
        if [ "$_gatygo_crc" = 63 ]; then
            gatygo_log error "geo: $_gatygo_n is too large: there is room for $((_gatygo_gr / 1048576)) MB"
            rm -f "$_gatygo_stage"/*.dat; return 1
        elif [ "$_gatygo_crc" != 0 ]; then
            gatygo_log error "geo: download of $_gatygo_n failed (HTTP ${_gatygo_code:-none}, curl exit $_gatygo_crc)"
            rm -f "$_gatygo_stage"/*.dat; return 1
        fi
        case $_gatygo_code in
            200)
                [ -s "$_gatygo_stage/$_gatygo_n" ] || { gatygo_log error "geo: empty $_gatygo_n"; rm -f "$_gatygo_stage"/*.dat; return 1; }
                _gatygo_staged=1 ;;
            304) rm -f "$_gatygo_stage/$_gatygo_n" ;;
            *)
                gatygo_log error "geo: download of $_gatygo_n failed (HTTP ${_gatygo_code:-none})"
                rm -f "$_gatygo_stage"/*.dat; return 1 ;;
        esac
    done
    printf '%s %s\n' "$1" "$2" > "$_gatygo_stage/.urls"
    [ "$_gatygo_staged" = 1 ] && return 0 || return 3
}

# gatygo_geo_damaged STAGE — exit 0 when a dat staged in STAGE is not a geo file; the log names it
gatygo_geo_damaged() {
    for _gatygo_n in geosite.dat geoip.dat; do
        [ -f "$1/$_gatygo_n" ] || continue
        ucode "${GATYGO_LIB:-/usr/lib/gatygo}/geocat.uc" "$1/$_gatygo_n" >/dev/null 2>&1 && continue
        gatygo_log error "geo: the downloaded $_gatygo_n is not a geo file"
        return 0
    done
    return 1
}

# gatygo_geo_restore — after a reboot (RAM is empty): the marked dats come again from the URLs they
# are recorded with, the subscription is not asked (with updates only by hand a reboot downloads
# nothing else). They are downloaded outside any lock, tested by xray against the installed config (a
# new release may lack a tag it names), and put in place under the update lock, only when they are
# still the recorded ones (an update or `gatygo forget` may have come meanwhile). A config with the
# user's own routing or the provider's record they do not fit is built again, without the categories
# they lack. exit 0 they are in place, 1 they could not be downloaded, or what came is no geo file, 2
# the installed dats have no mark (nothing done), 3 an update runs (try again later), 4 they do not fit
# the config; 1, 3, 4: nothing touched. Sets _gatygo_rd to 1 when what came is no geo file.
gatygo_geo_restore() {
    _gatygo_rm=$(gatygo_geo_mark) _gatygo_rb=0 _gatygo_rd=0
    [ -n "$_gatygo_rm" ] || return 2
    _gatygo_rgs=$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOSITE_URL)
    _gatygo_rgi=$(_gatygo_env_get "$GATYGO_STATE/geo-source.env" GATYGO_GEOIP_URL)
    _gatygo_rs=$(mktemp -d) || return 1
    echo "$_gatygo_rm" > "$_gatygo_rs/.mark"
    # the page may have them already, or be downloading them (lib/routing.sh)
    if (. "${GATYGO_LIB:-/usr/lib/gatygo}/routing.sh"; gatygo_routing_lists_take "$_gatygo_rm" "$_gatygo_rs" "$_gatygo_rgs $_gatygo_rgi"); then
        _gatygo_rf=0
    else
        (. "${GATYGO_LIB:-/usr/lib/gatygo}/routing.sh"; gatygo_routing_lists_drop "$_gatygo_rm")
        gatygo_geo_fetch "$_gatygo_rgs" "$_gatygo_rgi" "$_gatygo_rs"
        _gatygo_rf=$?
    fi
    rm -f "$GATYGO_RUN/direct-names"
    [ "$_gatygo_rf" -eq 1 ] || ! gatygo_geo_damaged "$_gatygo_rs" || _gatygo_rd=1 _gatygo_rf=1
    if [ "$_gatygo_rf" -eq 1 ]; then rm -rf "$_gatygo_rs"; return 1; fi
    if [ "$_gatygo_rf" -eq 0 ] && [ -s "$GATYGO_STATE/xray.json" ]; then
        mkdir "$_gatygo_rs/test"
        for _gatygo_n in $(_gatygo_geo_files "$_gatygo_rm"); do
            if [ -f "$_gatygo_rs/$_gatygo_n" ]; then ln -f "$_gatygo_rs/$_gatygo_n" "$_gatygo_rs/test/$_gatygo_n" 2>/dev/null || cp -p "$_gatygo_rs/$_gatygo_n" "$_gatygo_rs/test/$_gatygo_n"
            else ln -s "$GATYGO_ASSETS/$_gatygo_n" "$_gatygo_rs/test/$_gatygo_n"
            fi
        done
        if ! _gatygo_out=$(XRAY_LOCATION_ASSET=$_gatygo_rs/test "$GATYGO_XRAY" run -test -c "$GATYGO_STATE/xray.json" 2>&1); then
            if [ -s "$GATYGO_STATE/routing.json" ] || (. "${GATYGO_LIB:-/usr/lib/gatygo}/routing.sh"; gatygo_routing_choice "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env" quiet >/dev/null); then
                _gatygo_rb=1
            else
                gatygo_log error "geo: $(_gatygo_geo_whose "$_gatygo_rm") geo files do not fit the config: $(printf '%s' "$_gatygo_out" | grep -v -e '^Xray ' -e '^A unified' | tail -n 2 | tr '\n' ' ')"
                rm -rf "$_gatygo_rs"; return 4
            fi
        fi
        rm -rf "$_gatygo_rs/test"
    fi
    if ! gatygo_update_lock; then rm -rf "$_gatygo_rs"; return 3; fi
    _gatygo_rr=2
    if [ "$(gatygo_geo_mark)" = "$_gatygo_rm" ] && gatygo_geo_source_matches "$_gatygo_rgs" "$_gatygo_rgi"; then
        _gatygo_rr=0
        if [ "$_gatygo_rb" = 0 ]; then
            gatygo_geo_install "$_gatygo_rs" >/dev/null
        else
            (. "${GATYGO_LIB:-/usr/lib/gatygo}/update.sh"; gatygo_load_config
                gatygo_apply_profile "$GATYGO_STATE/subscription.json" "$_gatygo_rs" >/dev/null)
            case $? in 1 | 4) _gatygo_rr=4 ;; esac
        fi
    fi
    gatygo_update_unlock
    rm -rf "$_gatygo_rs"
    [ "$_gatygo_rr" = 0 ] || return "$_gatygo_rr"
    gatygo_geo_in_place "$_gatygo_rm"
}

# _gatygo_geo_wait STATE [NEXT] — tell the page the VPN waits for the marked dats
# ($GATYGO_RUN/geo-wait): downloading, failed with the time of the next try, or unfit (they do not
# fit the config: no more tries); and whether the home network is closed meanwhile
# (on_crash=block, the init script), as the settings are now
_gatygo_geo_wait() {
    _gatygo_blk=1; [ "$(gatygo_cfg on_crash block)" != direct ] || _gatygo_blk=0
    printf "GATYGO_GEO_WAIT='%s'\nGATYGO_GEO_NEXT='%s'\nGATYGO_GEO_BLOCK='%s'\n" "$1" "${2:-}" "$_gatygo_blk" \
        > "$GATYGO_RUN/geo-wait.tmp" && mv "$GATYGO_RUN/geo-wait.tmp" "$GATYGO_RUN/geo-wait"
}

# gatygo_geo_waiting — exit 0 when the VPN waits for the marked dats: their download runs, or
# they did not fit the config (until a Start or a Stop)
gatygo_geo_waiting() {
    [ -f "$GATYGO_RUN/geo-wait" ] || return 1
    [ "$(_gatygo_env_get "$GATYGO_RUN/geo-wait" GATYGO_GEO_WAIT)" != unfit ] || return 0
    gatygo_geo_restoring
}

# gatygo_geo_restoring — exit 0 when the download of the marked dats runs in the background
gatygo_geo_restoring() {
    _gatygo_rp=$(cat "$GATYGO_RUN/geo-retry" 2>/dev/null)
    [ -n "$_gatygo_rp" ] && kill -0 "$_gatygo_rp" 2>/dev/null
}

# _gatygo_geo_backoff SECONDS — the pause after SECONDS when no VPN waits: twice as long, an hour
# at most
_gatygo_geo_backoff() {
    _gatygo_b=$(($1 * 2))
    [ "$_gatygo_b" -le 3600 ] || _gatygo_b=3600
    echo "$_gatygo_b"
}

# gatygo_geo_restore_later [start] — gatygo_geo_restore in the background until the dats are in
# place, they have no mark any more, they do not fit the config, or the VPN is stopped by hand or
# switched off. With `start` the VPN waits for them ($GATYGO_RUN/geo-start, a running download takes
# it up too): a try every minute (GATYGO_GEO_RETRY_DELAY seconds), the page is told
# ($GATYGO_RUN/geo-wait), and the service is started once they are there. Without it, and after a
# damaged file (28 MB every minute), the pauses grow (_gatygo_geo_backoff). Only the first failed
# try is logged. At most one runs ($GATYGO_RUN/geo-retry: its pid; $GATYGO_RUN/geo-pause: it waits for
# its next try). It lets go of procd's lock (rc.common holds it on fd 1000): kept, it would hold up
# every stop until then.
gatygo_geo_restore_later() {
    mkdir -p "$GATYGO_RUN"
    _gatygo_alive=0
    _gatygo_rp=$(cat "$GATYGO_RUN/geo-retry" 2>/dev/null)
    [ -n "$_gatygo_rp" ] && kill -0 "$_gatygo_rp" 2>/dev/null && _gatygo_alive=1
    if [ "${1:-}" = start ]; then
        : > "$GATYGO_RUN/geo-start"
        # the page at once as the settings are now; a running download keeps its state
        if [ "$_gatygo_alive" = 1 ] && [ -f "$GATYGO_RUN/geo-wait" ]; then
            _gatygo_geo_wait "$(_gatygo_env_get "$GATYGO_RUN/geo-wait" GATYGO_GEO_WAIT)" "$(_gatygo_env_get "$GATYGO_RUN/geo-wait" GATYGO_GEO_NEXT)"
        else
            _gatygo_geo_wait downloading
        fi
    fi
    [ "$_gatygo_alive" = 0 ] || return 0
    (
        # the update lock it takes names this subshell, not the shell that started it
        read -r GATYGO_LOCK_PID _gatygo_x < /proc/self/stat
        _gatygo_base=${GATYGO_GEO_RETRY_DELAY:-60}
        _gatygo_rr='' _gatygo_failed=0 _gatygo_d=$_gatygo_base
        while :; do
            while [ ! -f "$GATYGO_RUN/stopped" ] && [ "$(gatygo_cfg enabled 0)" = 1 ]; do
                rm -f "$GATYGO_RUN/geo-pause"
                gatygo_geo_restore
                _gatygo_rr=$?
                case $_gatygo_rr in 0 | 2 | 4) break ;; esac
                if [ "$_gatygo_rr" = 1 ] && [ "$_gatygo_failed" = 0 ]; then
                    if [ -f "$GATYGO_RUN/geo-start" ] && [ "$_gatygo_rd" = 0 ]; then
                        gatygo_log error "geo: $(_gatygo_geo_whose "$(gatygo_geo_mark)") geo files could not be downloaded; trying again every minute"
                    else
                        gatygo_log error "geo: $(_gatygo_geo_whose "$(gatygo_geo_mark)") geo files could not be downloaded; trying again later"
                    fi
                    _gatygo_failed=1 GATYGO_LOG_QUIET=1
                fi
                if [ -f "$GATYGO_RUN/geo-start" ]; then
                    [ "$_gatygo_rd" = 1 ] || _gatygo_d=$_gatygo_base
                    # an update held its lock: the files came, they wait for it to end
                    if [ "$_gatygo_rr" = 3 ]; then _gatygo_geo_wait downloading
                    else _gatygo_geo_wait failed $(($(date +%s) + _gatygo_d))
                    fi
                fi
                : > "$GATYGO_RUN/geo-pause"
                sleep "$_gatygo_d"
                { [ -f "$GATYGO_RUN/geo-start" ] && [ "$_gatygo_rd" = 0 ]; } || _gatygo_d=$(_gatygo_geo_backoff "$_gatygo_d")
            done
            case $_gatygo_rr in 0 | 2 | 4) break ;; esac
            # stopped or switched off; a Start that came while it was leaving saw it still running
            # and started none of its own: then it goes on
            rm -f "$GATYGO_RUN/geo-retry"
            if [ ! -f "$GATYGO_RUN/stopped" ] && [ -f "$GATYGO_RUN/geo-start" ] && [ "$(gatygo_cfg enabled 0)" = 1 ]; then
                echo "$GATYGO_LOCK_PID" > "$GATYGO_RUN/geo-retry"
                continue
            fi
            break
        done
        GATYGO_LOG_QUIET=''
        [ "$_gatygo_rr" != 0 ] || gatygo_log info "geo: $(_gatygo_geo_whose "$(gatygo_geo_mark)") geo files are in place again"
        _gatygo_st=0; [ ! -f "$GATYGO_RUN/geo-start" ] || _gatygo_st=1
        # files that do not fit: the VPN keeps waiting with them refused, the page told why
        if [ "$_gatygo_rr" = 4 ] && [ "$_gatygo_st" = 1 ]; then _gatygo_geo_wait unfit
        else rm -f "$GATYGO_RUN/geo-wait"
        fi
        rm -f "$GATYGO_RUN/geo-start" "$GATYGO_RUN/geo-retry"
        case $_gatygo_rr in
            0 | 2) [ "$_gatygo_st" = 0 ] || [ -f "$GATYGO_RUN/stopped" ] || GATYGO_GEO_START=1 "${GATYGO_INIT:-/etc/init.d/gatygo}" start ;;
        esac
        # what was saved meanwhile waited for them (that start builds the config with it anyway)
        if [ "$_gatygo_rr$_gatygo_st" = 00 ] && [ ! -f "$GATYGO_RUN/stopped" ] \
            && { [ -f "$GATYGO_RUN/apply-wanted" ] || (. "${GATYGO_LIB:-/usr/lib/gatygo}/routing.sh"; gatygo_load_config
                gatygo_routing_pending "$GATYGO_STATE/subscription.json" "$GATYGO_STATE/headers.env"); }; then
            "${GATYGO_BIN:-/usr/bin/gatygo}" apply wait
        fi
    ) 1000>&- >/dev/null 2>&1 &
    echo "$!" > "$GATYGO_RUN/geo-retry"
}
