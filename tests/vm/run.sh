#!/bin/bash
# End-to-end check of the gatygo package on the lab VM. Run from the repo root:
#   tests/vm/run.sh [gatygo.apk]
# Needs: LAB_HOST, the ssh target of the machine running the OpenWrt VM, and LAB_DIR, a directory there
# (relative to the remote home or absolute) with openwrt.sh providing `wait` and `ssh [args] CMD`; the
# VM's ssh is forwarded to 127.0.0.1:2222 on that machine and reaches it as 10.0.2.2. The mock panel
# runs there with python3. FIXTURE defaults to tests/fixtures/subscription.json. LUCI_PASSWORD is the
# VM's root password for the LuCI login check (default: empty).
# The VM's /etc/config/gatygo and gatygo_apps from before the run (the lab may hold a real subscription) are put back
# at the end; everything the run created is removed.
set -u
: "${LAB_HOST:?set LAB_HOST to the ssh target of the lab host}" "${LAB_DIR:?set LAB_DIR to the lab directory there}"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
APK=${1:-$(ls "$ROOT"/bin/packages/x86_64/gatygo/gatygo-*.apk 2>/dev/null | tail -n 1)}
FIXTURE=${FIXTURE:-$ROOT/tests/fixtures/subscription.json}
LUCI_PASSWORD=${LUCI_PASSWORD:-}
[ -f "$APK" ] || { echo "no .apk: build it with tools/build-apk.sh" >&2; exit 1; }
LUCI_APK=${LUCI_APK:-$(ls "$(dirname "$APK")"/luci-app-gatygo-*.apk 2>/dev/null | tail -n 1)}
[ -f "$LUCI_APK" ] || { echo "no luci-app-gatygo .apk next to $APK" >&2; exit 1; }
[ -f "$FIXTURE" ] || { echo "no fixture at $FIXTURE" >&2; exit 1; }

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }
# vm CMD — run CMD inside the OpenWrt VM (quoted once for the lab host shell)
vm()  { ssh "$LAB_HOST" "cd $LAB_DIR && ./openwrt.sh ssh -o BatchMode=yes $(printf '%q' "$1")"; }
# check MSG CMD — pass when CMD succeeds inside the VM
check() { if vm "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }
# expect MSG EXPECTED CMD — pass when CMD's stdout inside the VM equals EXPECTED
expect() { local got; got=$(vm "$3" 2>/dev/null); if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 (got: $got)"; fi; }

echo "== 0. lab: mock panel + files"
scp -q "$APK" "$LAB_HOST:$LAB_DIR/gatygo.apk"
scp -q "$LUCI_APK" "$LAB_HOST:$LAB_DIR/luci-app-gatygo.apk"
scp -q "$FIXTURE" "$LAB_HOST:$LAB_DIR/fixture.json"
scp -q "$ROOT/tests/mock/sub_server.py" "$LAB_HOST:$LAB_DIR/sub_server.py"
ssh "$LAB_HOST" "mkdir -p $LAB_DIR/geo" && scp -q "$ROOT"/tests/fixtures/geo/*.dat "$LAB_HOST:$LAB_DIR/geo/"
ssh "$LAB_HOST" "cd $LAB_DIR && pkill -f sub_server.py; nohup python3 sub_server.py 8787 fixture.json geo http://10.0.2.2:8787 > mock.log 2>&1 &
             i=0; until curl -fs -o /dev/null localhost:8787/log; do i=\$((i + 1)); [ \$i -lt 20 ] || exit 1; sleep 0.5; done" \
    && ok "mock panel up on the lab host" || bad "mock panel"
# sel NAME — the command that switches the country. An update under way makes select turn back with 2,
# nothing done: tried again then, and only then
sel() { echo "i=0; until gatygo select '$1' >/dev/null 2>&1 || [ \$? != 2 ] || [ \$i -ge 30 ]; do i=\$((i + 1)); sleep 1; done"; }
# push — the packages to the VM's /tmp; dropbear has no sftp server: force the legacy scp protocol
push() { ssh "$LAB_HOST" "cd $LAB_DIR && ./openwrt.sh wait >/dev/null && scp -q -O -P 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR gatygo.apk luci-app-gatygo.apk root@127.0.0.1:/tmp/"; }
push
# the VM's busybox has no `timeout`: /tmp/tmo SECS CMD... runs CMD and kills it after SECS
TMO='printf "%s\n" "#!/bin/sh" "t=\$1; shift" "\"\$@\" & p=\$!" "( sleep \"\$t\"; kill \"\$p\" 2>/dev/null ) & w=\$!" "wait \"\$p\"; rc=\$?" "kill \"\$w\" 2>/dev/null" "exit \$rc" > /tmp/tmo && chmod +x /tmp/tmo'
vm "$TMO"
check "tmo helper works" '/tmp/tmo 1 sleep 5; test $? -ne 0 && /tmp/tmo 3 true'

echo "== 1. install"
vm 'cp /etc/config/gatygo /root/gatygo.config.pre-e2e 2>/dev/null; cp /etc/config/gatygo_apps /root/gatygo_apps.config.pre-e2e 2>/dev/null; true'
# page scripts copied to the VM by hand would hide a file the package forgot
vm 'ip netns del c1 2>/dev/null; ip link del veth-c1 2>/dev/null; /etc/init.d/gatygo stop 2>/dev/null; apk del luci-app-gatygo gatygo >/dev/null 2>&1; rm -rf /etc/gatygo /var/run/gatygo /etc/config/gatygo /etc/config/gatygo_apps /www/luci-static/resources/view/gatygo; true'
# geo files of unknown origin with a fresh mtime must not block the first update (they got 304 and stayed)
vm 'mkdir -p /usr/share/xray; echo junk > /usr/share/xray/geosite.dat; echo junk > /usr/share/xray/geoip.dat'
check "apk installs" 'apk add --allow-untrusted /tmp/gatygo.apk >/dev/null 2>&1'
check "luci-app-gatygo installs" 'apk add --allow-untrusted /tmp/luci-app-gatygo.apk >/dev/null 2>&1'
expect "gatygo version" "$(sed -n 's/^PKG_VERSION:=//p' "$ROOT/gatygo/Makefile")" 'gatygo version'
check "init script enabled" 'test -e /etc/rc.d/S95gatygo'
expect "a fresh install: when the VPN fails, the home network goes online directly" "direct" 'uci get gatygo.main.on_crash'

echo "== 2. configure + start"
vm 'uci set gatygo.main.enabled=1; uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub; uci commit gatygo'
check "start" '/etc/init.d/gatygo start && sleep 5'
expect "xray running" "true" 'gatygo status | jq -r .running'
expect "first balancer tile applied" "🌐 Auto" 'gatygo status | jq -r .profile_used'
# the first start downloaded the core pinned in the package (about 20 MB from GitHub), checked and unpacked it
check "core: the pinned xray is in gatygo's own directory" '. /usr/lib/gatygo/core.sh && gatygo_core_ready'
expect "core: xray runs from there" "/usr/lib/gatygo/core/xray" 'readlink /proc/$(gatygo status | jq -r .pid)/exe'
expect "core: status reports the pinned version" "$(sed -n 's#.*  [a-z-]*v\([0-9][0-9.]*\)[-/].*#\1#p' "$ROOT/gatygo/files/lib/core.pin" | head -n 1)" 'gatygo status | jq -r .xray_version'
expect "update result ok" "ok updated" 'gatygo status | jq -r "\"\(.last_update.result) \(.last_update.code)\""'
# the way of asking that worked (lib/fetch.sh): the mixed name, which the mock answers with Xray JSON
expect "the way of asking is kept: mixed" "mixed" '. /etc/gatygo/sub-way.env && echo "$GATYGO_WAY"'
if [ "$(ssh "$LAB_HOST" 'curl -s localhost:8787/log' | jq -r '[.[] | select(.path | startswith("/sub"))][-1].headers["user-agent"]')" = "Happ/3.0.0 (gatygo/$(sed -n 's/^PKG_VERSION:=//p' "$ROOT/gatygo/Makefile"))" ]; then
    ok "the subscription is asked for under the mixed name"; else bad "the subscription is asked for under the mixed name"; fi
if [ "$(ssh "$LAB_HOST" 'curl -s localhost:8787/log' | jq -r '[.[] | select(.path | startswith("/sub"))][-2].headers["user-agent"]')" = "gatygo/$(sed -n 's/^PKG_VERSION:=//p' "$ROOT/gatygo/Makefile")" ]; then
    ok "the update asks under gatygo's own name first"; else bad "the update asks under gatygo's own name first"; fi
check "xray.json installed 0600" 'test "$(ls -l /etc/gatygo/xray.json | cut -c1-10)" = -rw-------'
check "geo files installed" 'test -s /usr/share/xray/geosite.dat && test -s /usr/share/xray/geoip.dat'
check "foreign geo files replaced" 'test "$(wc -c < /usr/share/xray/geosite.dat)" -gt 100 && test -s /etc/gatygo/geo-source.env'

echo "== 2b. LuCI and ubus"
check "ubus object registered" 'ubus list gatygo >/dev/null'
expect "ubus status: running" "true" 'ubus -S call gatygo status | jq -r .running'
expect "ubus status: configured, not updating" "true false" 'ubus -S call gatygo status | jq -r "\"\\(.configured) \\(.updating)\""'
check "ubus status: uptime and next update known" 'ubus -S call gatygo status | jq -e ".uptime >= 0 and .next_update > 0" >/dev/null'
expect "ubus status: 22 profiles, 13 balanced" "22 13" 'ubus -S call gatygo status | jq -r "\"\\(.profiles | length) \\([.profiles[] | select(.balanced)] | length)\""'
check "gatygo nodes: api up, outbounds listed" 'gatygo nodes | jq -e ".api == true and (.nodes | length) >= 3 and .balancer == \"balancer\"" >/dev/null'
check "ubus log: text" 'ubus -S call gatygo log "{\"lines\":5}" | jq -e ".log | length > 0" >/dev/null'
expect "ubus update: started" "true" 'ubus -S call gatygo update | jq -r .started'
check "update finishes within 60 s" 'i=0; while gatygo updating && [ $i -lt 60 ]; do i=$((i+1)); sleep 1; done; ! gatygo updating'
expect "update result ok" "ok" 'gatygo status | jq -r .last_update.result'
check "check: probes go in through the tunnel's own inbound" 'gatygo check fresh | jq -e ".available == true and (.services | length) == 4 and (.services | map(.name) | join(\" \")) == \"YouTube Instagram Telegram WhatsApp\"" >/dev/null'
expect "check: a recent result is reused" "same" 'a=$(gatygo check | jq .time); sleep 1; b=$(ubus -S call gatygo check | jq .time); [ "$a" = "$b" ] && echo same'
# the mock panel is a private address: the fixture routes it direct, so an answer means the SOCKS handshake passed
check "check: the router's password opens the inbound" 'printf "proxy-user = \"gatygo:%s\"\n" "$(cat /etc/gatygo/check.secret)" | curl -K - -fs -o /dev/null -m 5 --socks5-hostname 127.0.0.1:10808 http://10.0.2.2:8787/log'
check "check: no way in without the password" '! curl -fs -o /dev/null -m 5 --socks5-hostname 127.0.0.1:10808 http://10.0.2.2:8787/log'
check "check: the password is kept 0600" 'test "$(ls -l /etc/gatygo/check.secret | cut -c1-10)" = -rw-------'
# the fixture's relays do not exist: what is checked is the run itself, a line for every country
check "ping: a run gives every country of the page a line" 'n=$(gatygo status | jq ".profiles | length"); gatygo ping | jq -e --argjson n "$n" ".measuring == false and .time > 0 and \$n > 0 and (.profiles | length) == \$n and (.profiles | all(has(\"ms\")))" >/dev/null'
expect "ping: ubus gives the kept result at once" "false true" 'n=$(gatygo status | jq ".profiles | length"); ubus -S call gatygo ping | jq -r --argjson n "$n" "\"\(.measuring) \((.profiles | length) == \$n)\""'
# the provider's messages and a move of the subscription (tests/mock/sub_server.py)
expect "provider: the panel's announcement" "Planned maintenance — use code 'GO' ✓" 'ubus -S call gatygo status | jq -r .provider.announce'
expect "provider: no coloured announcement on /sub" "null" 'ubus -S call gatygo status | jq -c .provider.info'
vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub-move; uci commit gatygo'
check "move: an update follows new-url" 'gatygo update >/dev/null 2>&1; test "$(uci get gatygo.main.sub_url)" = http://10.0.2.2:8787/sub-moved'
check "move: status notes when" 'ubus -S call gatygo status | jq -e ".url_moved > 0" >/dev/null'
expect "move: the page hides the notice" "null" 'ubus -S call gatygo newurl_dismiss >/dev/null; ubus -S call gatygo status | jq -c .url_moved'
vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub; uci commit gatygo'
check "menu and acl installed" 'test -f /usr/share/luci/menu.d/luci-app-gatygo.json && test -f /usr/share/rpcd/acl.d/luci-app-gatygo.json'
check "LuCI serves the page after login" 'curl -s -c /tmp/ck -o /dev/null -d "luci_username=root&luci_password='"$LUCI_PASSWORD"'" http://127.0.0.1/cgi-bin/luci/ && curl -s -b /tmp/ck http://127.0.0.1/cgi-bin/luci/admin/services/gatygo | grep -q "gatygo/main"'
for v in main advanced; do
    expect "the package brings the $v page's script" "$(wc -c < "$ROOT/luci-app-gatygo/htdocs/luci-static/resources/view/gatygo/$v.js" | tr -d ' ')" "curl -s http://127.0.0.1/luci-static/resources/view/gatygo/$v.js | wc -c"
done
check "LuCI serves the Advanced page" 'curl -s -b /tmp/ck http://127.0.0.1/cgi-bin/luci/admin/services/gatygo/advanced | grep -q "gatygo/advanced"'
check "i18n: the Russian catalog is installed" 'test -s /usr/lib/lua/luci/i18n/gatygo.ru.lmo'
expect "i18n: LuCI offers Russian" "Русский (Russian)" 'uci -q get luci.languages.ru'
# "auto" takes the first Accept-Language tag registered in luci.languages: English must stay registered
vm 'uci -q get luci.main.lang > /tmp/lang0; uci set luci.main.lang=auto; uci commit luci'
check "i18n: an English-first browser that also lists Russian stays English" "curl -s -b /tmp/ck -H 'Accept-Language: en-US,en;q=0.9,ru;q=0.8' http://127.0.0.1/cgi-bin/luci/admin/services/gatygo | grep -q 'translations/en'"
check "i18n: a Russian-first browser gets Russian" "curl -s -b /tmp/ck -H 'Accept-Language: ru-RU,ru;q=0.9,en;q=0.8' http://127.0.0.1/cgi-bin/luci/admin/services/gatygo | grep -q 'translations/ru'"
vm 'if [ -s /tmp/lang0 ]; then uci set luci.main.lang="$(cat /tmp/lang0)"; else uci -q delete luci.main.lang; fi; uci commit luci; rm -f /tmp/lang0'
# the key LuCI looks "Connect" up by, so the command sent to the VM stays ASCII
key=$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from po2lmo import sfh_hash; print("%08x" % sfh_hash(b"Connect"))' "$ROOT/luci-app-gatygo/po")
check "i18n: LuCI serves the Russian strings" "curl -s -b /tmp/ck http://127.0.0.1/cgi-bin/luci/admin/translations/ru | grep -q '\"$key\":'"
check "i18n: and not for English" "! curl -s -b /tmp/ck http://127.0.0.1/cgi-bin/luci/admin/translations/en | grep -q '\"$key\":'"

echo "== 2c. settings reload"
# the subscription requests the mock has had so far
subs() { ssh "$LAB_HOST" 'curl -s localhost:8787/log' | jq '[.[] | select(.path | startswith("/sub"))] | length'; }
n0=$(subs)
vm 'uci set gatygo.main.update_interval=6; uci commit gatygo; /etc/init.d/gatygo reload; sleep 10'
if [ "$(subs)" -gt "$n0" ]; then ok "reload re-downloads the subscription"; else bad "reload re-downloads the subscription"; fi
expect "still running after reload" "true" 'gatygo status | jq -r .running'
vm 'uci set gatygo.main.update_interval=""; uci commit gatygo; /etc/init.d/gatygo reload; sleep 10'

echo "== 2d. updates only by hand"
# update_interval off: Save & Apply, a rule and the first start after boot download nothing; a new
# Device ID does; the cron line is the hourly relay check (section 8c runs it)
IDLE='i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
vm "$IDLE"; n0=$(subs)
vm 'uci set gatygo.main.update_interval=off; uci commit gatygo; /etc/init.d/gatygo reload; sleep 10'
vm "$IDLE"
if [ "$(subs)" = "$n0" ]; then ok "off: Save & Apply downloads nothing"; else bad "off: Save & Apply downloads nothing"; fi
expect "off: one gatygo cron line, the hourly relay check" "0 * * * * /usr/bin/gatygo relay-check # gatygo" 'grep "# gatygo$" /etc/crontabs/root'
expect "off: status says so, no next update" "[false,null]" 'gatygo status | jq -c "[.auto_update, .next_update]"'
vm 'uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=rare.example; uci set gatygo.@rule[-1].to=direct; uci commit gatygo; /etc/init.d/gatygo reload'
check "off: the rule is applied" 'i=0; until gatygo rules | jq -e ".pending == false" >/dev/null; do i=$((i + 1)); [ $i -lt 90 ] || exit 1; sleep 1; done'
expect "off: the rule is in the config" "1" 'jq "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\"))] | length" /etc/gatygo/xray.json'
vm "sleep 5; $IDLE"
if [ "$(subs)" = "$n0" ]; then ok "off: a rule downloads nothing"; else bad "off: a rule downloads nothing"; fi
vm 'uci delete gatygo.@rule[-1]; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5'
vm "$IDLE"; n1=$(subs)
vm 'rm -f /var/run/gatygo/boot-update-done; /etc/init.d/gatygo stop; /etc/init.d/gatygo start; sleep 40'
if [ "$(subs)" = "$n1" ]; then ok "off: no download on the first start after boot"; else bad "off: no download on the first start after boot"; fi
check "off: the boot refresh counts as done" 'test -e /var/run/gatygo/boot-update-done'
expect "off: running after the start" "true" 'gatygo status | jq -r .running'
# the mock wants x-hwid: the download without it fails, so it notes nothing and turning the flag
# back on is no change
vm 'uci set gatygo.main.send_hwid=0; uci commit gatygo; /etc/init.d/gatygo reload; sleep 10'
vm "$IDLE"; n2=$(subs)
if [ "$n2" -gt "$n1" ]; then ok "off: a new Device ID setting downloads"; else bad "off: a new Device ID setting downloads"; fi
vm 'uci set gatygo.main.send_hwid=1; uci commit gatygo; /etc/init.d/gatygo reload; sleep 10'
vm "$IDLE"
if [ "$(subs)" = "$n2" ]; then ok "off: a failed download noted nothing: the flag back is no change"; else bad "off: a failed download noted nothing: the flag back is no change"; fi
vm 'uci set gatygo.main.update_interval=""; uci commit gatygo; /etc/init.d/gatygo reload; sleep 10'
vm "$IDLE"
n3=$(subs)
if [ "$n3" -gt "$n2" ]; then ok "back to automatic: Save & Apply downloads"; else bad "back to automatic: Save & Apply downloads"; fi
vm "sleep 40; $IDLE"
if [ "$(subs)" = "$n3" ]; then ok "back to automatic: once, no boot refresh after it"; else bad "back to automatic: once, no boot refresh after it"; fi
expect "back to automatic: the update line" "0 */3 * * * /usr/bin/gatygo update # gatygo" 'grep "# gatygo$" /etc/crontabs/root'
expect "back to automatic: status" "true ok" 'gatygo status | jq -r "\"\(.auto_update) \(.last_update.result)\""'

echo "== 3. firewall"
check "nft table inet gatygo present" 'nft list table inet gatygo >/dev/null'
check "policy rule present" 'ip rule | grep -q "fwmark 0x1 lookup 100"'
expect "caps: 600 per device, 1000 in all" "600 1000" 'echo $(nft list chain inet gatygo prerouting | sed -n "s/.*ct count over \([0-9]*\).*/\1/p")'
check "local route in table 100" 'ip route show table 100 | grep -q "^local default dev lo"'
check "fw4 table untouched" 'nft list table inet fw4 >/dev/null'

echo "== 4. dnsmasq"
check "dnsmasq forwards to xray first" 'uci get dhcp.@dnsmasq[0].server | grep -q "^127.0.0.1#5353"'
check "direct entries for relay names" 'test "$(uci get dhcp.@dnsmasq[0].server | tr " " "\n" | grep -c "^/")" -ge 1'
expect "noresolv set" "1" 'uci get dhcp.@dnsmasq[0].noresolv'
check "dnsmasq backup saved" 'test -s /etc/gatygo/dnsmasq.backup'

echo "== 5. cron"
check "cron line present" 'grep -q "# gatygo$" /etc/crontabs/root'
check "crond running" 'pgrep crond >/dev/null'

echo "== 6. unchanged update keeps the process"
P1=$(vm 'gatygo status | jq -r .pid')
vm 'gatygo update >/dev/null 2>&1'
expect "PID unchanged after an unchanged update" "$P1" 'gatygo status | jq -r .pid'
expect "result ok" "ok" 'gatygo status | jq -r .last_update.result'

echo "== 7. profile switch"
# select waits its turn behind an update: let a background one (after a start or a reload) end first
vm 'i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
vm "$(sel '📍 Bravo'); sleep 5"
P2=$(vm 'gatygo status | jq -r .pid')
[ -n "$P2" ] && [ "$P2" != "$P1" ] && ok "xray restarted on profile switch ($P1 -> $P2)" || bad "xray restarted on profile switch"
expect "profile_used updated" "📍 Bravo" 'gatygo status | jq -r .profile_used'
expect "Bravo config installed" "11" 'jq ".outbounds | length" /etc/gatygo/xray.json'
vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub-broken; uci commit gatygo; gatygo update >/dev/null 2>&1; uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub; uci commit gatygo'
expect "a failed update names its cause and keeps the profile in use" "error fetch_failed 📍 Bravo" 'gatygo status | jq -r "\"\(.last_update.result) \(.last_update.code) \(.profile_used)\""'
vm "$(sel '📍 Bravo')"
expect "a switch after it keeps the failed update in sight" "error fetch_failed ok applied" 'gatygo status | jq -r "\"\(.last_update.result) \(.last_update.code) \(.last_select.result) \(.last_select.code)\""'
vm 'gatygo update >/dev/null 2>&1'
expect "the next update drops the switch's result" "ok null" 'gatygo status | jq -r "\"\(.last_update.result) \(.last_select)\""'
# a provider that answers gatygo's name with a message in place of the servers (Xray JSON on a name
# that does not exist): the next name gets the countries (a message to every name: section 10a)
from() { echo "uci set gatygo.main.sub_url=http://10.0.2.2:8787/$1; uci commit gatygo; gatygo update >/dev/null 2>&1"; }
vm "$(from sub-stub)"
expect "a message to gatygo's name: the next one gets the countries" "ok 22 mixed 📍 Bravo" \
    '. /etc/gatygo/sub-way.env; echo "$(gatygo status | jq -r "\"\(.last_update.result) \(.profiles | length)\"") $GATYGO_WAY $(cat /etc/gatygo/profile)"'
vm "$(from sub)"

echo "== 7b. my rules"
# the panel down: Save & Apply puts the rules in from the cached subscription. The fixture's lists
# (tools/gen-geodat.py): ads.example.com an ad, example.org local (direct), video.example.com
# streaming (balancer), the three IPv4 documentation ranges local (geoip:local, direct); anything
# else takes the catch-all (balancer).
vm 'i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
ssh "$LAB_HOST" 'pkill -f sub_server.py'
vm 'r() { uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=$1; uci set gatygo.@rule[-1].to=$2; }
    a() { uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].ip=$1; uci set gatygo.@rule[-1].to=$2; }
    r rare.example direct; r other.example proxy; r example.org proxy; r video.example.com direct; r ads.example.com direct
    a 192.0.2.0/24 direct; a 198.51.100.7 proxy; a 2001:db8::/32 proxy; a 10.8.0.0/24 proxy; a 1.1.1.1 direct
    a 1.0.0.0/24 direct; a 1.0.0.0/25 proxy
    uci commit gatygo; /etc/init.d/gatygo reload'
check "my rules: applied with the panel down" 'i=0; until gatygo rules | jq -e ".pending == false" >/dev/null; do i=$((i + 1)); [ $i -lt 90 ] || exit 1; sleep 1; done'
expect "my rules: all twelve in the config" "12" 'jq "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\"))] | length" /etc/gatygo/xray.json'
expect "my rules: the addresses after the domains, IPv4 narrow to wide, then IPv6" '[null,null,null,null,null,"198.51.100.7","1.1.1.1","1.0.0.0/25","192.0.2.0/24","10.8.0.0/24","1.0.0.0/24","2001:db8::/32"]' \
    'jq -c "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\")) | .ip[0]?]" /etc/gatygo/xray.json'
expect "my rules: the provider's catch-all stays last" "tcp,udp" 'jq -r ".routing.rules[-1].network" /etc/gatygo/xray.json'
expect "my rules: a status for each" "works nochange provider_direct provider_proxy provider_block" 'gatygo rules | jq -r "[.rules[] | select(.domain) | .status] | join(\" \")"'
# 192.0.2.0/24 and 198.51.100.7 are the provider's (geoip:local, direct); IPv6 is blocked by default;
# 10.8.0.0/24 is the local network; 1.1.1.1 is in no list of the provider, nor is 1.0.0.0/24, a half of
# which goes to the tunnel by a rule of its own
expect "my rules: a status for each address" "nochange provider_direct ipv6_blocked local works works works" 'gatygo rules | jq -r "[.rules[] | select(.ip) | .status] | join(\" \")"'
expect "route: a domain the provider blocks" "block" 'ubus -S call gatygo route "{\"domain\":\"ads.example.com\"}" | jq -r .to'
expect "route: the user's rule" "direct" 'ubus -S call gatygo route "{\"domain\":\"rare.example\"}" | jq -r .to'
expect "route: an address" "direct null" 'ubus -S call gatygo route "{\"domain\":\"192.0.2.1\"}" | jq -r "\"\(.to) \(.why)\""'
expect "route: IPv6" "block ipv6_blocked" 'ubus -S call gatygo route "{\"domain\":\"2001:db8::5\"}" | jq -r "\"\(.to) \(.why)\""'
expect "route: the local network" "direct local" 'ubus -S call gatygo route "{\"domain\":\"10.8.0.5\"}" | jq -r "\"\(.to) \(.why)\""'
vm 'sleep 2; i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
expect "the download behind it failed, the rules stayed" "error fetch_failed 12" 'echo "$(gatygo status | jq -r "\"\(.last_update.result) \(.last_update.code)\"") $(jq "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\"))] | length" /etc/gatygo/xray.json)"'
# the panel back (as in section 0), the rules gone
ssh "$LAB_HOST" "cd $LAB_DIR && nohup python3 sub_server.py 8787 fixture.json geo http://10.0.2.2:8787 > mock.log 2>&1 &
             i=0; until curl -fs -o /dev/null localhost:8787/log; do i=\$((i + 1)); [ \$i -lt 20 ] || exit 1; sleep 0.5; done" \
    && ok "mock panel back up" || bad "mock panel back up"
vm 'while uci -q delete gatygo.@rule[0]; do :; done; uci commit gatygo; /etc/init.d/gatygo reload; sleep 2
    i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done; gatygo update >/dev/null 2>&1'
expect "no rules left, the update ok again" "0 ok" 'echo "$(jq "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\"))] | length" /etc/gatygo/xray.json) $(gatygo status | jq -r .last_update.result)"'

echo "== 8. LAN client (netns)"
# The lab's WAN (QEMU's user network) completes a handshake with any address, so where a connection
# went is read from its conntrack entry: xray's (tproxy hands it over untouched, the reply goes back
# to the LAN address) or direct (masqueraded on the WAN).
# path NS ADDR PORT — the command that tells where a connection of netns NS (address ADDR) from
# local port PORT to 192.0.2.1 went: xray or direct. A connection refused on its way (xray
# restarting after Save & Apply) leaves no entry: up to 5 tries, each from a port of its own, then
# "none" with what may say why.
path() {
    echo "for t in 0 1 2 3 4; do p=\$(($3 + t * 100))
            ip netns exec $1 curl -s -o /dev/null -m 4 --local-port \$p http://192.0.2.1/
            l=\$(grep -F \"src=$2 dst=192.0.2.1 sport=\$p dport=80 \" /proc/net/nf_conntrack)
            [ -n \"\$l\" ] && break; sleep 3
        done
        case \$l in
            '') echo \"none: running \$(gatygo status | jq -r .running), refused \$(nft list chain inet gatygo prerouting | grep 'jump conn_refuse' | grep -o 'packets [0-9]*' | cut -d' ' -f2 | tr '\\n' ' ')\" ;;
            *'dst=$2 sport=80 dport='*) echo xray ;;
            *) echo direct ;;
        esac"
}
C1='ip netns add c1 && ip link add veth-c1 type veth peer name veth-c1p && ip link set veth-c1p netns c1 && ip link set veth-c1 master br-lan up &&
    ip netns exec c1 sh -c "ip link set lo up; ip addr add 192.168.1.50/24 dev veth-c1p; ip link set veth-c1p up; ip route add default via 192.168.1.1"'
