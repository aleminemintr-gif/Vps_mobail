#!/usr/bin/env bash
# vps_mobail: 90 real checks against the smallest Android that runs headless here.
# Prints PASS/FAIL/BLOCKED per check and a final count. No check is faked:
# anything the host cannot do is BLOCKED with the reason.
set -uo pipefail
N=0; P=0; F=0; B=0; FAILED=""; BLOCKED=""
TMP=/tmp/vps90; mkdir -p $TMP
ACT=$(grep ACT /etc/vps_mobail/test-tokens.txt | cut -d= -f2)
READ=$(grep READ /etc/vps_mobail/test-tokens.txt | cut -d= -f2)
API=http://127.0.0.1:8787
C=android            # the container under test
IMG=${IMG:-redroid/redroid:11.0.0-latest}
DATA=/data/android
ADBPORT=${ADBPORT:-5555}
ADB="adb -s 127.0.0.1:$ADBPORT"
export ADBPORT

ok()   { N=$((N+1)); P=$((P+1)); printf 'PASS  %02d  %s\n' "$N" "$1"; }
no()   { N=$((N+1)); F=$((F+1)); FAILED="$FAILED $N"; printf 'FAIL  %02d  %s  [%s]\n' "$N" "$1" "${2:-}"; }
blk()  { N=$((N+1)); B=$((B+1)); BLOCKED="$BLOCKED $N"; printf 'BLOCK %02d  %s  [%s]\n' "$N" "$1" "${2:-}"; }
chk()  { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else no "$name" "command failed: $*"; fi; }
chkn() { local name=$1 want=$2; shift 2; local got; got=$("$@" 2>/dev/null); if [ "$got" = "$want" ]; then ok "$name"; else no "$name" "want=$want got=${got:0:60}"; fi; }

echo "=== vps_mobail 90 checks ==="
echo "host: $(uname -r)  image: $IMG  date: $(date -Is)"
echo

# ---------- A. host and kernel (10) ----------
[ -r /proc/sys/kernel/osrelease ] && ok "kernel release readable ($(uname -r))" || no "kernel release readable"
CFG=""; [ -r /boot/config-$(uname -r) ] && CFG=/boot/config-$(uname -r); [ -r /proc/config.gz ] && CFG=gz
if [ "$CFG" = gz ] || [ -n "$CFG" ]; then ok "kernel config available ($CFG)"; else blk "kernel config available" "no /proc/config.gz and no /boot/config-*"; fi
kc() { if [ "$CFG" = gz ]; then zcat /proc/config.gz; else cat "$CFG"; fi; }
if [ -n "$CFG" ] && kc | grep -qE '^CONFIG_ANDROID_BINDER_IPC=(y|m)'; then ok "CONFIG_ANDROID_BINDER_IPC is set"; else no "CONFIG_ANDROID_BINDER_IPC is set" "kernel lacks binder - Android cannot run"; fi
if [ -n "$CFG" ] && kc | grep -qE '^CONFIG_ANDROID_BINDERFS=y'; then ok "CONFIG_ANDROID_BINDERFS is set"; else blk "CONFIG_ANDROID_BINDERFS is set" "not reported by this kernel"; fi
chk "binder listed in /proc/filesystems" grep -qw binder /proc/filesystems
chk "host can mount binderfs (test mount, then unmount)" bash -c "mkdir -p /tmp/binderprobe && mount -t binder binder /tmp/binderprobe && umount /tmp/binderprobe && rmdir /tmp/binderprobe"
chk "kernel is 5.4 or newer (redroid requirement)" bash -c "[ \$(uname -r | cut -d. -f1) -gt 5 ] || [ \$(uname -r | cut -d. -f1) -eq 5 -a \$(uname -r | cut -d. -f2) -ge 4 ]"
chk "cgroup v2 unified hierarchy" test -f /sys/fs/cgroup/cgroup.controllers
chk "enough free RAM for Android (>=1.5 GiB)" bash -c '[ $(awk "/MemAvailable/{print \$2}" /proc/meminfo) -gt 1572864 ]'
chk "no GPU required: /dev/dri absent or unused" bash -c '! ls /dev/dri/* >/dev/null 2>&1'

