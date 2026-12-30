#!/usr/bin/env bash
# smoke - prove a vps_mobail stack actually works, through the API only.
# Creates one Linux instance, starts it, checks the screenshot is a real PNG,
# reads its log, stops it and deletes it. Reports the Android backend it found.
#
#   skills/vps-mobail/scripts/smoke.sh
#
# Exit 0 = the stack works. Exit 1 = something failed; the FAIL line says what.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
VM="$HERE/vmctl.sh"
API="${VPS_MOBAIL_API:-http://127.0.0.1:8787}"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*"; }

TOKEN="$(VPS_MOBAIL_API="$API" "$VM" token 2>/dev/null || true)"
if [ -z "$TOKEN" ]; then
    bad "no act token (set VPS_MOBAIL_TOKEN, or run inside the stack so tokens.plain is readable)"
    printf '\nchecks: %d PASS: %d FAIL: %d\n' "$((PASS + FAIL))" "$PASS" "$FAIL"
    exit 1
fi
export VPS_MOBAIL_TOKEN="$TOKEN"
export VPS_MOBAIL_API="$API"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
IID="smoke-$$"

# 1. health
health="$(curl -sS -H "Authorization: Bearer $TOKEN" "$API/health" || true)"
case "$health" in
    *'"mem_available_mb"'*) ok "/health answers with memory fields" ;;
    *) bad "/health did not answer as expected: $(printf '%s' "$health" | head -c 200)" ;;
esac
backend="$(printf '%s' "$health" | python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("backend", "missing"))
except Exception:
    print("unreadable")' 2>/dev/null)"
case "$backend" in
    redroid | waydroid) ok "Android backend reports $backend" ;;
    none) bad "Android backend reports none: Android is not up (see docker/preflight.sh)" ;;
    *) bad "Android backend field is $backend" ;;
esac

# 2. auth: no token must be refused
code="$(curl -s -o /dev/null -w '%{http_code}' "$API/health")"
if [ "$code" = "401" ]; then ok "a request without a token is refused (401)"; else bad "no-token request returned $code, expected 401"; fi

# 3. create, start, screenshot, logs, stop, delete
if "$VM" create xterm "$IID" >"$TMP/create.json" 2>&1; then
    ok "created instance $IID"
else
    bad "create failed: $(head -c 300 "$TMP/create.json")"
fi

if "$VM" start "$IID" >"$TMP/start.json" 2>&1 && grep -q '"running": true' "$TMP/start.json"; then
    ok "instance is running"
else
    bad "start failed: $(head -c 300 "$TMP/start.json")"
fi

if "$VM" shot "$IID" "$TMP/shot.png" >/dev/null 2>&1 && [ -s "$TMP/shot.png" ]; then
    magic="$(head -c 4 "$TMP/shot.png" | od -An -c | tr -d ' \n')"
    if [ "$magic" = '211PNG' ] || head -c 8 "$TMP/shot.png" | grep -q PNG; then
        ok "screenshot is a PNG ($(wc -c <"$TMP/shot.png") bytes)"
    else
        bad "screenshot is not a PNG: $magic"
    fi
else
    bad "screenshot failed or was empty"
fi

if curl -sS -H "Authorization: Bearer $TOKEN" -H 'X-Lines: 5' "$API/instances/$IID/logs" >"$TMP/log.json" 2>&1 \
    && grep -q '"log"' "$TMP/log.json"; then
    ok "log endpoint answered ($(wc -c <"$TMP/log.json") bytes of JSON)"
else
    bad "log endpoint did not answer: $(head -c 200 "$TMP/log.json")"
fi

if "$VM" stop "$IID" >"$TMP/stop.json" 2>&1 && grep -q '"running": false' "$TMP/stop.json"; then
    ok "instance stopped"
else
    bad "stop failed: $(head -c 300 "$TMP/stop.json")"
fi

if "$VM" rm "$IID" >"$TMP/rm.json" 2>&1 && grep -q "\"deleted\": \"$IID\"" "$TMP/rm.json"; then
    ok "instance deleted"
else
    bad "delete failed: $(head -c 300 "$TMP/rm.json")"
fi

echo
echo "checks: $((PASS + FAIL)) PASS: $PASS FAIL: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
