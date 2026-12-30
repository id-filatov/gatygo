#!/bin/sh
# Shared helpers for gatygo modules. Sourced, never executed.

# gatygo_log LEVEL MESSAGE... — one line "<timestamp> [LEVEL] MESSAGE" to stderr and to the
# system log with tag gatygo (cron, rpcd and the init script have no other visible output;
# `gatygo log` reads it back next to xray's lines). LEVEL: info | warn | error. Never fails.
# Never pass the subscription URL, user UUID or hwid here. GATYGO_LOG_QUIET=1 keeps it quiet (a
# try that repeats every minute logs its first failure only: lib/geo.sh).
gatygo_log() {
    [ "${GATYGO_LOG_QUIET:-}" != 1 ] || return 0
    _gatygo_lvl=$1
    shift
    _gatygo_line="$(date '+%Y-%m-%dT%H:%M:%S') [$_gatygo_lvl] $*"
    printf '%s\n' "$_gatygo_line" >&2
    case $_gatygo_lvl in
        error) _gatygo_prio=err ;;
        warn) _gatygo_prio=warning ;;
        *) _gatygo_prio=info ;;
    esac
    logger -t gatygo -p "daemon.$_gatygo_prio" "$_gatygo_line" 2>/dev/null
    return 0
}

# gatygo_room DIR [BLOCKS] — exit 0 when DIR takes BLOCKS of 4 KB more (4 by default; what no file system
# compresses). For /tmp (RAM), to be asked before what a failed step wrote there is removed: a step that
# ran out of room has left none.
gatygo_room() {
    dd if=/dev/urandom of="$1/.room" bs=4096 count="${2:-4}" 2>/dev/null
    _gatygo_room=$?
    rm -f "$1/.room"
    return "$_gatygo_room"
}

# _gatygo_uci_fits CONFIG... — exit 0 when the flash has room for these configs as a commit would write them
# now. Without it uci cuts the file to what fits, or empties it, and reports success: no commit without this.
_gatygo_uci_fits() {
    _gatygo_ub=3
    for _gatygo_uo in "$@"; do
        _gatygo_ub=$((_gatygo_ub + 1 + $(command uci -q ${_gatygo_ut:+-t "$_gatygo_ut"} export "$_gatygo_uo" | wc -c) / 4096))
    done
    gatygo_room "$GATYGO_STATE" "$_gatygo_ub"
}

# _gatygo_uci_dir DIR — a directory in DIR for the changes of this process alone, its path in _gatygo_ut; what dead
# ones left there goes. ($$ is not it: a subshell in the background has that of a shell that may be gone.)
_gatygo_uci_dir() {
    for _gatygo_ut in "$1"/.uci.*; do [ -d "/proc/${_gatygo_ut##*.}" ] || rm -rf "$_gatygo_ut"; done
    _gatygo_ut=$1/.uci.$(exec sh -c 'echo $PPID')
    rm -rf "$_gatygo_ut"
    mkdir -p "$GATYGO_STATE" "$_gatygo_ut"
}

# gatygo_uci_own [-n] CONFIGS CMD [ARG...] — CMD's changes (made by `uci`) written to CONFIGS, gatygo's own: all of
# them or, with an exit code of their own, none. They wait apart from the others in /tmp/.uci, so none of them is
# left there for the next commit of somebody else; those of others go in with a commit, as with a plain one.
# Exit 6: the flash has no room; 5: /tmp had none for the changes; else CMD's code or uci's. -n: written nowhere,
# only to know. CMD runs in a subshell.
gatygo_uci_own() (
    _gatygo_un=''
    [ "$1" != -n ] || { _gatygo_un=1; shift; }
    _gatygo_ucs=$1; shift
    if gatygo_room /tmp; then _gatygo_uci_dir "$GATYGO_RUN"; else _gatygo_uci_dir "$GATYGO_STATE"; fi || exit 6
    uci() { command uci -t "$_gatygo_ut" "$@"; }
    "$@" 2>/dev/null
    _gatygo_uc=$?
    if [ "$_gatygo_uc" = 0 ] && ! _gatygo_uci_fits $_gatygo_ucs; then
        gatygo_log error "the settings could not be written: is the router's flash full?"
        _gatygo_uc=6
    elif ! gatygo_room "$_gatygo_ut" 1; then
        # it filled up meanwhile, and uci loses changes without a word, or fails over what is left of them
        gatygo_log error "the settings could not be written: the router ran out of memory (is /tmp full?)"
        _gatygo_uc=5
    fi
    if [ "$_gatygo_uc$_gatygo_un" = 0 ]; then
        for _gatygo_uo in $_gatygo_ucs; do
            # (such a commit takes in the ones in /tmp too, and leaves them there)
            if uci commit "$_gatygo_uo"; then rm -f "${GATYGO_UCI_DELTA:-/tmp/.uci}/$_gatygo_uo"; else _gatygo_uc=1; fi
        done
    fi
    rm -rf "$_gatygo_ut"
    exit "$_gatygo_uc"
)

