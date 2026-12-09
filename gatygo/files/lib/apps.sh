#!/bin/sh
# The devices allowed for the gatygo app: a program chosen in the app goes around the VPN, the rest
# of the device does not. The app marks the packets of those programs (DSCP $GATYGO_APP_DSCP);
# firewall.sh lets marked packets of an allowed device leave before tproxy, as a device going
# direct as a whole (devices.sh), and clears the mark before the WAN. The devices live in a config
# of their own, /etc/config/gatygo_apps (named sections `device`): the page's form never saves
# over them, Forget leaves them (they are not the provider's), and a gatygo without them (rolled
# back by an upgrade from the page) neither reads nor rewrites them. A section holds the device's
# key as sha256 (option key), the name and platform the app gave, its MAC (option mac) or, when that
# MAC stands for several devices (a repeater), its IPv4 address (option ip), and the programs it
# sends direct (option apps, a JSON array). Requires config.sh; the requests, buttons and the API
# also service.sh (gatygo_lock) and firewall.sh (gatygo_fw_refresh).

. "${GATYGO_LIB:-/usr/lib/gatygo}/devices.sh"
. "${GATYGO_LIB:-/usr/lib/gatygo}/rules.sh"

# _gatygo_apps_ids — the names of the device sections, in the order of the file
_gatygo_apps_ids() {
    uci -q show gatygo_apps 2>/dev/null | sed -n 's/^gatygo_apps\.\([^.=]*\)=device$/\1/p'
}

# gatygo_apps_direct — print `mac <mac>` or `ip <address>` for each valid device section (by its
# address when it has one), in the order of the file. A section without a key, with a MAC or an
# address that is not one, or naming a device listed before is skipped, with a warning in the log.
gatygo_apps_direct() {
    _gatygo_seen=' '
    for _gatygo_id in $(_gatygo_apps_ids); do
        _gatygo_mac=$(uci -q get "gatygo_apps.$_gatygo_id.mac" 2>/dev/null)
        _gatygo_ip=$(uci -q get "gatygo_apps.$_gatygo_id.ip" 2>/dev/null)
        _gatygo_why='' _gatygo_k=mac _gatygo_v=''
        if [ -z "$(uci -q get "gatygo_apps.$_gatygo_id.key" 2>/dev/null)" ]; then _gatygo_why='no key'
        elif [ -n "$_gatygo_ip" ]; then
            _gatygo_k=ip
            _gatygo_v=$(gatygo_device_ip_norm "$_gatygo_ip") || _gatygo_why='not the IPv4 address of one device'
        else _gatygo_v=$(gatygo_device_mac_norm "$_gatygo_mac") || _gatygo_why='not a MAC address'
        fi
        if [ -z "$_gatygo_why" ]; then
            case $_gatygo_seen in *" $_gatygo_v "*) _gatygo_why='listed twice' ;; esac
        fi
        if [ -n "$_gatygo_why" ]; then
            gatygo_log warn "app device '$_gatygo_id' skipped: $_gatygo_why"
            continue
        fi
        _gatygo_seen="$_gatygo_seen$_gatygo_v "
        printf '%s %s\n' "$_gatygo_k" "$_gatygo_v"
    done
}

# --- requests, Allow, Forget and the app's API. The requests wait in RAM ($GATYGO_RUN/apps:
# req.<id>, JSON), as do the time and address of each device's last report (seen.<section>:
# "<time> <address>"), its programs (apps.<section>: the JSON list) and the name the app last sent
# (name.<section>): the page's until a reboot, the flash's copy may lag a minute behind.

# _gatygo_apps_rand N — N lowercase hex digits from the kernel's random source
_gatygo_apps_rand() { head -c 32 /dev/urandom | sha256sum | cut -c1-"$1"; }

# _gatygo_apps_who IP — print the MAC of the device of the home network at IP (IPv4, a complete or
# permanent neighbour entry on a LAN interface), exit 1 for anything else
_gatygo_apps_who() {
    case $1 in '' | *[!0-9.]*) return 1 ;; esac
    _gatygo_m=$(awk -v ip="$1" -v ifs=" $GATYGO_LAN_IFACES " 'NR > 1 && $1 == ip && ($3 == "0x2" || $3 == "0x6") && index(ifs, " " $6 " ") { print tolower($4); exit }' \
        "$GATYGO_SYSROOT/proc/net/arp" 2>/dev/null)
    gatygo_device_mac_norm "$_gatygo_m"
}

