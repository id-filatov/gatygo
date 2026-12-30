#!/bin/sh
# Minimal assertion helpers for POSIX sh tests. Source this file, call `report` at the end.
# Tests must not use `set -e`: assert_exit relies on non-zero exit codes.
_t_pass=0
_t_fail=0

_t_ok() { _t_pass=$((_t_pass + 1)); }
_t_bad() { _t_fail=$((_t_fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }

# assert_eq EXPECTED ACTUAL MESSAGE
assert_eq() {
    if [ "$1" = "$2" ]; then
        _t_ok
    else
        _t_bad "$3
  expected: $1
  actual:   $2"
    fi
}

# assert_exit CODE MESSAGE CMD... — run CMD (stdout/stderr discarded), compare its exit status
assert_exit() {
    _t_want=$1; _t_msg=$2; shift 2
    "$@" >/dev/null 2>&1
    _t_rc=$?
    if [ "$_t_rc" -eq "$_t_want" ]; then
        _t_ok
    else
        _t_bad "$_t_msg (exit $_t_rc, expected $_t_want)"
    fi
}

# full_tmp DIR — a mkdir in DIR, for the front of PATH, whose *.lock directories take no pid: /tmp is full to
# the last byte (a directory still fits, a byte does not; not /dev/full: a cat of it never ends)
full_tmp() {
    mkdir -p "$1"
    printf '#!/bin/sh\n%s "$@" || exit\nfor _d; do :; done\ncase $_d in *.lock) ln -s /dev/null/x "$_d/pid" ;; esac\n' "$(command -v mkdir)" > "$1/mkdir"
    chmod +x "$1/mkdir"
}

# full_flash DIR [BLOCKS] — a dd in DIR, for the front of PATH, that has room for BLOCKS of 4 KB (0 by default) in
# $GATYGO_STATE, and for anything elsewhere
full_flash() {
    mkdir -p "$1"
    printf '#!/bin/sh\ncase " $* " in *" of=%s/"*) _n=${*##*count=}; [ "${_n%%%% *}" -le %s ] || exit 1 ;; esac\nexec %s "$@"\n' "$GATYGO_STATE" "${2:-0}" "$(command -v dd)" > "$1/dd"
    chmod +x "$1/dd"
}

# report — print totals; exit status 1 if anything failed
report() {
    printf '%s: %d passed, %d failed\n' "$(basename "$0")" "$_t_pass" "$_t_fail"
    [ "$_t_fail" -eq 0 ]
}