vm "$C1"
check "client reaches the router" 'ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null'
dns_counter() { vm 'nft list chain inet gatygo dns_redirect | grep -o "packets [0-9]*" | tail -n1 | cut -d" " -f2'; }
tp_counter()  { vm 'nft list chain inet gatygo prerouting | grep tproxy | grep -o "packets [0-9]*" | tail -n1 | cut -d" " -f2'; }
D0=$(dns_counter); vm 'ip netns exec c1 /tmp/tmo 3 nslookup example.com 8.8.8.8 >/dev/null 2>&1; true'; D1=$(dns_counter)
[ "${D1:-0}" -gt "${D0:-0}" ] && ok "DNS to 8.8.8.8 is redirected ($D0 -> $D1)" || bad "DNS to 8.8.8.8 is redirected ($D0 -> $D1)"
vm 'ip netns exec c1 /tmp/tmo 3 nslookup example.com 192.168.1.1 >/dev/null 2>&1; true'; D2=$(dns_counter)
[ "$D2" = "$D1" ] && ok "DNS to the router itself is not redirected" || bad "DNS to the router itself is not redirected ($D1 -> $D2)"
T0=$(tp_counter); vm 'ip netns exec c1 /tmp/tmo 3 nc 1.1.1.1 443 </dev/null >/dev/null 2>&1; true'; T1=$(tp_counter)
[ "${T1:-0}" -gt "${T0:-0}" ] && ok "TCP from the LAN hits tproxy ($T0 -> $T1)" || bad "TCP from the LAN hits tproxy ($T0 -> $T1)"
expect "TCP from the LAN is accepted by xray" "xray" "$(path c1 192.168.1.50 41000)"
check "the tproxy inbound cannot be reached directly from the LAN" '! ip netns exec c1 /tmp/tmo 3 nc 192.168.1.1 12345 </dev/null'
# an address rule takes a LAN connection without a name (no TLS, no HTTP: nothing to sniff), as
# xray's debug log names the rule. 1.1.1.1: in no list of the provider (192.0.2.0/24 is geoip:local,
# the provider's rule would come first). Port 80: port 53 is the DNS hijack's.
vm 'uci set gatygo.main.loglevel=debug; uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].ip=1.1.1.1; uci set gatygo.@rule[-1].to=direct
    uci commit gatygo; /etc/init.d/gatygo reload'
