#!/bin/sh
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_STATE="$tmp/state" GATYGO_CRONTAB="$tmp/crontabs/root" \
       GATYGO_CRON_INIT=/src/tests/stubs/cron-init GATYGO_CRON_LOG="$tmp/cron.log"
mkdir -p "$GATYGO_STATE"; : > "$UCI_STUB_FILE"; : > "$GATYGO_CRON_LOG"
. "$GATYGO_LIB/config.sh"
. "$GATYGO_LIB/service.sh"
gatygo_load_config

# --- interval: UCI > header > 12, minimum 1
assert_eq "12" "$(gatygo_update_interval_hours)" "default 12h"
printf "GATYGO_UPDATE_INTERVAL='3'\n" > "$GATYGO_STATE/headers.env"
assert_eq "3" "$(gatygo_update_interval_hours)" "from the subscription header"
uci set gatygo.main.update_interval=6; gatygo_load_config
assert_eq "6" "$(gatygo_update_interval_hours)" "UCI wins"
uci set gatygo.main.update_interval=0; gatygo_load_config
assert_eq "1" "$(gatygo_update_interval_hours)" "minimum 1h"
uci set gatygo.main.update_interval=abc; gatygo_load_config
assert_eq "3" "$(gatygo_update_interval_hours)" "garbage in UCI -> header"
assert_exit 0 "garbage in UCI: automatic updates stay on" gatygo_auto_update
assert_eq "3" "$(gatygo_update_schedule)" "garbage in UCI: scheduled by the header"

# --- only by hand: update_interval=off
uci set gatygo.main.update_interval=off; gatygo_load_config
assert_exit 1 "off: no automatic updates" gatygo_auto_update
assert_eq "off" "$(gatygo_update_schedule)" "off: the schedule says off"
assert_eq "3" "$(gatygo_update_interval_hours)" "off: the hours are still the header's (the page names them)"
uci set gatygo.main.update_interval=6; gatygo_load_config
assert_exit 0 "6: automatic updates on" gatygo_auto_update
assert_eq "6" "$(gatygo_update_schedule)" "6: every 6 hours"
uci set gatygo.main.update_interval=''; gatygo_load_config
assert_exit 0 "empty: automatic updates on" gatygo_auto_update
assert_eq "3" "$(gatygo_update_schedule)" "empty: as the header suggests"

# --- cron line
gatygo_cron_sync 6
assert_eq "0 */6 * * * /usr/bin/gatygo update # gatygo" "$(cat "$GATYGO_CRONTAB")" "every 6 hours"
assert_eq "restart" "$(cat "$GATYGO_CRON_LOG")" "cron restarted after the change"
: > "$GATYGO_CRON_LOG"
gatygo_cron_sync 6
assert_eq "" "$(cat "$GATYGO_CRON_LOG")" "no restart when the line is already right"
printf '5 4 * * * /bin/echo keep\n' >> "$GATYGO_CRONTAB"
gatygo_cron_sync 24
assert_eq "5 4 * * * /bin/echo keep
0 3 * * * /usr/bin/gatygo update # gatygo" "$(cat "$GATYGO_CRONTAB")" "24h+ becomes daily at 03:00; foreign lines kept"
gatygo_cron_remove
assert_eq "5 4 * * * /bin/echo keep" "$(cat "$GATYGO_CRONTAB")" "only our line removed"
: > "$GATYGO_CRON_LOG"
gatygo_cron_remove
assert_eq "" "$(cat "$GATYGO_CRON_LOG")" "remove without our line is a no-op"

# --- only by hand: the hourly relay check replaces the update line, and back
gatygo_cron_sync 6
: > "$GATYGO_CRON_LOG"
gatygo_cron_sync off
assert_eq "5 4 * * * /bin/echo keep
0 * * * * /usr/bin/gatygo relay-check # gatygo" "$(cat "$GATYGO_CRONTAB")" "off replaces the update line with the hourly relay check; foreign lines kept"
assert_eq "restart" "$(cat "$GATYGO_CRON_LOG")" "off: cron restarted"
: > "$GATYGO_CRON_LOG"
gatygo_cron_sync off
assert_eq "" "$(cat "$GATYGO_CRON_LOG")" "off again: no restart"
gatygo_cron_sync 6
assert_eq "5 4 * * * /bin/echo keep
0 */6 * * * /usr/bin/gatygo update # gatygo" "$(cat "$GATYGO_CRONTAB")" "and back: one update line again"
gatygo_cron_remove

