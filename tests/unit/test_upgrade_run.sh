#!/bin/sh
# An upgrade from the page, step by step: the progress file, the router's checks, the download
# of both versions. GitHub is a local http.server, apk a stub. Every case runs in a subshell
# with a fresh run dir and work dir and prints what the assertions compare.
. "$(dirname "$0")/../lib.sh"
tmp=$(mktemp -d)
export GATYGO_STATE="$tmp/state" GATYGO_RUN="$tmp/run" GATYGO_CORE_DIR="$tmp/core"
export APK_STUB_LOG="$tmp/apk.log"
mkdir -p "$GATYGO_STATE" "$GATYGO_RUN" "$GATYGO_CORE_DIR"
: > "$UCI_STUB_FILE"; : > "$SYSLOG_STUB_FILE"; : > "$APK_STUB_LOG"
cp -a "$GATYGO_LIB" "$tmp/lib"
echo 20261027.1753 > "$tmp/lib/version"
export GATYGO_LIB="$tmp/lib"
. "$GATYGO_LIB/upgrade.sh"
gatygo_load_config

# _sysroot RELEASE ARCH — a fresh fake root with this openwrt_release
_sysroot() {
    GATYGO_SYSROOT=$(mktemp -d); mkdir -p "$GATYGO_SYSROOT/etc"
    printf "DISTRIB_RELEASE='%s'\nDISTRIB_ARCH='%s'\n" "$1" "$2" > "$GATYGO_SYSROOT/etc/openwrt_release"
}
_sysroot 25.12.5 aarch64_generic
export GATYGO_SYSROOT

# the router's free space: the tests say how much
gatygo_upgrade_free_kb() {
    case $1 in /tmp) echo "${FREE_TMP_KB:-999999}" ;; *) echo "${FREE_KB:-999999}" ;; esac
}

# --- GitHub: the latest release, the installed one, the assets, the new version's core.pin
www=$tmp/www
mkdir -p "$www/releases/tags" "$www/assets" "$www/raw/v20261105.1200/gatygo/files/lib"
for _v in 20261105.1200 20261027.1753; do
    for _p in gatygo luci-app-gatygo; do echo "$_p $_v" > "$www/assets/$_p-$_v-r1.apk"; done
done
_sha() { sha256sum < "$1" | cut -d' ' -f1; }
# _release FILE V GATYGO_DIGEST — a GitHub release of V, luci asset first, no digest for luci
_release() {
    jq -n --arg v "$2" --arg digest "$3" '
        {tag_name: "v\($v)", draft: false, prerelease: false,
         assets: [{name: "luci-app-gatygo-\($v)-r1.apk",
                   browser_download_url: "http://127.0.0.1:8793/assets/luci-app-gatygo-\($v)-r1.apk"},
                  {name: "gatygo-\($v)-r1.apk", digest: $digest,
                   browser_download_url: "http://127.0.0.1:8793/assets/gatygo-\($v)-r1.apk"}]}' > "$1"
}
_latest_ok() { _release "$www/releases/latest" 20261105.1200 "sha256:$(_sha "$www/assets/gatygo-20261105.1200-r1.apk")"; }
_latest_ok
_release "$www/releases/tags/v20261027.1753" 20261027.1753 ""
NEWPIN="1111111111111111111111111111111111111111111111111111111111111111  v26.10.1/Xray-linux-arm64-v8a.zip"
printf '# test pin\n%s\n' "$NEWPIN" > "$www/raw/v20261105.1200/gatygo/files/lib/core.pin"
echo "2222222222222222222222222222222222222222222222222222222222222222  v26.9.9/Xray-linux-arm64-v8a.zip" > "$GATYGO_CORE_DIR/pin"

# the files of $www; FILE.status next to one makes its answer that HTTP error
cat > "$tmp/srv.py" <<'EOF'
import http.server, os, sys
os.chdir(sys.argv[1])
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        try:
            code = int(open(self.translate_path(self.path) + '.status').read())
        except OSError:
            return super().do_GET()
        self.send_error(code)
http.server.ThreadingHTTPServer(('127.0.0.1', 8793), H).serve_forever()
EOF
python3 "$tmp/srv.py" "$www" >/dev/null 2>&1 &
_srv=$!
for _ in $(seq 1 50); do curl -fs -o /dev/null http://127.0.0.1:8793/releases/latest && break; sleep 0.1; done
uci set gatygo.main.release_api=http://127.0.0.1:8793/releases
uci set gatygo.main.release_raw=http://127.0.0.1:8793/raw

# _fresh — a new run dir and work dir for one case (call inside the case's subshell)
_fresh() { GATYGO_RUN=$(mktemp -d); WORK=$(mktemp -d); }
_j() { jq -c "$1" "$GATYGO_RUN/upgrade.json"; }
# _pre — begin and run the router's checks; prints "<exit> <check> <code> <args>"
_pre() {
    gatygo_upgrade_begin 20261027.1753 20261105.1200
    gatygo_upgrade_preflight "$WORK" >/dev/null 2>&1
    echo "$? $(_j .steps.check) $(_j .code) $(_j .args)"
}

