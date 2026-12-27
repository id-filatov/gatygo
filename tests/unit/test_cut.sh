#!/bin/sh
# The power goes while the user's own routing changes its geo files or its config (lib/update.sh,
# gatygo_swap), before every step of it in turn: the next start of the router runs a config whose geo
# files are there, without asking the provider, and the files it needs are downloaded only when they
# were in RAM.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
M=http://127.0.0.1:8791
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" GATYGO_ASSETS="$tmp/assets" GATYGO_XRAY=/usr/local/bin/xray \
       GATYGO_INIT=/src/tests/stubs/gatygo-init GATYGO_INIT_LOG="$tmp/init.log" GATYGO_INIT_RUNNING_RC=1 \
       GATYGO_GEO_DEFAULT_BASE=$M/geo/default GATYGO_GITHUB=$M/geo GATYGO_GEO_RETRY_DELAY=1 GATYGO_BIN="$tmp/cli"
mkdir -p "$GATYGO_STATE" "$GATYGO_RUN" "$GATYGO_ASSETS" "$tmp/bin" "$tmp/cut"
CLI=/src/gatygo/files/gatygo

RSRC=$tmp/geo-src/hydraponique/roscomvpn-geosite/releases/latest/download RIP=$tmp/geo-src/hydraponique/roscomvpn-geoip/releases/latest/download
ASRC=$tmp/geo-src/itdoginfo/allow-domains/releases/latest/download
# _dats DIR SITES IPS — a pair of files with these categories
_dats() {
    python3 - "$@" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", "/src/tools/gen-geodat.py")
g = importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
g.GEOSITE = {c.upper(): [(2, c + ".example")] for c in sys.argv[2].split()}
g.GEOIP = {c.upper(): ["198.51.100.0/24"] for c in sys.argv[3].split()}
g.main()
PYEOF
}
_dats "$RSRC" "win-spy category-ru" x; _dats "$RIP" x "direct"; rm "$RSRC/geoip.dat" "$RIP/geosite.dat"
_dats "$ASRC" "russia-inside" x; rm "$ASRC/geoip.dat"
cp "$FIXTURES/geo/"*.dat "$tmp/geo-src/"
python3 /src/tests/mock/sub_server.py 8791 "$FIXTURES/subscription.json" "$tmp/geo-src" $M &
_mock=$!
for _ in $(seq 1 50); do curl -fs -o /dev/null $M/log && break; sleep 0.1; done
printf '#!/bin/sh\necho "Filesystem 1K-blocks Used Available Use%% Mounted on"\necho "overlay 99999 1 ${FREE_KB:-99999} 1%% /"\n' > "$tmp/bin/df"; chmod +x "$tmp/bin/df"
PATH=$tmp/bin:$PATH

# what changes a file of the router: before the CUT_AT-th such call the power goes (the whole CLI is killed)
export CUT_COUNT="$tmp/count" CUT_AT
for n in mv cp rm ln; do
    cat > "$tmp/cut/$n" <<STUB
#!/bin/sh
case "\$*" in *"$GATYGO_STATE/"* | *"$GATYGO_ASSETS/"* | *"$GATYGO_RUN/geo/"*)
    _c=\$((\$(cat "\$CUT_COUNT") + 1)); echo "\$_c" > "\$CUT_COUNT"
    if [ "\$_c" = "\$CUT_AT" ]; then
        echo "$n \$*" > "$tmp/last-op"
        read -r _ _ _ _ _pg _ < /proc/self/stat
        kill -9 "-\$_pg"
        sleep 5
    fi ;;
esac
exec $(command -v $n) "\$@"
STUB
    chmod +x "$tmp/cut/$n"
done
# _cut N CMD... — the CLI, the power gone before its Nth step; exit 137 when it was
_cut() { CUT_AT=$1; shift; echo 0 > "$CUT_COUNT"; PATH=$tmp/cut:$PATH setsid sh "$CLI" "$@" >/dev/null 2>&1 & wait $!; }

# the init script, as in test_init.sh; its CLI is the real one but for the update, which must not be needed
sed -e "s#^GATYGO_LIB=.*#GATYGO_LIB=$GATYGO_LIB#" -e "s#/usr/bin/gatygo#$tmp/cli#g" \
    -e 's/^_gatygo_env() {/_gatygo_env_real() {/' /src/gatygo/files/gatygo.init > "$tmp/init.sh"