# --- gatygo_log_tail N: xray (relayed by procd) and gatygo lines from the system log, prefix cut to the tag
cat > "$SYSLOG_STUB_FILE" <<'SYSLOG'
Wed Sep 16 14:00:00 2026 cron.err crond[3146]: USER root pid 6746 cmd /usr/bin/gatygo update
Wed Sep 16 14:00:01 2026 daemon.info xray[2845]: 2026/09/16 14:00:01.1 [Warning] core: Xray 26.3.27 started
Wed Sep 16 14:00:02 2026 daemon.info gatygo[6746]: 2026-09-16T14:00:02 [info] subscription updated
Wed Sep 16 14:00:03 2026 daemon.warn odhcpd[2148]: A default route is present but gatygo[1]: is not a tag
Wed Sep 16 14:00:04 2026 daemon.err xray: 2026/09/16 14:00:04.2 [Error] app/dns: failed
SYSLOG
assert_eq "xray: 2026/09/16 14:00:01.1 [Warning] core: Xray 26.3.27 started
gatygo: 2026-09-16T14:00:02 [info] subscription updated
xray: 2026/09/16 14:00:04.2 [Error] app/dns: failed" "$(gatygo_log_tail 200)" "only the xray and gatygo tags, with or without pid, syslog prefix cut"
assert_eq "xray: 2026/09/16 14:00:04.2 [Error] app/dns: failed" "$(gatygo_log_tail 1)" "last N lines"

# --- update lock: a directory with the holder's pid
export GATYGO_RUN="$tmp/run"
assert_exit 0 "lock taken" gatygo_update_lock
assert_eq "$$" "$(cat "$GATYGO_RUN/update.lock/pid")" "lock records the pid"
# a subshell in the background (lib/geo.sh) outlives the process that started it: it names itself
gatygo_update_unlock
( read -r GATYGO_LOCK_PID _x < /proc/self/stat; gatygo_update_lock; echo "$GATYGO_LOCK_PID $(cat "$GATYGO_RUN/update.lock/pid")" > "$tmp/lockpid"; gatygo_update_unlock )
assert_eq "$(cut -d' ' -f1 "$tmp/lockpid")" "$(cut -d' ' -f2 "$tmp/lockpid")" "a subshell that names itself records its own pid"
assert_exit 1 "not the pid of the shell that started it" test "$(cut -d' ' -f2 "$tmp/lockpid")" = "$$"
( gatygo_update_lock; cat "$GATYGO_RUN/update.lock/pid" > "$tmp/lockpid"; gatygo_update_unlock )
assert_eq "$$" "$(cat "$tmp/lockpid")" "any other subshell records \$\$, as before (the upgrade compares with it)"
gatygo_update_lock
assert_exit 0 "updating while held by a live pid" gatygo_updating
assert_exit 1 "second lock refused while held" gatygo_update_lock
gatygo_update_unlock
assert_exit 1 "not updating after unlock" gatygo_updating
mkdir -p "$GATYGO_RUN/update.lock"; echo 999999 > "$GATYGO_RUN/update.lock/pid"
assert_exit 1 "stale lock (dead pid) does not count as updating" gatygo_updating
assert_exit 0 "stale lock is taken over" gatygo_update_lock
gatygo_update_unlock
# taken a moment ago, its pid not written yet: held, not left behind
mkdir -p "$GATYGO_RUN/update.lock"
assert_exit 1 "a fresh lock without a pid is being taken: refused" gatygo_update_lock
assert_exit 0 "and counts as held" gatygo_updating
touch -t 202601010000 "$GATYGO_RUN/update.lock"
assert_exit 1 "an old lock without a pid was left behind: not held" gatygo_updating
assert_exit 0 "and is taken over" gatygo_update_lock
gatygo_update_unlock
# the pid cannot be written: not taken, and not taken for held; no directory stays behind
full_tmp "$tmp/full"
assert_eq "2 none" "$(PATH="$tmp/full:$PATH"; gatygo_update_lock 2>/dev/null; echo "$? $(ls -d "$GATYGO_RUN/update.lock" 2>/dev/null || echo none)")" "no room for the pid"
mkdir -p "$GATYGO_RUN/update.lock"; echo 999999 > "$GATYGO_RUN/update.lock/pid"
assert_eq "2 none" "$(PATH="$tmp/full:$PATH"; gatygo_update_lock 2>/dev/null; echo "$? $(ls -d "$GATYGO_RUN/update.lock" 2>/dev/null || echo none)")" "nor when a dead one's is taken over"
gatygo_update_lock
assert_eq "1 $$" "$(PATH="$tmp/full:$PATH"; gatygo_update_lock 2>/dev/null; echo "$? $(cat "$GATYGO_RUN/update.lock/pid")")" "another's lock is held all the same, and stays"
gatygo_update_unlock
assert_exit 0 "there is room again: taken" gatygo_update_lock
gatygo_update_unlock