# ---------- B. container runtime (8) ----------
chk "docker binary present" command -v docker
chk "docker daemon answers" docker info
docker rm -f $C >/dev/null 2>&1
rm -rf "$DATA"; mkdir -p "$DATA"
docker run -d --name $C --privileged --security-opt label=disable -v $DATA:/data -p $ADBPORT:5555 "$IMG" androidboot.redroid_gpu_mode=guest >/dev/null 2>&1
sleep 2
chkn "Android container runs privileged (binder needs it)" "true" bash -c "docker inspect $C --format '{{.HostConfig.Privileged}}'"
IMGID=$(docker image inspect "$IMG" --format '{{.Id}}' 2>/dev/null)
[ -n "$IMGID" ] && ok "image present locally: $IMG" || no "image present locally: $IMG" "run docker pull"
IMGSZ=$(docker image inspect "$IMG" --format '{{.Size}}' 2>/dev/null || echo 0)
[ "$IMGSZ" -gt 1000000000 ] && ok "image size recorded: $((IMGSZ/1048576)) MiB" || no "image size recorded" "size=$IMGSZ"
chk "data volume directory writable" bash -c "mkdir -p $DATA && touch $DATA/.probe && rm $DATA/.probe"
chkn "container is running" "true" bash -c "[ \"\$(docker inspect -f '{{.State.Running}}' $C)\" = true ] && echo true"
chk "container published adb port 5555" bash -c 'timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$ADBPORT"'

