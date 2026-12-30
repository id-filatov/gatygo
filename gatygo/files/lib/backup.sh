#!/bin/sh
# gatygo backup / restore: the user's settings as one JSON file, to put back on this router or to
# move to another one: the link and the country, the options, my rules, the choice of routing,
# the devices going direct and the ones allowed for the gatygo app.
#   {"gatygo_backup": 1, "version", "time", "main": {option: value}, "rules": [{domain|ip, to}],
#    "blocks": [{domain|ip}], "routing": {source, rest, block, proxy, direct},
#    "devices": [{mac|ip, name}], "apps": [{id, key, name, …}]}
# The device ID is not in it: it comes from the router's hardware, and a second router with the ID
# of the first would confuse the provider. What the subscription brought is not either: it is
# downloaded again. Fields are added, never renamed; a file with another number is refused.
# Requires config.sh, service.sh, forget.sh, rules.sh and apps.sh.

GATYGO_BACKUP_OPTIONS="enabled sub_url send_hwid profile update_interval tproxy_port dns_port check_port mark ipv6_block lan_ifaces direct_dns loglevel on_crash conn_per_device conn_total"

# _gatygo_backup_object SECTION OPTION... — the options of SECTION that are set, as a JSON object
_gatygo_backup_object() {
    _gatygo_bs=$1; shift
    for _gatygo_bo in "$@"; do
        _gatygo_bv=$(uci -q get "$_gatygo_bs.$_gatygo_bo" 2>/dev/null)
        [ -z "$_gatygo_bv" ] || printf '%s=%s\n' "$_gatygo_bo" "$_gatygo_bv"
    done | jq -Rnc '[inputs | index("=") as $i | {(.[:$i]): .[$i + 1:]}] | add // {}'
}

# _gatygo_backup_list TYPE OPTION... — every section of TYPE, in the order of the settings, as a
# JSON array
_gatygo_backup_list() {
    _gatygo_bt=$1; shift
    _gatygo_bn=$(_gatygo_rules_count "$_gatygo_bt") _gatygo_bi=0
    while [ "$_gatygo_bi" -lt "$_gatygo_bn" ]; do
        _gatygo_backup_object "gatygo.@$_gatygo_bt[$_gatygo_bi]" "$@"
        _gatygo_bi=$((_gatygo_bi + 1))
    done | jq -sc .
}

# _gatygo_backup_routing — the user's choice of routing: its options, and each direction's categories in a
# list; {} without one
_gatygo_backup_routing() {
    {
        _gatygo_backup_object gatygo.routing source rest
        for _gatygo_bo in block proxy direct; do
            uci -q get "gatygo.routing.$_gatygo_bo" 2>/dev/null | tr ' ' '\n' | jq -Rnc --arg to "$_gatygo_bo" '{($to): [inputs]}'
        done
    } | jq -sc 'if .[0].source then add else {} end'
}

# gatygo_backup — print the backup
gatygo_backup() {
    # shellcheck disable=SC2086
    jq -n --arg version "$GATYGO_VERSION" --argjson time "$(date +%s)" \
        --argjson main "$(_gatygo_backup_object gatygo.main $GATYGO_BACKUP_OPTIONS)" \
        --argjson rules "$(_gatygo_backup_list rule domain ip to)" \
        --argjson blocks "$(_gatygo_backup_list block domain ip)" \
        --argjson routing "$(_gatygo_backup_routing)" \
        --argjson devices "$(_gatygo_backup_list device mac ip name)" \
        --argjson apps "$(for _gatygo_id in $(_gatygo_apps_ids); do
            _gatygo_backup_object "gatygo_apps.$_gatygo_id" key name platform mac ip apps | jq -c --arg id "$_gatygo_id" '{id: $id} + .'
        done | jq -sc .)" \
        '{gatygo_backup: 1, version: $version, time: $time, main: $main, rules: $rules, blocks: $blocks, routing: $routing, devices: $devices, apps: $apps}'
}