# --- next update: cron slots in local time (tests run in UTC)
export TZ=UTC
assert_eq "1004400" "$(gatygo_next_update 3 1000000)" "13:46:40 + 3h slots -> 15:00"
assert_eq "1047600" "$(gatygo_next_update 24 1000000)" "daily -> next 03:00"
assert_eq "1008000" "$(gatygo_next_update 1 1006000)" "15:26:40 + 1h slots -> 16:00"
assert_eq "1036800" "$(gatygo_next_update 5 1024000)" "20:26:40 + 5h slots -> midnight (cron restarts the */5 sequence)"

# --- process uptime from /proc, xray version
export GATYGO_SYSROOT="$FIXTURES/sysroot"
assert_eq "50000" "$(gatygo_proc_uptime 4242)" "uptime = system uptime - start time"
assert_exit 1 "unknown pid -> exit 1" gatygo_proc_uptime 1
# the test image's xray is the pinned core (tools/pin-core.sh moves both)
assert_eq "$(sed -n 's#.*  [a-z-]*v\([0-9][0-9.]*\)[-/].*#\1#p' "$GATYGO_LIB/core.pin" | head -n 1)" "$(gatygo_xray_version)" "xray version parsed, and it is the pinned one"

# --- xray quit by itself: procd keeps the instance it gave up on; after a stop it knows nothing
assert_exit 1 "stopped -> not crashed" gatygo_xray_crashed
assert_eq "137" "$(UBUS_STUB_CRASHED=1 gatygo_xray_crashed)" "an instance that is not running -> crashed, with xray's exit code"
UBUS_STUB_CRASHED=1 gatygo_xray_crashed >/dev/null; assert_eq "0" "$?" "crashed -> exit 0"
assert_exit 1 "running -> not crashed" env UBUS_STUB_RUNNING=1 sh -c ". $GATYGO_LIB/service.sh; gatygo_xray_crashed"

# --- CLI: status tells a VPN that stopped by itself from one that was stopped
CLI=/src/gatygo/files/gatygo
assert_eq "false null" "$(sh "$CLI" status | jq -r '"\(.running) \(.crashed)"')" "cli: stopped"
assert_eq "true null" "$(UBUS_STUB_RUNNING=1 sh "$CLI" status | jq -r '"\(.running) \(.crashed)"')" "cli: running"
assert_eq "false 137" "$(UBUS_STUB_CRASHED=1 sh "$CLI" status | jq -r '"\(.running) \(.crashed)"')" "cli: crashed, with the exit code"

# --- CLI: status says when automatic updates are off; there is no next update then
printf "GATYGO_UPDATE_INTERVAL='3'\n" > "$GATYGO_STATE/headers.env"
uci set gatygo.main.update_interval=off
assert_eq "false null 3" "$(UBUS_STUB_RUNNING=1 sh "$CLI" status | jq -r '"\(.auto_update) \(.next_update) \(.update_interval)"')" "status: off -> auto_update false, no next update, the header's hours"
uci set gatygo.main.update_interval=''
assert_eq "true number 3" "$(UBUS_STUB_RUNNING=1 sh "$CLI" status | jq -r '"\(.auto_update) \(.next_update | type) \(.update_interval)"')" "status: on -> auto_update true, a next update"
rm -f "$GATYGO_STATE/headers.env"

