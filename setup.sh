#!/usr/bin/env bash
# vps_mobail setup - the exact commands that worked on the test machine (Debian 13).
#   sudo ./setup.sh            layer 1: virtual display + VNC + noVNC + API
#   sudo ./setup.sh --android  also Waydroid (needs a kernel with binder)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WITH_ANDROID=0
[ "${1:-}" = "--android" ] && WITH_ANDROID=1

[ "$(id -u)" = 0 ] || { echo "run as root: sudo ./setup.sh"; exit 1; }
export DEBIAN_FRONTEND=noninteractive

say() { printf '\n=== %s\n' "$*"; }

say "packages for the display layer"
apt-get update -qq
apt-get install -y --no-install-recommends \
  xvfb x11vnc novnc websockify xdotool imagemagick xterm \
  curl ca-certificates python3 jq kmod

say "files"
install -d -m 755 /opt/vps_mobail /etc/vps_mobail /var/log/vps_mobail
install -m 755 "$HERE/api.py" /opt/vps_mobail/api.py
install -m 755 "$HERE/mcp.py" /opt/vps_mobail/mcp.py
install -m 644 "$HERE/apps.json" /etc/vps_mobail/apps.json
install -m 755 "$HERE/android-up.sh" /opt/vps_mobail/android-up.sh 2>/dev/null || true

say "tokens (read = watch only, act = control)"
if [ ! -s /etc/vps_mobail/tokens.json ]; then
  python3 - <<'PY'
import base64, hashlib, json, os, secrets
def tok(): return base64.b64encode(secrets.token_bytes(18)).decode().replace("+","").replace("/","").replace("=","")
read, act = tok(), tok()
t = {"tokens": {
    hashlib.sha256(read.encode()).hexdigest(): {"name": "readonly", "scope": "read"},
    hashlib.sha256(act.encode()).hexdigest():  {"name": "agent-act", "scope": "act"},
}}
open("/etc/vps_mobail/tokens.json","w").write(json.dumps(t, indent=2))
os.chmod("/etc/vps_mobail/tokens.json", 0o600)
open("/etc/vps_mobail/tokens.plain","w").write("READ=%s\nACT=%s\n" % (read, act))
os.chmod("/etc/vps_mobail/tokens.plain", 0o600)
print("wrote /etc/vps_mobail/tokens.json and tokens.plain (keep it private)")
PY
else
  echo "tokens already exist, left alone"
fi

say "API service (127.0.0.1:8787 by default)"
install -m 644 "$HERE/systemd/vps-mobail-api.service" /etc/systemd/system/vps-mobail-api.service
systemctl daemon-reload
systemctl enable --now vps-mobail-api
sleep 1
systemctl --no-pager --lines=3 status vps-mobail-api || true

if [ "$WITH_ANDROID" = 1 ]; then
  say "kernel check: binder"
  cfg=/boot/config-$(uname -r)
  if [ -r "$cfg" ]; then
    grep -E 'CONFIG_ANDROID_BINDER' "$cfg" || true
  fi
  if ! grep -qE '^CONFIG_ANDROID_BINDER_IPC=(y|m)' "$cfg" 2>/dev/null; then
    echo "WARNING: this kernel does not report binder support. Waydroid will not run."
    echo "         Ubuntu: apt install linux-modules-extra-\$(uname -r) then reboot."
    echo "         Otherwise use a kernel built with CONFIG_ANDROID_BINDER_IPC."
  fi

  say "waydroid"
  curl -s https://repo.waydro.id | bash
  apt-get update -qq
  apt-get install -y waydroid sway wayvnc
  # images: 2.3 GiB download on first run
  waydroid init || true   # may stop on the missing-modprobe check; kmod is installed above

  say "android session service"
  install -m 644 "$HERE/systemd/vps-mobail-android.service" /etc/systemd/system/vps-mobail-android.service
  systemctl daemon-reload
  systemctl enable --now vps-mobail-android
  sleep 5
  waydroid status || true
fi

say "done"
echo "API:      http://127.0.0.1:8787   token in /etc/vps_mobail/tokens.plain"
echo "noVNC:    http://127.0.0.1:6081/vnc.html  (per instance: 6081, 6082, ...)"
echo "Tunnel:   ssh -L 8787:127.0.0.1:8787 -L 6081:127.0.0.1:6081 user@server"