# _gatygo_apps_shared MAC — print 1 when MAC stands for several devices (a repeater putting its own
# MAC on the devices behind it, devices.sh), else 0; the whole list of the network's devices, so
# only for a request or a report
_gatygo_apps_shared() {
    gatygo_devices_json | jq -r --arg m "$1" 'if any(.devices[]; .mac == $m and .shared) then 1 else 0 end'
}

# _gatygo_apps_locked CMD... — run CMD under the apps lock (requests and settings change together)
_gatygo_apps_locked() {
    _gatygo_w=0
    until gatygo_lock apps; do
        _gatygo_w=$((_gatygo_w + 1))
        [ "$_gatygo_w" -lt 5 ] || return 1
        sleep 1
    done
    "$@"; _gatygo_rc=$?
    gatygo_unlock apps
    return "$_gatygo_rc"
}

# _gatygo_apps_reqs [prune] — every request still in time, as a JSON array. With prune (under the
# apps lock only) the expired go; without (the page's read) nothing is removed. A file being
# written (req.<id>.t) is no request.
_gatygo_apps_reqs() {
    mkdir -p "$GATYGO_RUN/apps"
    _gatygo_now=$(date +%s)
    for _gatygo_f in "$GATYGO_RUN"/apps/req.*; do
        case $_gatygo_f in *.t) continue ;; esac
        [ -f "$_gatygo_f" ] || continue
        if ! jq -e --argjson now "$_gatygo_now" '.time + 600 > $now' "$_gatygo_f" >/dev/null 2>&1; then
            [ "${1:-}" != prune ] || rm -f "$_gatygo_f"
            continue
        fi
        cat "$_gatygo_f"
    done | jq -sc '.'
}

# _gatygo_apps_save — the settings written; a failed commit is logged
_gatygo_apps_save() {
    uci commit gatygo_apps || { gatygo_log error "apps: the settings could not be written"; return 1; }
}

