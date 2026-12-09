#!/bin/bash
# Quick install on his Redmi (10-29: 「十秒之内搞完」). adb install sent the whole ~50 MB APK at ~260 KB/s over Tailscale
# to the school (3 min); the Redmi downloading it over HTTP itself gets ~1 MB/s, and most of the APK is the same as the
# build it already has. So: build the fast APK, make a zstd patch against the APK installed on the Redmi (fast builds
# are reproducible: rebuilding the installed source gave the same md5, 10-29), push only the patch, rebuild the APK
# there in Termux (it can read /data/app/…/base.apk), check its md5 and pipe it to pm install. When the installed APK
# is not the one the Mac last sent (installed some other way), the whole APK goes once. Either way the Redmi downloads
# it from the Mac in 16 ranges at once (fast-serve.py, fast-fetch.sh): ~640 KB/s instead of ~90.
#   Android/fast-install.sh            build and install
#   NOBUILD=1 Android/fast-install.sh  install the APK already built
#   ALLOW_DROP="原因" Android/fast-install.sh  install even though the Redmi's build has commits this one lacks
# The Redmi is found by redmi_adb.py probe, never at a fixed address: Android's wireless debugging port is a random one
# in 30000-49999 and changes each time it is switched on (11-20: 36095, 42623, 38657 in one morning; the old
# DEV=<redmi-ip>:5555 default was never it). Before anything is sent, redmi_adb.py check-lineage: the commit this
# APK was built from (assets/ark_build.gitrev) has to contain the one installed on the Redmi, or the install would take
# features off the phone (11-20: main's 58 went over the clicker branch's 57 and 触控板, 老板键, 蓝牙连点 were gone).
set -euo pipefail
cd "$(dirname "$0")"
ADB=${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}
REDMI=${REDMI_ADB_PY:-$HOME/Money/手机迁移/dsh_web/redmi_adb.py}
PY=${PYTHON3:-/opt/homebrew/bin/python3}
export REDMI_ADB="$ADB"         # redmi_adb.py talks to the Redmi through the same adb as this script
# an ALLOW_DROP of only spaces is no reason: trimmed, it is empty and the lineage refusal stands
DROP=$(printf '%s' "${ALLOW_DROP:-}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
REPO=$(cd .. && pwd)
# the Mac's Tailscale address, where the Redmi downloads from: MAC env > ~/.config/ark/push.env > tailscale ip -4
if [ -z "${MAC:-}" ] && [ -f "$HOME/.config/ark/push.env" ]; then
    MAC=$(sed -n 's/^ARK_MAC_TS_IP=//p' "$HOME/.config/ark/push.env" | head -1 | tr -d "\"' ")
fi
if [ -z "${MAC:-}" ]; then
    TS_BIN=$(command -v tailscale || ([ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ] && echo /Applications/Tailscale.app/Contents/MacOS/Tailscale) || true)
    [ -n "$TS_BIN" ] && MAC=$("$TS_BIN" ip -4 2>/dev/null | head -1) || true
fi
if [ -z "${MAC:-}" ]; then
    echo "未设置 MAC（可通过环境变量 MAC 或 ~/.config/ark/push.env 的 ARK_MAC_TS_IP 指定本机 Tailscale IP），没装" >&2
    exit 1
fi
PORT=8791
PKG=com.herclyon.arkremote
APK=../.build/Android/app/outputs/apk/fast/app-fast.apk
KEEP=../.build/fast-install    # last.apk = the same bytes as the APK installed on the Redmi
TX=/data/data/com.termux/files
T=$TX/home/fastinst
t0=$(date +%s)

cleanup_build() {
    [ -n "${srv:-}" ] && kill "$srv" 2>/dev/null || true
    if [ -z "${NOBUILD:-}" ]; then
        gradle --stop >/dev/null 2>&1 || true
        pkill -f "KotlinCompileDaemon.*kotlin-compiler-in-arkremote" 2>/dev/null || true
    fi
}
trap cleanup_build EXIT
if [ -z "${NOBUILD:-}" ]; then
    # the build's own exit status decides: a failure whose lines are not 「e: 」/「error:」 used to fall through and
    # install the APK of the build before. --no-daemon ensures no JVM daemon lingers after build.
    if ! log=$(skip gradle --no-daemon -p . -I fast-swift.init.gradle.kts :app:assembleFast -q 2>&1); then
        printf '%s\n' "$log" | grep -E "^e: |error:" || printf '%s\n' "$log" | tail -20
        echo "编译没过，没装" >&2
        exit 1
    fi
fi
if [ ! -f "$APK" ]; then
    echo "找不到 $APK（NOBUILD=1 时要先编过一次），没装" >&2
    exit 1
fi
t1=$(date +%s)
# --json: stdout is the JSON alone; the exit status is the verdict (0 found, 1 scan incomplete, 2 none in the whole
# range, 3 open but not paired, 4 Tailscale) and only 0 has a serial
if [ ! -f "$REDMI" ]; then
    # python3 on a missing file exits 2 too, which would read as 「整段扫完确无」
    echo "找不到 $REDMI（REDMI_ADB_PY 可以指到别处）：没找红米，没装" >&2
    exit 1
fi
probe_rc=0
probe=$("$PY" "$REDMI" probe --json) || probe_rc=$?
DEV=$(printf '%s' "$probe" | "$PY" -c 'import json, sys; print(json.load(sys.stdin).get("serial") or "")' 2>/dev/null) || DEV=""
if [ "$probe_rc" -ne 0 ] || [ -z "$DEV" ]; then
    printf '%s' "$probe" | "$PY" -c 'import json, sys; print("\n".join("  " + l for l in json.load(sys.stdin)["log"]))' >&2 2>/dev/null || true
    echo "redmi_adb.py probe 退出码 $probe_rc：没找到红米，没装（2=整段扫完确无，3=没配对，4=Tailscale，1=没扫完）" >&2
    [ "$probe_rc" -ne 0 ] || probe_rc=1
    exit "$probe_rc"
fi
lin_rc=0
"$PY" "$REDMI" check-lineage "$APK" --pkg $PKG --repo "$REPO" || lin_rc=$?
if [ "$lin_rc" -ne 0 ]; then
    if [ "$lin_rc" -eq 5 ] && [ -n "$DROP" ]; then
        echo "ALLOW_DROP：$DROP，照装"
    else
        echo "血缘检查没过（退出码 $lin_rc），没装" >&2
        exit "$lin_rc"
    fi
fi
mkdir -p "$KEEP"
size=$(stat -f%z "$APK")
sum=$(md5 -q "$APK")
# not installed / unreadable: empty, and the whole APK goes (pipefail would otherwise end the script right here)
paths=$("$ADB" -s "$DEV" shell pm path $PKG) || paths=""
# split APKs list several paths: base.apk is the one the patch is made against
all=$(printf '%s\n' "$paths" | sed -n 's/^package://p' | tr -d '\r')
base=$(printf '%s\n' "$all" | grep '/base\.apk$' | head -1) || base=""
[ -n "$base" ] || base=$(printf '%s\n' "$all" | head -1)
have=""
if [ -n "$base" ]; then
    # </dev/null: adb shell must not read this script's stdin; an empty $base would have left md5sum reading it
    have=$("$ADB" -s "$DEV" shell "md5sum $base" </dev/null | cut -d' ' -f1) || have=""
fi
want=$([ -f "$KEEP/last.apk" ] && md5 -q "$KEEP/last.apk" || echo none)
if [ "$have" = "$sum" ]; then
    echo "红米上装的就是这一版，不用装"
    exit 0
fi
rm -f "$KEEP/send"
if [ "$have" = "$want" ]; then
    zstd -q -f -9 --long=27 --patch-from="$KEEP/last.apk" "$APK" -o "$KEEP/send"
    what="patch"
else
    cp "$APK" "$KEEP/send"      # the Redmi has some other build: the whole APK, once
    what="full"
fi
bytes=$(stat -f%z "$KEEP/send")
sent=$([ $what = patch ] && echo "补丁 $((bytes / 1024)) KB" || echo "整包 $((bytes / 1048576)) MB")
# the Redmi downloads it from the Mac in 16 ranges at once: one connection over Tailscale gets ~90 KB/s, 16 ~640 KB/s
"$PY" fast-serve.py "$KEEP" "$MAC" "$PORT" >/dev/null 2>&1 &
srv=$!
"$ADB" -s "$DEV" push fast-fetch.sh /data/local/tmp/ark-fetch.sh >/dev/null
parts=$([ "$bytes" -gt 262144 ] && echo 16 || echo 1)
sleep 0.3
if [ $what = patch ]; then
    make="LD_LIBRARY_PATH=$TX/usr/lib $TX/usr/bin/zstd -q -f -d --long=27 --patch-from=$base got -o new.apk && rm got"
else
    make="mv got new.apk"
fi
# into a variable, not piped to grep -q: under pipefail, grep -q leaving at the first match can kill adb with
# SIGPIPE and turn a good package into 「不对」
made=$("$ADB" -s "$DEV" shell "chmod 644 /data/local/tmp/ark-fetch.sh; run-as com.termux sh -c 'mkdir -p $T && cd $T && \
sh /data/local/tmp/ark-fetch.sh http://$MAC:$PORT/send $bytes got $parts && $make && md5sum new.apk'") || true
case "$made" in
    *"$sum"*) ;;
    *) echo "红米上拼出来的包不对，没装"; exit 1 ;;
esac
t2=$(date +%s)
res=$("$ADB" -s "$DEV" shell "run-as com.termux cat $T/new.apk | pm install -r -S $size" 2>&1) || true
"$ADB" -s "$DEV" shell "run-as com.termux rm -f $T/new.apk" || true
printf '%s\n' "$res" | tail -1
case "$res" in
    *Success*) ;;
    *) echo "pm install 没说 Success，没装上" >&2; exit 1 ;;
esac
cp "$APK" "$KEEP/last.apk"
t3=$(date +%s)
echo "编译 $((t1 - t0)) 秒，传$sent并拼好 $((t2 - t1)) 秒，装 $((t3 - t2)) 秒，共 $((t3 - t0)) 秒"
