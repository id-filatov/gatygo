#!/bin/sh
# Service-side helpers: procd instance state, the cron line for periodic updates, log rotation.

. "${GATYGO_LIB:-/usr/lib/gatygo}/config.sh"

# gatygo_xray_running — exit 0 iff procd runs the `xray` instance of service `gatygo`
gatygo_xray_running() {
    ubus call service list '{"name":"gatygo"}' 2>/dev/null | jq -e '.gatygo.instances.xray.running == true' >/dev/null 2>&1
}

# gatygo_xray_crashed — xray quit by itself: procd still has the instance (the one it is about
# to restart, or gave up restarting after 5 tries) but it does not run; after a stop procd knows
# nothing of the service. Prints xray's exit code; exit 0 iff crashed.
gatygo_xray_crashed() {
    ubus call service list '{"name":"gatygo"}' 2>/dev/null \
        | jq -e -r '.gatygo.instances.xray | select(. != null and .running != true) | .exit_code // 0' 2>/dev/null || return 1
}

gatygo_xray_pid() {
    ubus call service list '{"name":"gatygo"}' 2>/dev/null | jq -r '.gatygo.instances.xray.pid // empty' 2>/dev/null
}

# gatygo_update_interval_hours — UCI update_interval → profile-update-interval header → 12; minimum 1.
# `off` (updates only by hand) is not a number either: the hours are the header's, which the
# settings page names.
gatygo_update_interval_hours() {
    _gatygo_h=$GATYGO_UPDATE_INTERVAL
    case $_gatygo_h in '' | *[!0-9]*) _gatygo_h=$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_UPDATE_INTERVAL 2>/dev/null) ;; esac
    case $_gatygo_h in '' | *[!0-9]*) _gatygo_h=12 ;; esac
    [ "$_gatygo_h" -ge 1 ] || _gatygo_h=1
    printf '%s\n' "$_gatygo_h"
}

# gatygo_auto_update — exit 1 iff the subscription is updated only by hand (update_interval off)
gatygo_auto_update() {
    [ "$GATYGO_UPDATE_INTERVAL" != off ]
}

# gatygo_update_schedule — what gatygo_cron_sync gets: `off`, or the interval in hours
gatygo_update_schedule() {
    if gatygo_auto_update; then gatygo_update_interval_hours; else echo off; fi
}

_gatygo_cron_restart() {
    _gatygo_i=${GATYGO_CRON_INIT:-/etc/init.d/cron}
    [ -x "$_gatygo_i" ] && "$_gatygo_i" restart >/dev/null 2>&1
    return 0
}

# gatygo_cron_sync HOURS|off — make the crontab carry exactly one `# gatygo` line: the update every
# HOURS, or with `off` the hourly look at relays that moved (lib/relay.sh), which an update would
# otherwise do
gatygo_cron_sync() {
    _gatygo_f=${GATYGO_CRONTAB:-/etc/crontabs/root}
    if [ "$1" = off ]; then
        _gatygo_line="0 * * * * /usr/bin/gatygo relay-check # gatygo"
    elif [ "$1" -ge 24 ]; then
        _gatygo_line="0 3 * * * /usr/bin/gatygo update # gatygo"
    else
        _gatygo_line="0 */$1 * * * /usr/bin/gatygo update # gatygo"
    fi
    mkdir -p "$(dirname "$_gatygo_f")"
    touch "$_gatygo_f"
    grep -qxF "$_gatygo_line" "$_gatygo_f" && return 0
    grep -v '# gatygo$' "$_gatygo_f" > "$_gatygo_f.tmp"
    echo "$_gatygo_line" >> "$_gatygo_f.tmp"
    mv "$_gatygo_f.tmp" "$_gatygo_f"
    _gatygo_cron_restart
}

