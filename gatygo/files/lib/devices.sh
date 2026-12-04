#!/bin/sh
# The devices of the home network that go direct, around the VPN, as if gatygo were not there:
# `config device` sections of /etc/config/gatygo, a MAC (option mac) or the IPv4 address of one
# device (option ip), and the name the page saw it by (option name, shown only). firewall.sh keeps
# their traffic away from tproxy and their DNS away from xray. A gatygo without them (rolled back
# by an upgrade from the page) neither reads nor rewrites these sections.
# The page checks what it saves; this checks again: the file can be edited by hand, and one bad
# section must not cost the home its ruleset. Requires config.sh.

. "${GATYGO_LIB:-/usr/lib/gatygo}/addr.sh"

# gatygo_device_mac_norm MAC — print MAC as stored: six pairs of lowercase hex digits joined by
# ':'. Typed with ':' or '-' (not both), in any case. A multicast or all-zero MAC is no device's:
# exit 1, nothing printed.
gatygo_device_mac_norm() {
    case $1 in *:*-* | *-*:*) return 1 ;; esac
    _gatygo_m=$(printf '%s' "$1" | tr 'ABCDEF-' 'abcdef:')
    case $_gatygo_m in
        [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
        *) return 1 ;;
    esac
    case $_gatygo_m in ?[13579bdf]:* | 00:00:00:00:00:00) return 1 ;; esac
    printf '%s\n' "$_gatygo_m"
}

# gatygo_device_ip_norm IP — print IP in its canonical form when it is the IPv4 address of one
# device (addr.sh's gatygo_addr_host4); exit 1 otherwise, nothing printed
gatygo_device_ip_norm() {
    gatygo_addr_host4 "$1"
}

# gatygo_devices_direct — print `mac <mac>` or `ip <address>` for each valid device section, in the
# order of the settings. A section with neither, with both, with a MAC or an address that is not
# one, or naming a device listed before is skipped, with a warning in the log.
gatygo_devices_direct() {
    _gatygo_seen=' ' _gatygo_n=0 _gatygo_i=0
    while uci -q get "gatygo.@device[$_gatygo_n]" >/dev/null 2>&1; do _gatygo_n=$((_gatygo_n + 1)); done
    while [ "$_gatygo_i" -lt "$_gatygo_n" ]; do
        _gatygo_mac=$(uci -q get "gatygo.@device[$_gatygo_i].mac" 2>/dev/null)
        _gatygo_ip=$(uci -q get "gatygo.@device[$_gatygo_i].ip" 2>/dev/null)
        _gatygo_i=$((_gatygo_i + 1))
        _gatygo_why='' _gatygo_k=mac _gatygo_raw=$_gatygo_mac _gatygo_v=''
        if [ -n "$_gatygo_mac" ] && [ -n "$_gatygo_ip" ]; then _gatygo_why='a device is a MAC or an address, not both'
        elif [ -n "$_gatygo_mac" ]; then _gatygo_v=$(gatygo_device_mac_norm "$_gatygo_mac") || _gatygo_why='not a MAC address'
        elif [ -n "$_gatygo_ip" ]; then
            _gatygo_k=ip _gatygo_raw=$_gatygo_ip
            _gatygo_v=$(gatygo_device_ip_norm "$_gatygo_ip") || _gatygo_why='not the IPv4 address of one device'
        else _gatygo_why='neither a MAC nor an address'
        fi
        if [ -z "$_gatygo_why" ]; then
            case $_gatygo_seen in *" $_gatygo_v "*) _gatygo_why='listed twice' ;; esac
        fi
        if [ -n "$_gatygo_why" ]; then
            gatygo_log warn "device '$_gatygo_raw' skipped: $_gatygo_why"
            continue
        fi
        _gatygo_seen="$_gatygo_seen$_gatygo_v "
        printf '%s %s\n' "$_gatygo_k" "$_gatygo_v"
    done
}