# gatygo_apps_json — for the page: {requests: [{id, name, platform, ip, mac, age}],
# devices: [{id, name, platform, ip, mac, apps, online}]}; online: a report in the last 15 minutes
gatygo_apps_json() {
    _gatygo_now=$(date +%s)
    for _gatygo_id in $(_gatygo_apps_ids); do
        _gatygo_seen=$(cat "$GATYGO_RUN/apps/seen.$_gatygo_id" 2>/dev/null)
        _gatygo_apps=$(cat "$GATYGO_RUN/apps/apps.$_gatygo_id" 2>/dev/null) || _gatygo_apps=$(uci -q get "gatygo_apps.$_gatygo_id.apps" 2>/dev/null)
        _gatygo_name=$(cat "$GATYGO_RUN/apps/name.$_gatygo_id" 2>/dev/null) || _gatygo_name=$(uci -q get "gatygo_apps.$_gatygo_id.name" 2>/dev/null)
        jq -nc --arg id "$_gatygo_id" --arg name "$_gatygo_name" \
            --arg platform "$(uci -q get "gatygo_apps.$_gatygo_id.platform" 2>/dev/null)" \
            --arg ip "$(uci -q get "gatygo_apps.$_gatygo_id.ip" 2>/dev/null)" --arg mac "$(uci -q get "gatygo_apps.$_gatygo_id.mac" 2>/dev/null)" \
            --arg apps "$_gatygo_apps" --arg seen "$_gatygo_seen" --argjson now "$_gatygo_now" '
            ($seen | split(" ")) as $s
            | {id: $id, name: $name, platform: $platform,
               ip: (if $ip != "" then $ip else ($s[1] // "") end), mac: $mac,
               apps: (try ($apps | fromjson | if type == "array" then . else [] end) catch []),
               online: (($s[0] // "0" | tonumber? // 0) + 900 > $now)}'
    done | jq -sc --argjson reqs "$(_gatygo_apps_reqs)" --argjson now "$_gatygo_now" '
        {requests: [$reqs[] | select(.state == "pending") | {id, name, platform, ip, mac, age: ($now - .time)}], devices: .}'
}

# _gatygo_apps_allow ID — under the lock: the request becomes a device with a new key; the device
# asked from (its MAC, or its address when the MAC is shared) replaces any earlier one
_gatygo_apps_allow() {
    _gatygo_f=$GATYGO_RUN/apps/req.$1
    case $1 in *[!0-9a-f]* | '') return 2 ;; esac
    _gatygo_r=$(_gatygo_apps_reqs prune | jq -c --arg id "$1" '.[] | select(.id == $id and .state == "pending")')
    [ -n "$_gatygo_r" ] || return 2
    _gatygo_key=$(_gatygo_apps_rand 32)
    _gatygo_mac=$(printf '%s' "$_gatygo_r" | jq -r .mac) _gatygo_ip=$(printf '%s' "$_gatygo_r" | jq -r 'if .shared then .ip else "" end')
    [ -f "$GATYGO_SYSROOT/etc/config/gatygo_apps" ] || : > "$GATYGO_SYSROOT/etc/config/gatygo_apps"
    for _gatygo_id in $(_gatygo_apps_ids); do
        if [ -n "$_gatygo_ip" ]; then
            [ "$(uci -q get "gatygo_apps.$_gatygo_id.ip" 2>/dev/null)" = "$_gatygo_ip" ] || continue
        else
            [ -z "$(uci -q get "gatygo_apps.$_gatygo_id.ip" 2>/dev/null)" ] && [ "$(uci -q get "gatygo_apps.$_gatygo_id.mac" 2>/dev/null)" = "$_gatygo_mac" ] || continue
        fi
        uci -q delete "gatygo_apps.$_gatygo_id"; rm -f "$GATYGO_RUN/apps/seen.$_gatygo_id" "$GATYGO_RUN/apps/apps.$_gatygo_id" "$GATYGO_RUN/apps/name.$_gatygo_id"
    done
    _gatygo_id=d$(_gatygo_apps_rand 12)
    uci set "gatygo_apps.$_gatygo_id=device"
    uci set "gatygo_apps.$_gatygo_id.key=$(printf '%s' "$_gatygo_key" | sha256sum | cut -d' ' -f1)"
    uci set "gatygo_apps.$_gatygo_id.name=$(printf '%s' "$_gatygo_r" | jq -r .name)"
    uci set "gatygo_apps.$_gatygo_id.platform=$(printf '%s' "$_gatygo_r" | jq -r .platform)"
    uci set "gatygo_apps.$_gatygo_id.mac=$_gatygo_mac"
    [ -z "$_gatygo_ip" ] || uci set "gatygo_apps.$_gatygo_id.ip=$_gatygo_ip"
    uci set "gatygo_apps.$_gatygo_id.apps=[]"
    _gatygo_apps_save || return 1
    # the app gets ten minutes from now to pick its key up, however late the owner allowed
    printf '%s' "$_gatygo_r" | jq -c --arg key "$_gatygo_key" --argjson now "$(date +%s)" '.state = "approved" | .key = $key | .time = $now' \
        > "$_gatygo_f.t" && mv "$_gatygo_f.t" "$_gatygo_f"
    gatygo_log info "apps: $_gatygo_mac${_gatygo_ip:+ ($_gatygo_ip)} allowed"
}

# _gatygo_apps_reject ID — under the lock: the app hears "rejected" until the request expires
_gatygo_apps_reject() {
    case $1 in *[!0-9a-f]* | '') return 2 ;; esac
    _gatygo_r=$(_gatygo_apps_reqs prune | jq -c --arg id "$1" '.[] | select(.id == $id and .state == "pending")')
    [ -n "$_gatygo_r" ] || return 2
    printf '%s' "$_gatygo_r" | jq -c '.state = "rejected"' > "$GATYGO_RUN/apps/req.$1.t" && mv "$GATYGO_RUN/apps/req.$1.t" "$GATYGO_RUN/apps/req.$1"
}

# _gatygo_apps_forget ID — under the lock: the device goes; its key with it
_gatygo_apps_forget() {
    case " $(_gatygo_apps_ids | tr '\n' ' ') " in *" $1 "*) ;; *) return 2 ;; esac
    uci -q delete "gatygo_apps.$1"
    _gatygo_apps_save || return 1
    rm -f "$GATYGO_RUN/apps/seen.$1" "$GATYGO_RUN/apps/apps.$1" "$GATYGO_RUN/apps/name.$1"
    gatygo_log info "apps: $1 forgotten"
}

# gatygo_apps_allow|reject|forget ID — the page's buttons: {ok: true} or {error: "not_found"};
# Allow and Forget take effect at once (the ruleset, not xray)
_gatygo_apps_button() {
    _gatygo_apps_locked "$@"; _gatygo_b=$?
    case $_gatygo_b in
        0) echo '{"ok":true}' ;;
        2) echo '{"error":"not_found"}' ;;
        *) echo '{"error":"failed"}' ;;
    esac
    return "$_gatygo_b"
}
gatygo_apps_allow() { _gatygo_apps_button _gatygo_apps_allow "$1" && gatygo_fw_refresh; }
gatygo_apps_reject() { _gatygo_apps_button _gatygo_apps_reject "$1"; }
gatygo_apps_forget() { _gatygo_apps_button _gatygo_apps_forget "$1" && gatygo_fw_refresh; }

