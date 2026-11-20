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
set -eu
cd "$(dirname "$0")"
DEV=${DEV:?请设置 DEV=<redmi-ip:port>}
ADB=${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}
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

if [ -z "${NOBUILD:-}" ]; then
    if skip gradle -p . -I fast-swift.init.gradle.kts :app:assembleFast -q 2>&1 | grep -E "^e: |error:"; then exit 1; fi
fi
t1=$(date +%s)
mkdir -p "$KEEP"
size=$(stat -f%z "$APK")
sum=$(md5 -q "$APK")
base=$("$ADB" -s "$DEV" shell pm path $PKG | head -1 | sed 's/^package://' | tr -d '\r')
have=$("$ADB" -s "$DEV" shell "md5sum $base" | cut -d' ' -f1)
want=$([ -f "$KEEP/last.apk" ] && md5 -q "$KEEP/last.apk" || echo none)
if [ "$have" = "$sum" ]; then
    echo "红米上装的就是这一版，不用装"
    exit 0
fi
rm -f "$KEEP/send"
if [ "$have" = "$want" ]; then
    zstd -q -f -9 --long=27 --patch-from="$KEEP/last.apk" "$APK" -o "$KEEP/send"
    what=patch
else
    cp "$APK" "$KEEP/send"      # the Redmi has some other build: the whole APK, once
    what=full
fi
bytes=$(stat -f%z "$KEEP/send")
sent=$([ $what = patch ] && echo "补丁 $((bytes / 1024)) KB" || echo "整包 $((bytes / 1048576)) MB")
# the Redmi downloads it from the Mac in 16 ranges at once: one connection over Tailscale gets ~90 KB/s, 16 ~640 KB/s
python3 fast-serve.py "$KEEP" "$MAC" "$PORT" >/dev/null 2>&1 &
srv=$!
trap 'kill $srv 2>/dev/null' EXIT
"$ADB" -s "$DEV" push fast-fetch.sh /data/local/tmp/ark-fetch.sh >/dev/null
parts=$([ "$bytes" -gt 262144 ] && echo 16 || echo 1)
sleep 0.3
if [ $what = patch ]; then
    make="LD_LIBRARY_PATH=$TX/usr/lib $TX/usr/bin/zstd -q -f -d --long=27 --patch-from=$base got -o new.apk && rm got"
else
    make="mv got new.apk"
fi
"$ADB" -s "$DEV" shell "chmod 644 /data/local/tmp/ark-fetch.sh; run-as com.termux sh -c 'mkdir -p $T && cd $T && \
sh /data/local/tmp/ark-fetch.sh http://$MAC:$PORT/send $bytes got $parts && $make && md5sum new.apk'" \
    | grep -q "$sum" || { echo "红米上拼出来的包不对，没装"; exit 1; }
t2=$(date +%s)
"$ADB" -s "$DEV" shell "run-as com.termux cat $T/new.apk | pm install -r -S $size" | tail -1
"$ADB" -s "$DEV" shell "run-as com.termux rm -f $T/new.apk"
cp "$APK" "$KEEP/last.apk"
t3=$(date +%s)
echo "编译 $((t1 - t0)) 秒，传$sent并拼好 $((t2 - t1)) 秒，装 $((t3 - t2)) 秒，共 $((t3 - t0)) 秒"