# gatygo_devices_json — the devices the router knows, for the page to choose from:
# {devices: [{mac, ip, name, online, private, shared[, lease_mac]}]}. From dnsmasq's leases, the
# static leases (dhcp host sections: their name comes first) and the neighbour table of the LAN
# interfaces (online: a complete or permanent entry there). Not the router's own MACs, nothing past
# the WAN, IPv4 only. The neighbour table says which MAC an address really comes from. A MAC with
# several addresses one of which is leased to another MAC stands for several devices (a repeater
# that puts its own MAC on the devices behind it): one entry per address, named by the lease of
# that address (shared: a rule for it goes by the address; lease_mac: the MAC of that lease, the
# device's own, when there is one); a lease whose address the table holds under another MAC is left
# out (its MAC never reaches the router). Several addresses and no such lease is one device whose
# old address the table still holds: one entry, by its lease. Sorted by name, the nameless last,
# then by address.
gatygo_devices_json() {
    _gatygo_lf=$(uci -q get 'dhcp.@dnsmasq[0].leasefile' 2>/dev/null)
    _gatygo_own=$(cat "$GATYGO_SYSROOT"/sys/class/net/*/address 2>/dev/null | tr 'ABCDEF' 'abcdef' | tr '\n' ' ')
    {
        _gatygo_n=0
        while uci -q get "dhcp.@host[$_gatygo_n]" >/dev/null 2>&1; do
            _gatygo_hip=$(uci -q get "dhcp.@host[$_gatygo_n].ip" 2>/dev/null)
            _gatygo_hn=$(uci -q get "dhcp.@host[$_gatygo_n].name" 2>/dev/null)
            for _gatygo_m in $(uci -q get "dhcp.@host[$_gatygo_n].mac" 2>/dev/null); do
                _gatygo_m=$(gatygo_device_mac_norm "$_gatygo_m") && printf 'H %s %s %s\n' "$_gatygo_m" "${_gatygo_hip:--}" "${_gatygo_hn:--}"
            done
            _gatygo_n=$((_gatygo_n + 1))
        done
        awk '{ print "L", tolower($2), $3, ($4 == "*" || $4 == "" ? "-" : $4) }' "$GATYGO_SYSROOT${_gatygo_lf:-/tmp/dhcp.leases}" 2>/dev/null
        awk -v ifs=" $GATYGO_LAN_IFACES " 'NR > 1 && ($3 == "0x2" || $3 == "0x6") && index(ifs, " " $6 " ") { print "A", tolower($4), $1, "-" }' \
            "$GATYGO_SYSROOT/proc/net/arp" 2>/dev/null
    } | awk -v own=" $_gatygo_own" '
        function mac(m) {
            return m ~ /^[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]$/ \
                && index("13579bdf", substr(m, 2, 1)) == 0 && m != "00:00:00:00:00:00" && index(own, " " m " ") == 0
        }
        function v4(a) { return a ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ }
        function priv(m) { return index("2367abef", substr(m, 2, 1)) > 0 }
        !mac($2) { next }
        $1 == "A" && v4($3) { if (!(($2, $3) in seen)) { seen[$2, $3] = 1; ips[$2]++; at[$3] = $2; nmac++; amac[nmac] = $2; aip[nmac] = $3 } }
        # a static lease may hold no address (ip ignore: no DHCP for the device)
        $1 == "H" { if (!($2 in hn)) { hn[$2] = $4; hip[$2] = v4($3) ? $3 : "-"; n++; order[n] = $2 } }
        $1 == "L" && v4($3) { if (!($2 in ln)) { ln[$2] = $4; lip[$2] = $3; byip[$3] = $4; lmac[$3] = $2; n++; order[n] = $2 } }
        END {
            for (i = 1; i <= nmac; i++) {
                m = amac[i]; a = aip[i]
                if (!(m in sh)) {
                    sh[m] = 0
                    if (ips[m] > 1)
                        for (j = 1; j <= nmac; j++)
                            if (amac[j] == m && (aip[j] in lmac) && lmac[aip[j]] != m) sh[m] = 1
                }
                if (sh[m]) {
                    printf "%s\t%s\t%s\t1\t%d\t1\t%s\n", m, a, (a in byip) ? byip[a] : "-", priv(m), (a in lmac) ? lmac[a] : "-"
                    done[m] = 1
                    continue
                }
                if (m in done) continue
                done[m] = 1
                if (ips[m] > 1 && (m in lip) && ((m, lip[m]) in seen)) a = lip[m]
                nm = (m in hn && hn[m] != "-") ? hn[m] : ((m in ln) ? ln[m] : "-")
                printf "%s\t%s\t%s\t1\t%d\t0\n", m, a, nm, priv(m)
            }
            for (i = 1; i <= n; i++) {
                m = order[i]
                if (m in done) continue
                done[m] = 1
                a = (m in hip && hip[m] != "-") ? hip[m] : ((m in lip) ? lip[m] : "-")
                if (a != "-" && (a in at)) continue
                nm = (m in hn && hn[m] != "-") ? hn[m] : ((m in ln) ? ln[m] : "-")
                printf "%s\t%s\t%s\t0\t%d\t0\n", m, a, nm, priv(m)
            }
        }' | jq -Rnc '[inputs | split("\t")
            | { mac: .[0], ip: (if .[1] == "-" then "" else .[1] end), name: (if .[2] == "-" then "" else .[2] end),
                online: (.[3] == "1"), private: (.[4] == "1"), shared: (.[5] == "1") }
              + (if (.[6] // "-") == "-" then {} else { lease_mac: .[6] } end)]
        | sort_by([(.name == ""), (.name | ascii_downcase), (if .ip == "" then [] else .ip | split(".") | map(tonumber) end)])
        | { devices: . }'
}
