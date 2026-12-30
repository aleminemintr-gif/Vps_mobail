#!/usr/bin/env bash
# Preflight for the Docker stack. Run on the Docker host, before `docker compose up`.
# It answers the one question that cannot be fixed later: does this kernel have binder?
set -uo pipefail

FAIL=0
ok() { printf 'PASS  %s\n' "$*"; }
warn() { printf 'WARN  %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*"; FAIL=1; }

echo "== vps_mobail preflight =="

# 1) kernel: redroid needs binder in the kernel, and 5.4 or newer.
rel="$(uname -r)"
major="$(printf '%s' "$rel" | cut -d. -f1)"
minor="$(printf '%s' "$rel" | cut -d. -f2)"
if [ "$major" -gt 5 ] || { [ "$major" -eq 5 ] && [ "$minor" -ge 4 ]; }; then
    ok "kernel $rel is 5.4 or newer"
else
    bad "kernel $rel is older than 5.4; redroid will not run"
fi

cfg=""
if [ -r /proc/config.gz ]; then
    cfg="$(zcat /proc/config.gz 2>/dev/null)"
elif [ -r "/boot/config-$rel" ]; then
    cfg="$(cat "/boot/config-$rel")"
fi

if [ -z "$cfg" ]; then
    warn "no kernel config found (/proc/config.gz or /boot/config-$rel); checking for the device instead"
elif printf '%s\n' "$cfg" | grep -q '^CONFIG_ANDROID_BINDER_IPC=y'; then
    ok "CONFIG_ANDROID_BINDER_IPC=y"
elif printf '%s\n' "$cfg" | grep -q '^CONFIG_ANDROID_BINDER_IPC=m'; then
    if lsmod 2>/dev/null | grep -q '^binder_linux'; then
        ok "CONFIG_ANDROID_BINDER_IPC=m and binder_linux is loaded"
    else
        warn "CONFIG_ANDROID_BINDER_IPC=m but binder_linux is not loaded: run 'sudo modprobe binder_linux'"
    fi
else
    bad "this kernel was built without CONFIG_ANDROID_BINDER_IPC: Android cannot start here"
fi

if printf '%s\n' "$cfg" | grep -q '^CONFIG_ANDROID_BINDERFS=y'; then
    ok "CONFIG_ANDROID_BINDERFS=y"
fi

if [ -e /dev/binder ] || mountpoint -q /dev/binderfs 2>/dev/null; then
    ok "binder device present"
else
    warn "no /dev/binder and no binderfs mount yet; the privileged redroid container makes its own"
fi

# 2) docker
if command -v docker >/dev/null 2>&1; then
    if docker info >/dev/null 2>&1; then
        ok "docker daemon answers"
        if docker compose version >/dev/null 2>&1; then
            ok "docker compose v2 present: $(docker compose version --short 2>/dev/null)"
        else
            bad "docker compose v2 is missing (install the compose plugin)"
        fi
    else
        bad "docker is installed but the daemon does not answer (are you root / in the docker group?)"
    fi
else
    bad "docker is not installed"
fi

# 3) room for the images: Android alone is 2.4-3.0 GiB.
mem_mb="$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)"
if [ "$mem_mb" -ge 3000 ]; then
    ok "RAM ${mem_mb} MiB (Android plus the API need about 1.5 GiB, 3 GiB is comfortable)"
else
    warn "RAM ${mem_mb} MiB; Android needs about 1 GiB on its own"
fi

free_gb="$(df -Pk /var/lib/docker 2>/dev/null || df -Pk /)"
free_gb="$(printf '%s\n' "$free_gb" | awk 'NR==2{printf "%d", $4/1048576}')"
if [ "${free_gb:-0}" -ge 10 ]; then
    ok "disk ${free_gb} GiB free on the docker root"
else
    bad "disk ${free_gb} GiB free; the Android image alone needs 2.4-3.0 GiB"
fi

# 4) one Android session per host. A second stack will fight over the same binder devices.
if docker ps --format '{{.Image}}' 2>/dev/null | grep -q 'redroid'; then
    warn "a redroid container is already running on this host: stop it before starting this stack"
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "verdict: this host can run the stack"
else
    echo "verdict: this host cannot run the stack as it is (see FAIL lines)"
fi
exit "$FAIL"