# _gatygo_backup_plan FILE — the uci commands that put FILE back, one per line: "add CONFIG TYPE",
# "set KEY=VALUE" or "list KEY=VALUE". Exit 1 when FILE is not a backup. A value its option does
# not take is left out, the default stands in for it (rules and devices are checked again where they
# are read, as after an edit by hand); without a known author the choice of routing is left out whole.
# OpenWrt's jq has no regular expressions.
_gatygo_backup_plan() {
    [ -s "$1" ] && [ "$(wc -c < "$1")" -le 1048576 ] || return 1
    jq -r '
        def plain($max): type == "string" and length > 0 and length <= $max and (explode | all(. >= 32 and . != 127));
        def only($set): plain(4096) and (explode - ($set | explode) | length == 0);
        def low: "abcdefghijklmnopqrstuvwxyz"; def dig: "0123456789"; def hex: "0123456789abcdefABCDEF";
        def within($a; $b): only(dig) and length <= 5 and (tonumber | . >= $a and . <= $b);
        def bool: . == "0" or . == "1";
        def domain: only(low + dig + ".-") and length <= 253;
        def addr: only(hex + ":./") and length <= 64;
        def mac: only(hex + ":-") and length == 17;
        def opt($k; f): .[$k] | if f then ["\($k)=\(.)"] else [] end;
        def place: opt("domain"; domain) as $d | if $d != [] then $d else opt("ip"; addr) end;
        def list: if type == "array" then .[] | select(type == "object") else empty end;
        def section($type; f): f as $o | "add gatygo \($type)", ($o[] | "set gatygo.@\($type)[-1].\(.)");
        if type == "object" and .gatygo_backup == 1 and (.main | type) == "object" then . else error("not a backup") end
        | (.main
            | opt("enabled"; bool), opt("send_hwid"; bool), opt("ipv6_block"; bool),
              opt("sub_url"; plain(4096) and (((startswith("http://") or startswith("https://")) and (contains(" ") | not))
                or ((startswith("vless://") or startswith("trojan://") or startswith("hysteria2://") or startswith("hy2://")) and (split("#")[0] | contains("@") and (contains(" ") | not)))
                or ((startswith("vmess://") or startswith("ss://")) and (split("#")[0] | contains(" ") | not)))),
              opt("profile"; plain(512)),
              opt("update_interval"; . == "off" or within(1; 999)),
              opt("tproxy_port"; within(1; 65535)), opt("dns_port"; within(1; 65535)), opt("check_port"; within(1; 65535)),
              opt("mark"; only(dig) and length <= 10 or (only(hex + "x") and startswith("0x") and length <= 10 and (.[2:] | only(hex)))),
              opt("lan_ifaces"; only(low + (low | ascii_upcase) + dig + "._@- ")),
              opt("direct_dns"; only(dig + ".") and length <= 15),
              opt("loglevel"; . == "warning" or . == "info" or . == "debug" or . == "error" or . == "none"),
              opt("on_crash"; . == "block" or . == "direct"),
              opt("conn_per_device"; within(1; 65535)), opt("conn_total"; within(1; 65535))
            | .[] | "set gatygo.main.\(.)"),
          (.rules | list | select(.to == "proxy" or .to == "direct") | place as $p | select($p != [])
            | section("rule"; $p + ["to=\(.to)"])),
          (.blocks | list | place as $p | select($p != []) | section("block"; $p)),
          (.routing | select(type == "object") | select(.source | IN("roscomvpn", "allow-domains", "loyalsoldier"))
            | "set gatygo.routing=routing", ((opt("source"; true), opt("rest"; IN("proxy", "direct")))[] | "set gatygo.routing.\(.)"),
              # a category goes to one place, the first (as lib/routing.sh reads them)
              ([("block", "proxy", "direct") as $to | .[$to] | if type == "array" then .[] else empty end
                  | select(plain(100) and (startswith("geosite:") or startswith("geoip:")) and (split(":")[1:] | join(":") | only(low + dig + "_.!@-")))
                  | {$to, cat: .}] | to_entries | unique_by(.value.cat) | sort_by(.key)[].value | "list gatygo.routing.\(.to)=\(.cat)")),
          (.devices | list | (opt("mac"; mac) as $m | if $m != [] then $m else opt("ip"; addr) end) as $p | select($p != [])
            | section("device"; $p + opt("name"; plain(256)))),
          (.apps | list | select((.id | only(low + dig) and length <= 32) and (.key | only(hex) and length == 64)) | .id as $id
            | (opt("mac"; mac) + opt("ip"; addr)) as $p | select($p != [])
            | "set gatygo_apps.\($id)=device",
              ((["key=\(.key)"] + $p + opt("name"; plain(256)) + opt("platform"; plain(32))
                + opt("apps"; plain(65536) and (try (fromjson | type == "array") catch false)))[] | "set gatygo_apps.\($id).\(.)"))
    ' "$1" 2>/dev/null
}

