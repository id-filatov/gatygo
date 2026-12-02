#!/bin/sh
# The devices that go direct (config device sections): what counts as a MAC or a device's address,
# what is read from the settings and what is skipped.
# The MAC table (the first <<'EOF') and its bad cases (the first `for bad in`) are read by
# tools/check-page-addr.mjs as well: the page normalizes a MAC the same way. Keep them first.
. "$(dirname "$0")/../lib.sh"
: > "$UCI_STUB_FILE"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/devices.sh"
gatygo_load_config

# --- a MAC in the one form the page and the daemon store: lowercase, colons
while read -r in want; do
    assert_eq "$want" "$(gatygo_device_mac_norm "$in")" "norm: $in"
done <<'EOF'
8C:79:F5:1A:22:0B 8c:79:f5:1a:22:0b
8c-79-f5-1a-22-0b 8c:79:f5:1a:22:0b
8C-79-f5-1A-22-0b 8c:79:f5:1a:22:0b
8c:79:f5:1a:22:0b 8c:79:f5:1a:22:0b
6a:3e:91:c4:05:7d 6a:3e:91:c4:05:7d
00:1b:21:aa:01:60 00:1b:21:aa:01:60
02:00:00:00:00:00 02:00:00:00:00:00
fe:ff:ff:ff:ff:ff fe:ff:ff:ff:ff:ff
00:00:00:00:00:01 00:00:00:00:00:01
AA:BB:CC:00:11:22 aa:bb:cc:00:11:22
aa-bb-cc-00-11-22 aa:bb:cc:00:11:22
EOF
for bad in '' 8c:79:f5:1a:22 8c:79:f5:1a:22:0b:00 zz:79:f5:1a:22:0b 8c:79:f5:1a:22:0 8c:79:f5:1a:22:0bb \
           01:00:5e:00:00:01 ff:ff:ff:ff:ff:ff 00:00:00:00:00:00 8c79.f51a.220b 8c79f51a220b \
           8c:79-f5:1a:22:0b ' 8c:79:f5:1a:22:0b' '8c:79:f5:1a:22:0b ' 8c::79:f5:1a:22:0b; do
    assert_exit 1 "not a MAC: '$bad'" gatygo_device_mac_norm "$bad"
    assert_eq "" "$(gatygo_device_mac_norm "$bad")" "nothing printed for: '$bad'"
done

# --- a device's own IPv4 address: one address, not a subnet, not a reserved block
assert_eq "192.168.1.60" "$(gatygo_device_ip_norm 192.168.1.60)" "an address"
assert_eq "192.168.1.60" "$(gatygo_device_ip_norm 192.168.1.60/32)" "/32 is one address"
assert_eq "10.0.0.7" "$(gatygo_device_ip_norm 10.0.0.7)" "another private network"
for nope in 192.168.1.0/24 10.0.0.0/8 127.0.0.1 0.0.0.0 0.1.2.3 224.0.0.1 239.255.255.250 240.0.0.1 \
            255.255.255.255 fd00::1 2001:db8::1 example.com 256.1.1.1 '' 8c:79:f5:1a:22:0b; do
    assert_exit 1 "not a device's address: '$nope'" gatygo_device_ip_norm "$nope"
    assert_eq "" "$(gatygo_device_ip_norm "$nope")" "nothing printed for: '$nope'"
done

# --- the devices as the settings hold them
: > "$UCI_STUB_FILE"; : > "$SYSLOG_STUB_FILE"
assert_eq "" "$(gatygo_devices_direct)" "no devices: nothing"
assert_exit 0 "no devices is no error" gatygo_devices_direct
_d() { uci set "gatygo.@device[$1]=device"; uci set "gatygo.@device[$1].$2=$3"; }
_d 0 mac 8C-79-F5-1A-22-0B; _d 1 ip 192.168.1.60; _d 2 mac zz:79:f5:1a:22:0b
_d 3 mac 00:1b:21:aa:01:60; uci set "gatygo.@device[3].ip=192.168.1.61"
_d 4 mac 8c:79:f5:1a:22:0b; _d 5 ip 10.0.0.0/8; _d 6 name Kindle; _d 7 ip 192.168.1.60/32
uci set "gatygo.@device[0].name=Samsung-TV"
uci set gatygo.main=gatygo
assert_eq "mac 8c:79:f5:1a:22:0b
ip 192.168.1.60" "$(gatygo_devices_direct)" "valid devices in UCI order, normalized; the rest skipped"
assert_eq "6" "$(grep -c 'skipped' "$SYSLOG_STUB_FILE")" "each skipped device is logged"
assert_eq "2 1 1 1 1" "$(grep -c 'listed twice' "$SYSLOG_STUB_FILE") $(grep -c 'not a MAC' "$SYSLOG_STUB_FILE") $(grep -c 'not both' "$SYSLOG_STUB_FILE") $(grep -c 'not the IPv4 address of one device' "$SYSLOG_STUB_FILE") $(grep -c 'neither' "$SYSLOG_STUB_FILE")" \
    "each skip says why"
assert_eq "1" "$(grep -c "device 'zz:79:f5:1a:22:0b' skipped: not a MAC address" "$SYSLOG_STUB_FILE")" "the skip names the device as written"

report