# --- the progress file
_r=$(_fresh
    gatygo_upgrade_begin 20261027.1753 20261105.1200
    _j '[.state, .from, .to, .steps.check, .steps.download, .code, .args, .rolled_back, (.time | type)]'
    gatygo_upgrade_mark check ok
    _j '[.steps.check, .steps.download, .steps.install]'
    gatygo_upgrade_mark download skip
    _j '[.steps.download, .steps.install]'
    gatygo_upgrade_set_to 20261106.0000
    _j .to
    gatygo_upgrade_fail no_space 40 29 2>/dev/null
    _j '[.state, .from, .to, .steps.install, .steps.core, .code, .args]')
assert_eq '["running","20261027.1753","20261105.1200","now","todo","",[],false,"number"]
["ok","now","todo"]
["skip","now"]
"20261106.0000"
["failed","20261027.1753","20261106.0000","fail","todo","no_space",["40","29"]]' "$_r" "begin, mark, set_to, fail"
_r=$(_fresh; gatygo_upgrade_begin 20261027.1753 20261105.1200; gatygo_upgrade_finish 2>/dev/null; _j .state)
assert_eq '"ok"' "$_r" "finish"

# --- all good: the checks pass, both versions are downloaded, the new one is simulated once
_r=$(_fresh
    : > "$APK_STUB_LOG"
    _pre
    echo "$_gatygo_up_new $_gatygo_up_core"
    gatygo_upgrade_download "$WORK" >/dev/null 2>&1
    echo "$? $(_j .steps.download) $(_j .steps.install)"
    echo $(ls "$WORK/new") / $(ls "$WORK/old")
    cat "$WORK/new/gatygo.apk" "$WORK/old/luci-app-gatygo.apk"
    grep -c -- '^add --simulate' "$APK_STUB_LOG")
assert_eq '0 "ok" "" []
20261105.1200 1
0 "ok" "now"
gatygo.apk luci-app-gatygo.apk / gatygo.apk luci-app-gatygo.apk
gatygo 20261105.1200
luci-app-gatygo 20261027.1753
1' "$_r" "all good"

# --- /tmp gets full meanwhile, or curl is killed for want of memory: told as that, the part that came goes
_full() { curl() { for _x; do [ "$_y" != -o ] || echo part > "$_x"; _y=$_x; done; return "$_rc1"; }; }
for _rc1 in 23 27 137; do
    assert_eq '1 "fail" "no_memory" ["1","0"] 0' "$(_fresh; _full; FREE_TMP_KB=0; _pre > "$tmp/pre"; echo "$(cat "$tmp/pre") $(ls "$WORK" | wc -l | tr -d ' ')")" "a check's download, curl's $_rc1"
    assert_eq '1 "fail" "no_memory" ["1","0"] 0' "$(_fresh; _pre >/dev/null; _full; GATYGO_UPGRADE_TMP=/tmp FREE_TMP_KB=0; gatygo_upgrade_download "$WORK" >/dev/null 2>&1
        echo "$? $(_j .steps.download) $(_j .code) $(_j .args) $(ls "$WORK/new" | wc -l | tr -d ' ')")" "a package, curl's $_rc1"
done
full_tmp "$tmp/full"
assert_eq '1 "fail" "no_memory" ["1","976"]' "$(_fresh; PATH="$tmp/full:$PATH"; _pre)" "no room for the update lock: not busy"

# --- the checks, one refusal each
_r=$(_fresh; sleep 30 & _s=$!; mkdir -p "$GATYGO_RUN/update.lock"; echo "$_s" > "$GATYGO_RUN/update.lock/pid"
    _pre; kill "$_s")
assert_eq '1 "fail" "busy" []' "$_r" "another action holds the update lock"

_release "$www/releases/latest" 20261027.1753 ""
assert_eq '1 "fail" "no_release" []' "$(_fresh; _pre)" "nothing newer on GitHub"
_latest_ok

mv "$www/releases/tags/v20261027.1753" "$tmp/tag.json"
assert_eq '1 "fail" "no_rollback" []' "$(_fresh; _pre)" "the installed version is not on GitHub"
mv "$tmp/tag.json" "$www/releases/tags/v20261027.1753"

uci set gatygo.main.release_api=http://127.0.0.1:1/releases
assert_eq '1 "fail" "no_answer" []' "$(_fresh; _pre)" "GitHub does not answer: no_answer, not a missing release"
uci set gatygo.main.release_api=http://127.0.0.1:8793/releases

