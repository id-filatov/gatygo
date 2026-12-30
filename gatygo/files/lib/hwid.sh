#!/bin/sh
# Router hardware ID sent as the x-hwid subscription header.
# Generated once and stored in UCI; regenerating it costs a slot in the panel's device limit.

# gatygo_hwid_generate SERIAL MAC — print the first 32 hex chars of sha256(SERIAL + MAC).
gatygo_hwid_generate() {
    printf '%s%s' "$1" "$2" | sha256sum | cut -c1-32
}

# gatygo_hwid_valid HWID — exit 0 iff HWID matches the panel's regex /^[a-zA-Z0-9=-]{10,64}$/
# (the panel ignores anything else as if no hwid was sent).
gatygo_hwid_valid() {
    printf '%s' "$1" | grep -Eq '^[a-zA-Z0-9=-]{10,64}$'
}

# gatygo_hwid_ensure — print the router's hwid; generate and store it in UCI when missing or invalid.
# Serial = /proc/device-tree/serial-number (NUL-terminated) or board_name; MAC = first LAN device.
# Requires gatygo_load_config (GATYGO_LAN_IFACES, GATYGO_SYSROOT).
gatygo_hwid_ensure() {
    _gatygo_h=$(uci -q get gatygo.main.hwid 2>/dev/null)
    if ! gatygo_hwid_valid "$_gatygo_h"; then
        # brace group: a failed `<` prints its error before a trailing 2>/dev/null takes effect (x86 has no device tree)
        _gatygo_serial=$({ tr -d '\000' < "$GATYGO_SYSROOT/proc/device-tree/serial-number"; } 2>/dev/null)
        [ -n "$_gatygo_serial" ] || _gatygo_serial=$(cat "$GATYGO_SYSROOT/tmp/sysinfo/board_name" 2>/dev/null)
        _gatygo_dev=${GATYGO_LAN_IFACES%% *}
        _gatygo_mac=$(cat "$GATYGO_SYSROOT/sys/class/net/${_gatygo_dev:-br-lan}/address" 2>/dev/null)
        _gatygo_h=$(gatygo_hwid_generate "$_gatygo_serial" "$_gatygo_mac")
        # (not kept with a full flash: used all the same, the next time gives the same one)
        ! gatygo_uci_own gatygo uci set gatygo.main.hwid="$_gatygo_h" \
            || gatygo_log info "generated a new hwid (device limit on the panel counts a new device)"
    fi
    printf '%s\n' "$_gatygo_h"
}

# gatygo_hwid_always — exit 0 when the provider of the link in use wants the device ID on every
# request: its last good answer said so (subscription-always-hwid-enable, kept in headers.env), and
# that answer was for this link, not for one changed by hand since. Requires gatygo_load_config.
gatygo_hwid_always() {
    [ "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_HWID_ALWAYS 2>/dev/null)" = 1 ] || return 1
    [ "$(_gatygo_env_get "$GATYGO_STATE/headers.env" GATYGO_HEADERS_FOR 2>/dev/null)" \
        = "$(printf '%s' "$GATYGO_SUB_URL" | sha256sum | cut -d' ' -f1)" ]
}

# gatygo_hwid_send — 1 when the device ID goes with the subscription requests: Device ID is on,
# or the provider wants it always (gatygo_hwid_always); else 0. Requires gatygo_load_config.
gatygo_hwid_send() {
    if [ "$GATYGO_SEND_HWID" = 1 ] || gatygo_hwid_always; then echo 1; else echo 0; fi
}