# gatygo_uci_write CONFIG — make and commit the changes on stdin, one "<command of uci> <argument>" a line.
# With a full /tmp, where the changes wait for the commit, uci loses them and reports success: they
# wait on the flash then, all of them again when it filled up on the way. A commit takes in what others
# left waiting, once, wherever ours wait. With a full flash: exit 1, nothing is committed, and the
# changes go on waiting in /tmp, where uci and the init scripts see them until a reboot; exit 2 when
# /tmp is full too: they are lost. The caller reads back what must last.
gatygo_uci_write() {
    mkdir -p "$GATYGO_STATE"
    _gatygo_ut='' _gatygo_ul=$(cat) _gatygo_ud=${GATYGO_UCI_DELTA:-/tmp/.uci}/$1
    gatygo_room /tmp || _gatygo_uci_dir "$GATYGO_STATE"
    _gatygo_us=$(cat "$_gatygo_ud" 2>/dev/null | wc -c)
    _gatygo_uci_lines
    if [ -z "$_gatygo_ut" ] && ! gatygo_room /tmp 1; then
        # (/tmp/.uci is cut back to what others had left there)
        dd if=/dev/null of="$_gatygo_ud" bs=1 seek="$_gatygo_us" 2>/dev/null
        _gatygo_uci_dir "$GATYGO_STATE"
        _gatygo_uci_lines
    fi
    _gatygo_uci_fits "$1" && uci -q ${_gatygo_ut:+-t "$_gatygo_ut"} commit "$1"
    _gatygo_uc=$?
    if [ -n "$_gatygo_ut" ]; then
        # (such a commit takes in the ones in /tmp too, and leaves them there)
        if [ "$_gatygo_uc" = 0 ]; then rm -f "$_gatygo_ud"; else _gatygo_uc=2; fi
        rm -rf "$_gatygo_ut"
    fi
    return "$_gatygo_uc"
}
_gatygo_uci_lines() {
    printf '%s\n' "$_gatygo_ul" | while read -r _gatygo_uo _gatygo_ua; do
        [ -z "$_gatygo_uo" ] || uci -q ${_gatygo_ut:+-t "$_gatygo_ut"} "$_gatygo_uo" "$_gatygo_ua" </dev/null
    done
}

# gatygo_http_url VALUE — print VALUE and exit 0 when it is an http:// or https:// address (the
# scheme in any case) with something after it and no blank or control character; else exit 1.
# Links from the network reach the page only through this: no javascript:, data: or app schemes.
gatygo_http_url() {
    case $1 in
        [Hh][Tt][Tt][Pp]://?* | [Hh][Tt][Tt][Pp][Ss]://?*) ;;
        *) return 1 ;;
    esac
    case $1 in *[[:space:][:cntrl:]]*) return 1 ;; esac
    printf '%s\n' "$1"
}

# gatygo_is_key VALUE — exit 0 when it is the key of one server (lib/links.jq), which takes the place
# of the subscription link in the settings. Its name, after the #, may have spaces.
gatygo_is_key() {
    case $1 in vless://?*@?* | trojan://?*@?* | vmess://?* | ss://?* | hysteria2://?*@?* | hy2://?*@?*) ;; *) return 1 ;; esac
    case ${1%%#*} in *[[:space:]]*) return 1 ;; esac
    case $1 in *[[:cntrl:]]*) return 1 ;; esac
}

# gatygo_shquote STR — print STR as a single-quoted POSIX shell literal, safe to source.
gatygo_shquote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}