assert_eq '1 "fail" "openwrt" ["24.10.2"]' "$(_fresh; _sysroot 24.10.2 aarch64_generic; _pre)" "OpenWrt 24.10"
assert_eq '1 "fail" "openwrt" ["unknown"]' "$(_fresh; GATYGO_SYSROOT=$tmp/nowhere; _pre)" "no openwrt_release"
assert_eq '1 "fail" "conflict" ["luci-app-openclash"]' \
    "$(_fresh; APK_STUB_INSTALLED_PKGS="luci-app-openclash luci-base"; export APK_STUB_INSTALLED_PKGS; _pre)" "a conflicting package"
assert_eq '1 "fail" "no_core" []' "$(_fresh; _sysroot 25.12.5 powerpc_8548; _pre)" "no xray core for the processor"
mv "$www/raw/v20261105.1200/gatygo/files/lib/core.pin" "$tmp/core.pin.away"
assert_eq '1 "fail" "no_core" []' "$(_fresh; _pre)" "the new version has no core.pin"
mv "$tmp/core.pin.away" "$www/raw/v20261105.1200/gatygo/files/lib/core.pin"
uci set gatygo.main.release_raw=http://127.0.0.1:1/raw
assert_eq '1 "fail" "no_answer" []' "$(_fresh; _pre)" "raw files do not answer: no_answer, not a missing core"
uci set gatygo.main.release_raw=http://127.0.0.1:8793/raw
# only a 404 says that the file is not there; GitHub's limit of requests or a failure of its own is
# worth another try, whatever was asked for
for _f in releases/latest releases/tags/v20261027.1753 raw/v20261105.1200/gatygo/files/lib/core.pin; do
    for _c in 403 429 503; do
        echo "$_c" > "$www/$_f.status"
        assert_eq '1 "fail" "no_release" []' "$(_fresh; _pre)" "HTTP $_c for $_f: no_release"
    done
    rm -f "$www/$_f.status"
done
mv "$www/releases/latest" "$tmp/latest.json"
assert_eq '1 "fail" "no_release" []' "$(_fresh; _pre)" "no release at all"
mv "$tmp/latest.json" "$www/releases/latest"
# _mounts LINE... — a fresh root with this /proc/mounts (the container has no /overlay: the check looks at /)
_mounts() { _sysroot 25.12.5 aarch64_generic; mkdir -p "$GATYGO_SYSROOT/proc"; printf '%s\n' "$@" > "$GATYGO_SYSROOT/proc/mounts"; }
_pre_core() { _pre > "$WORK/pre.out"; echo "$(cat "$WORK/pre.out") $_gatygo_up_core"; }
assert_eq '1 "fail" "no_space" ["36","29"]' "$(_fresh; FREE_KB=30000; _pre)" "too little flash for a new core (no mounts: 36 MB)"
assert_eq '0 "ok" "" [] 1' "$(_fresh; FREE_KB=24000; _mounts '/dev/ubi0_1 / ubifs rw 0 0'; _pre_core)" "ubifs: 24 MB are enough for a new core"
assert_eq '0 "ok" "" [] 1' "$(_fresh; FREE_KB=15200; _mounts '/dev/ubi0_2 / ubifs rw 0 0'; _pre_core)" "ubifs: 14.8 MB are enough (a 32 MB overlay took the core with 14.7 MB free)"
assert_eq '1 "fail" "no_space" ["14","12"]' "$(_fresh; FREE_KB=13000; _mounts '/dev/ubi0_1 / ubifs rw 0 0'; _pre)" "ubifs: less than 14 MB"
assert_eq '0 "ok" "" [] 1' "$(_fresh; FREE_KB=14500; _mounts '/dev/mtdblock6 / jffs2 rw 0 0'; _pre_core)" "jffs2: 14 MB"
assert_eq '1 "fail" "no_space" ["36","29"]' "$(_fresh; FREE_KB=30000; _mounts '/dev/sda2 / ext4 rw 0 0'; _pre)" "ext4: 36 MB"
assert_eq '0 "ok" "" [] 1' "$(_fresh; FREE_KB=37000; _mounts '/dev/sda2 / ext4 rw 0 0'; _pre_core)" "ext4: 37 MB are enough"
assert_eq '0 "ok" "" [] 1' "$(_fresh; FREE_KB=24000; _mounts 'tmpfs / tmpfs rw 0 0' '/dev/ubi0_1 / ubifs rw 0 0'; _pre_core)" "two mounts on one point: the last one counts"
assert_eq '1 "fail" "no_space" ["36","23"]' "$(_fresh; FREE_KB=24000; _mounts '/dev/ubi0_1 / ubifs rw 0 0' 'tmpfs / tmpfs rw 0 0'; _pre)" "two mounts on one point, the other way round: the last one counts"
assert_eq '0 "ok" "" [] 0' "$(_fresh; FREE_KB=3000; echo "$NEWPIN" > "$GATYGO_CORE_DIR/pin"; _pre > "$WORK/pre.out"; echo "$(cat "$WORK/pre.out") $_gatygo_up_core")" \
    "the same core: 2 MB of flash are enough"