# --- CLI: status hands the page the provider's messages and when the address moved
. "$GATYGO_LIB/headers.sh"
gatygo_parse_headers "$FIXTURES/headers-full.txt" > "$GATYGO_STATE/headers.env"
uci set gatygo.main.sub_url=https://sub.example.com/s/1
printf "GATYGO_URLS_FOR='https://sub.example.com/s/1'\nGATYGO_URLS_FALLBACK=''\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED='1790000000'\n" > "$GATYGO_STATE/sub-urls.env"
assert_eq '{"announce":"Planned maintenance — use code '"'"'GO'"'"' ✓","site":"https://example.com","support":"https://support.example.com/chat","info":{"text":"Japan is in the list now. Press Update now.","color":"green","button_text":"More","button_link":"https://example.com/news"},"expire_notice":{"link":"https://example.com/renew"}}' \
    "$(sh "$CLI" status | jq -c .provider)" "status: the provider's messages"
assert_eq "1790000000" "$(sh "$CLI" status | jq .url_moved)" "status: when the address moved"
assert_exit 0 "newurl dismiss" sh "$CLI" newurl dismiss
assert_eq "" "$(sh "$CLI" newurl dismiss 2>&1)" "dismiss prints nothing"
assert_eq "null" "$(sh "$CLI" status | jq .url_moved)" "dismissed: no notice"
printf "GATYGO_URLS_FOR='https://other.example.com/s'\nGATYGO_URLS_FALLBACK=''\nGATYGO_URLS_PREVIOUS=''\nGATYGO_URLS_MOVED='1790000000'\n" > "$GATYGO_STATE/sub-urls.env"
assert_eq "null" "$(sh "$CLI" status | jq .url_moved)" "another link's move is not shown"
gatygo_parse_headers "$FIXTURES/headers-minimal.txt" > "$GATYGO_STATE/headers.env"
assert_eq '{"announce":null,"site":null,"support":null,"info":null,"expire_notice":null}' "$(sh "$CLI" status | jq -c .provider)" "status: nothing from the provider"
printf "GATYGO_INFO_TEXT='Hi'\nGATYGO_INFO_COLOR='red'\nGATYGO_EXPIRE_NOTICE='1'\n" > "$GATYGO_STATE/headers.env"
assert_eq '{"info":{"text":"Hi","color":"red","button_text":null,"button_link":null},"expire_notice":{"link":null}}' \
    "$(sh "$CLI" status | jq -c '.provider | {info, expire_notice}')" "status: no button, no renew link"
rm -f "$GATYGO_STATE/headers.env" "$GATYGO_STATE/sub-urls.env"; uci delete gatygo.main.sub_url

# --- CLI: updating / log
printf 'Wed Sep  9 14:00:0%s 2026 %s\n' 1 'daemon.info xray[1]: one' 2 'daemon.info gatygo[2]: two' 3 'daemon.err xray[1]: three' > "$SYSLOG_STUB_FILE"
assert_eq "gatygo: two
xray: three" "$(GATYGO_LIB=$GATYGO_LIB sh "$CLI" log 2)" "log N prints the last N lines"
assert_eq "3" "$(GATYGO_LIB=$GATYGO_LIB sh "$CLI" log | wc -l | tr -d ' ')" "log defaults to the last 200 lines"
# the balancer's health probes fail by the dozen per hour on a large subscription: not shown
printf 'Wed Sep  9 14:00:0%s 2026 %s\n' 4 'daemon.info xray[1]: 2026/09/09 14:00:04.1 [Warning] app/observatory/burst: error ping https://probe.example.com/generate_204 with proxy-7: context deadline exceeded' \
    5 'daemon.info xray[1]: 2026/09/09 14:00:05.1 [Warning] core: Xray started' >> "$SYSLOG_STUB_FILE"
assert_eq "xray: three
xray: 2026/09/09 14:00:05.1 [Warning] core: Xray started" "$(GATYGO_LIB=$GATYGO_LIB sh "$CLI" log 2)" "log skips the balancer's failed probes, and N counts what is shown"
assert_exit 1 "cli: not updating" sh "$CLI" updating
gatygo_update_lock
assert_exit 0 "cli: updating while locked" sh "$CLI" updating
gatygo_update_unlock