check "address rule: applied" 'i=0; until gatygo rules | jq -e ".pending == false and .rules[0].status == \"works\"" >/dev/null; do i=$((i + 1)); [ $i -lt 90 ] || exit 1; sleep 1; done'
TAG=$(vm 'jq -r "[.routing.rules[] | select(.ip == [\"1.1.1.1\"]) | .ruleTag][0]" /etc/gatygo/xray.json')
check "address rule: a nameless connection from the LAN takes it ($TAG)" "ip netns exec c1 sh -c '(echo hello; sleep 2) | /tmp/tmo 4 nc 1.1.1.1 80 >/dev/null 2>&1'; sleep 1
    logread -e xray | tail -n 200 | grep -F -q 'Hit route rule: [$TAG] so taking detour [direct]'"
vm 'uci -q delete gatygo.@rule[0]; uci set gatygo.main.loglevel=warning; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5
    i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'

echo "== 8a. block rules"
# ahead of every rule: a name sniffed from TLS, the provider's own streaming domain, a nameless
# address; a rule inside a blocked domain is blocked by it. xray's debug log names the rule.
vm 'uci set gatygo.main.loglevel=debug
    b() { uci add gatygo block >/dev/null; uci set gatygo.@block[-1].$1=$2; }
    b domain downloads.openwrt.org; b domain video.example.com; b ip 1.1.1.1
    uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=sub.video.example.com; uci set gatygo.@rule[-1].to=direct
    uci commit gatygo; /etc/init.d/gatygo reload'
check "block rules: applied" 'i=0; until gatygo rules | jq -e ".pending == false and .rules[0].status == \"works\"" >/dev/null; do i=$((i + 1)); [ $i -lt 90 ] || exit 1; sleep 1; done'
expect "block rules: blocks first, each works, the rule inside one is blocked by it" "works works works blocked_by video.example.com" \
    'gatygo rules | jq -r "[.rules[].status] + [.rules[3].by] | join(\" \")"'
expect "block rules: gatygo's blackhole, last" "gatygo-block blackhole" 'jq -r ".outbounds[-1] | \"\(.tag) \(.protocol)\"" /etc/gatygo/xray.json'
TAGD=$(vm 'jq -r "[.routing.rules[] | select(.domain == [\"domain:downloads.openwrt.org\"]) | .ruleTag][0]" /etc/gatygo/xray.json')
TAGA=$(vm 'jq -r "[.routing.rules[] | select(.ip == [\"1.1.1.1\"]) | .ruleTag][0]" /etc/gatygo/xray.json')
# the name is sniffed from the TLS handshake: no DNS in the netns needed, and 192.0.2.1 answers nobody
check "block: a TLS connection to the blocked name is cut at once, not left to time out ($TAGD)" "ip netns exec c1 sh -c 't0=\$(date +%s); curl -s -o /dev/null -m 8 --resolve downloads.openwrt.org:443:192.0.2.1 https://downloads.openwrt.org/; rc=\$?; t1=\$(date +%s); [ \$rc -ne 0 ] && [ \$rc -ne 28 ] && [ \$((t1 - t0)) -lt 3 ]' && sleep 1 &&
    logread -e xray | tail -n 200 | grep -F -q 'Hit route rule: [$TAGD] so taking detour [gatygo-block]'"
check "block: a nameless connection to a blocked address ($TAGA)" "ip netns exec c1 sh -c '(echo hello; sleep 2) | /tmp/tmo 4 nc 1.1.1.1 80 >/dev/null 2>&1'; sleep 1
    logread -e xray | tail -n 200 | grep -F -q 'Hit route rule: [$TAGA] so taking detour [gatygo-block]'"
check "block: the blocked name still resolves for the LAN" 'ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1'
expect "route: a site inside a blocked domain" "block" 'ubus -S call gatygo route "{\"domain\":\"sub.video.example.com\"}" | jq -r .to'
vm 'while uci -q delete gatygo.@block[0]; do :; done; while uci -q delete gatygo.@rule[0]; do :; done
    uci set gatygo.main.loglevel=warning; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5
    i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
expect "block rules gone: no blackhole of gatygo's left" "0" 'jq "[.outbounds[] | select(.tag == \"gatygo-block\")] | length" /etc/gatygo/xray.json'
# a cap set in the settings reaches the rules with Save & Apply; over it the device's next connection
# is refused at once (curl 7) instead of being taken by xray (192.0.2.1 answers nobody: curl 28)
vm 'uci set gatygo.main.conn_per_device=2; uci commit gatygo; reload_config; sleep 5'
expect "caps: Save & Apply puts a new cap in place" "2 1000" 'echo $(nft list chain inet gatygo prerouting | sed -n "s/.*ct count over \([0-9]*\).*/\1/p")'
expect "caps: over the device's cap a new connection is refused at once" "7" 'ip netns exec c1 sh -c "(sleep 6 | nc 192.0.2.1 80 >/dev/null 2>&1 &); (sleep 6 | nc 192.0.2.1 80 >/dev/null 2>&1 &); sleep 1; curl -s -o /dev/null -m 3 http://192.0.2.1/; echo \$?"'
vm 'uci set gatygo.main.conn_per_device=600; uci commit gatygo; reload_config; sleep 12'

echo "== 8d. devices going direct"
# c1 goes direct by its MAC; c2 (no rule) is the rest of the home. Where a connection went: path
# (section 8). The counters of the device rules tell the rest. Updates are waited for: a new
# ruleset zeroes them.
vm 'ip netns add c2 && ip link add veth-c2 type veth peer name veth-c2p && ip link set veth-c2p netns c2 && ip link set veth-c2 master br-lan up &&
    ip netns exec c2 sh -c "ip link set lo up; ip addr add 192.168.1.51/24 dev veth-c2p; ip link set veth-c2p up; ip route add default via 192.168.1.1"
    ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null; ip netns exec c2 ping -c1 -W2 192.168.1.1 >/dev/null; true'
MAC1=$(vm 'ip netns exec c1 cat /sys/class/net/veth-c1p/address')
check "devices: the router knows c1 ($MAC1), online" "gatygo devices | jq -e '.devices[] | select(.mac == \"$MAC1\" and .online)' >/dev/null"
counter() { vm "nft list chain inet gatygo $1 | grep -F '$2' | grep -o 'packets [0-9]*' | cut -d' ' -f2"; }
expect "devices: before the rule c1 goes to xray" "xray" "$(path c1 192.168.1.50 41001)"
vm "uci add gatygo device >/dev/null; uci set gatygo.@device[-1].mac=$MAC1; uci set gatygo.@device[-1].name=c1; uci commit gatygo
    /etc/init.d/gatygo reload; sleep 5; i=0; while gatygo updating && [ \$i -lt 90 ]; do i=\$((i + 1)); sleep 1; done"
check "devices: Save & Apply puts c1 in the set" "nft list set inet gatygo direct_mac | grep -q '$MAC1'"
D0=$(counter prerouting 'ether saddr @direct_mac counter packets')
expect "devices: c1 goes out directly, not to xray" "direct" "$(path c1 192.168.1.50 41002)"
D1=$(counter prerouting 'ether saddr @direct_mac counter packets')
[ "${D1:-0}" -gt "${D0:-0}" ] && ok "devices: c1's packets take the device rule ($D0 -> $D1)" || bad "devices: c1's packets take the device rule ($D0 -> $D1)"
check "devices: c1 reaches the internet" "[ \"\$(ip netns exec c1 curl -s -o /dev/null -m 6 -w '%{http_code}' http://1.1.1.1/)\" != 000 ]"
expect "devices: c2 still goes to xray" "xray" "$(path c2 192.168.1.51 41003)"
N0=$(counter dns_redirect '@direct_mac meta nfproto ipv4')
check "devices: c1 resolves through the router" 'ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1'
N1=$(counter dns_redirect '@direct_mac meta nfproto ipv4')
[ "${N1:-0}" -gt "${N0:-0}" ] && ok "devices: c1's query went to the direct resolver ($N0 -> $N1)" || bad "devices: c1's query went to the direct resolver ($N0 -> $N1)"
vm 'ip netns exec c2 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1; true'
N2=$(counter dns_redirect '@direct_mac meta nfproto ipv4')
[ "$N2" = "$N1" ] && ok "devices: c2's DNS stays with xray" || bad "devices: c2's DNS stays with xray ($N1 -> $N2)"
# one device, two MACs (a NAS whose ports are bonded): what comes from c1's address goes direct with
# another MAC too, its DNS as well; that MAC from another address does not, nor c1's address once it
# is forgotten (10 minutes without the listed MAC: taken out by hand here)
mac1() { echo "ip netns exec c1 ip link set veth-c1p address $1; ip neigh flush dev br-lan; ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null; true"; }
vm "$(mac1 02:00:00:00:02:01)"
expect "devices: c1's address with another MAC goes direct" "direct" "$(path c1 192.168.1.50 41011)"
N3=$(counter dns_redirect 'ip saddr @direct_seen fib')
check "devices: and resolves through the router" 'ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1'
N4=$(counter dns_redirect 'ip saddr @direct_seen fib')
[ "${N4:-0}" -gt "${N3:-0}" ] && ok "devices: that query went to the direct resolver ($N3 -> $N4)" || bad "devices: that query went to the direct resolver ($N3 -> $N4)"
vm 'ip netns exec c1 sh -c "ip addr add 192.168.1.52/24 dev veth-c1p; ip route replace default via 192.168.1.1 src 192.168.1.52"'
expect "devices: that MAC from another address goes to xray" "xray" "$(path c1 192.168.1.52 41012)"
vm 'ip netns exec c1 sh -c "ip route replace default via 192.168.1.1; ip addr del 192.168.1.52/24 dev veth-c1p"; nft delete element inet gatygo direct_seen "{ 192.168.1.50 }"'
expect "devices: c1's address forgotten, that MAC goes to xray" "xray" "$(path c1 192.168.1.50 41013)"
vm "$(mac1 "$MAC1")"
expect "devices: c1 by its own MAC, direct again" "direct" "$(path c1 192.168.1.50 41014)"
# a direct resolver at home (a Pi-hole; here dnsmasq in c2): its answer comes back through the router
vm 'ip netns exec c2 dnsmasq --port=53 --no-resolv --no-hosts --listen-address=192.168.1.51 --bind-interfaces \
        --address=/hairpin.test/192.0.2.99 --address=/panel.test/10.0.2.2 -C /dev/null --pid-file=/tmp/c2dns.pid
    uci set gatygo.main.direct_dns=192.168.1.51; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5
    i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
check "devices: a direct resolver at home answers c1 through the router" \
    'ip netns exec c1 /tmp/tmo 5 nslookup hairpin.test 192.168.1.1 2>/dev/null | grep -q 192.0.2.99'
# the subscription at a name the VPN's DNS does not find (its servers dead, say): that resolver is asked
vm 'uci set gatygo.main.sub_url=http://panel.test:8787/sub; uci commit gatygo; gatygo update >/dev/null 2>&1'
expect "an update at a name only the resolver outside the tunnel knows" "ok updated" 'gatygo status | jq -r "\"\(.last_update.result) \(.last_update.code)\""'
vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub; uci commit gatygo; gatygo update >/dev/null 2>&1'
vm 'kill $(cat /tmp/c2dns.pid) 2>/dev/null; rm -f /tmp/c2dns.pid; uci delete gatygo.main.direct_dns; uci commit gatygo
    /etc/init.d/gatygo reload; sleep 5; i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