echo "2222222222222222222222222222222222222222222222222222222222222222  v26.9.9/Xray-linux-arm64-v8a.zip" > "$GATYGO_CORE_DIR/pin"
assert_eq '1 "fail" "no_space" ["2","1"]' "$(_fresh; FREE_KB=1500; echo "$NEWPIN" > "$GATYGO_CORE_DIR/pin"; _pre)" "the same core: less than 2 MB"
echo "2222222222222222222222222222222222222222222222222222222222222222  v26.9.9/Xray-linux-arm64-v8a.zip" > "$GATYGO_CORE_DIR/pin"
assert_eq '1 "fail" "no_memory" ["30","19"]' "$(_fresh; FREE_TMP_KB=20000; _pre)" "too little memory for a new core"

# --- the download
_release "$www/releases/latest" 20261105.1200 "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
_r=$(_fresh; _pre >/dev/null; gatygo_upgrade_download "$WORK" >/dev/null 2>&1
    echo "$? $(_j .steps.check) $(_j .steps.download) $(_j .code)")
assert_eq '1 "ok" "fail" "checksum"' "$_r" "a damaged file"
_latest_ok

mv "$www/assets/luci-app-gatygo-20261027.1753-r1.apk" "$tmp/old-luci.apk"
_r=$(_fresh; _pre >/dev/null; gatygo_upgrade_download "$WORK" >/dev/null 2>&1; echo "$? $(_j .steps.download) $(_j .code)")
assert_eq '1 "fail" "download_failed"' "$_r" "a package is not there"
mv "$tmp/old-luci.apk" "$www/assets/luci-app-gatygo-20261027.1753-r1.apk"

_r=$(_fresh; _pre >/dev/null
    APK_STUB_SIMULATE_RC=1 APK_STUB_SIMULATE_OUT="ERROR: unable to select packages:
  kmod-nft-foo (no such package):
    required by: gatygo-20261105.1200-r1[kmod-nft-foo]
  libfoo2 (no such package):
    required by: gatygo-20261105.1200-r1[libfoo2]"
    export APK_STUB_SIMULATE_RC APK_STUB_SIMULATE_OUT
    gatygo_upgrade_download "$WORK" >/dev/null 2>&1; echo "$? $(_j .steps.download) $(_j .code) $(_j .args)")
assert_eq '1 "fail" "deps" ["kmod-nft-foo libfoo2"]' "$_r" "the feeds miss a dependency"
_r=$(_fresh; _pre >/dev/null; APK_STUB_SIMULATE_RC=1 gatygo_upgrade_download "$WORK" >/dev/null 2>&1; echo "$(_j .code) $(_j .args)")
assert_eq '"deps" [""]' "$_r" "the feeds refuse without naming a package"

# the feeds' index lives in tmpfs (gone after a reboot): it is fetched before apk resolves anything
_r=$(_fresh; : > "$APK_STUB_LOG"; _pre >/dev/null; gatygo_upgrade_download "$WORK" >/dev/null 2>&1
    grep -E '^(update|add --simulate)' "$APK_STUB_LOG" | cut -d' ' -f1-2 | tr '\n' ','; echo)
assert_eq "update,add --simulate," "$_r" "the feeds' index is fetched before the simulation"
_r=$(_fresh; _pre >/dev/null; APK_STUB_UPDATE_RC=1 gatygo_upgrade_download "$WORK" >/dev/null 2>&1; echo "$? $(_j .steps.download)")
assert_eq '0 "ok"' "$_r" "an index that does not come is not a refusal by itself"
# df answering something else than a number refuses, it does not kill the run
assert_eq '1 "fail" "no_space" ["36","0"]' "$(_fresh; FREE_KB='12%'; _pre)" "free space that is not a number"

# --- nothing was installed by any of the above
assert_exit 0 "the simulations are in the apk log" grep -q -- '^add --simulate' "$APK_STUB_LOG"
assert_eq "0" "$(grep '^add' "$APK_STUB_LOG" | grep -vc -- '--simulate')" "apk add only ever simulated"


