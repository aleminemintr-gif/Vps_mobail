#!/usr/bin/env bash
# Bring up Waydroid headless: binder, headless Wayland compositor (sway), VNC, waydroid session.
set -uo pipefail
RUNDIR=/run/waydroid-runtime
log() { echo "[android-up] $*"; }

mkdir -p "$RUNDIR"; chmod 700 "$RUNDIR"

# 1) binder: the kernel has CONFIG_ANDROID_BINDERFS, so a binderfs mount is enough.
if ! mountpoint -q /dev/binderfs; then
  mkdir -p /dev/binderfs
  mount -t binder binder /dev/binderfs || { log "binderfs mount failed"; exit 1; }
fi
for n in binder hwbinder vndbinder; do
  [ -e "/dev/binderfs/anbox-$n" ] && ln -sf "/dev/binderfs/anbox-$n" "/dev/$n"
done

# 2) Waydroid's session config bind-mounts a pulse socket; headless has no audio server.
mkdir -p "$RUNDIR/pulse"; [ -e "$RUNDIR/pulse/native" ] || touch "$RUNDIR/pulse/native"

export XDG_RUNTIME_DIR=$RUNDIR

# 3) headless Wayland compositor (Waydroid needs Wayland; there is no GPU and no seat)
if ! pgrep -f "sway -c /tmp/empty-sway.conf" >/dev/null; then
  : > /tmp/empty-sway.conf
  WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 \
    setsid sway -c /tmp/empty-sway.conf >/tmp/sway.log 2>&1 &
  sleep 3
fi
export WAYLAND_DISPLAY=wayland-1

# 4) VNC server on the compositor, so the Android screen can be watched in a browser
pgrep -f "wayvnc 127.0.0.1 5901" >/dev/null || setsid wayvnc 127.0.0.1 5901 >/tmp/wayvnc.log 2>&1 &

# 5) a session bus for waydroid
if [ ! -s /tmp/dbus.out ]; then
  dbus-daemon --session --fork --print-address=1 --print-pid=1 > /tmp/dbus.out 2>&1
fi
export DBUS_SESSION_BUS_ADDRESS=$(head -1 /tmp/dbus.out)

# 6) waydroid session (starts the container too)
systemctl is-active --quiet waydroid-container || systemctl start waydroid-container
if ! waydroid status 2>/dev/null | grep -q RUNNING; then
  setsid waydroid session start >/tmp/waydroid-session.log 2>&1 &
fi
for i in $(seq 1 45); do
  waydroid status 2>/dev/null | grep -q RUNNING && break
  sleep 2
done
waydroid status