# the WAN comes up with another DNS (set on the interface here): the direct resolver follows it, in
# the device rules and in dnsmasq's entries for the relay names, and back again
wan_dns() { echo "i=0; until nft list chain inet gatygo dns_redirect | grep -q 'dnat ip to $1\$' &&
        [ \"\$(uci get dhcp.@dnsmasq[0].server | tr ' ' '\\n' | sed -n 's|^/.*/||p' | sort -u)\" = $1 ]; do
        i=\$((i + 1)); [ \$i -lt 30 ] || exit 1; sleep 1; done"; }
WAN0=$(vm 'nft list chain inet gatygo dns_redirect | sed -n "s/.* dnat ip to \([0-9.]*\)$/\1/p" | head -n 1')
vm 'uci set network.wan.peerdns=0; uci add_list network.wan.dns=9.9.9.9; uci commit network; ifup wan'
check "devices: a new WAN DNS, the direct resolver follows it ($WAN0 -> 9.9.9.9)" "$(wan_dns 9.9.9.9)"
vm 'uci -q delete network.wan.dns; uci -q delete network.wan.peerdns; uci commit network; ifup wan'
check "devices: and back ($WAN0)" "$(wan_dns "$WAN0")"
# IPv6 in a test ULA of our own and a route the router forwards to: DNS to the router is refused
# at once (there is no direct IPv6 resolver), forwarded IPv6 passes the IPv6 block. The route goes
# by the router itself: the lab's LAN is QEMU's user network too, whose announcements give c1 a
# default route of their own.
vm 'ip -6 addr add fd00:aaaa::1/64 dev br-lan nodad; ip -6 route add 2001:db8:ffff::/48 dev eth1
    ip netns exec c1 sh -c "ip -6 addr add fd00:aaaa::50/64 dev veth-c1p nodad; ip -6 route add 2001:db8:ffff::/48 via fd00:aaaa::1"; sleep 2'
check "devices: c1's DNS over IPv6 to the router is refused at once" \
    't0=$(date +%s); ip netns exec c1 /tmp/tmo 5 nslookup example.com fd00:aaaa::1 >/dev/null 2>&1 && exit 1; [ $(($(date +%s) - t0)) -lt 3 ]'
F0=$(counter forward6 'ether saddr @direct_mac counter packets')
vm 'ip netns exec c1 ping -6 -c3 -W2 2001:db8:ffff::1 >/dev/null 2>&1; true'
F1=$(counter forward6 'ether saddr @direct_mac counter packets')
[ "${F1:-0}" -gt "${F0:-0}" ] && ok "devices: the IPv6 block lets c1 through ($F0 -> $F1)" || bad "devices: the IPv6 block lets c1 through ($F0 -> $F1)"
vm "$(mac1 02:00:00:00:02:01); ip netns exec c1 ping -6 -c3 -W2 2001:db8:ffff::1 >/dev/null 2>&1; $(mac1 "$MAC1")"
F2=$(counter forward6 'ip6 saddr @direct_seen6 counter packets')
[ "${F2:-0}" -gt 0 ] && ok "devices: and with another MAC ($F2)" || bad "devices: and with another MAC (${F2:-no rule})"
vm 'ip -6 route del 2001:db8:ffff::/48 dev eth1; ip -6 addr del fd00:aaaa::1/64 dev br-lan; ip netns exec c1 sh -c "ip -6 route del 2001:db8:ffff::/48; ip -6 addr del fd00:aaaa::50/64 dev veth-c1p"; true'
# xray quits for good with on_crash=block (so until section 8b): the home network is closed, c1 is not
vm 'uci set gatygo.main.on_crash=block; uci commit gatygo; for i in 1 2 3 4 5 6 7; do p=$(gatygo status | jq -r .pid); [ -n "$p" ] && kill -9 "$p"; sleep 7; done'
check "devices: xray gave up, the home network stays closed" 'gatygo status | jq -e ".running == false" >/dev/null && nft list table inet gatygo >/dev/null'
check "devices: closed, c1 still resolves and reaches the internet" \
    'ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1 && [ "$(ip netns exec c1 curl -s -o /dev/null -m 6 -w "%{http_code}" http://1.1.1.1/)" != 000 ]'
check "devices: closed, c2 gets nowhere" '! ip netns exec c2 /tmp/tmo 6 curl -s -o /dev/null -m 4 http://1.1.1.1/'
vm '/etc/init.d/gatygo start; sleep 5'
check "devices: start puts xray back" 'gatygo status | jq -e ".running == true and .crash == null" >/dev/null'
vm 'uci -q delete gatygo.@device[0]; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5
    i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
check "devices: none left, no set of them" '! nft list set inet gatygo direct_mac >/dev/null 2>&1'
expect "devices: c1 goes to xray again" "xray" "$(path c1 192.168.1.50 41004)"
vm 'ip netns del c2; ip link del veth-c2 2>/dev/null; true'

echo "== 8e. programs going direct (the gatygo app)"
# c1 has the app: the packets of its chosen programs carry DSCP 5 (here: from local ports
# 42000-42999); c2 marks the same way but is not allowed. The app talks to the CGI on the router's
# LAN address. A probe on the WAN counts packets that leave with the app's mark (the router's own
# NTP leaves with a DSCP of its own, so not "any mark").
vm 'ip netns add c2 && ip link add veth-c2 type veth peer name veth-c2p && ip link set veth-c2p netns c2 && ip link set veth-c2 master br-lan up &&
    ip netns exec c2 sh -c "ip link set lo up; ip addr add 192.168.1.51/24 dev veth-c2p; ip link set veth-c2p up; ip route add default via 192.168.1.1"
    for n in c1 c2; do ip netns exec $n nft -f - <<EOF
table ip mk { chain o { type filter hook output priority 0; policy accept; tcp sport 42000-42999 ip dscp set 5; }; }
EOF
    done
    nft add table inet gyprobe; nft add chain inet gyprobe p "{ type filter hook postrouting priority 300; policy accept; }"
    nft add rule inet gyprobe p oifname eth1 ip dscp 5 counter
    ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null; ip netns exec c2 ping -c1 -W2 192.168.1.1 >/dev/null; true'
# appc NS JSON — the command that sends the app's request JSON from netns NS
appc() { echo "ip netns exec $1 curl -s -m 8 -H 'Content-Type: application/json' --data-binary '$2' http://192.168.1.1/cgi-bin/gatygo-app"; }
expect "app: hello from the home network" "1 true 5" "$(appc c1 '{"op":"hello"}') | jsonfilter -e @.api -e @.running -e @.dscp | tr '\n' ' ' | sed 's/ \$//'"
REQ=$(vm "$(appc c1 '{"op":"request","name":"e2e box","platform":"android"}') | jsonfilter -e @.request")
check "app: the request waits on the page ($REQ)" "gatygo apps | jq -e '.requests[] | select(.id == \"$REQ\" and .ip == \"192.168.1.50\")' >/dev/null"
check "app: Allow" "ubus call gatygo apps_allow '{\"id\":\"$REQ\"}' | jq -e .ok >/dev/null"
# the JSON built first: macOS's bash 3.2 brace-expands {a,b} written inside "$( "..." )"
PB="{\"op\":\"poll\",\"request\":\"$REQ\"}"
POLL=$(vm "$(appc c1 "$PB")")
KEY=$(printf '%s' "$POLL" | jq -r '.key // empty' 2>/dev/null)
[ "${#KEY}" = 32 ] && ok "app: the device that asked gets its key" || bad "app: the device that asked gets its key (got: $POLL)"
REP="{\"op\":\"report\",\"key\":\"$KEY\",\"apps\":[\"e2e\"]}"
expect "app: a report" "ok" "$(appc c1 "$REP") | jsonfilter -e @.state"
# other programs within the minute: the page sees them at once (RAM), the flash keeps the first
REP2="{\"op\":\"report\",\"key\":\"$KEY\",\"apps\":[\"e2e2\"]}"
vm "$(appc c1 "$REP2") >/dev/null"
expect "app: the page sees the last report's programs at once" '["e2e2"] ["e2e"]' \
    'echo "$(gatygo apps | jq -c ".devices[0].apps") $(uci get gatygo_apps.$(gatygo apps | jq -r ".devices[0].id").apps)"'
expect "app: the report's answer carries gatygo's version" "$(vm 'cat /usr/lib/gatygo/version')" "$(appc c1 "$REP") | jsonfilter -e @.gatygo"
# repn NAME [KEY] — a report with a name (renamed in the app); an apostrophe as ', appc quotes with '
repn() { jq -nc --arg k "${2:-$KEY}" --arg n "$1" '{op: "report", key: $k, apps: ["e2e"], name: $n}' | sed "s/'/\\\\u0027/g"; }
# the page has a new name at once; names are data, kept as they came
for n in 'Гостиная TV' "TV 📺 \"Box\" 'one'" '<script>alert(1)</script>'; do
    expect "app: a report with the name $n" "ok" "$(appc c1 "$(repn "$n")") | jsonfilter -e @.state"
    expect "app: the page has it at once, as it came: $n" "$n" 'gatygo apps | jq -r ".devices[0].name"'
done
# a name that is not one is left out, the report is taken all the same
for n in '   ' "$(printf 'a\nb')" "$(printf 'a\342\200\250b')" "$(printf 'x\342\200\256y')"; do
    expect "app: a report with a bad name ($(printf '%s' "$n" | od -An -c | tr -s ' '))" "ok" "$(appc c1 "$(repn "$n")") | jsonfilter -e @.state"
    expect "app: the bad name left out" '<script>alert(1)</script>' 'gatygo apps | jq -r ".devices[0].name"'
done
# my rules do not apply to the programs chosen in the app: it gets none, and a blocked address opens
vm 'uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=kino.example; uci set gatygo.@rule[-1].to=proxy
    uci add gatygo block >/dev/null; uci set gatygo.@block[-1].ip=1.1.1.1; uci commit gatygo; /etc/init.d/gatygo reload'
check "app: my rules are applied" 'i=0; until gatygo rules | jq -e ".pending == false and (.rules | length) == 2" >/dev/null; do i=$((i + 1)); [ $i -lt 90 ] || exit 1; sleep 1; done'
expect "app: the report's answer has none of my rules" "[]" "$(appc c1 "$REP") | jq -c .rules"
expect "app: a block of mine is in force, c1's marked connection goes past it" "block yes" \
    'echo "$(gatygo route 1.1.1.1 | jq -r .to) $([ "$(ip netns exec c1 curl -s -o /dev/null -m 6 --local-port 42010 -w "%{http_code}" http://1.1.1.1/)" != 000 ] && echo yes)"'
vm "while uci -q delete gatygo.@rule[0]; do :; done; while uci -q delete gatygo.@block[0]; do :; done; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5; $IDLE"
expect "app: c1's marked connection goes direct" "direct" "$(path c1 192.168.1.50 42001)"
expect "app: c1's other connections go to xray" "xray" "$(path c1 192.168.1.50 41010)"
# with another MAC (its ports bonded, section 8d) the marked ones still go direct, and only they do
vm "$(mac1 02:00:00:00:02:01)"
expect "app: c1 with another MAC, its marked connection goes direct" "direct" "$(path c1 192.168.1.50 42004)"
expect "app: and its other connections go to xray" "xray" "$(path c1 192.168.1.50 41021)"
vm "$(mac1 "$MAC1")"
expect "app: c2 marks the same but is not allowed: xray" "xray" "$(path c2 192.168.1.51 42002)"
# a marked download keeps going while the VPN restarts: it never was xray's
DL=$(vm 'u=http://downloads.openwrt.org/releases/25.12.5/targets/armsr/armv8
    f=$(curl -s -m 8 $u/ | grep -o "openwrt-[^\"]*combined[^\"]*\.img\.gz" | head -n 1)
    [ -n "$f" ] || { echo "no file at $u"; exit 0; }
    # the netns has the router'"'"'s resolv.conf (127.0.0.1, its own loopback there): the address from here
    a=$(nslookup downloads.openwrt.org 127.0.0.1 2>/dev/null | awk "/^Address/ && \$NF !~ /:/ { print \$NF }" | tail -n 1)
    (ip netns exec c1 curl -s -o /dev/null -m 15 --limit-rate 200k --local-port 42500 --resolve "downloads.openwrt.org:80:$a" "$u/$f"; echo $? > /tmp/dl.rc) &
    sleep 4; /etc/init.d/gatygo restart >/dev/null 2>&1; wait; cat /tmp/dl.rc
    i=0; until gatygo status | jq -e .running >/dev/null; do i=$((i + 1)); [ $i -lt 180 ] || break; sleep 1; done')
[ "$DL" = 28 ] && ok "app: a marked download lives through a restart of the VPN" || bad "app: a marked download lives through a restart of the VPN (curl exit $DL)"
# a new address (DHCP): the report from it is enough; by its MAC the device still goes direct
vm 'ip netns exec c1 sh -c "ip addr del 192.168.1.50/24 dev veth-c1p; ip addr add 192.168.1.52/24 dev veth-c1p; ip route add default via 192.168.1.1"; ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null; true'
expect "app: a report from the new address" "ok" "$(appc c1 "$REP") | jsonfilter -e @.state"
check "app: the page sees the new address" "gatygo apps | jq -e '.devices[0].ip == \"192.168.1.52\"' >/dev/null"
# the WAN probe over one marked connection that goes direct: its packets leave without the mark
# (counted alone: while the VPN restarts there is no ruleset to clear it, and a download cut off
# above may still trail a packet or two)
check "app: the ruleset with the app's rules is back after the restart" \
    'i=0; until nft list chain inet gatygo app_dscp >/dev/null 2>&1; do i=$((i + 1)); [ $i -lt 180 ] || exit 1; sleep 1; done'
# a fresh rule, a fresh count (`nft reset counters` touches named counters only)
vm 'nft flush chain inet gyprobe p; nft add rule inet gyprobe p oifname eth1 ip dscp 5 counter'
expect "app: c1 at its new address still goes direct" "direct" "$(path c1 192.168.1.52 42003)"
expect "app: no marked packet reached the WAN" "0" "nft list chain inet gyprobe p | grep -o 'packets [0-9]*' | cut -d' ' -f2"
vm 'ip netns exec c1 sh -c "ip addr del 192.168.1.52/24 dev veth-c1p; ip addr add 192.168.1.50/24 dev veth-c1p; ip route add default via 192.168.1.1"; ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null; true'
# DNS of the chosen programs: the app marks its queries to the router, and those go to the resolver
# outside the tunnel (the counter of c1's rule), whatever the VPN does. Here every query a netns
# sends is marked while its table mkdns is there; c2 marks too but is not allowed. A reload makes
# new rules: the counts start again.
q() { echo "ip netns exec $1 /tmp/tmo 5 nslookup ${3:-downloads.openwrt.org} $2 >/dev/null 2>&1"; }
MKDNS='ip netns exec $n nft -f - <<EOF
table inet mkdns { chain o { type filter hook output priority 0; policy accept; meta nfproto ipv4 meta l4proto { tcp, udp } th dport 53 ip dscp set 5; meta nfproto ipv6 meta l4proto { tcp, udp } th dport 53 ip6 dscp set 5; }; }
EOF'
MKOFF='ip netns exec c1 nft delete table inet mkdns'
UP='i=0; until nft list chain inet gatygo app_dscp >/dev/null 2>&1 && gatygo status | jq -e .running >/dev/null; do i=$((i + 1)); [ $i -lt 180 ] || break; sleep 1; done'
Q0=$(counter dns_redirect 'ether saddr @app_mac')
check "app DNS: c1's unmarked query is answered" "$(q c1 192.168.1.1)"
Q1=$(counter dns_redirect 'ether saddr @app_mac')
[ "$Q1" = "$Q0" ] && ok "app DNS: unmarked, it stays with xray" || bad "app DNS: unmarked, it stays with xray ($Q0 -> $Q1)"
vm "for n in c1 c2; do $MKDNS
done
nft flush chain inet gyprobe p; nft add rule inet gyprobe p oifname eth1 ip dscp 5 counter"
check "app DNS: c1's marked query is answered" "$(q c1 192.168.1.1)"
Q2=$(counter dns_redirect 'ether saddr @app_mac')
[ "${Q2:-0}" -gt "${Q1:-0}" ] && ok "app DNS: by the resolver outside the tunnel ($Q1 -> $Q2)" || bad "app DNS: by the resolver outside the tunnel ($Q1 -> $Q2)"
vm "$(q c2 192.168.1.1); true"
Q3=$(counter dns_redirect 'ether saddr @app_mac')
[ "$Q3" = "$Q2" ] && ok "app DNS: c2 marks the same but is not allowed: xray" || bad "app DNS: c2 marks the same but is not allowed: xray ($Q2 -> $Q3)"
R0=$(counter dns_redirect 'redirect to')
vm "$(q c1 1.1.1.1); true"
R1=$(counter dns_redirect 'redirect to')
[ "$R1" = "$R0" ] && ok "app DNS: c1's marked query to another resolver is not taken" || bad "app DNS: c1's marked query to another resolver is not taken ($R0 -> $R1)"
expect "app DNS: the marked queries left for the WAN without the mark" "0" "nft list chain inet gyprobe p | grep -o 'packets [0-9]*' | cut -d' ' -f2"
vm 'ip -6 addr add fd00:aaaa::1/64 dev br-lan nodad; ip netns exec c1 ip -6 addr add fd00:aaaa::50/64 dev veth-c1p nodad; sleep 2'
check "app DNS: c1's marked query over IPv6 to the router is refused at once" \
    't0=$(date +%s); ip netns exec c1 /tmp/tmo 5 nslookup example.com fd00:aaaa::1 >/dev/null 2>&1 && exit 1; [ $(($(date +%s) - t0)) -lt 3 ]'
# to another resolver over IPv6 (through the router: a route of c1's own), not taken either
vm 'ip netns exec c1 ip -6 route add 2001:db8:ffff::/48 via fd00:aaaa::1'
R2=$(counter dns_redirect 'redirect to')
vm 'ip netns exec c1 /tmp/tmo 5 nslookup example.com 2001:db8:ffff::53 >/dev/null 2>&1; true'
R3=$(counter dns_redirect 'redirect to')
[ "$R3" = "$R2" ] && ok "app DNS: c1's marked query over IPv6 to another resolver is not taken" || bad "app DNS: c1's marked query over IPv6 to another resolver is not taken ($R2 -> $R3)"
vm 'ip netns exec c1 ip -6 route del 2001:db8:ffff::/48; ip -6 addr del fd00:aaaa::1/64 dev br-lan; ip netns exec c1 ip -6 addr del fd00:aaaa::50/64 dev veth-c1p; true'
# a direct resolver at home (here dnsmasq in c2), with only the app's devices to send to it
vm "ip netns exec c2 dnsmasq --port=53 --no-resolv --no-hosts --listen-address=192.168.1.51 --bind-interfaces \
        --address=/hairpin.test/192.0.2.99 -C /dev/null --pid-file=/tmp/c2dns.pid
    uci set gatygo.main.direct_dns=192.168.1.51; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5
    i=0; while gatygo updating && [ \$i -lt 90 ]; do i=\$((i + 1)); sleep 1; done; $UP"
check "app DNS: a resolver at home answers c1's marked query through the router" \
    'ip netns exec c1 /tmp/tmo 5 nslookup hairpin.test 192.168.1.1 2>/dev/null | grep -q 192.0.2.99'
vm "kill \$(cat /tmp/c2dns.pid) 2>/dev/null; rm -f /tmp/c2dns.pid; uci delete gatygo.main.direct_dns; uci commit gatygo
    /etc/init.d/gatygo reload; sleep 5; i=0; while gatygo updating && [ \$i -lt 90 ]; do i=\$((i + 1)); sleep 1; done; $UP"
# closed: the ruleset of a VPN waiting for its geo files
vm '. /usr/lib/gatygo/firewall.sh; gatygo_load_config; gatygo_fw_apply closed'
check "app DNS: closed (geo files awaited), c2's DNS is refused" \
    "nft list chain inet gatygo prerouting | grep -q 'th dport 53 counter.* jump conn_refuse' && ! $(q c2 192.168.1.1)"
Q4=$(counter dns_redirect 'ether saddr @app_mac')
check "app DNS: closed, c1's marked query is answered" "$(q c1 192.168.1.1)"
Q5=$(counter dns_redirect 'ether saddr @app_mac')
[ "${Q5:-0}" -gt "${Q4:-0}" ] && ok "app DNS: closed, by the resolver outside the tunnel ($Q4 -> $Q5)" || bad "app DNS: closed, by the resolver outside the tunnel ($Q4 -> $Q5)"
check "app DNS: closed, c1's unmarked query is refused" "$MKOFF && ! $(q c1 192.168.1.1)"
vm "n=c1; $MKDNS
. /usr/lib/gatygo/firewall.sh; gatygo_load_config; gatygo_fw_apply"
# xray quits for good with on_crash=block
vm 'for i in 1 2 3 4 5 6 7; do p=$(gatygo status | jq -r .pid); [ -n "$p" ] && kill -9 "$p"; sleep 7; done'
check "app DNS: xray gave up, the home network stays closed" 'gatygo status | jq -e ".running == false" >/dev/null && nft list table inet gatygo >/dev/null'
Q6=$(counter dns_redirect 'ether saddr @app_mac')
check "app DNS: xray gone, c1's marked query is answered" "$(q c1 192.168.1.1)"
Q7=$(counter dns_redirect 'ether saddr @app_mac')
[ "${Q7:-0}" -gt "${Q6:-0}" ] && ok "app DNS: xray gone, by the resolver outside the tunnel ($Q6 -> $Q7)" || bad "app DNS: xray gone, by the resolver outside the tunnel ($Q6 -> $Q7)"
check "app DNS: xray gone, c1's unmarked query gets no answer" "$MKOFF && ! $(q c1 192.168.1.1)"
vm "/etc/init.d/gatygo start; sleep 5; $UP"
check "app DNS: start puts xray back" 'gatygo status | jq -e ".running == true and .crash == null" >/dev/null'
SID=$(vm 'gatygo apps | jq -r ".devices[0].id"')
check "app: Forget" "ubus call gatygo apps_forget '{\"id\":\"$SID\"}' | jq -e .ok >/dev/null"
expect "app: forgotten, c1's marked connection goes to xray" "xray" "$(path c1 192.168.1.50 42004)"
expect "app: the app hears it" "forgotten" "$(appc c1 "$REP") | jsonfilter -e @.state"
check "app: none left, no set or chain of theirs" '! nft list set inet gatygo app_mac >/dev/null 2>&1 && ! nft list chain inet gatygo app_dscp >/dev/null 2>&1'
vm 'nft delete table inet gyprobe; for n in c1 c2; do ip netns exec $n nft delete table ip mk; done; ip netns exec c1 nft delete table inet mkdns 2>/dev/null; ip netns del c2; ip link del veth-c2 2>/dev/null; true'

echo "== 8b. xray quits by itself"
# procd restarts it 5 times, 5 s apart, then gives up: the instance stays, not running
vm 'for i in 1 2 3 4 5 6 7; do p=$(gatygo status | jq -r .pid); [ -n "$p" ] && kill -9 "$p"; sleep 7; done'
expect "status tells a crash from a stop" "false 137" 'gatygo status | jq -r "\"\(.running) \(.crashed)\""'
# the watcher (the service's second instance) noted it; on_crash is block
check "the moment is noted, the home network stays closed" 'gatygo status | jq -e ".crash.time > 1700000000 and .crash.direct == false" >/dev/null && nft list table inet gatygo >/dev/null'
check "closed: a LAN client gets nowhere around the VPN" '! ip netns exec c1 /tmp/tmo 6 curl -s -o /dev/null -m 4 http://1.1.1.1/'
check "the log says what happened" 'gatygo log 20 | grep -q "gatygo: .*xray quit by itself .*no internet"'
vm '/etc/init.d/gatygo start; sleep 5'
expect "start brings it back, with nothing left to show" "true null null" 'gatygo status | jq -r "\"\(.running) \(.crashed) \(.crash)\""'
# [g]: the pattern must not match the shell that runs the check
expect "one watcher, one subscriber" "1 1" 'echo $(pgrep -f "[g]atygo watch" | wc -l) $(pgrep -f "[u]bus subscribe service" | wc -l)'
# on_crash=direct: the rules and the DNS settings are taken back, the crash is still there to see
vm 'uci set gatygo.main.on_crash=direct; uci commit gatygo; for i in 1 2 3 4 5 6 7; do p=$(gatygo status | jq -r .pid); [ -n "$p" ] && kill -9 "$p"; sleep 7; done'
expect "direct: the crash is there to see" "false 137 true" 'gatygo status | jq -r "\"\(.running) \(.crashed) \(.crash.direct)\""'
check "direct: the home network is back on the regular internet" '! nft list table inet gatygo >/dev/null 2>&1 && test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)" && ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1'
vm 'uci delete gatygo.main.on_crash; uci commit gatygo; /etc/init.d/gatygo start; sleep 5'
check "start puts the tunnel back" 'gatygo status | jq -e ".running == true and .crash == null" >/dev/null && nft list table inet gatygo >/dev/null'

echo "== 8c. a relay that moved"
# Two relay servers in the VM under one name, VLESS over gRPC; the name moves from the first to the
# second. xray keeps its gRPC connection to the first for as long as it answers; the next update
# has to notice and restart xray. The name lives in dnsmasq's /tmp/hosts: /etc/hosts reaches its
# jail as a single file, and a rewritten one goes unseen until dnsmasq restarts. The servers'
# freedom allows private addresses (blocked by default for what comes in over VLESS).
scp -q "$ROOT/tests/fixtures/relay-moved.json" "$LAB_HOST:$LAB_DIR/relay-moved.json"
ssh "$LAB_HOST" "cd $LAB_DIR && nohup python3 sub_server.py 8788 relay-moved.json geo http://10.0.2.2:8788 > mock-relay.log 2>&1 &
             i=0; until curl -fs -o /dev/null localhost:8788/log; do i=\$((i + 1)); [ \$i -lt 20 ] || exit 1; sleep 0.5; done" \
    && ok "mock panel with the relay profile up" || bad "mock panel with the relay profile"
vm 'for n in 1 2; do
        ip addr add 10.99.0.$n/32 dev lo
        jq -nc --arg a 10.99.0.$n "{inbounds: [{listen: \$a, port: 8443, protocol: \"vless\", settings: {clients: [{id: \"00000000-0000-4000-8000-000000000001\"}], decryption: \"none\"},
            streamSettings: {network: \"grpc\", grpcSettings: {serviceName: \"gg\"}}}],
            outbounds: [{protocol: \"freedom\", settings: {finalRules: [{action: \"allow\"}]}}]}" > /tmp/relay$n.json
        /usr/lib/gatygo/core/xray run -c /tmp/relay$n.json </dev/null >/tmp/relay$n.log 2>&1 &
        echo $! > /tmp/relay$n.pid
    done
    echo "10.99.0.1 relay.e2e.test" > /tmp/hosts/e2e-relay; killall -HUP dnsmasq'
# a request through the tunnel (the check inbound, routed to the relay); the relay servers xray holds
THROUGH='curl -fs -o /dev/null -m 5 --socks5-hostname 127.0.0.1:10808 --proxy-user "gatygo:$(cat /etc/gatygo/check.secret)" http://10.0.2.2:8787/log'
HELD='p=$(gatygo status | jq -r .pid); netstat -tnpW | awk -v p="$p/" "\$6 == \"ESTABLISHED\" && index(\$7, p) == 1 { print \$5 }" | grep "^10\.99\.0\." | sort -u | tr "\n" " " | sed "s/ $//"'
check "both relay servers run" 'kill -0 $(cat /tmp/relay1.pid) && kill -0 $(cat /tmp/relay2.pid)'
vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8788/sub; uci commit gatygo; gatygo update >/dev/null 2>&1; sleep 5'
expect "the relay profile runs" "📍 Relay" 'gatygo status | jq -r .profile_used'
check "traffic goes through the relay" "$THROUGH"
expect "xray is on the first server" "10.99.0.1:8443" "$HELD"
R1=$(vm 'gatygo status | jq -r .pid')
vm 'echo "10.99.0.2 relay.e2e.test" > /tmp/hosts/e2e-relay; killall -HUP dnsmasq; sleep 6'
check "the name points to the second server now" 'nslookup relay.e2e.test | grep -q "^Address: 10\.99\.0\.2$"'
vm "$THROUGH"
expect "without an update xray stays on the first server (the gRPC connection is reused)" "10.99.0.1:8443" "$HELD"
vm 'gatygo update >/dev/null 2>&1; sleep 5'
R2=$(vm 'gatygo status | jq -r .pid')
[ -n "$R2" ] && [ "$R2" != "$R1" ] && ok "the update restarted xray ($R1 -> $R2)" || bad "the update restarted xray ($R1 -> $R2)"
check "the log says why" 'gatygo log 30 | grep -q "relay relay.e2e.test moved; xray is still connected to its old address 10.99.0.1:8443"'
check "traffic goes through the relay" "$THROUGH"
expect "xray is on the second server" "10.99.0.2:8443" "$HELD"
vm 'gatygo update >/dev/null 2>&1'
expect "the next update leaves it alone" "$R2" 'gatygo status | jq -r .pid'
# updates only by hand: no update comes, the hourly relay check does the same without the panel
relay_subs() { ssh "$LAB_HOST" 'curl -s localhost:8788/log' | jq '[.[] | select(.path | startswith("/sub"))] | length'; }
vm 'uci set gatygo.main.update_interval=off; uci commit gatygo; /etc/init.d/gatygo reload; sleep 5'
vm "$IDLE"; R3=$(vm 'gatygo status | jq -r .pid'); n8=$(relay_subs)
vm 'echo "10.99.0.1 relay.e2e.test" > /tmp/hosts/e2e-relay; killall -HUP dnsmasq; sleep 6'
vm "$THROUGH"
expect "off: without a check xray stays on the second server" "10.99.0.2:8443" "$HELD"
vm 'gatygo relay-check; sleep 5'
R4=$(vm 'gatygo status | jq -r .pid')
[ -n "$R4" ] && [ "$R4" != "$R3" ] && ok "off: relay-check restarted xray ($R3 -> $R4)" || bad "off: relay-check restarted xray ($R3 -> $R4)"
check "off: traffic goes through the relay" "$THROUGH"
expect "off: xray is on the first server again" "10.99.0.1:8443" "$HELD"
if [ "$(relay_subs)" = "$n8" ]; then ok "off: relay-check asked the panel nothing"; else bad "off: relay-check asked the panel nothing"; fi
vm 'gatygo relay-check'
expect "off: the next relay-check leaves it alone" "$R4" 'gatygo status | jq -r .pid'
vm 'kill $(cat /tmp/relay1.pid) $(cat /tmp/relay2.pid); ip addr del 10.99.0.1/32 dev lo; ip addr del 10.99.0.2/32 dev lo
    rm -f /tmp/hosts/e2e-relay /tmp/relay*; killall -HUP dnsmasq
    uci set gatygo.main.update_interval=""; uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub; uci commit gatygo; gatygo update >/dev/null 2>&1; sleep 5'
expect "back on the main fixture" "📍 Bravo" 'gatygo status | jq -r .profile_used'

echo "== 8f. a port forward from outside"
# A peer outside (netns w1 behind veth-w: 203.0.113.2, and 2001:db8:ffff::2 over IPv6) reaches
# c1's web server on port 8080. Over IPv4 through the router's port 8080: a DNAT as fw4 makes for a
# port forward or UPnP. fw4 lets the new connections in, and the neighbour discovery on veth-w
# (rules by hand, gone with the clean-up: veth-w is in no zone of fw4's).
# The peer's address is not a reserved one: an answer to one leaves prerouting anyway. c1's
# answers are the WAN's (the rules' counters), its own connections still go to xray.
vm 'mkdir -p /tmp/pf && echo pong > /tmp/pf/x
    ip netns add w1 && ip link add veth-w type veth peer name veth-wp && ip link set veth-wp netns w1
    ip addr add 203.0.113.1/24 dev veth-w; ip -6 addr add 2001:db8:ffff::1/64 dev veth-w nodad; ip link set veth-w up
    ip netns exec w1 sh -c "ip link set lo up; ip addr add 203.0.113.2/24 dev veth-wp; ip -6 addr add 2001:db8:ffff::2/64 dev veth-wp nodad
        ip link set veth-wp up; ip route add default via 203.0.113.1; ip -6 route add default via 2001:db8:ffff::1"
    ip -6 addr add fd00:aaaa::1/64 dev br-lan nodad
    ip netns exec c1 sh -c "ip -6 addr add fd00:aaaa::50/64 dev veth-c1p nodad; ip -6 route add 2001:db8:ffff::/48 via fd00:aaaa::1"
    nft add table ip gypf; nft add chain ip gypf pre "{ type nat hook prerouting priority dstnat; policy accept; }"
    nft add rule ip gypf pre iifname veth-w tcp dport 8080 dnat to 192.168.1.50:8080
    nft insert rule inet fw4 forward iifname veth-w accept; nft insert rule inet fw4 input iifname veth-w accept; sleep 2
    # c1 speaks first: the lab bridge may not pass a neighbour solicitation from the router
    ip netns exec c1 ping -6 -c1 -W2 -I fd00:aaaa::50 fd00:aaaa::1 >/dev/null
    ip netns exec c1 uhttpd -f -p 192.168.1.50:8080 -p "[fd00:aaaa::50]:8080" -h /tmp/pf </dev/null >/dev/null 2>&1 &
    echo $! > /tmp/pf.pid; sleep 1'
P0=$(counter prerouting 'ct direction reply ct status dnat')
expect "port forward: the peer outside gets c1's answer" "pong" 'ip netns exec w1 curl -s -m 6 http://203.0.113.1:8080/x'
P1=$(counter prerouting 'ct direction reply ct status dnat')
[ "${P1:-0}" -gt "${P0:-0}" ] && ok "port forward: c1's answers leave before tproxy ($P0 -> $P1)" || bad "port forward: c1's answers leave before tproxy ($P0 -> $P1)"
expect "port forward: c1's own connections still go to xray" "xray" "$(path c1 192.168.1.50 41020)"
# the closed ruleset (the VPN waits for its geo files): the forward still answers
vm '. /usr/lib/gatygo/firewall.sh; gatygo_load_config; gatygo_fw_apply closed'
expect "port forward: closed, the peer outside still gets the answer" "pong" 'ip netns exec w1 curl -s -m 6 http://203.0.113.1:8080/x'
vm '. /usr/lib/gatygo/firewall.sh; gatygo_load_config; gatygo_fw_apply'
# IPv6: no NAT, the IPv6 block (ipv6_block=1, the default) lets the answers through
V0=$(counter forward6 'ct direction reply')
expect "port forward: over IPv6 the peer outside gets c1's answer" "pong" 'ip netns exec w1 curl -s -m 6 -g "http://[fd00:aaaa::50]:8080/x"'
V1=$(counter forward6 'ct direction reply')
[ "${V1:-0}" -gt "${V0:-0}" ] && ok "port forward: c1's answers pass the IPv6 block ($V0 -> $V1)" || bad "port forward: c1's answers pass the IPv6 block ($V0 -> $V1)"
B0=$(counter forward6 'ip6 daddr !=')
vm 'ip netns exec c1 /tmp/tmo 4 curl -s -o /dev/null -m 3 -g "http://[2001:db8:ffff::2]:9/"; true'
B1=$(counter forward6 'ip6 daddr !=')
[ "${B1:-0}" -gt "${B0:-0}" ] && ok "port forward: c1's own IPv6 is still blocked ($B0 -> $B1)" || bad "port forward: c1's own IPv6 is still blocked ($B0 -> $B1)"
vm 'kill $(cat /tmp/pf.pid) 2>/dev/null; rm -rf /tmp/pf /tmp/pf.pid; nft delete table ip gypf
    for c in forward input; do for h in $(nft -a list chain inet fw4 $c | sed -n "s/.*veth-w.* # handle \([0-9]*\)$/\1/p"); do nft delete rule inet fw4 $c handle $h; done; done
    ip netns exec c1 sh -c "ip -6 route del 2001:db8:ffff::/48; ip -6 addr del fd00:aaaa::50/64 dev veth-c1p"; ip -6 addr del fd00:aaaa::1/64 dev br-lan
    ip netns del w1; ip link del veth-w 2>/dev/null; true'
check "port forward: nothing of the test left in fw4" '! nft list table inet fw4 | grep -q veth-w'

echo "== 9. stop cleans up"
vm '/etc/init.d/gatygo stop; sleep 2'
expect "the watcher goes with the service" "0 0" 'echo $(pgrep -f "[g]atygo watch" | wc -l) $(pgrep -f "[u]bus subscribe service" | wc -l)'
expect "a stop is not a crash" "false null" 'gatygo status | jq -r "\"\(.running) \(.crashed)\""'
check "table removed" '! nft list table inet gatygo >/dev/null 2>&1'
check "policy rule removed" '! ip rule | grep -q "fwmark 0x1"'
check "cron line removed" '! grep -q "# gatygo$" /etc/crontabs/root'
check "dnsmasq restored" 'test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)" && ! test -e /etc/gatygo/dnsmasq.backup'
# dnsmasq restarts with its own servers back: on a slow router (the TCG lab) it answers ~5 s later
check "LAN client resolves via the router again" 'i=0; until ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1; do i=$((i + 1)); [ $i -lt 15 ] || exit 1; sleep 1; done'
# Save & Apply (reload_config is what LuCI runs) with the VPN stopped by hand: the subscription is
# downloaded with the new settings, the VPN stays off
n0=$(subs)
vm 'uci set gatygo.main.update_interval=6; uci commit gatygo; reload_config; sleep 12'
if [ "$(subs)" -gt "$n0" ]; then ok "settings applied while stopped refresh the subscription"; else bad "settings applied while stopped refresh the subscription"; fi
expect "and the VPN stays off" "false" 'gatygo status | jq -r .running'
check "with nothing of the tunnel back" '! nft list table inet gatygo >/dev/null 2>&1 && test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)"'
# nor does autostart, switched off and on again: it decides about a boot (section 10b)
vm 'uci set gatygo.main.update_interval=""; uci set gatygo.main.enabled=0; uci commit gatygo; reload_config; sleep 4; uci set gatygo.main.enabled=1; uci commit gatygo; reload_config; sleep 8'
expect "autostart switched on does not start it either" "false true" 'gatygo status | jq -r "\"\(.running) \(.enabled)\""'

echo "== 9a. a package upgrade keeps a VPN stopped by hand stopped"
# what apk runs after an upgrade: the package's own post-upgrade script (PKG_UPGRADE=1, then
# default_postinst, which skips `enable` but always calls `start`)
UPGRADE='rm -rf /tmp/s; mkdir -p /tmp/s && tar -xzf /lib/apk/db/scripts.tar.gz -C /tmp/s && sh /tmp/s/gatygo-*.post-upgrade >/dev/null 2>&1; rm -rf /tmp/s; sleep 3'
vm "$UPGRADE"
expect "stopped by hand, still stopped after the upgrade" "false" 'gatygo status | jq -r .running'
check "nothing of the tunnel back" '! nft list table inet gatygo >/dev/null 2>&1 && test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)"'
check "still marked as stopped by hand" 'test -e /var/run/gatygo/stopped'
# the Start button (setInitAction start, no PKG_UPGRADE) starts it as always
check "Start still starts it" '/etc/init.d/gatygo start && sleep 5 && gatygo status | jq -e .running >/dev/null'
P3=$(vm 'gatygo status | jq -r .pid')
vm "$UPGRADE"
expect "a running VPN keeps its process over an upgrade" "$P3" 'gatygo status | jq -r .pid'
vm '/etc/init.d/gatygo stop; sleep 2'

echo "== 9b. delete the subscription"
vm 'uci -q get gatygo.main.hwid > /tmp/hwid.pre'
# on a stopped VPN (section 9a left it stopped): nothing of the tunnel to undo, the rest the same
check "forget on a stopped VPN" 'gatygo forget'
check "state gone, the dir kept" 'test -d /etc/gatygo && test -z "$(ls -A /etc/gatygo)"'
expect "not configured, not enabled" "false false" 'gatygo status | jq -r "\"\(.configured) \(.enabled)\""'
check "forget again is a no-op" 'gatygo forget'
# connect again, then delete while it runs
check "connect again" 'gatygo connect http://10.0.2.2:8787/sub && sleep 5'
expect "running again" "true" 'gatygo status | jq -r .running'
# the user's own settings, a rule and a device: none of them is the provider's
vm "uci set gatygo.main.loglevel=info; uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=example.org; uci set gatygo.@rule[-1].to=direct
    uci add gatygo device >/dev/null; uci set gatygo.@device[-1].mac=$MAC1; uci commit gatygo"
check "forget on a running VPN" 'gatygo forget'
check "state gone, the run dir says stopped" 'test -z "$(ls -A /etc/gatygo)" && test "$(ls -A /var/run/gatygo)" = stopped'
expect "xray stopped" "false" 'gatygo status | jq -r .running'
check "table removed" '! nft list table inet gatygo >/dev/null 2>&1'
check "cron line removed" '! grep -q "# gatygo$" /etc/crontabs/root'
check "dnsmasq restored" 'test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)" && ! uci -q get dhcp.@dnsmasq[0].server | grep -q "127.0.0.1#5353"'
check "LAN client resolves via the router" 'i=0; until ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1; do i=$((i + 1)); [ $i -lt 15 ] || exit 1; sleep 1; done'
check "gatygo's geo files gone" '! test -e /usr/share/xray/geosite.dat && ! test -e /usr/share/xray/geoip.dat'
check "the xray core stays" 'test -x /usr/lib/gatygo/core/xray'
check "the boot link stays, as after an install" 'test -e /etc/rc.d/S95gatygo'
expect "the link and the country gone, autostart off, the user's settings kept" "0 - - info" 'echo "$(uci -q get gatygo.main.enabled) $(uci -q get gatygo.main.sub_url || echo -) $(uci -q get gatygo.main.profile || echo -) $(uci -q get gatygo.main.loglevel)"'
check "the rule and the device stay" "test \"\$(uci -q get gatygo.@rule[0].domain)\" = example.org && test \"\$(uci -q get gatygo.@device[0].mac)\" = $MAC1"
check "the device ID kept" 'test "$(uci -q get gatygo.main.hwid)" = "$(cat /tmp/hwid.pre)"'
# and a new link connects at once (section 10 goes on from a running VPN)
check "connect after a delete" 'gatygo connect http://10.0.2.2:8787/sub && sleep 5'
expect "running after the reconnect" "true" 'gatygo status | jq -r .running'
check "after the reconnect the rule works without typing it again" 'gatygo rules | jq -e ".rules | map(select(.domain == \"example.org\")) | length == 1" >/dev/null'
check "and the device goes direct" "nft list set inet gatygo direct_mac | grep -q '$MAC1'"
echo "== 9c. backup and restore"
UPD='i=0; sleep 2; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
vm "$UPD; ubus -S call gatygo backup > /tmp/backup.json"
check "the backup holds the link, the rule and the device" "jq -e '.main.sub_url == \"http://10.0.2.2:8787/sub\" and .rules[0].domain == \"example.org\" and .devices[0].mac == \"$MAC1\"' /tmp/backup.json"
check "but not the device ID" '! grep -q "$(uci -q get gatygo.main.hwid)" /tmp/backup.json'
S9='uci show gatygo; uci -q show gatygo_apps'
vm "($S9) > /tmp/settings.pre"
# the same router: other settings meanwhile, put back through the page's call
vm 'uci set gatygo.main.loglevel=error; uci set gatygo.@rule[0].domain=changed.example; uci -q delete gatygo.@device[0]
    uci add gatygo block >/dev/null; uci set gatygo.@block[-1].domain=blocked.example; uci commit gatygo; gatygo apply >/dev/null 2>&1'
expect "restore through the page" '{"result":"ok"}' 'jq -c "{data: tojson}" /tmp/backup.json > /tmp/restore.arg; ubus -S call gatygo restore "$(cat /tmp/restore.arg)"'
vm 'i=0; until gatygo rules | jq -e ".pending == false and .rules[0].domain == \"example.org\"" >/dev/null 2>&1; do i=$((i + 1)); [ $i -lt 60 ] || break; sleep 1; done'"; $UPD"
expect "the settings as they were" "same" "($S9) | sort > /tmp/settings.post; sort /tmp/settings.pre | cmp -s - /tmp/settings.post && echo same"
expect "the rule works again, the block is gone, the VPN runs" "example.org 1 true" 'echo "$(gatygo rules | jq -r "\"\(.rules[0].domain) \(.rules | length)\"") $(gatygo status | jq -r .running)"'
check "the device goes direct again" "nft list set inet gatygo direct_mac | grep -q '$MAC1'"
check "a file that is no backup is refused" 'test "$(ubus -S call gatygo restore "{\"data\":\"{}\"}")" = "{\"result\":\"not_backup\"}" && gatygo status | jq -e .running'
# a new router: nothing of gatygo's settings, another device ID (the restore's restart may have an update
# under way: forget turns back then)
vm 'i=0; until gatygo forget 2>/dev/null || [ $i -ge 30 ]; do i=$((i + 1)); sleep 1; done; cp /usr/lib/gatygo/defaults.config /etc/config/gatygo; uci set gatygo.main.hwid=00112233445566778899aabbccddeeff; uci commit gatygo'
check "restore on a new router" 'gatygo restore /tmp/backup.json'
vm "$UPD; sleep 3"
expect "the VPN runs with the backup's subscription" "true ok" 'gatygo status | jq -r "\"\(.running) \(.last_update.result)\""'
expect "the rule and the device came along" "example.org 1" 'echo "$(gatygo rules | jq -r ".rules[0].domain") $(uci show gatygo | grep -c "=device$")"'
expect "the device ID is the new router's own" "00112233445566778899aabbccddeeff" 'uci -q get gatygo.main.hwid'
vm 'uci set gatygo.main.hwid="$(cat /tmp/hwid.pre)"; uci commit gatygo; rm -f /tmp/backup.json /tmp/restore.arg /tmp/settings.pre /tmp/settings.post'
# put back for section 10 without a reload: its download would still run when section 10 starts
vm 'uci -q delete gatygo.@rule[0]; uci -q delete gatygo.@device[0]; uci set gatygo.main.loglevel=warning; uci commit gatygo'

echo "== 9d. a list of links, and keys of live servers"
vm 'gatygo forget; gatygo connect http://10.0.2.2:8787/sub-links'; vm "$UPD"
expect "a list of links: a profile for every server" "true ok 📍 Alpha,Bravo,Charlie" 'gatygo status | jq -r "\"\(.running) \(.last_update.result) \([.profiles[].remarks] | join(\",\"))\""'
expect "a hysteria2 server is looked up outside the tunnel" "1" "$(sel Charlie)"'; uci get dhcp.@dnsmasq[0].server | grep -o "/relay-3.example.com/" | wc -l'
# a server of every kind on the router itself, the same core; what goes through one is in its access log
vm 'mkdir -p /tmp/srv && cd /tmp/srv && X=/usr/lib/gatygo/core/xray && $X tls cert --domain=srv.example --name=srv.example > c.json &&
    jq "{log: {loglevel: \"warning\", access: \"/tmp/srv/access.log\"}, outbounds: [{tag: \"out\", protocol: \"freedom\"}], inbounds: [
        {tag: \"in-vless\", listen: \"192.168.1.1\", port: 18080, protocol: \"vless\", settings: {decryption: \"none\", clients: [{id: \"11111111-2222-4333-8444-555555555555\"}]}, streamSettings: {network: \"ws\", wsSettings: {path: \"/w\"}}},
        {tag: \"in-vmess\", listen: \"192.168.1.1\", port: 18081, protocol: \"vmess\", settings: {clients: [{id: \"11111111-2222-4333-8444-555555555555\"}]}, streamSettings: {network: \"ws\", wsSettings: {path: \"/v\"}}},
        {tag: \"in-ss\", listen: \"192.168.1.1\", port: 18082, protocol: \"shadowsocks\", settings: {method: \"chacha20-ietf-poly1305\", password: \"p@ss\", network: \"tcp,udp\"}},
        {tag: \"in-ss22\", listen: \"192.168.1.1\", port: 18083, protocol: \"shadowsocks\", settings: {method: \"2022-blake3-aes-128-gcm\", password: \"MTIzNDU2Nzg5MDEyMzQ1Ng==\", network: \"tcp,udp\"}},
        {tag: \"in-trojan\", listen: \"192.168.1.1\", port: 18084, protocol: \"trojan\", settings: {clients: [{password: \"p@ss\"}]}, streamSettings: {network: \"tcp\", security: \"tls\", tlsSettings: {certificates: [.]}}},
        {tag: \"in-hy2\", listen: \"192.168.1.1\", port: 18443, protocol: \"hysteria\", settings: {version: 2, clients: [{auth: \"p@ss\"}]},
         streamSettings: {network: \"hysteria\", security: \"tls\", tlsSettings: {alpn: [\"h3\"], certificates: [.]}, hysteriaSettings: {version: 2, auth: \"p@ss\"},
           finalmask: {udp: [{type: \"salamander\", settings: {password: \"obfs\"}}]}}}]}" c.json > s.json &&
    jq -r ".certificate | join(\"\n\")" c.json > c.pem && $X tls hash --cert c.pem > hash.txt
    ($X run -c s.json > s.log 2>&1 &)'
# through KEY SERVER_TAG — connect with KEY, then ask for a site through the tunnel
through() {
    vm "gatygo forget; gatygo connect '$1'"; vm "$UPD; sleep 2; : > /tmp/srv/access.log"
    check "$2: a site opens" 'printf "proxy-user = \"gatygo:%s\"\n" "$(cat /etc/gatygo/check.secret)" | curl -K - -s -o /dev/null -m 15 --socks5-hostname 127.0.0.1:10808 http://downloads.openwrt.org/'
    check "$2: through that server" "grep -q 'downloads.openwrt.org.*\[$2' /tmp/srv/access.log"
}
through 'vless://11111111-2222-4333-8444-555555555555@192.168.1.1:18080?type=ws&path=%2Fw#My server' in-vless
expect "a key: its name is the profile" "My server" 'gatygo status | jq -r .profile_used'
expect "LAN DNS goes through it" "1" 'nslookup openwrt.org 127.0.0.1 >/dev/null 2>&1; grep -c "1.1.1.1:443" /tmp/srv/access.log | sed "s/[1-9][0-9]*/1/"'
PIN=$(vm 'grep -oE "[0-9a-f]{64}" /tmp/srv/hash.txt | head -n 1')
through "hysteria2://p%40ss@192.168.1.1:18443/?sni=srv.example&obfs=salamander&obfs-password=obfs&insecure=1&pinSHA256=$PIN#Hy" in-hy2
through "trojan://p%40ss@192.168.1.1:18084?sni=srv.example&allowInsecure=1&pcs=$PIN#Tr" in-trojan
through "ss://$(printf 'chacha20-ietf-poly1305:p@ss' | base64)@192.168.1.1:18082#Ss" in-ss
through 'ss://2022-blake3-aes-128-gcm:MTIzNDU2Nzg5MDEyMzQ1Ng%3D%3D@192.168.1.1:18083#Ss22' in-ss22
through "vmess://$(printf '{"v":"2","ps":"Vm","add":"192.168.1.1","port":"18081","id":"11111111-2222-4333-8444-555555555555","aid":"0","scy":"auto","net":"ws","type":"none","host":"","path":"/v","tls":""}' | base64 | tr -d '\n')" in-vmess
expect "a vmess key: the name inside it is the profile" "Vm" 'gatygo status | jq -r .profile_used'
expect "connect with another key while the VPN runs: used at once" "Ss" "gatygo connect 'ss://$(printf 'chacha20-ietf-poly1305:p@ss' | base64)@192.168.1.1:18082#Ss' >/dev/null 2>&1; gatygo status | jq -r .profile_used"
check "no key in the log" '! logread | grep -E "gatygo|xray" | grep -qE "p%40ss|p@ss|11111111-2222"'
vm 'kill $(pgrep -f "[r]un -c s.json") 2>/dev/null; rm -rf /tmp/srv; gatygo forget; gatygo connect http://10.0.2.2:8787/sub'; vm "$UPD"

echo "== 9e. routing: the lists of an author, the provider's record"
# A list of two links with the same live server on the router itself: the names of the tunnel are
# asked through it, a site known by its address alone (geoip) needs that. Nothing is downloaded by
# itself (update_interval off): every update here is asked for, or is the one a new author wants.
K='vless://11111111-2222-4333-8444-555555555555@192.168.1.1:18080?type=ws&path=%2Fw'
printf '%s#One\n%s#Two\n' "$K" "$K" | ssh "$LAB_HOST" "cat > $LAB_DIR/geo/sub.body; : > $LAB_DIR/geo/sub.headers"
vm 'gatygo forget; uci set gatygo.main.update_interval=off; uci commit gatygo; gatygo connect http://10.0.2.2:8787/sub-file'
vm 'mkdir -p /tmp/rt; cat > /tmp/rt/s.json <<EOF
{"log": {"loglevel": "warning", "access": "/tmp/rt/access.log"}, "outbounds": [{"tag": "out", "protocol": "freedom"}],
 "inbounds": [{"tag": "in", "listen": "192.168.1.1", "port": 18080, "protocol": "vless", "settings": {"decryption": "none", "clients": [{"id": "11111111-2222-4333-8444-555555555555"}]},
  "streamSettings": {"network": "ws", "wsSettings": {"path": "/w"}}}]}
EOF
    (/usr/lib/gatygo/core/xray run -c /tmp/rt/s.json </dev/null >/tmp/rt/s.log 2>&1 &)
    # the address of a record is never one of the home network: the mock has a name here
    echo "10.0.2.2 lists.e2e.test" > /tmp/hosts/e2e-lists; killall -HUP dnsmasq'
# settled SECS — wait until the config is made with the saved routing and rules, no update runs and
# xray answers; twice: a reload starts its update after the config is in
settled() {
    local w="i=0; until gatygo routing | jq -e '.pending == false' >/dev/null && gatygo rules | jq -e '.api and .pending == false' >/dev/null; do i=\$((i + 1)); [ \$i -lt $1 ] || exit 1; sleep 1; done"
    echo "$w; sleep 3; $w; nslookup openwrt.org 127.0.0.1 >/dev/null 2>&1; true"
}
# choice SOURCE REST [DIRECTION=CATEGORY...] — the uci commands that write the section as the page does
choice() {
    local s="uci -q delete gatygo.routing; uci set gatygo.routing=routing; uci set gatygo.routing.source=$1; uci set gatygo.routing.rest=$2" a
    shift 2
    for a; do s="$s; uci add_list gatygo.routing.$a"; done
    echo "$s"
}
SAVE='uci commit gatygo; reload_config; sleep 2'
# the categories in the installed config, by where they go and in their order, and the rest
CATS='jq -c "[.routing.rules[] | select((.domain // .ip // [\"\"])[0] | startswith(\"geo\")) | [.outboundTag] + (.domain // .ip)] + [[.routing.rules[-1].outboundTag]]" /etc/gatygo/xray.json'
STATE='gatygo routing | jq -r "\"\(.mode) \(.source) \(.rest) \(.files.where) \(.saved) \(.pending)\""'
to() { expect "routing: $1 goes: $2${3:+ ($3)}" "$2" "gatygo route $1 | jq -r .to"; }
check "routing: a list of links without routing runs" "$(settled 90)"
expect "routing: it is the user's to choose, nothing is chosen" "own null proxy null false false" "$STATE"
vm 'cp /etc/gatygo/xray.json /tmp/rt/plain.json'
expect "routing lists: an unknown author is an error in JSON" "error unknown_source" 'ubus -S call gatygo routing_lists "{\"source\":\"nobody\"}" | jq -r "\"\(.state) \(.code)\""'
expect "routing lists: asked for, they are downloaded" "downloading" 'ubus -S call gatygo routing_lists "{\"source\":\"roscomvpn\"}" | jq -r .state'
check "routing lists: ready, every category with its count" 'i=0
    while ubus -S call gatygo routing_lists "{\"source\":\"roscomvpn\"}" > /tmp/rt/lists.json; [ "$(jq -r .state /tmp/rt/lists.json)" = downloading ]; do i=$((i + 1)); [ $i -lt 120 ] || exit 1; sleep 1; done
    jq -e ".state == \"ready\" and (.categories | all(.count > 0)) and ([\"geosite:win-spy\", \"geosite:youtube\", \"geosite:whitelist\", \"geoip:direct\"] - [.categories[].name]) == []" /tmp/rt/lists.json'
expect "routing find: a site, in the lists that wait" true 'ubus -S call gatygo routing_find "{\"source\":\"roscomvpn\",\"text\":\"www.youtube.com\"}" | jq ".categories | index(\"geosite:youtube\") != null"'
expect "routing find: an address" true 'ubus -S call gatygo routing_find "{\"source\":\"roscomvpn\",\"text\":\"77.88.8.8\"}" | jq ".categories | index(\"geoip:direct\") != null"'
# the recommended set
check "routing: RoscomVPN's set comes into force" "$(choice roscomvpn proxy block=geosite:win-spy block=geosite:category-ads proxy=geosite:youtube proxy=geosite:telegram direct=geosite:category-ru direct=geosite:whitelist direct=geoip:direct); $SAVE; $(settled 120)"
expect "routing: its small files are on the flash" "own roscomvpn proxy flash false false" "$STATE"
check "routing: they are in place, none waits in RAM" 'cd /usr/share/xray && for f in geosite.dat geoip.dat; do [ -s $f ] && [ ! -L $f ] || exit 1; done; ! test -e /var/run/gatygo/geo-lists'
expect "routing: block, tunnel, direct, the rest" '[["block","geosite:win-spy","geosite:category-ads"],["proxy","geosite:youtube","geosite:telegram"],["direct","geosite:category-ru","geosite:whitelist"],["direct","geoip:direct"],["proxy"]]' "$CATS"
to adnxs.com block win-spy
to ad.mail.ru block "category-ads, over the whitelist that has mail.ru"
to youtube.com proxy
to gosuslugi.ru direct
to ya.ru direct
# (not sberbank.ru itself: geoip:direct leaves its one address out, 84.252.149.206, 2026-12-28)
to online.sberbank.ru direct "by its address alone"
to 77.88.8.8 direct "an address of geoip:direct"
to example.com proxy "the rest"
# what the server got: the check inbound goes by the same rules as the LAN
expect "routing: a tunnel site is asked of the server, a direct one is not" "youtube.com" ': > /tmp/rt/access.log
    for d in youtube.com gosuslugi.ru; do printf "proxy-user = \"gatygo:%s\"\n" "$(cat /etc/gatygo/check.secret)" | curl -K - -s -o /dev/null -m 8 --socks5-hostname 127.0.0.1:10808 http://$d/; done
    grep -oE "youtube\.com|gosuslugi\.ru" /tmp/rt/access.log | sort -u'
# a category over my rule, my rule over the rest; the direct resolver is a dnsmasq at home (as in
# 8d) with an answer of its own for a direct name and for a tunnel one (no test network: the router's
# dnsmasq drops those).
# rutube.ru is in geosite:whitelist, and nothing before asks for it.
# The ping: the router still has the MAC of the c2 of before for this address, and would ask past this one
vm 'ip netns add c2 && ip link add veth-c2 type veth peer name veth-c2p && ip link set veth-c2p netns c2 && ip link set veth-c2 master br-lan up &&
    ip netns exec c2 sh -c "ip link set lo up; ip addr add 192.168.1.51/24 dev veth-c2p; ip link set veth-c2p up; ip route add default via 192.168.1.1"
    ip netns exec c2 ping -c 1 -W 3 192.168.1.1 >/dev/null 2>&1 || true
    ip netns exec c2 dnsmasq --port=53 --no-resolv --no-hosts --listen-address=192.168.1.51 --bind-interfaces \
        --address=/rutube.ru/198.18.0.77 --address=/telegram.org/198.18.0.77 -C /dev/null --pid-file=/tmp/c2dns.pid'
check "routing: my rules and a direct resolver are applied" "uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=ya.ru; uci set gatygo.@rule[-1].to=proxy; uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=example.com; uci set gatygo.@rule[-1].to=direct; uci set gatygo.main.direct_dns=192.168.1.51; $SAVE; $(settled 90)"
expect "routing: a direct category wins over my rule, my rule over the rest" "direct direct provider_direct works" 'echo "$(gatygo route ya.ru | jq -r .to) $(gatygo route example.com | jq -r .to) $(gatygo rules | jq -r "[.rules[].status] | join(\" \")")"'
expect "routing: a direct name is asked of the direct resolver, a tunnel one is not" "yes no" 'echo $(for d in rutube.ru telegram.org; do nslookup $d 127.0.0.1 2>/dev/null | grep -qF 198.18.0.77 && echo yes || echo no; done)'
vm 'uci -q delete gatygo.@rule[0]; uci -q delete gatygo.@rule[0]; uci -q delete gatygo.main.direct_dns; kill $(cat /tmp/c2dns.pid) 2>/dev/null; rm -f /tmp/c2dns.pid; ip netns del c2; ip link del veth-c2 2>/dev/null; true'
# 28 MB, in RAM; a reboot loses them (here: by hand, the service started again)
RAM='gatygo routing | jq -r "\"\(.source) \(.files.where) \(.files.size > 10000000) \(.missing | length)\""; ls -l /usr/share/xray/geosite.dat /usr/share/xray/geoip.dat | grep -c " -> /var/run/gatygo/geo/"'
check "routing: a category of Loyalsoldier's comes into force" "$(choice loyalsoldier proxy direct=geosite:category-gov-ru); $SAVE; $(settled 300)"
expect "routing: his files are in RAM, the flash links to them" "loyalsoldier ram true 0 2" "echo \$($RAM)"
vm '/etc/init.d/gatygo stop; rm -rf /var/run/gatygo/geo; /etc/init.d/gatygo start'
check "routing: the RAM lost, the files come again and the VPN starts" "$(settled 300)"
expect "routing: with the same choice" "loyalsoldier ram true 0 2" "echo \$($RAM)"
to gosuslugi.ru direct
# another author while GitHub cannot be reached
vm 'echo "127.0.0.1 github.com" > /tmp/hosts/e2e-github; killall -HUP dnsmasq'
vm "$(choice allow-domains direct proxy=geosite:russia-inside); $SAVE"'
    i=0; until [ "$(gatygo status | jq -r .last_update.code)" = lists_pending ]; do i=$((i + 1)); [ $i -lt 120 ] || break; sleep 1; done
    i=0; while gatygo updating && [ $i -lt 90 ]; do i=$((i + 1)); sleep 1; done'
expect "routing: an author out of reach: the update says so, the choice waits" "warning lists_pending allow-domains true" 'echo "$(gatygo status | jq -r "\"\(.last_update.result) \(.last_update.code)\"") $(gatygo routing | jq -r "\"\(.source) \(.pending)\"")"'
expect "routing: and the one of before stays in force" '[["direct","geosite:category-gov-ru"],["proxy"]]' "$CATS"
expect "routing: a switch of the country works meanwhile" "ok applied Two true" "$(sel Two)"'; gatygo status | jq -r "\"\(.last_select.result) \(.last_select.code) \(.profile_used) \(.running)\""'
vm 'rm -f /tmp/hosts/e2e-github; killall -HUP dnsmasq; sleep 2; gatygo update >/dev/null 2>&1'
check "routing: GitHub is back, the next update brings the lists" "$(settled 90)"
expect "routing: allow-domains in force" "own allow-domains direct flash false false" "$STATE"
check "routing: it has no geoip.dat, and nothing is left in RAM" 'test -s /usr/share/xray/geosite.dat && ! test -e /usr/share/xray/geoip.dat && ! test -L /usr/share/xray/geoip.dat && test -z "$(ls -A /var/run/gatygo/geo 2>/dev/null)"'
to youtube.com proxy
to example.com direct "the rest"
# the provider sends a record in the apps' flat form, with the fixture's lists (tools/gen-geodat.py)
printf 'routing: happ://routing/add/%s\n' "$(printf '%s' '{"Name":"e2e","GlobalProxy":"true","DomainStrategy":"AsIs","Geositeurl":"http://lists.e2e.test:8787/geo/geosite.dat","Geoipurl":"http://lists.e2e.test:8787/geo/geoip.dat","BlockSites":["geosite:ads"],"ProxySites":["geosite:streaming"],"DirectSites":["geosite:local"]}' | base64 | tr -d '\n')" \
    | ssh "$LAB_HOST" "cat > $LAB_DIR/geo/sub.headers"
vm 'gatygo update >/dev/null 2>&1'
check "routing: the provider's record comes into force" "$(settled 60)"
expect "routing: the provider's, the user's choice is kept" "provider null proxy flash true false" "$STATE"
expect "routing: its groups are shown" '{"block":[{"kind":"site","name":"ads"}],"proxy":[{"kind":"site","name":"streaming"}],"direct":[{"kind":"site","name":"local"}]}' 'ubus -S call gatygo routing | jq -c .groups'
to ads.example.com block "the provider's"
to example.org direct "the provider's"
to example.com proxy "the provider's rest, not the user's"
ssh "$LAB_HOST" ": > $LAB_DIR/geo/sub.headers"
vm 'gatygo update >/dev/null 2>&1'
check "routing: the record gone, an update" "$(settled 90)"
expect "routing: the user's choice acts again" "own allow-domains direct flash false false" "$STATE"
to example.com direct
# a backup, no lists, the backup back
expect "routing: the backup has the choice" '{"source":"allow-domains","rest":"direct","block":[],"proxy":["geosite:russia-inside"],"direct":[]}' 'gatygo backup > /tmp/rt/backup.json; jq -c .routing /tmp/rt/backup.json'
check "routing: no lists" "uci delete gatygo.routing; $SAVE; $(settled 90)"
expect "routing: nothing is chosen, no files" "own null proxy null false false" "$STATE"
check "routing: no lists: neither files nor a trace of them" 'test -z "$(ls /usr/share/xray/geosite.dat /usr/share/xray/geoip.dat /var/run/gatygo/geo/* /etc/gatygo/geo-source.env /etc/gatygo/routing.json 2>/dev/null)"'
check "routing: no lists: the config is what it was without routing" 'cmp -s /tmp/rt/plain.json /etc/gatygo/xray.json'
check "routing: restore brings the choice back" "gatygo restore /tmp/rt/backup.json || exit 1; $(settled 90)"
expect "routing: in force" 'own allow-domains direct flash false false [["proxy","geosite:russia-inside"],["direct"]]' "echo \"\$($STATE) \$($CATS)\""
# as section 9d left it
vm 'kill $(pgrep -f "[r]un -c /tmp/rt/s.json") 2>/dev/null; rm -rf /tmp/rt /tmp/hosts/e2e-lists /tmp/hosts/e2e-github; killall -HUP dnsmasq
    gatygo forget; uci -q delete gatygo.routing; uci set gatygo.main.update_interval=""; uci commit gatygo; gatygo connect http://10.0.2.2:8787/sub'; vm "$UPD"
ssh "$LAB_HOST" "rm -f $LAB_DIR/geo/sub.body $LAB_DIR/geo/sub.headers"
check "routing: nothing of the test left" '! uci -q get gatygo.routing && gatygo status | jq -e ".running and .last_update.result == \"ok\""'

echo "== 10. start again, reboot"
# the cached config needs geo files that are gone (as after a sysupgrade): start gets them first
vm 'rm -f /usr/share/xray/geosite.dat /usr/share/xray/geoip.dat; /etc/init.d/gatygo start; sleep 5'
expect "running after start" "true" 'gatygo status | jq -r .running'
check "start brought the missing geo files back" 'test -s /usr/share/xray/geosite.dat && test -s /usr/share/xray/geoip.dat'
# a name from the app: within the minute of the last write the page has the newer one (RAM), after
# a reboot the one on the flash
vm 'ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null; true'
REQ=$(vm "$(appc c1 '{"op":"request","name":"e2e reboot","platform":"android"}') | jsonfilter -e @.request")
vm "ubus call gatygo apps_allow '{\"id\":\"$REQ\"}' >/dev/null"
PB="{\"op\":\"poll\",\"request\":\"$REQ\"}"
K10=$(vm "$(appc c1 "$PB") | jsonfilter -e @.key")
# the one written goes through uci as it came: quotes, an apostrophe, markup, not Latin
FN="Зал \"TV\" 'one' <b>x</b> 📺"
vm "$(appc c1 "$(repn "$FN" "$K10")") >/dev/null; $(appc c1 "$(repn 'in RAM' "$K10")") >/dev/null"
expect "app: a newer name within the minute: the page has it, the flash the one before" "in RAM|$FN" \
    'echo "$(gatygo apps | jq -r ".devices[0].name")|$(uci get gatygo_apps.$(gatygo apps | jq -r ".devices[0].id").name)"'
vm 'reboot' >/dev/null 2>&1; sleep 5
ssh "$LAB_HOST" "cd $LAB_DIR && ./openwrt.sh wait >/dev/null" && sleep 15
expect "app: after the reboot the page has the name on the flash" "$FN" 'gatygo apps | jq -r ".devices[0].name"'
expect "running after reboot" "true" 'gatygo status | jq -r .running'
expect "last update result survives the reboot" "ok" 'gatygo status | jq -r .last_update.result'
check "table present after reboot" 'nft list table inet gatygo >/dev/null'

echo "== 10a. the provider refuses to give servers"
# One link, what its answer says changes (/sub-file of the mock): says NAME [HEADER], NAME is servers
# (as /sub), message (a message in place of them) or none
says() { ssh "$LAB_HOST" "cd $LAB_DIR/geo && cp $1.body sub.body && cp $1.headers sub.headers && { [ -z '${2:-}' ] || echo '${2:-}' >> sub.headers; }"; }
LIMIT='x-hwid-max-devices-reached: true'
ssh "$LAB_HOST" "cd $LAB_DIR/geo && curl -s -D servers.h -o servers.body -A Happ/3.0.0 -H 'x-hwid: 1' localhost:8787/sub && curl -s -o message.body localhost:8787/sub-stuball
    tr -d '\r' < servers.h | grep -iE '^(profile-|subscription-|announce|routing)' > servers.headers; rm servers.h; echo '[]' > none.body; : > message.headers; : > none.headers; echo 500 > sub.rest"
says servers
vm "$TMO; $C1; $UPD; uci set gatygo.main.on_crash=block; uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub-file; uci commit gatygo; gatygo update >/dev/null 2>&1; $(sel '📍 Bravo'); sleep 5"
expect "refusal: before it the VPN runs, nothing is refused" "true null 📍 Bravo" 'gatygo status | jq -r "\"\(.running) \(.refused) \(.profile_used)\""'
# not beside an update of gatygo's own (30 s after a boot or a package upgrade): ours would be skipped
ASK="$IDLE; gatygo update >/dev/null 2>&1; $IDLE; sleep 3"
# reload_config returns before the reload has begun
SETTLE="sleep 5; $UPD; sleep 5"
REFUSED='gatygo status | jq -r "\"\(.refused.code) \(.refused.rows | length) \(.refused.first) \(.refused.block) \(.running) \(.crashed) \(.profiles | length) \(.profile)\""'
CRON='grep -c "/usr/bin/gatygo update # gatygo$" /etc/crontabs/root'
C1NET='ip netns exec c1 /tmp/tmo 5 nslookup downloads.openwrt.org 192.168.1.1 >/dev/null 2>&1'
C1WEB='[ "$(ip netns exec c1 curl -s -o /dev/null -m 6 -w "%{http_code}" http://1.1.1.1/)" != 000 ]'
# (dnsmasq restarted a moment ago answers some seconds later on a slow router)
OPEN="i=0; until $C1NET; do i=\$((i + 1)); [ \$i -lt 15 ] || exit 1; sleep 1; done; $C1WEB"
CLOSED="nft list table inet gatygo >/dev/null && /tmp/tmo 2 true && ip netns exec c1 ping -c1 -W2 192.168.1.1 >/dev/null && ! $C1NET && ! $C1WEB"
BACK='i=0; until gatygo status | jq -e .running >/dev/null; do i=$((i + 1)); [ $i -lt 60 ] || exit 1; sleep 1; done; sleep 3'
says servers "$LIMIT"; vm "$ASK"
expect "refusal: the device limit, the provider's rows, the network closed, the country kept" "device_limit 22 false true false null 0 📍 Bravo" "$REFUSED"
expect "refusal: neither xray nor the watcher runs" "0 0 0" 'echo $(pgrep -f "[g]atygo/core/xray" | wc -l) $(pgrep -f "[g]atygo watch" | wc -l) $(pgrep -f "[u]bus subscribe service" | wc -l)'
check "refusal: the service is still registered, with its trigger" 'ubus call service list "{\"name\":\"gatygo\",\"verbose\":true}" | jq -e ".gatygo | (.instances // {} | length) == 0 and (.triggers | length) > 0"'
expect "refusal: the updates go on" "1" "$CRON"
check "refusal: block: a LAN client has neither the internet nor DNS" "$CLOSED"
check "refusal: block: the router itself resolves names and reaches the panel by one" 'echo "10.0.2.2 panel.e2e.test" > /tmp/hosts/e2e-panel; killall -HUP dnsmasq; sleep 1
    nslookup downloads.openwrt.org 127.0.0.1 && curl -fs -o /dev/null -m 5 http://panel.e2e.test:8787/log; rc=$?; rm -f /tmp/hosts/e2e-panel; killall -HUP dnsmasq; exit $rc'
vm "$UPGRADE"
expect "refusal: a package upgrade leaves it as it is" "device_limit 22 false true false null 0 📍 Bravo" "$REFUSED"
check "refusal: and the network closed" "$CLOSED"
vm "uci set gatygo.main.on_crash=direct; uci commit gatygo; reload_config; $SETTLE"
expect "refusal: Save & Apply with on_crash=direct opens the network" "device_limit 22 false false false null 0 📍 Bravo" "$REFUSED"
check "refusal: direct: a LAN client is on the regular internet" "! nft list table inet gatygo >/dev/null 2>&1 || exit 1; $OPEN"
expect "refusal: direct: the updates go on" "1" "$CRON"
vm "uci set gatygo.main.on_crash=block; uci commit gatygo; reload_config; $SETTLE"
check "refusal: back to block closes it" "$CLOSED"
says none "$LIMIT"; vm "$ASK"
expect "refusal: the limit without rows" "device_limit 0 false true false null 0 📍 Bravo" "$REFUSED"
says none 'x-hwid-not-supported: true'; vm "$ASK"
expect "refusal: the device ID wanted" "hwid_required 0 false true false null 0 📍 Bravo" "$REFUSED"
says message; vm "$ASK"
expect "refusal: a message to every name" "provider_message 1 false true false null 0 📍 Bravo Your plan has ended" "echo \"\$($REFUSED) \$(gatygo status | jq -r '.refused.rows[0]')\""
vm 'sync; reboot' >/dev/null 2>&1; sleep 5
ssh "$LAB_HOST" "cd $LAB_DIR && ./openwrt.sh wait >/dev/null" && sleep 15
vm "$TMO; $C1"
expect "refusal: after a reboot, the same" "provider_message 1 false true false null 0 📍 Bravo" "$REFUSED"
check "refusal: after a reboot the network is closed" "$CLOSED"
expect "refusal: after a reboot the updates go on" "1" "$CRON"
says servers; vm "$ASK; $UPD"
check "refusal: servers again: the VPN starts by itself" "$BACK"
expect "refusal: with the country chosen before, all of them there" "null 📍 Bravo 22 ok" 'gatygo status | jq -r "\"\(.refused) \(.profile_used) \(.profiles | length) \(.last_update.result)\""'
expect "refusal: the home network goes to xray again" "xray" "$(path c1 192.168.1.50 41030)"
expect "refusal: the updates go on after it" "1" "$CRON"
# a Stop during it is a Stop
says servers "$LIMIT"; vm "$ASK; /etc/init.d/gatygo stop; sleep 2"
expect "refusal: a Stop opens the network, the refusal is still told" "device_limit 22 false false false null 0 📍 Bravo" "$REFUSED"
check "refusal: stopped: a LAN client is on the regular internet" "$OPEN"
says servers; vm "$ASK"
expect "refusal: servers again after a Stop: the VPN stays off" "false null 22" 'gatygo status | jq -r "\"\(.running) \(.refused) \(.profiles | length)\""'
check "refusal: and Start starts it" "/etc/init.d/gatygo start; $BACK"
# a message to gatygo's own name alone, 500 to the others: the provider may not serve that name
P5=$(vm 'gatygo status | jq -r .pid')
says message; vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub-ownfile; uci commit gatygo; gatygo update >/dev/null 2>&1; sleep 3'
expect "a message to gatygo's name, no answer to the others: a failed update, the VPN goes on" "$P5 null fetch_failed 22" 'gatygo status | jq -r "\"\(.pid) \(.refused) \(.last_update.code) \(.profiles | length)\""'
# /json alone has the servers and is out, the link gives a message to every name: an outage, however long
way() { ssh "$LAB_HOST" "echo '$1' > $LAB_DIR/geo/sub.way"; }
way 'sub json'; vm "$IDLE; uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub-wayfile; uci commit gatygo; gatygo update >/dev/null 2>&1; sleep 5"
P5=$(vm 'gatygo status | jq -r .pid')
way '502 json'; vm "$ASK; $ASK"
expect "/json out for two updates, a message to the rest: a failed update, the VPN goes on" "$P5 null fetch_failed 22" 'gatygo status | jq -r "\"\(.pid) \(.refused) \(.last_update.code) \(.profiles | length)\""'
# refused at the first connect, with on_crash=direct
says none "$LIMIT"; vm '(uci set gatygo.main.on_crash=direct; uci commit gatygo; gatygo forget; gatygo connect http://10.0.2.2:8787/sub-file) >/dev/null 2>&1; sleep 3'
expect "refusal: at the first connect" "device_limit 0 true false false null 0 " "$REFUSED"
says servers; vm "$ASK; $UPD"
check "refusal: at the first connect, servers then: the VPN starts by itself, its rules are back" "$BACK; nft list table inet gatygo >/dev/null"
vm 'uci set gatygo.main.sub_url=http://10.0.2.2:8787/sub; uci commit gatygo; gatygo update >/dev/null 2>&1'
ssh "$LAB_HOST" "cd $LAB_DIR/geo && rm -f sub.body sub.headers sub.rest sub.way servers.* message.* none.*"

echo "== 10b. autostart off, a power cut"
P6=$(vm 'gatygo status | jq -r .pid')
vm "uci set gatygo.main.enabled=0; uci commit gatygo; reload_config; $SETTLE"
expect "autostart switched off: the VPN goes on" "$P6 false" 'gatygo status | jq -r "\"\(.pid) \(.enabled)\""'
vm "uci set gatygo.main.enabled=1; uci commit gatygo; reload_config; $SETTLE"
expect "autostart switched on: it goes on too" "$P6 true" 'gatygo status | jq -r "\"\(.pid) \(.enabled)\""'
vm 'uci set gatygo.main.enabled=0; uci commit gatygo; sync'
check "before the power cut dnsmasq asks xray, the cron line is there" 'test -s /etc/gatygo/dnsmasq.backup && uci -q get dhcp.@dnsmasq[0].noresolv && grep -q "# gatygo$" /etc/crontabs/root'
# no init script stops anything: the kernel reboots at once
vm '(sleep 1; echo b > /proc/sysrq-trigger) >/dev/null 2>&1 &'; sleep 5
ssh "$LAB_HOST" "cd $LAB_DIR && ./openwrt.sh wait >/dev/null" && sleep 15
vm "$TMO; $C1"
expect "autostart off: the VPN is off after the boot, and it is no crash" "false null false" 'gatygo status | jq -r "\"\(.running) \(.crashed) \(.enabled)\""'
check "autostart off: marked as stopped" 'test -e /var/run/gatygo/stopped'
check "autostart off: no rules, no cron line, dnsmasq as before gatygo" '! nft list table inet gatygo >/dev/null 2>&1 && ! ip rule | grep -q "fwmark 0x1" && ! grep -q "# gatygo$" /etc/crontabs/root &&
    test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)" && ! uci -q get dhcp.@dnsmasq[0].server | grep -q "127.0.0.1#5353" && ! test -e /etc/gatygo/dnsmasq.backup'
check "autostart off: a LAN client is on the regular internet" "$OPEN"
vm "uci add gatygo rule >/dev/null; uci set gatygo.@rule[-1].domain=rare.example; uci set gatygo.@rule[-1].to=direct; uci commit gatygo; reload_config; $SETTLE"
expect "autostart off: Save & Apply builds the config and starts nothing" "1 false" 'echo "$(jq "[.routing.rules[] | select((.ruleTag // \"\") | startswith(\"gatygo-rule-\"))] | length" /etc/gatygo/xray.json) $(gatygo status | jq -r .running)"'
check "autostart off: Start starts it" "/etc/init.d/gatygo start; $BACK; nft list table inet gatygo >/dev/null"

echo "== 10c. installed again over its settings, autostart off"
push
vm 'apk del luci-app-gatygo gatygo >/dev/null 2>&1; rm -rf /var/run/gatygo; apk add --allow-untrusted /tmp/gatygo.apk /tmp/luci-app-gatygo.apk >/dev/null 2>&1; sleep 3'
expect "the link is still there, the VPN stays off" "true false false" 'gatygo status | jq -r "\"\(.configured) \(.running) \(.enabled)\""'
check "marked as stopped, nothing of the tunnel" 'test -e /var/run/gatygo/stopped && ! nft list table inet gatygo >/dev/null 2>&1 && test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)"'

echo "== 11. removal"
vm '/etc/init.d/gatygo stop; apk del luci-app-gatygo gatygo >/dev/null 2>&1; true'
check "i18n: Russian is no longer offered once the package is gone" '! uci -q get luci.languages.ru'
check "i18n: the English entry added for it goes too" '! uci -q get luci.languages.en'
check "core removed with the package" '! test -e /usr/lib/gatygo/core'
check "table gone after removal" '! nft list table inet gatygo >/dev/null 2>&1'
check "dnsmasq restored after removal" 'test -z "$(uci -q get dhcp.@dnsmasq[0].noresolv)"'
# the fixture geo files must not survive either: a real subscription would keep them (304 on the newer mtime)
vm 'rm -rf /etc/gatygo /var/run/gatygo /etc/config/gatygo /etc/config/gatygo_apps /usr/share/xray/geosite.dat /usr/share/xray/geoip.dat; [ -f /root/gatygo.config.pre-e2e ] && mv /root/gatygo.config.pre-e2e /etc/config/gatygo; [ -f /root/gatygo_apps.config.pre-e2e ] && mv /root/gatygo_apps.config.pre-e2e /etc/config/gatygo_apps; true'
check "no e2e state left behind" '! test -e /etc/gatygo && ! test -e /usr/share/xray/geosite.dat && test "$(uci -q get gatygo.main.profile)" != "📍 Bravo"'

ssh "$LAB_HOST" 'pkill -f sub_server.py; true'
echo "== $pass passed, $fail failed"
[ "$fail" -eq 0 ]