# jq: a string of 1..$max characters, none of them a control character (C0, DEL, C1), a character
# that turns the text's direction (a name made to read as another), or what was not UTF-8 (jq reads
# such bytes as U+FFFD). A device's name (okname): such a string of 1..40, not of spaces only and
# with no line or paragraph separator (U+2028, U+2029)
GATYGO_APPS_JQ_STR='def okstr($max): type == "string" and length >= 1 and length <= $max
    and (explode | all(. >= 32 and (. < 127 or . > 159) and . != 1564 and . != 8206 and . != 8207
        and (. < 8234 or . > 8238) and (. < 8294 or . > 8297) and . != 65533));
    def okname: okstr(40) and (explode | any(. != 32) and all(. != 8232 and . != 8233));'

# _gatygo_apps_rules — my rules for the app, in the order the router's xray tries them, the first
# that matches winning (order.jq): [{to: block|vpn|direct, domain or ip}], the blocks first, a
# domain with its subdomains; "proxy" is "vpn" in the API. Two rules of one rank never take the
# same connection: they go in the order of their values, so the settings' order alone changes
# neither the list nor its hash. The provider's rules are not there: they do not touch what the
# app sends direct.
_gatygo_apps_rules() {
    gatygo_rules_json quiet | jq -c -L "${GATYGO_LIB:-/usr/lib/gatygo}" 'include "order"; sort_by(.domain // .ip)
        | ([.[] | select(.to == "block")] | in_rule_order) + ([.[] | select(.to != "block")] | in_rule_order)
        | map({to: (if .to == "proxy" then "vpn" else .to end)} + (if has("domain") then {domain} else {ip} end))'
}

# _gatygo_apps_report BODY IP MAC SHARED — under the lock: the device of the key, its programs,
# name and address noted; prints forgotten (no such key), refresh (its MAC or address changed: the
# ruleset to load again) or ok. The programs come sorted, once each. The name is optional: one that
# is not a name (okname, as a request's) is left out, the rest of the report counts.
# A change of the programs or the name alone is written at most once a minute (the flash), the
# report after that writes it; RAM has them at once.
_gatygo_apps_report() {
    _gatygo_h=$(printf '%s' "$1" | jq -r .key | tr -d '\n' | sha256sum | cut -d' ' -f1)
    _gatygo_id=''
    for _gatygo_s in $(_gatygo_apps_ids); do
        [ "$(uci -q get "gatygo_apps.$_gatygo_s.key" 2>/dev/null)" = "$_gatygo_h" ] && { _gatygo_id=$_gatygo_s; break; }
    done
    if [ -z "$_gatygo_id" ]; then
        echo forgotten
        return 0
    fi
    _gatygo_ch=0 _gatygo_fw=0 _gatygo_now=$(date +%s)
    _gatygo_apps=$(printf '%s' "$1" | jq -c '.apps | unique')
    _gatygo_name=$(printf '%s' "$1" | jq -r "$GATYGO_APPS_JQ_STR"' .name | select(okname)')
    _gatygo_wrote=$(cat "$GATYGO_RUN/apps/wrote.$_gatygo_id" 2>/dev/null)
    if [ "$(uci -q get "gatygo_apps.$_gatygo_id.apps" 2>/dev/null)" != "$_gatygo_apps" ] \
        || { [ -n "$_gatygo_name" ] && [ "$(uci -q get "gatygo_apps.$_gatygo_id.name" 2>/dev/null)" != "$_gatygo_name" ]; }; then
        _gatygo_new=1
    else
        _gatygo_new=0
    fi
    if [ "$(uci -q get "gatygo_apps.$_gatygo_id.mac" 2>/dev/null)" != "$3" ]; then
        uci set "gatygo_apps.$_gatygo_id.mac=$3"; _gatygo_ch=1 _gatygo_fw=1
    fi
    _gatygo_was=$(uci -q get "gatygo_apps.$_gatygo_id.ip" 2>/dev/null)
    if [ "$4" = 1 ] && [ "$_gatygo_was" != "$2" ]; then
        uci set "gatygo_apps.$_gatygo_id.ip=$2"; _gatygo_ch=1 _gatygo_fw=1
    elif [ "$4" != 1 ] && [ -n "$_gatygo_was" ]; then
        uci -q delete "gatygo_apps.$_gatygo_id.ip"; _gatygo_ch=1 _gatygo_fw=1
    fi
    # the programs and the name with the address that changed, or when the last write is a minute old
    if [ "$_gatygo_new" = 1 ] && { [ "$_gatygo_ch" = 1 ] || [ $((_gatygo_now - ${_gatygo_wrote:-0})) -ge 60 ]; }; then
        uci set "gatygo_apps.$_gatygo_id.apps=$_gatygo_apps"; _gatygo_ch=1
        [ -z "$_gatygo_name" ] || uci set "gatygo_apps.$_gatygo_id.name=$_gatygo_name"
    fi
    if [ "$_gatygo_ch" = 1 ]; then
        _gatygo_apps_save || return 1
        echo "$_gatygo_now" > "$GATYGO_RUN/apps/wrote.$_gatygo_id"
    fi
    echo "$_gatygo_now $2" > "$GATYGO_RUN/apps/seen.$_gatygo_id"
    echo "$_gatygo_apps" > "$GATYGO_RUN/apps/apps.$_gatygo_id"
    [ -z "$_gatygo_name" ] || printf '%s\n' "$_gatygo_name" > "$GATYGO_RUN/apps/name.$_gatygo_id"
    [ "$_gatygo_fw" = 0 ] && echo ok || echo refresh
}