printf '#!/bin/sh\necho "$*" >> %s\n[ "$1" = update ] || exec sh %s "$@"\n' "$tmp/cli.log" "$CLI" > "$tmp/cli"; chmod +x "$tmp/cli"
procd_open_instance() { [ "$1" != xray ] || : > "$tmp/xray-started"; }
procd_set_param() { :; }
procd_close_instance() { :; }
. "$tmp/init.sh"
_gatygo_env() {
    _gatygo_env_real
    gatygo_fw_apply() { :; }
    gatygo_fw_remove() { :; }
    gatygo_dns_restore() { :; }
}
_worker() { cat "$GATYGO_RUN/geo-retry" 2>/dev/null; }
_gone() { [ -n "$1" ] || return 0; _i=0; while kill -0 "$1" 2>/dev/null && [ "$_i" -lt 100 ]; do _i=$((_i + 1)); sleep 0.1; done; }
# _boot — the router starts: RAM is empty; the start the download of the files asks for comes after it
_boot() {
    rm -rf "$GATYGO_RUN"; mkdir -p "$GATYGO_RUN"; rm -f "$tmp/xray-started" "$tmp/cli.log"; : > "$GATYGO_INIT_LOG"
    start_service >/dev/null 2>&1
    _gone "$(_worker)"
    ! grep -q start "$GATYGO_INIT_LOG" || GATYGO_GEO_START=1 start_service >/dev/null 2>&1
}
# _whole — what is wrong with the router after that: nothing, when xray started with a config its files fit
_whole() {
    [ -e "$tmp/xray-started" ] || { echo "no start"; return; }
    XRAY_LOCATION_ASSET=$GATYGO_ASSETS xray run -test -c "$GATYGO_STATE/xray.json" >/dev/null 2>&1 || { echo "xray refuses the config"; return; }
    ! grep -q '^update' "$tmp/cli.log" 2>/dev/null || { echo "the provider was asked"; return; }
    ! (. "$GATYGO_LIB/geo.sh"; gatygo_geo_gone) || echo "files missing"
}
_rules() { jq -r '[.routing.rules[] | (.domain // .ip)[]? | select(startswith("geosite:") or startswith("geoip:"))] | join(" ")' "$GATYGO_STATE/xray.json"; }
_mark() { (. "$GATYGO_LIB/geo.sh"; gatygo_geo_mark); }
_keep() { rm -rf "$tmp/kept"; mkdir "$tmp/kept"; cp -a "$GATYGO_STATE" "$GATYGO_ASSETS" "$GATYGO_RUN" "$tmp/kept/"; }
_back() { rm -rf "$GATYGO_STATE" "$GATYGO_ASSETS" "$GATYGO_RUN"; cp -a "$tmp/kept/"* "$tmp/"; }
# _every WANTED HUB CMD... — CMD cut before each of its steps, then a boot, with GitHub (HUB=down:
# without it), then CMD again; WANTED: the mark and the categories at the end. Prints what went wrong.
_every() {
    _want=$1 _hub=$2 _n=0; shift 2
    _keep
    while [ "$_n" -lt 80 ]; do
        _n=$((_n + 1)); _back
        _cut "$_n" "$@"; [ $? = 137 ] || break
        [ "$_hub" = up ] || mv "$tmp/geo-src" "$tmp/geo-away"
        _boot; _bad=$(_whole)
        [ "$_hub" = up ] || mv "$tmp/geo-away" "$tmp/geo-src"
        [ -z "$_bad" ] || { echo "before step $_n ($(sed "s#$tmp/##g" "$tmp/last-op")): $_bad"; continue; }
        sh "$CLI" "$@" >/dev/null 2>&1
        [ "$(_mark):$(_rules)" = "$_want" ] || echo "before step $_n ($(sed "s#$tmp/##g" "$tmp/last-op")): in the end $(_mark):$(_rules)"
    done
    [ "$_n" -gt 5 ] || echo "only $_n steps seen"
    [ "$(_mark):$(_rules)" = "$_want" ] || echo "uncut: $(_mark):$(_rules)"
    [ -z "$(find "$GATYGO_STATE" "$GATYGO_ASSETS" -name '*.new' -o -name '*.tmp')" ] || echo "leftovers"
}

: > "$UCI_STUB_FILE"; uci set gatygo.main=gatygo; uci set gatygo.main.enabled=1; uci set gatygo.main.update_interval=off
KEY="trojan://k3ysecret@relay-9.example.com:443#Mine"
uci set "gatygo.main.sub_url=$KEY"
_choose() { uci delete gatygo.routing; uci set gatygo.routing=routing; for _l; do uci add_list "gatygo.routing.$_l"; done; }
_ros() { _choose source=roscomvpn block=geosite:win-spy direct=geosite:category-ru direct=geoip:direct; }
_allow() { _choose source=allow-domains rest=direct proxy=geosite:russia-inside; }

_ros; sh "$CLI" update; assert_eq "roscomvpn:geosite:win-spy geosite:category-ru geoip:direct" "$(_mark):$(_rules)" "RoscomVPN's files, on the flash"
_allow
assert_eq "" "$(_every "allow-domains:geosite:russia-inside" down update settings)" "to allow-domains, on the flash: whole after every cut, GitHub down"
_ros
assert_eq "" "$(_every "roscomvpn:geosite:win-spy geosite:category-ru geoip:direct" down update settings)" "and back"

# the same author: a category of the choice comes back in newer files, the config names it again
_ros; uci add_list gatygo.routing.proxy=geosite:youtube; sh "$CLI" apply
assert_eq "geosite:win-spy geosite:category-ru geoip:direct" "$(_rules)" "a category the files lack"
_dats "$RSRC" "win-spy youtube category-ru" x; rm "$RSRC/geoip.dat"
touch -d '2026-01-01 00:00:00' "$GATYGO_ASSETS"/*.dat
assert_eq "" "$(_every "roscomvpn:geosite:win-spy geosite:youtube geosite:category-ru geoip:direct" down update)" "it comes with newer files: whole after every cut, GitHub down"

# in RAM: a cut always means a download, from the author the config is of
export FREE_KB=5000
_allow
assert_eq "" "$(_every "allow-domains:geosite:russia-inside" up update settings)" "flash to RAM: whole after every cut"
_ros
assert_eq "" "$(_every "roscomvpn:geosite:win-spy geosite:category-ru geoip:direct" up update settings)" "RAM to RAM: whole after every cut"

# the provider begins to give routing: its files take the place of the author's
unset FREE_KB
uci set gatygo.main.sub_url=$M/sub
_want=:$(GATYGO_STATE=$tmp/s2 GATYGO_ASSETS=$tmp/a2 GATYGO_RUN=$tmp/r2 sh "$CLI" update >/dev/null 2>&1; GATYGO_STATE=$tmp/s2; _rules)
assert_eq "" "$(_every "$_want" up update)" "to the provider's files: whole after every cut"

kill $_mock 2>/dev/null; rm -rf "$tmp"
report