# === install, core, rebuild, roll back
export GATYGO_UPGRADE_TARGET="$tmp/newlib" GATYGO_BIN=/src/tests/stubs/gatygo-cli GATYGO_INIT=/src/tests/stubs/gatygo-init
export GATYGO_CLI_LOG="$tmp/cli.log" GATYGO_INIT_LOG="$tmp/init.log" APK_STUB_ADDED="$tmp/added" GATYGO_UPGRADE_SETTLE=0
mkdir -p "$GATYGO_UPGRADE_TARGET"
echo 20261105.1200 > "$GATYGO_UPGRADE_TARGET/version"
# the new version's core.sh: FAKE_CORE says what gatygo_core_ensure did, FAKE_WHY the cause it noted; a new core replaces the
# file (a new inode, as the real one does with xray.new)
cat > "$GATYGO_UPGRADE_TARGET/core.sh" <<'EOF'
gatygo_core_ensure() {
    _gatygo_why=${FAKE_WHY:-}
    case ${FAKE_CORE:-ready} in
        none) echo "$_gatygo_why"; return 1 ;;
        installed) echo new > "$GATYGO_CORE_DIR/xray.new"; mv "$GATYGO_CORE_DIR/xray.new" "$GATYGO_CORE_DIR/xray"
            echo newpin > "$GATYGO_CORE_DIR/pin" ;;
    esac
    echo "${FAKE_CORE:-ready}"
}
EOF
# xray as procd reports it: RUNNING (default 1); with PID_FILE the pid changes on every look
gatygo_xray_running() { [ "${RUNNING:-1}" = 1 ]; }
gatygo_xray_pid() {
    [ -n "${PID_FILE:-}" ] || { echo 4242; return; }
    _n=$(cat "$PID_FILE" 2>/dev/null || echo 100); echo $((_n + 1)) > "$PID_FILE"; echo "$_n"
}
# _setup — the router before the upgrade: old core and pin, old config, empty logs
_setup() {
    GATYGO_RUN=$(mktemp -d)
    rm -rf "$GATYGO_STATE" "$GATYGO_CORE_DIR" "$GATYGO_CORE_DIR.prev"
    mkdir -p "$GATYGO_STATE" "$GATYGO_CORE_DIR"
    echo '{"v":"old"}' > "$GATYGO_STATE/xray.json"
    echo '{"sub":"cached"}' > "$GATYGO_STATE/subscription.json"
    echo '{"checked":1,"version":"20261105.1200"}' > "$GATYGO_STATE/upgrade-latest.json"
    echo old > "$GATYGO_CORE_DIR/xray"; echo oldpin > "$GATYGO_CORE_DIR/pin"
    : > "$APK_STUB_LOG"; : > "$APK_STUB_ADDED"; : > "$GATYGO_INIT_LOG"; : > "$GATYGO_CLI_LOG"
}
# _run — the whole upgrade; prints "<exit> <state> <code> <rolled_back> <core step> <restart step>"
_run() {
    gatygo_upgrade_run >/dev/null 2>&1
    echo "$? $(_j .state) $(_j .code) $(_j .rolled_back) $(_j .steps.core) $(_j .steps.restart)"
}
_added() { sed -n "s#.*/\($1\)/\(.*\)#\1/\2#p" "$APK_STUB_ADDED" | tr '\n' ' '; }
_starts() { grep -c '^start$' "$GATYGO_INIT_LOG"; }
_clean() {
    ls -d "$GATYGO_RUN/update.lock" "$GATYGO_RUN/upgrade.lock" "$GATYGO_CORE_DIR.prev" /tmp/gatygo-upgrade.* 2>/dev/null | wc -l | tr -d ' '
}

_r=$(_setup; _run; echo "$(_added new)/ $(_added old)/ $(_starts) $(cat "$GATYGO_CORE_DIR/xray") $(cat "$GATYGO_STATE/xray.json") $(_clean)")
assert_eq '0 "ok" "" false "skip" "ok"
new/gatygo.apk new/luci-app-gatygo.apk / / 1 old {"v":"new"} 0' "$_r" "success, the same core: new packages once, one start, nothing left over"

_r=$(_setup; export FAKE_CORE=installed FAKE_WHY=no_room; _run; echo "$(cat "$GATYGO_CORE_DIR/xray") $(cat "$GATYGO_CORE_DIR/pin") $(_clean)")
assert_eq '0 "ok" "" false "ok" "ok"
new newpin 0' "$_r" "success, a new core: the old one is gone"

assert_eq '0 "ok" "" false "warn" "ok"' "$(_setup; export FAKE_CORE=kept; _run)" "the old core kept: success with a warning"
_r=$(for w in download no_room no_memory damaged; do _setup; export FAKE_CORE=kept FAKE_WHY=$w; _run; _j .core_why; done)
assert_eq '0 "ok" "" false "warn" "ok"
"download"
0 "ok" "" false "warn" "ok"
"no_room"
0 "ok" "" false "warn" "ok"
"no_memory"
0 "ok" "" false "warn" "ok"
"damaged"' "$_r" "and why the new one is not in place"

_r=$(_setup; export FAKE_CORE=none; _run; echo "$(_added old)/ $(cat "$GATYGO_STATE/xray.json") $(cat "$GATYGO_CORE_DIR/xray") $(_starts) $(_clean)"
    tr '\n' ' ' < "$GATYGO_INIT_LOG")
assert_eq '1 "failed" "core_failed" true "fail" "todo"
old/gatygo.apk old/luci-app-gatygo.apk / {"v":"old"} old 1 0
stop start ' "$_r" "no core: the new version stopped, rolled back and started again"

_r=$(_setup; export FAKE_CORE=none FAKE_WHY=no_memory; _run; _j .args)
assert_eq '1 "failed" "core_failed" true "fail" "todo"
["no_memory"]' "$_r" "no core: the page gets the cause"