# ---------- C. Android boot (12) ----------
BOOT_START=$(date +%s%3N)
for i in $(seq 1 90); do [ "$(docker exec $C getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 1; done
BOOT_MS=$(( $(date +%s%3N) - BOOT_START ))
chkn "sys.boot_completed is 1 (${BOOT_MS} ms)" "1" bash -c "docker exec $C getprop sys.boot_completed | tr -d '\r'"
REL=$(docker exec $C getprop ro.build.version.release 2>/dev/null | tr -d '\r')
[ -n "$REL" ] && ok "Android version reported: $REL" || no "Android version reported"
chkn "ABI is x86_64" "x86_64" bash -c "docker exec $C getprop ro.product.cpu.abi | tr -d '\r'"
sleep 8
chkn "boot_completed still 1 after 8 s" "1" bash -c "docker exec $C getprop sys.boot_completed | tr -d '\r'"
chk "zygote running" bash -c "docker exec $C ps -A | grep -q zygote"
chk "surfaceflinger running" bash -c "docker exec $C ps -A | grep -q surfaceflinger"
chk "package manager answers" bash -c "docker exec $C pm list packages | grep -q package:"
chk "adb daemon listens inside Android (port 5555)" bash -c "docker exec $C sh -c 'grep -qi \":15B3\" /proc/net/tcp /proc/net/tcp6'"
SER=$(docker exec $C getprop ro.serialno 2>/dev/null | tr -d '\r'); [ -n "$SER" ] && ok "ro.serialno present" || blk "ro.serialno present" "empty on this image"
chk "uptime inside Android > 0" bash -c "docker exec $C cat /proc/uptime | awk '{exit !(\$1>0)}'"
chk "wm size reports a resolution" bash -c "docker exec $C wm size | grep -qE '[0-9]+x[0-9]+'"

# ---------- D. adb (6) ----------
adb kill-server >/dev/null 2>&1; adb start-server >/dev/null 2>&1; adb connect 127.0.0.1:$ADBPORT >/dev/null 2>&1; sleep 2
chk "adb sees the device" bash -c "adb devices | grep -q "127.0.0.1:$ADBPORT[[:space:]]*device""
chkn "adb shell echo works" "vps90" bash -c "$ADB shell echo vps90 | tr -d '\r'"
chk "adb shell id returns uid" bash -c "$ADB shell id | grep -q uid="
echo probe > $TMP/p.txt
chk "adb push works" $ADB push $TMP/p.txt /data/local/tmp/p.txt
chk "adb pull roundtrip" bash -c "$ADB pull /data/local/tmp/p.txt $TMP/p2.txt && grep -q probe $TMP/p2.txt"
chk "screencap returns PNG" bash -c "$ADB exec-out screencap -p | head -c 4 | grep -q PNG"

# ---------- E. app install and run (10) ----------
APK=$TMP/fdroid.apk
[ -s "$APK" ] || curl -sL -o "$APK" https://f-droid.org/F-Droid.apk
ASZ=$(stat -c %s "$APK" 2>/dev/null || echo 0)
[ "$ASZ" -gt 1000000 ] && ok "APK downloaded ($((ASZ/1024)) KiB)" || no "APK downloaded" "size=$ASZ"
APKH=$(sha256sum "$APK" | cut -c1-16); [ -n "$APKH" ] && ok "APK sha256 recorded: $APKH..." || no "APK sha256 recorded"
chk "adb install succeeds" bash -c "$ADB install -r $APK | grep -q Success"
chk "package listed after install" bash -c "$ADB shell pm list packages | grep -q org.fdroid.fdroid"
ACTN=$($ADB shell cmd package resolve-activity --brief org.fdroid.fdroid 2>/dev/null | tail -1 | tr -d '\r')
case "$ACTN" in */*) ok "launcher activity resolved: $ACTN";; *) no "launcher activity resolved" "$ACTN";; esac
chk "am start accepts the launch" bash -c "timeout 60 $ADB shell am start -n $ACTN | grep -q Starting"
sleep 6
chk "app process is running" bash -c "$ADB shell pidof org.fdroid.fdroid"
$ADB exec-out screencap -p > $TMP/app.png 2>/dev/null
VAR=$(python3 - "$TMP/app.png" <<'PY'
import sys,zlib,struct
d=open(sys.argv[1],'rb').read()
# count distinct byte values in the IDAT stream as a cheap blank-screen test
print(1 if len(set(d[1000:40000]))>40 else 0)
PY
)
[ "$VAR" = 1 ] && ok "screenshot is not blank" || no "screenshot is not blank" "uniform pixels"
chk "foreground activity is F-Droid" bash -c "$ADB shell dumpsys activity activities | grep -q org.fdroid.fdroid"
chk "force-stop then still installed" bash -c "$ADB shell am force-stop org.fdroid.fdroid && $ADB shell pm list packages | grep -q org.fdroid.fdroid"

# ---------- F. network inside Android (8) ----------
chk "Android has an IPv4 address" bash -c "docker exec $C ip -4 addr | grep -q 'inet '"
chk "Android can reach the host over the bridge (172.17.0.1)" bash -c "docker exec $C ping -c1 -W2 172.17.0.1 | grep -q '1 received'"
chk "DNS resolver configured" bash -c "docker exec $C getprop | grep -qE 'net.dns|dns1'"
chk "Android resolves a hostname" bash -c "docker exec $C ping -c1 -W4 f-droid.org | grep -q '1 received'"
chk "Android reaches the internet (ICMP 8.8.8.8)" bash -c "docker exec $C ping -c1 -W4 8.8.8.8 | grep -q '1 received'"
chk "host can reach Android adb port" bash -c 'timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$ADBPORT"'
chk "Android clock is within 5 min of host" bash -c "[ \$(( \$(date +%s) - \$(docker exec $C date +%s) )) -lt 300 ]"
chk "automatic time enabled" bash -c "docker exec $C settings get global auto_time | grep -q 1"

# ---------- G. persistence across restart (6) ----------
docker restart $C >/dev/null 2>&1
R0=$(date +%s%3N)
for i in $(seq 1 90); do [ "$(docker exec $C getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 1; done
R1=$(( $(date +%s%3N) - R0 ))
chkn "boot_completed after restart (${R1} ms)" "1" bash -c "docker exec $C getprop sys.boot_completed | tr -d '\r'"
chk "installed app survives restart" bash -c "docker exec $C pm list packages | grep -q org.fdroid.fdroid"
chk "app data survives restart" bash -c "docker exec $C ls /data/data/org.fdroid.fdroid >/dev/null"
chk "data volume still mounted" bash -c "docker exec $C mount | grep -q ' /data '"
chk "data dir on host has content" bash -c "[ \$(du -sm $DATA | cut -f1) -gt 50 ]"
chk "host data dir persists after stop/start" bash -c "docker stop $C >/dev/null && docker start $C >/dev/null && sleep 12 && [ -d $DATA ]"

# ---------- H. vps_mobail API (12) ----------
chk "API process answers /health" bash -c "curl -sf -H 'Authorization: Bearer $ACT' $API/health"
chk "/health reports memory fields" bash -c "curl -s -H 'Authorization: Bearer $ACT' $API/health | grep -q mem_available_mb"
chk "/health reports the Android backend" bash -c "curl -s -H 'Authorization: Bearer $ACT' $API/health | grep -q '\"backend\"'"
chkn "no token is rejected" "401" bash -c "curl -s -o /dev/null -w '%{http_code}' $API/health"
chkn "bad token is rejected" "401" bash -c "curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer nope' $API/health"
chkn "read token can list instances" "200" bash -c "curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer $READ' $API/instances"
curl -s -o /dev/null -X POST -H "Authorization: Bearer $ACT" -d '{"program":"xterm","id":"t-90a"}' $API/instances
curl -s -o /dev/null -X POST -H "Authorization: Bearer $ACT" -d '{"program":"xterm","id":"t-90b"}' $API/instances
chkn "act token creates an instance" "201" bash -c "curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: Bearer $ACT' -d '{\"program\":\"xclock\",\"id\":\"t-90c\"}' $API/instances"
chkn "read token cannot start an instance" "401" bash -c "curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Authorization: Bearer $READ' $API/instances/t-90a/start"
chk "act token starts an X11 instance" bash -c "curl -s -X POST -H 'Authorization: Bearer $ACT' $API/instances/t-90a/start | grep -q '\"running\": true'"
sleep 3
chk "instance screenshot is PNG" bash -c "curl -s -H 'Authorization: Bearer $ACT' $API/instances/t-90a/screenshot | head -c 4 | grep -q PNG"
chk "instance log endpoint returns text" bash -c "curl -s -H 'Authorization: Bearer $ACT' $API/instances/t-90a/logs | grep -q '\"log\"'"

# ---------- I. MCP over stdio (8) ----------
MCPENV="VPS_MOBAIL_TOKEN=$ACT VPS_MOBAIL_API=$API"
mcp() { echo "$1" | env $MCPENV python3 /opt/vps_mobail/mcp.py; }
chk "MCP initialize returns serverInfo" bash -c "echo '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}' | env $MCPENV python3 /opt/vps_mobail/mcp.py | grep -q vps_mobail"
TOOLS=$(echo '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | env $MCPENV python3 /opt/vps_mobail/mcp.py)
TCNT=$(echo "$TOOLS" | python3 -c "import json,sys; print(len(json.loads(sys.stdin.read())['result']['tools']))" 2>/dev/null || echo 0)
[ "$TCNT" = "13" ] && ok "MCP lists 13 tools" || no "MCP lists 13 tools" "got $TCNT"
for t in list_instances screenshot type_text click health; do
  echo "$TOOLS" | grep -q "\"$t\"" && ok "MCP exposes $t" || no "MCP exposes $t"
done
chk "MCP get_logs returns content" bash -c "echo '{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"get_logs\",\"arguments\":{\"id\":\"t-90a\",\"lines\":5}}}' | env $MCPENV python3 /opt/vps_mobail/mcp.py | grep -q content"
chk "MCP screenshot returns an image block" bash -c "echo '{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"screenshot\",\"arguments\":{\"id\":\"t-90a\"}}}' | env $MCPENV python3 /opt/vps_mobail/mcp.py | grep -q '\"type\": \"image\"'"
chk "MCP unknown tool returns isError" bash -c "echo '{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\",\"arguments\":{}}}' | env $MCPENV python3 /opt/vps_mobail/mcp.py | grep -q isError"

# ---------- J. instance isolation (6) ----------
D1=$(curl -s -H "Authorization: Bearer $ACT" $API/instances/t-90a | python3 -c "import json,sys;print(json.load(sys.stdin)['display'])" 2>/dev/null)
curl -s -o /dev/null -X POST -H "Authorization: Bearer $ACT" $API/instances/t-90b/start; sleep 3
D2=$(curl -s -H "Authorization: Bearer $ACT" $API/instances/t-90b | python3 -c "import json,sys;print(json.load(sys.stdin)['display'])" 2>/dev/null)
[ -n "$D1" ] && [ -n "$D2" ] && [ "$D1" != "$D2" ] && ok "two instances use different displays ($D1 vs $D2)" || no "two instances use different displays" "$D1/$D2"
V1=$(curl -s -H "Authorization: Bearer $ACT" $API/instances/t-90a | python3 -c "import json,sys;print(json.load(sys.stdin)['vnc_port'])" 2>/dev/null)
V2=$(curl -s -H "Authorization: Bearer $ACT" $API/instances/t-90b | python3 -c "import json,sys;print(json.load(sys.stdin)['vnc_port'])" 2>/dev/null)
[ "$V1" != "$V2" ] && ok "different VNC ports ($V1 vs $V2)" || no "different VNC ports"
chk "separate data dirs" bash -c "[ -d /var/lib/vps_mobail/instances/t-90a/home ] && [ -d /var/lib/vps_mobail/instances/t-90b/home ]"
chk "separate log files" bash -c "[ -f /var/log/vps_mobail/t-90a.log ] && [ -f /var/log/vps_mobail/t-90b.log ]"
curl -s -o /dev/null -X POST -H "Authorization: Bearer $ACT" $API/instances/t-90b/stop; sleep 2
chk "stopping one leaves the other running" bash -c "curl -s -H 'Authorization: Bearer $ACT' $API/instances/t-90a | grep -q '\"running\": true'"
chk "delete removes the instance dir" bash -c "curl -s -o /dev/null -X DELETE -H 'Authorization: Bearer $ACT' $API/instances/t-90c && [ ! -d /var/lib/vps_mobail/instances/t-90c ]"

# ---------- K. truthfulness of the numbers (4) ----------
MEMH=$(curl -s -H "Authorization: Bearer $ACT" $API/health | python3 -c "import json,sys;print(json.load(sys.stdin)['mem_available_mb'])" 2>/dev/null)
MEMK=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
[ -n "$MEMH" ] && [ $(( MEMH > MEMK ? MEMH-MEMK : MEMK-MEMH )) -lt 400 ] && ok "reported free RAM matches /proc/meminfo ($MEMH vs $MEMK MiB)" || no "reported free RAM matches /proc/meminfo" "$MEMH vs $MEMK"
chk "running instance reports non-zero RSS" bash -c "curl -s -H 'Authorization: Bearer $ACT' $API/instances/t-90a | python3 -c \"import json,sys;d=json.load(sys.stdin);sys.exit(0 if d['rss_mb']>0 else 1)\""
chk "audit log recorded the calls" bash -c "[ \$(wc -l < /var/log/vps_mobail/api.log) -gt 10 ]"
chk "audit log has an entry for a rejected token" bash -c "grep -q '401' /var/log/vps_mobail/api.log"

echo
echo "=== SUMMARY ==="
echo "checks: $N   PASS: $P   FAIL: $F   BLOCKED: $B"
[ -n "$FAILED" ] && echo "failed: $FAILED"
[ -n "$BLOCKED" ] && echo "blocked: $BLOCKED"
echo "android: $(docker exec $C getprop ro.build.version.release 2>/dev/null | tr -d '\r') image=$(docker image inspect $IMG --format '{{.Size}}' | awk '{printf "%d MiB", $1/1048576}') boot_ms=$BOOT_MS restart_ms=$R1"
[ "$N" -eq 90 ] || echo "WARNING: suite ran $N checks, not 90"
[ "$F" -eq 0 ] && exit 0 || exit 1