# gatygo_cron_remove — drop our line; restart cron only if something was removed
gatygo_cron_remove() {
    _gatygo_f=${GATYGO_CRONTAB:-/etc/crontabs/root}
    [ -f "$_gatygo_f" ] && grep -q '# gatygo$' "$_gatygo_f" || return 0
    grep -v '# gatygo$' "$_gatygo_f" > "$_gatygo_f.tmp"
    mv "$_gatygo_f.tmp" "$_gatygo_f"
    _gatygo_cron_restart
}

# gatygo_log_tail N — last N lines of the system log that belong to us: xray's console (procd
# relays it, tag xray) and gatygo_log (tag gatygo). A logread line is "Day Mon D HH:MM:SS YYYY
# facility.prio tag[pid]: message"; the tag is matched in that position only, and the six
# fields before it are cut. Nothing of ours is written anywhere else: logd's ring buffer bounds
# the memory. The balancer's failed health probes are left out: on a large subscription they are
# most of xray's output and say nothing about the tunnel (logread still has them).
gatygo_log_tail() {
    logread | grep -E '^([^ ]+ +){6}(gatygo|xray)(\[[0-9]+\])?: ' | grep -v ' app/observatory/[a-z]*: error ping ' \
        | tail -n "$1" | sed -E 's/^([^ ]+ +){6}(gatygo|xray)(\[[0-9]+\])?: /\2: /'
}

# gatygo_lock NAME — take $GATYGO_RUN/NAME.lock (a directory: mkdir is atomic). Exit 1 when a
# live process holds it; a lock left by a dead process is taken over. Exit 2 when the pid cannot be written
# (/tmp is full): not taken, and nothing of it stays. The pid is $$, or
# GATYGO_LOCK_PID: a subshell in the background outlives the shell $$ names (lib/geo.sh).
gatygo_lock() {
    mkdir -p "$GATYGO_RUN"
    _gatygo_l=$GATYGO_RUN/$1.lock
    if ! mkdir "$_gatygo_l" 2>/dev/null; then
        gatygo_locked "$1" && return 1
        rm -rf "$_gatygo_l"
        mkdir "$_gatygo_l" 2>/dev/null || return 1
    fi
    { echo "${GATYGO_LOCK_PID:-$$}" > "$_gatygo_l/pid"; } 2>/dev/null
    [ ! -s "$_gatygo_l/pid" ] || return 0
    rm -rf "$_gatygo_l"
    return 2
}

gatygo_unlock() {
    rm -rf "$GATYGO_RUN/$1.lock"
}

# gatygo_locked NAME — exit 0 iff a live process holds the lock. A lock without a pid is being
# taken this very moment (mkdir, then the pid): held for 10 s, left behind after that.
gatygo_locked() {
    _gatygo_p=$(cat "$GATYGO_RUN/$1.lock/pid" 2>/dev/null)
    if [ -n "$_gatygo_p" ]; then
        kill -0 "$_gatygo_p" 2>/dev/null
        return
    fi
    _gatygo_lm=$(date -r "$GATYGO_RUN/$1.lock" +%s 2>/dev/null) || return 1
    [ $(($(date +%s) - _gatygo_lm)) -lt 10 ]
}

# the update cycle: one at a time
gatygo_update_lock() { gatygo_lock update; }
gatygo_update_unlock() { gatygo_unlock update; }
gatygo_updating() { gatygo_locked update; }

# gatygo_update_to_init — the holder of the update lock is about to call the init script (or a
# package that does): it may wait there for procd's lock, which a start holds while it waits for
# an update. gatygo_update_awaited — exit 0 while an update runs that a start can wait for: not the
# upgrade whose package calls that start (v20261226.1710 does not say to-init: PKG_UPGRADE=1, and its two
# locks have one pid).
gatygo_update_to_init() { [ ! -d "$GATYGO_RUN/update.lock" ] || : > "$GATYGO_RUN/update.lock/to-init"; }
gatygo_update_awaited() {
    gatygo_updating && [ ! -e "$GATYGO_RUN/update.lock/to-init" ] || return 1
    [ "${PKG_UPGRADE:-}" = 1 ] || return 0
    _gatygo_p=$(cat "$GATYGO_RUN/update.lock/pid" 2>/dev/null)
    [ -z "$_gatygo_p" ] || [ "$_gatygo_p" != "$(cat "$GATYGO_RUN/upgrade.lock/pid" 2>/dev/null)" ]
}