_r=$(_setup; export APK_STUB_ADD_FAIL=/new/; _run; echo "$(_j .steps.install) $(_added old)/ $(_clean)")
assert_eq '1 "failed" "install_failed" true "todo" "todo"
"fail" old/gatygo.apk old/luci-app-gatygo.apk / 0' "$_r" "apk refused: rolled back"

_r=$(_setup; export FAKE_CORE=installed GATYGO_CLI_APPLY_RC=1; _run
    echo "$(cat "$GATYGO_CORE_DIR/xray") $(cat "$GATYGO_CORE_DIR/pin") $(cat "$GATYGO_STATE/xray.json") $(_clean)")
assert_eq '1 "failed" "config_failed" true "ok" "fail"
old oldpin {"v":"old"} 0' "$_r" "the config does not build: the old core, pin and config are back"

_r=$(_setup; export GATYGO_CLI_APPLY_RC=2; _run)
assert_eq '1 "failed" "not_started" true "skip" "fail"' "$_r" "the rebuild waited in vain for the update lock"

_r=$(_setup; export PID_FILE="$GATYGO_RUN/pid"; _run; echo "$(cat "$GATYGO_STATE/xray.json") $(_clean)")
assert_eq '1 "failed" "not_started" true "skip" "fail"
{"v":"old"} 0' "$_r" "xray does not stay up: rolled back, the old config is back"

_r=$(_setup; export RUNNING=0 GATYGO_CLI_VERSION=20261105.1200; _run; _starts)
assert_eq '0 "ok" "" false "skip" "ok"
0' "$_r" "a VPN stopped by hand stays stopped"
_r=$(_setup; export RUNNING=0; _run)
assert_eq '0 "ok" "" false "skip" "ok"' "$_r" "the version is asked of the installed library, not of the executor's copy"
_r=$(_setup; export RUNNING=0 GATYGO_CLI_VERSION=20261027.1753; _run; _starts)
assert_eq '1 "failed" "not_started" true "skip" "fail"
0' "$_r" "stopped, and the new version does not answer: rolled back, still stopped"

_r=$(_setup; : > "$SYSLOG_STUB_FILE"; export FAKE_CORE=none APK_STUB_ADD_FAIL=/; _run; grep -c 'install_failed' "$SYSLOG_STUB_FILE")
assert_eq '1 "failed" "rollback_failed" false "todo" "todo"
1' "$_r" "the rollback fails too, and the log keeps why the upgrade failed"
# apk refuses both installs (another apk holds its database): nothing changed, nothing to put back
echo 20261027.1753 > "$GATYGO_UPGRADE_TARGET/version"
_r=$(_setup; export APK_STUB_ADD_FAIL=/; _run)
echo 20261105.1200 > "$GATYGO_UPGRADE_TARGET/version"
assert_eq '1 "failed" "install_failed" true "todo" "todo"' "$_r" "apk refused everything, the installed version is the old one: rolled back, not rollback_failed"
# apk waits for its database instead of failing at once
_r=$(_setup; export APK_STUB_WAIT_LOG="$GATYGO_RUN/wait.log"; _run >/dev/null; sort -u "$APK_STUB_WAIT_LOG" | tr '\n' ',')
assert_eq "60 add,60 update," "$_r" "apk waits for its database lock"
# the installed version's processes see their own library and defaults, not the executor's
_r=$(_setup; export GATYGO_INIT_ENV_LOG="$GATYGO_RUN/env.log"; _run >/dev/null; sort -u "$GATYGO_INIT_ENV_LOG")
assert_eq "lib=none" "$_r" "the init script does not get the executor's library copy"
_r=$(GATYGO_STATE=/etc/gatygo GATYGO_RUN=/var/run/gatygo GATYGO_ASSETS=/usr/share/xray GATYGO_CORE_DIR=/usr/lib/gatygo/core \
    GATYGO_XRAY=/usr/lib/gatygo/core/xray GATYGO_SYSROOT=; _gatygo_upgrade_env | tr '\n' ' ')
assert_eq "-u GATYGO_LIB -u GATYGO_STATE -u GATYGO_RUN -u GATYGO_ASSETS -u GATYGO_CORE_DIR -u GATYGO_XRAY -u GATYGO_SYSROOT " "$_r" \
    "paths that are only this version's defaults are left to the installed version"
assert_eq "-u GATYGO_LIB " "$(GATYGO_ASSETS="$tmp/assets"; _gatygo_upgrade_env | tr '\n' ' ')" "paths set on purpose are kept"
# no room for its work dir: a failure the page shows, nothing written elsewhere
_r=$(_setup; export GATYGO_UPGRADE_TMP=/nonexistent; _run; ls /release.json /new /state 2>/dev/null | wc -l | tr -d ' ')
assert_eq '1 "failed" "no_memory" false "todo" "todo"
0' "$_r" "no work dir: no_memory, nothing on the flash"
# a relative state path is never emptied
_r=$(cd "$(mktemp -d)" && mkdir rel && echo keep > rel/keep && W=$(mktemp -d) && mkdir "$W/state" \
    && GATYGO_STATE=rel GATYGO_RUN=$(mktemp -d) && gatygo_upgrade_begin a b && _gatygo_up_running=0 \
    && { gatygo_upgrade_rollback "$W" >/dev/null 2>&1; echo "$? $(cat rel/keep)"; })
