# Runs on the Redmi in Termux (run-as com.termux sh fast-fetch.sh 地址 字节数 存成 段数): download one file from the Mac in
# that many ranges at once (one connection over Tailscale gets ~90 KB/s, 16 at once ~640 KB/s, 10-29), then join them.
# A connection that stalls (10-29: one of 16 sat at 24 KB for five minutes) gives up after 4 s and its range goes again.
export LD_LIBRARY_PATH=/data/data/com.termux/files/usr/lib
C=/data/data/com.termux/files/usr/bin/curl
url=$1; size=$2; out=$3; n=$4
dir=$out.parts; rm -rf "$dir"; mkdir -p "$dir"
part=$(( (size + n - 1) / n )); i=0
while [ $i -lt $n ]; do
    a=$((i * part)); [ $a -ge "$size" ] && break
    b=$((a + part - 1)); [ $b -ge "$size" ] && b=$((size - 1))
    $C -sf --connect-timeout 5 --speed-time 4 --speed-limit 2000 -m 60 --retry 3 -r $a-$b -o "$dir/$i" "$url" &
    i=$((i + 1))
done
wait
# a range that failed or came back short is fetched again (10-29: one of 16 went missing over the school Wi-Fi)
for try in 1 2 3 4 5; do
    bad=0; j=0
    while [ $j -lt $i ]; do
        a=$((j * part)); b=$((a + part - 1)); [ $b -ge "$size" ] && b=$((size - 1))
        if [ "$(wc -c < "$dir/$j" 2>/dev/null || echo 0)" -ne $((b - a + 1)) ]; then
            bad=1; $C -sf --connect-timeout 5 --speed-time 4 --speed-limit 2000 -m 60 --retry 3 -r $a-$b -o "$dir/$j" "$url" &
        fi
        j=$((j + 1))
    done
    wait
    [ $bad = 0 ] && break
done
: > "$out"; j=0
while [ $j -lt $i ]; do cat "$dir/$j" >> "$out"; j=$((j + 1)); done
rm -rf "$dir"