# _gatygo_apps_report_answer BODY — the answer to a report of a device the router knows, made after
# the lock is let go (my rules may be many); gatygo's version in it, as hello's
_gatygo_apps_report_answer() {
    _gatygo_rules=$(_gatygo_apps_rules)
    _gatygo_rh=$(printf '%s' "$_gatygo_rules" | sha256sum | cut -d' ' -f1)
    jq -nc --arg v "$GATYGO_VERSION" --argjson dscp "$GATYGO_APP_DSCP" --argjson running "$(_gatygo_apps_running)" --argjson rules "$_gatygo_rules" \
        --arg hash "$_gatygo_rh" --arg had "$(printf '%s' "$1" | jq -r '.rules_hash // ""')" \
        '{api: 1, state: "ok", gatygo: $v, dscp: $dscp, running: $running, rules_hash: $hash} + (if $had == $hash then {} else {rules: $rules} end)'
}

# _gatygo_apps_running — true when gatygo's ruleset is in place (the VPN on, closed or not)
_gatygo_apps_running() { nft list table inet gatygo >/dev/null 2>&1 && echo true || echo false; }

# _gatygo_apps_request BODY IP MAC SHARED — under the lock: a request, or the device's waiting one
_gatygo_apps_request() {
    _gatygo_reqs=$(_gatygo_apps_reqs prune)
    _gatygo_who=$2; [ "$4" = 1 ] || _gatygo_who=$3
    _gatygo_id=$(printf '%s' "$_gatygo_reqs" | jq -r --arg w "$_gatygo_who" '.[] | select(.state == "pending" and (if .shared then .ip else .mac end) == $w) | .id' | head -n 1)
    if [ -z "$_gatygo_id" ]; then
        [ "$(printf '%s' "$_gatygo_reqs" | jq '[.[] | select(.state == "pending")] | length')" -lt 5 ] || { echo '{"api":1,"error":"busy"}'; return 0; }
        _gatygo_id=$(_gatygo_apps_rand 16)
    fi
    printf '%s' "$1" | jq -c --arg id "$_gatygo_id" --arg ip "$2" --arg mac "$3" --argjson shared "$([ "$4" = 1 ] && echo true || echo false)" \
        --argjson time "$(date +%s)" '{id: $id, name, platform, ip: $ip, mac: $mac, shared: $shared, time: $time, state: "pending"}' \
        > "$GATYGO_RUN/apps/req.$_gatygo_id.t" && mv "$GATYGO_RUN/apps/req.$_gatygo_id.t" "$GATYGO_RUN/apps/req.$_gatygo_id"
    jq -nc --arg id "$_gatygo_id" '{api: 1, request: $id}'
}