# procd's lock of the service: rc.common holds it (fd 1000) for the whole run of the init script,
# start, stop and reload alike
GATYGO_PROCD_LOCK=${GATYGO_PROCD_LOCK:-/var/lock/procd_gatygo.lock}

# gatygo_procd_locked WHAT CMD [ARG...] — run CMD (a function too) under procd's lock of the
# service: a command outside the init script that changes what start and stop set up sees the
# service as they leave it, not half-way. One the init script runs holds the lock already (fd 1000,
# inherited) and goes at once. Busybox flock has no timeout of its own: a try a second, 15 in all;
# a service busy for longer: CMD is not run, the log names WHAT is left to it, exit 75. Else CMD's
# exit status.
gatygo_procd_locked() {
    _gatygo_what=$1; shift
    mkdir -p "${GATYGO_PROCD_LOCK%/*}"
    (
        if ! flock -n 1000 2>/dev/null; then
            _gatygo_w=0
            until flock -n 9; do
                _gatygo_w=$((_gatygo_w + 1))
                [ "$_gatygo_w" -lt 15 ] || { gatygo_log warn "$_gatygo_what: the service stays busy (start, stop or reload), it is left to it"; exit 75; }
                sleep 1
            done
        fi
        "$@"
    ) 9>"$GATYGO_PROCD_LOCK"
}

# gatygo_next_update HOURS [NOW] — epoch of the next cron slot written by gatygo_cron_sync:
# every HOURS hours on the hour counted from local midnight (`0 */H`), or 03:00 daily when
# HOURS >= 24.
gatygo_next_update() {
    _gatygo_h=$1 _gatygo_now=${2:-$(date +%s)}
    _gatygo_z=$(date +%z)                       # e.g. +0300
    _gatygo_zh=${_gatygo_z#?}; _gatygo_zh=${_gatygo_zh%??}; _gatygo_zm=${_gatygo_z#???}
    _gatygo_off=$(( ${_gatygo_zh#0} * 3600 + ${_gatygo_zm#0} * 60 ))
    case $_gatygo_z in -*) _gatygo_off=$(( -_gatygo_off )) ;; esac
    _gatygo_sod=$(( (_gatygo_now + _gatygo_off) % 86400 ))
    if [ "$_gatygo_h" -ge 24 ]; then
        _gatygo_wait=$(( (3 * 3600 - _gatygo_sod + 86400) % 86400 ))
        [ "$_gatygo_wait" -gt 0 ] || _gatygo_wait=86400
    else
        _gatygo_slot=$(( _gatygo_h * 3600 ))
        _gatygo_wait=$(( _gatygo_slot - _gatygo_sod % _gatygo_slot ))
        # the */H sequence restarts at midnight
        [ $(( _gatygo_sod + _gatygo_wait )) -le 86400 ] || _gatygo_wait=$(( 86400 - _gatygo_sod ))
    fi
    echo $(( _gatygo_now + _gatygo_wait ))
}

# gatygo_proc_uptime PID — seconds since the process started (from /proc; CLK_TCK is 100 on Linux)
gatygo_proc_uptime() {
    _gatygo_up=$(cut -d' ' -f1 "$GATYGO_SYSROOT/proc/uptime" 2>/dev/null); _gatygo_up=${_gatygo_up%.*}
    _gatygo_st=$(awk '{print $22}' "$GATYGO_SYSROOT/proc/$1/stat" 2>/dev/null)
    [ -n "$_gatygo_up" ] && [ -n "$_gatygo_st" ] || return 1
    echo $(( _gatygo_up - _gatygo_st / 100 ))
}

gatygo_xray_version() {
    "$GATYGO_XRAY" version 2>/dev/null | sed -n '1s/^Xray \([^ ]*\).*/\1/p'
}
