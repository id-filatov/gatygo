#!/bin/sh
# gatygo_transform IN OUT TPROXY_PORT DNS_PORT MARK LOGLEVEL CHECK_PORT CHECK_PASS [USER_RULES [USER_FIRST]]
# Run transform.jq on the selected profile config. Ports and mark are decimal unsigned
# integers (convert UCI "0xff" with $(( 0xff )) before calling). CHECK_PASS is the password of
# the check inbound (gatygo_check_secret). USER_RULES: the user's domain and address rules, block
# rules among them, as gatygo_rules_json prints them, none by default. USER_FIRST 1: the
# profile's routing is the user's own (gatygo_routing_own), the user's tunnel and direct rules go
# right after its first rule, the local network; 2: it is the provider's record (gatygo_routing_provider);
# 0 by default. On any failure exit 1 and leave OUT untouched.

. "${GATYGO_LIB:-/usr/lib/gatygo}/common.sh"

_gatygo_is_uint() {
    case $1 in '' | *[!0-9]*) return 1 ;; esac
}

gatygo_transform() {
    _gatygo_in=$1 _gatygo_out=$2 _gatygo_tp=$3 _gatygo_dp=$4 _gatygo_mark=$5 _gatygo_lvl=$6 _gatygo_cp=$7
    _gatygo_pass=$8 _gatygo_ur=${9:-[]} _gatygo_uf=${10:-0}
    if ! _gatygo_is_uint "$_gatygo_tp" || ! _gatygo_is_uint "$_gatygo_dp" || ! _gatygo_is_uint "$_gatygo_mark" \
        || ! _gatygo_is_uint "$_gatygo_cp"; then
        gatygo_log error "transform: tproxy port, dns port, mark and check port must be unsigned integers"
        return 1
    fi
    if [ -z "$_gatygo_pass" ]; then
        gatygo_log error "transform: the check inbound needs a password"
        return 1
    fi
    _gatygo_tmp="$_gatygo_out.tmp.$$"
    if jq --argjson tproxy_port "$_gatygo_tp" --argjson dns_port "$_gatygo_dp" --argjson mark "$_gatygo_mark" \
          --arg loglevel "$_gatygo_lvl" --argjson check_port "$_gatygo_cp" --arg check_pass "$_gatygo_pass" \
          --argjson user_rules "$_gatygo_ur" --argjson user_first "$_gatygo_uf" \
          -L "${GATYGO_LIB:-/usr/lib/gatygo}" -f "${GATYGO_LIB:-/usr/lib/gatygo}/transform.jq" "$_gatygo_in" > "$_gatygo_tmp" 2>/dev/null; then
        mv "$_gatygo_tmp" "$_gatygo_out"
    else
        rm -f "$_gatygo_tmp"
        gatygo_log error "transform: jq failed on the selected config"
        return 1
    fi
}