# --- CLI: connect (the first run from the page) stores the link, enables the service, starts it
export GATYGO_INIT=/src/tests/stubs/gatygo-init GATYGO_INIT_LOG="$tmp/init.log"
: > "$GATYGO_INIT_LOG"
assert_exit 0 "cli: connect" sh "$CLI" connect "https://panel.example.com/sub/abc"
assert_eq "https://panel.example.com/sub/abc" "$(uci -q get gatygo.main.sub_url)" "connect stores the link"
assert_eq "1" "$(uci -q get gatygo.main.enabled)" "connect turns autostart on"
assert_eq "enable start" "$(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "connect enables and starts the init script"
assert_exit 1 "cli: connect refuses what is not a link" sh "$CLI" connect "hello"
assert_eq "https://panel.example.com/sub/abc" "$(uci -q get gatygo.main.sub_url)" "and leaves the stored link alone"
full_flash "$tmp/ff"; : > "$GATYGO_INIT_LOG"; _u0=$(cat "$UCI_STUB_FILE")
PATH="$tmp/ff:$PATH" sh "$CLI" connect "https://panel.example.com/sub/other" 2>/dev/null; assert_eq "6 $_u0 " "$? $(cat "$UCI_STUB_FILE") $(cat "$GATYGO_INIT_LOG")" "a full flash: nothing is stored, nothing started"
sh "$CLI" connect "https://panel.example.com/sub/other" bg; assert_eq "0 https://panel.example.com/sub/other" "$? $(uci get gatygo.main.sub_url)" "in the background: the link is stored by then"
printf '#!/bin/sh\n[ "$1" != start ] || sleep 6\n' > "$tmp/slow-init"; chmod +x "$tmp/slow-init"; _t0=$(date +%s)
_e=$(GATYGO_INIT="$tmp/slow-init" sh "$CLI" connect "https://panel.example.com/sub/other" bg 2>&1 >/dev/null); assert_exit 0 "nor is a slow start waited for by who reads what it says" test $(($(date +%s) - _t0)) -lt 5
sleep 1; assert_eq "enable start" "$(tr '\n' ' ' < "$GATYGO_INIT_LOG" | sed 's/ $//')" "and the rest follows"

# --- Save & Apply: would the config fit with what the page's session has changed (rpcd keeps that apart)
_sid=0123456789abcdef0123456789abcdef; export GATYGO_RPCD="$tmp/rpcd"; mkdir -p "$GATYGO_RPCD/uci-$_sid"
full_flash "$tmp/ff" 5; _u0=$(cat "$UCI_STUB_FILE")
_room() { PATH="$tmp/ff:$PATH" sh "$CLI" room "$@" >/dev/null 2>&1; echo $?; }
echo 'set gatygo.main.profile=A' > "$GATYGO_RPCD/uci-$_sid/gatygo"; assert_eq "0" "$(_room $_sid)" "room for a small change"
echo "set gatygo.main.profile=$(printf '%09000d' 0)" > "$GATYGO_RPCD/uci-$_sid/gatygo"; assert_eq "6 0" "$(_room $_sid) $(_room 00000000000000000000000000000000)" "none for a large one; a session without changes"
assert_eq "$_u0 1" "$(cat "$UCI_STUB_FILE") $(ls "$GATYGO_RPCD/uci-$_sid" | wc -l | tr -d ' ')" "nothing is written, the changes wait on"
for _x in '' ../x 'a b'; do assert_eq "1" "$(_room "$_x")" "not a session: '$_x'"; done

# --- off, and dnsmasq's settings are still to be put back: the page keeps saying so until they are
touch "$GATYGO_STATE/dnsmasq.backup"
assert_eq "true false" "$(UBUS_STUB_RUNNING=0 sh "$CLI" status | jq .dns_left) $(UBUS_STUB_RUNNING=1 sh "$CLI" status | jq .dns_left)" "status: the DNS of the router is left to put back"
rm "$GATYGO_STATE/dnsmasq.backup"; assert_eq "false" "$(UBUS_STUB_RUNNING=0 sh "$CLI" status | jq .dns_left)" "it is back"

rm -rf "$tmp"
report