# _gatygo_backup_write PLAN — for gatygo_uci_own: the settings replaced by PLAN's: options it does not name go back to
# the default, but for those a backup never holds (the device ID)
_gatygo_backup_write() {
    uci set gatygo.main=gatygo
    for _gatygo_bo in $GATYGO_BACKUP_OPTIONS; do uci -q delete "gatygo.main.$_gatygo_bo"; done
    for _gatygo_bt in rule block device; do
        _gatygo_bn=$(_gatygo_rules_count "$_gatygo_bt")
        while [ "$_gatygo_bn" -gt 0 ]; do
            _gatygo_bn=$((_gatygo_bn - 1))
            uci -q delete "gatygo.@$_gatygo_bt[$_gatygo_bn]"
        done
    done
    uci -q delete gatygo.routing
    [ -f "$GATYGO_SYSROOT/etc/config/gatygo_apps" ] || : > "$GATYGO_SYSROOT/etc/config/gatygo_apps"
    for _gatygo_id in $(_gatygo_apps_ids); do uci -q delete "gatygo_apps.$_gatygo_id"; done
    while IFS= read -r _gatygo_bl; do
        case $_gatygo_bl in
            add\ *) _gatygo_bl=${_gatygo_bl#add }; uci add "${_gatygo_bl% *}" "${_gatygo_bl#* }" >/dev/null || return 1 ;;
            set\ *) uci set "${_gatygo_bl#set }" || return 1 ;;
            list\ *) uci add_list "${_gatygo_bl#list }" || return 1 ;;
        esac
    done < "$1"
}

# gatygo_restore FILE — replace the settings with FILE's. A backup with another link: the
# subscription there is goes first, with all it brought (lib/forget.sh). Exit 0 done, 1 the
# settings could not be written, 2 an update or an upgrade runs (nothing touched), 3 FILE is no
# backup (nothing touched), 4 the VPN could not be stopped (nothing touched), 5 /tmp is full. Sets
# _gatygo_restored: what applies it, `start` (another link), `reload` (as Save & Apply) or `none`
# (no link to run on). 6: the flash has no room (nothing touched).
gatygo_restore() {
    _gatygo_bw=$(mktemp -d) || return 5
    _gatygo_backup_plan "$1" > "$_gatygo_bw/all"
    _gatygo_brc=$?
    gatygo_room "$_gatygo_bw" || { rm -rf "$_gatygo_bw"; return 5; }
    [ "$_gatygo_brc" = 0 ] || { rm -rf "$_gatygo_bw"; return 3; }
    # the network interfaces are this router's: names it does not have would leave the home without VPN
    for _gatygo_bi in $(sed -n 's/^set gatygo\.main\.lan_ifaces=//p' "$_gatygo_bw/all"); do
        [ -e "$GATYGO_SYSROOT/sys/class/net/$_gatygo_bi" ] || {
            gatygo_log warn "restore: no interface $_gatygo_bi here, the home network is the router's own"
            sed -i '/^set gatygo\.main\.lan_ifaces=/d' "$_gatygo_bw/all"
            break
        }
    done
    _gatygo_blink=$(sed -n 's/^set gatygo\.main\.sub_url=//p' "$_gatygo_bw/all")
    [ -n "$_gatygo_blink" ] || sed -i '/^set gatygo\.main\.enabled=/d' "$_gatygo_bw/all"
    _gatygo_restored=reload
    if [ "$_gatygo_blink" != "$GATYGO_SUB_URL" ]; then
        # (asked before anything is erased)
        gatygo_uci_own -n "gatygo gatygo_apps" _gatygo_backup_write "$_gatygo_bw/all"
        _gatygo_brc=$?
        case $_gatygo_brc in 0) ;; 5 | 6) rm -rf "$_gatygo_bw"; return "$_gatygo_brc" ;; *) rm -rf "$_gatygo_bw"; return 1 ;; esac
        gatygo_forget
        case $? in
            0) ;;
            2) rm -rf "$_gatygo_bw"; return 2 ;;
            3) rm -rf "$_gatygo_bw"; return 1 ;;
            5 | 6) _gatygo_brc=$?; rm -rf "$_gatygo_bw"; return "$_gatygo_brc" ;;
            *) rm -rf "$_gatygo_bw"; return 4 ;;
        esac
        _gatygo_restored=start
    fi
    [ -n "$_gatygo_blink" ] || _gatygo_restored=none
    if gatygo_locked upgrade; then rm -rf "$_gatygo_bw"; return 2; fi
    gatygo_update_lock || { _gatygo_brc=$?; rm -rf "$_gatygo_bw"; [ "$_gatygo_brc" = 2 ] && return 5; return 2; }
    _gatygo_apps_locked gatygo_uci_own "gatygo gatygo_apps" _gatygo_backup_write "$_gatygo_bw/all"
    _gatygo_brc=$?
    gatygo_update_unlock
    rm -rf "$_gatygo_bw"
    case $_gatygo_brc in 0) ;; 5 | 6) return "$_gatygo_brc" ;; *) return 1 ;; esac
    rm -f "$GATYGO_RUN"/apps/seen.* "$GATYGO_RUN"/apps/apps.* "$GATYGO_RUN"/apps/name.*
    gatygo_log info "settings restored from a backup"
}