# _gatygo_apps_poll BODY IP — under the lock: where the request stands; the key once, to its address
_gatygo_apps_poll() {
    _gatygo_id=$(printf '%s' "$1" | jq -r .request)
    _gatygo_r=$(_gatygo_apps_reqs prune | jq -c --arg id "$_gatygo_id" '.[] | select(.id == $id)')
    if [ -z "$_gatygo_r" ]; then echo '{"api":1,"state":"expired"}'; return 0; fi
    if [ "$(printf '%s' "$_gatygo_r" | jq -r .ip)" != "$2" ]; then echo '{"api":1,"error":"forbidden"}'; return 0; fi
    printf '%s' "$_gatygo_r" | jq -c '{api: 1, state} + (if .state == "approved" then {key} else {} end)'
    [ "$(printf '%s' "$_gatygo_r" | jq -r .state)" != approved ] || rm -f "$GATYGO_RUN/apps/req.$_gatygo_id"
}

# gatygo_apps_api IP — the app's request (JSON on stdin, at most 16 KiB) from the device at IP, as
# the CGI gives it; prints the answer, always JSON with api 1. Only a device of the home network the
# router sees now (IPv4) is answered.
gatygo_apps_api() {
    _gatygo_body=$(head -c 16385)
    _gatygo_mac=$(_gatygo_apps_who "$1") || { echo '{"api":1,"error":"forbidden"}'; return 0; }
    # exactly one JSON object, and from here on that object as jq writes it: a second value in the
    # body would pass `jq -e`, which looks at the last one only
    [ "$(printf '%s' "$_gatygo_body" | wc -c)" -le 16384 ] \
        && _gatygo_body=$(printf '%s' "$_gatygo_body" | jq -cs 'if length == 1 and (.[0] | type) == "object" then .[0] else error end' 2>/dev/null) \
        && _gatygo_op=$(printf '%s' "$_gatygo_body" | jq -r '.op // ""') \
        || { echo '{"api":1,"error":"bad_request"}'; return 0; }
    case $_gatygo_op in
        hello) _gatygo_check='true' ;;
        request) _gatygo_check='(.name | okname) and (.platform | IN("android", "macos", "windows"))' ;;
        poll) _gatygo_check='(.request | type == "string" and length == 16 and (explode | all((. >= 48 and . <= 57) or (. >= 97 and . <= 102))))' ;;
        report) _gatygo_check='(.key | type == "string" and length == 32 and (explode | all((. >= 48 and . <= 57) or (. >= 97 and . <= 102))))
            and (.apps | type == "array" and length <= 50 and all(okstr(60)))
            and ((.rules_hash // "") | type == "string" and length <= 64)' ;;
        *) echo '{"api":1,"error":"unknown_op"}'; return 0 ;;
    esac
    printf '%s' "$_gatygo_body" | jq -e "$GATYGO_APPS_JQ_STR $_gatygo_check" >/dev/null 2>&1 || { echo '{"api":1,"error":"bad_request"}'; return 0; }
    mkdir -p "$GATYGO_RUN/apps"
    _gatygo_sh=0
    case $_gatygo_op in request | report) _gatygo_sh=$(_gatygo_apps_shared "$_gatygo_mac") ;; esac
    set -- "$_gatygo_body" "$1" "$_gatygo_mac" "${_gatygo_sh:-0}"
    case $_gatygo_op in
        hello) jq -nc --arg v "$GATYGO_VERSION" --argjson dscp "$GATYGO_APP_DSCP" --argjson running "$(_gatygo_apps_running)" \
            '{api: 1, gatygo: $v, running: $running, dscp: $dscp}' ;;
        request) _gatygo_apps_locked _gatygo_apps_request "$@" || echo '{"api":1,"error":"busy"}' ;;
        poll) _gatygo_apps_locked _gatygo_apps_poll "$@" || echo '{"api":1,"error":"busy"}' ;;
        report)
            _gatygo_st=$(_gatygo_apps_locked _gatygo_apps_report "$@") || { echo '{"api":1,"error":"busy"}'; return 0; }
            case $_gatygo_st in
                forgotten) echo '{"api":1,"state":"forgotten"}'; return 0 ;;
                refresh) gatygo_fw_refresh >/dev/null ;;
            esac
            _gatygo_apps_report_answer "$1"
            ;;
    esac
}
