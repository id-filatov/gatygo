#!/bin/sh
# install.sh: what it says at the end, by the state of the VPN after the packages are in
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
mkdir -p "$tmp/run" "$tmp/state"
printf '#!/bin/sh\n[ "$1" = running ] && [ -e %s ]\n' "$tmp/running" > "$tmp/init"; chmod +x "$tmp/init"
{
    echo 'set -eu; CORE_STATE=ready CORE=1'
    sed -n '/^say() /p; /^note() /p; /^warn() /p' /src/install.sh
    sed -n '/^# --- 3\./,$p' /src/install.sh
} | sed -e "s#/etc/init.d/gatygo running#$tmp/init running#; s#/var/run/gatygo#$tmp/run#g; s#/etc/gatygo#$tmp/state#g" > "$tmp/end.sh"
# _end — the line on the state and the first line of the advice
_end() { sh "$tmp/end.sh" 2>&1 | sed -n 's/^  gatygo [^ ]* \(is running\|installed\)/\1/p; /^Next: \|^The VPN is off\|^The reason\|^Nothing else/p' | tr '\n' '|'; }
NEXT='installed, not started|Next: LuCI -> Services -> gatygo -> paste the subscription URL -> Connect.|'
OFF='installed; the VPN stays stopped, as it was|The VPN is off: it was stopped by hand, or autostart is off.|'

: > "$UCI_STUB_FILE"; uci set gatygo.main=gatygo
touch "$tmp/run/stopped"
assert_eq "$NEXT" "$(_end)" "a first install, marked as stopped with nothing to start: paste the link"
uci set gatygo.main.sub_url=https://panel.example.com/sub/x
assert_eq "$OFF" "$(_end)" "a link, the VPN stopped: Start"
uci delete gatygo.main.sub_url; echo x > "$tmp/state/xray.json"
assert_eq "$OFF" "$(_end)" "no link and a config from one: Start runs it"
rm "$tmp/run/stopped"; assert_eq "$NEXT" "$(_end)" "not marked, not running"
touch "$tmp/running"; assert_eq "is running|Nothing else to do: the tunnel is up (gatygo status).|" "$(_end)" "running"
rm "$tmp/running" "$tmp/state/xray.json"; uci set gatygo.main.sub_url=https://panel.example.com/sub/x

# no xray, no mark, and a link: the provider refuses, or the VPN waits for its geo files
WHY='The reason is on the page: LuCI -> Services -> gatygo.|'
echo '{}' > "$tmp/state/refused.json"
assert_eq "installed; the VPN is off: the VPN provider gives no servers|$WHY" "$(_end)" "the provider refuses"
touch "$tmp/run/stopped"
assert_eq "$OFF" "$(_end)" "the provider refuses, the VPN stopped: Start"
rm "$tmp/run/stopped" "$tmp/state/refused.json"; touch "$tmp/run/geo-wait"
assert_eq "installed; the VPN waits for its geo files|$WHY" "$(_end)" "the VPN waits for its geo files"

rm -rf "$tmp"
report