assert_eq "1 keep" "$_r" "the rollback does not empty a relative state path"

_r=$(_setup; rm -f "$GATYGO_STATE"/*; export RUNNING=0; _run)
assert_eq '0 "ok" "" false "skip" "ok"' "$_r" "no subscription yet"
_r=$(_setup; rm -f "$GATYGO_STATE/subscription.json"; export RUNNING=0 GATYGO_CLI_APPLY_RC=1; _run)
assert_eq '0 "ok" "" false "skip" "ok"' "$_r" "a link whose subscription never came: nothing to rebuild, no rollback"

# an update that holds the lock longer than the rebuild waits: wait for it again, no rollback
_r=$(_setup; export GATYGO_CLI_APPLY_BUSY_ONCE="$GATYGO_RUN/busy-once"; _run)
assert_eq '0 "ok" "" false "skip" "ok"' "$_r" "the rebuild waits out a long update"
# a cron update that slips in after the failed rebuild: the rollback waits for it, then puts the old config back
_r=$(_setup; export GATYGO_CLI_APPLY_RACE=1; _run; sleep 3; cat "$GATYGO_STATE/xray.json")
assert_eq '1 "failed" "config_failed" true "skip" "fail"
{"v":"old"}' "$_r" "the rollback takes the update lock: a cron update cannot write over it"

# the shell it was started from goes away (ssh dropped): the upgrade goes on
_r=$(_setup; export APK_STUB_ADD_SLEEP=2
    ( gatygo_upgrade_run >/dev/null 2>&1 ) &
    _bg=$!
    for _ in $(seq 1 50); do [ "$(_j .steps.install 2>/dev/null)" = '"now"' ] && break; sleep 0.1; done
    kill -HUP "$_bg"; wait "$_bg"
    _j .state)
assert_eq '"ok"' "$_r" "a hangup does not stop the upgrade"

_r=$(_setup; sleep 30 & _s=$!; mkdir -p "$GATYGO_RUN/upgrade.lock"; echo "$_s" > "$GATYGO_RUN/upgrade.lock/pid"
    gatygo_upgrade_run >/dev/null 2>&1; echo "$? $(ls "$GATYGO_RUN" | tr '\n' ' ')$(grep -c . "$APK_STUB_LOG")"; kill "$_s")
assert_eq "0 upgrade.lock 0" "$_r" "another upgrade runs: nothing touched"

_r=$(_setup; sleep 30 & _s=$!; mkdir -p "$GATYGO_RUN/update.lock"; echo "$_s" > "$GATYGO_RUN/update.lock/pid"
    _run; [ "$(cat "$GATYGO_RUN/update.lock/pid")" = "$_s" ] && echo "its lock stays"; kill "$_s")
assert_eq '1 "failed" "busy" false "todo" "todo"
its lock stays' "$_r" "an update runs: busy, and the update keeps its lock"

# a periodic update while the packages install waits its turn (the update lock)
_r=$(_setup; echo '{"sub":"before"}' > "$GATYGO_STATE/subscription.json"; : > "$SYSLOG_STUB_FILE"
    export APK_STUB_ADD_SLEEP=3
    ( gatygo_upgrade_run >/dev/null 2>&1 ) &
    _bg=$!
    for _ in $(seq 1 50); do [ "$(_j .steps.install 2>/dev/null)" = '"now"' ] && break; sleep 0.1; done
    sh /src/gatygo/files/gatygo update >/dev/null 2>&1
    wait "$_bg"
    echo "$(grep -c 'update: after the gatygo upgrade' "$SYSLOG_STUB_FILE") $(_j .state)"
    cat "$GATYGO_STATE/subscription.json")
assert_eq '1 "ok"
{"sub":"before"}' "$_r" "cron during the install waits: the subscription is not touched"
_r=$(_setup; : > "$SYSLOG_STUB_FILE"; export APK_STUB_ADD_SLEEP=3 GATYGO_CLI_UPDATE_MARK="$GATYGO_RUN/updated"
    ( gatygo_upgrade_run >/dev/null 2>&1 ) &
    _bg=$!
    for _ in $(seq 1 50); do [ "$(_j .steps.install 2>/dev/null)" = '"now"' ] && break; sleep 0.1; done
    sh /src/gatygo/files/gatygo update >/dev/null 2>&1
    wait "$_bg"; sleep 2
    ls "$GATYGO_RUN" | grep -c '^updated$')
assert_eq "1" "$_r" "the update cron asked for during the upgrade runs after it"

# --- CLI: the executor runs from a copy of the library and leaves nothing in /tmp
CLI=/src/gatygo/files/gatygo
uci set gatygo.main.release_api=http://127.0.0.1:1/releases
_r=$(_setup; sh "$CLI" upgrade run >/dev/null 2>&1; echo "$? $(_j .state) $(_j .code) $(ls -d /tmp/gatygo-upgrade.* 2>/dev/null | wc -l | tr -d ' ')"
    sh "$CLI" upgrade dismiss; echo "$? $(ls "$GATYGO_RUN" | tr '\n' ' ')")
assert_eq '1 "failed" "no_answer" 0
0 ' "$_r" "cli: upgrade run fails cleanly, dismiss drops the progress file"
uci set gatygo.main.release_api=http://127.0.0.1:8793/releases
_r=$(_setup; sleep 30 & _s=$!; mkdir -p "$GATYGO_RUN/upgrade.lock"; echo "$_s" > "$GATYGO_RUN/upgrade.lock/pid"
    echo '{"state":"running"}' > "$GATYGO_RUN/upgrade.json"
    sh "$CLI" upgrade running; echo "running $?"
    sh "$CLI" upgrade dismiss; echo "$(_j .state)"
    kill "$_s"; wait "$_s" 2>/dev/null
    sh "$CLI" upgrade running; echo "running $?")
assert_eq 'running 0
"running"
running 1' "$_r" "cli: running while the executor lives; dismiss leaves a running upgrade alone"
assert_exit 1 "cli: unknown upgrade action" sh "$CLI" upgrade nonsense
_r=$(_setup; GATYGO_UPGRADE_TMP=/nonexistent sh "$CLI" upgrade run >/dev/null 2>&1; echo "$(_j .state) $(_j .code)")
assert_eq '"failed" "no_memory"' "$_r" "cli: no room for the library copy: a failure the page shows"
# start: the check, the launch and the wait for the runner's lock, one caller at a time
uci set gatygo.main.release_api=http://127.0.0.1:1/releases
_r=$(_setup; sleep 30 & _s=$!; mkdir -p "$GATYGO_RUN/upgrade.lock"; echo "$_s" > "$GATYGO_RUN/upgrade.lock/pid"
    sh "$CLI" upgrade start; kill "$_s")
assert_eq '{"started":false}' "$_r" "cli: start while an upgrade runs"
_r=$(_setup; mkdir -p "$GATYGO_RUN/upgrade-start.lock"
    sh "$CLI" upgrade start; rm -rf "$GATYGO_RUN/upgrade-start.lock")
assert_eq '{"started":false}' "$_r" "cli: start while another start is under way"
_r=$(_setup; sh "$CLI" upgrade start; sleep 1; echo "$(_j .code) $(ls -d "$GATYGO_RUN"/*.lock 2>/dev/null | wc -l | tr -d ' ')")
assert_eq '{"started":true}
"no_answer" 0' "$_r" "cli: start launches the runner; nothing locked afterwards"
uci set gatygo.main.release_api=http://127.0.0.1:8793/releases
_r=$(_setup; PATH="$tmp/full:$PATH" sh "$CLI" upgrade start; ls -d "$GATYGO_RUN"/*.lock 2>/dev/null; ls "$GATYGO_RUN" | grep -c upgrade.json)
assert_eq '{"started":false,"code":"no_memory"}
0' "$_r" "cli: start with a full /tmp says so, nothing is launched"
# the page asks these every few seconds: no settings to read for them
mkdir -p "$tmp/uci-count"
printf '#!/bin/sh\necho x >> "%s/uci-count/calls"\nexec /src/tests/stubs/uci "$@"\n' "$tmp" > "$tmp/uci-count/uci"; chmod +x "$tmp/uci-count/uci"
_r=$(_setup; PATH="$tmp/uci-count:$PATH"; sh "$CLI" upgrade running; sh "$CLI" upgrade due; sh "$CLI" upgrade dismiss
    cat "$tmp/uci-count/calls" 2>/dev/null | wc -l | tr -d ' ')
assert_eq "0" "$_r" "cli: running, due and dismiss read no settings"
# a rebuild the upgrade did not ask for waits for it: the upgrade rebuilds with the new code
uci set gatygo.main.sub_url=https://panel.example.com/sub/x
_r=$(_setup; : > "$SYSLOG_STUB_FILE"; sleep 30 & _s=$!; mkdir -p "$GATYGO_RUN/upgrade.lock"; echo "$_s" > "$GATYGO_RUN/upgrade.lock/pid"
    sh "$CLI" apply; echo "$? $(grep -c 'apply: the gatygo upgrade' "$SYSLOG_STUB_FILE")"
    GATYGO_UPGRADE_RUN=1 sh "$CLI" apply >/dev/null 2>&1; echo "upgrade's own: $?"; kill "$_s")
assert_eq '0 1
upgrade'"'"'s own: 1' "$_r" "cli: apply during an upgrade is left to it; the upgrade's own apply runs"
uci delete gatygo.main.sub_url

kill "$_srv" 2>/dev/null
rm -rf "$tmp"
report
