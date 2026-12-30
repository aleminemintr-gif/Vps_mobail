#!/usr/bin/env bash
# vmctl - drive the vps_mobail API from a shell.
#
#   vmctl health                  load, RAM, disk, Android backend
#   vmctl apps                    program ids you can create
#   vmctl ls                      instances
#   vmctl get ID                  one instance
#   vmctl create PROGRAM [ID]     create an instance (does not start it)
#   vmctl start|stop|restart ID   start, stop, restart
#   vmctl rm ID                   delete the instance and its data (irreversible)
#   vmctl shot ID [FILE]          PNG screenshot, written to FILE
#   vmctl logs ID [LINES]         tail of that instance's log
#   vmctl click ID X Y [BUTTON]   click on that screen
#   vmctl type ID TEXT            type into the focused window
#   vmctl key ID KEYS             press a key: "Return" on Linux, "KEYCODE_ENTER" on Android
#   vmctl token                   print the act token (do not paste it anywhere)
#
# Environment: VPS_MOBAIL_API (default http://127.0.0.1:8787), VPS_MOBAIL_TOKEN,
# or VPS_MOBAIL_TOKENS (default /etc/vps_mobail/tokens.plain). Inside the Docker
# stack, leave the token unset and it is read from the api container.
set -euo pipefail

API="${VPS_MOBAIL_API:-http://127.0.0.1:8787}"

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

token() {
    if [ -n "${VPS_MOBAIL_TOKEN:-}" ]; then
        printf '%s' "$VPS_MOBAIL_TOKEN"
        return 0
    fi
    local f="${VPS_MOBAIL_TOKENS:-/etc/vps_mobail/tokens.plain}"
    if [ -r "$f" ]; then
        sed -n 's/^ACT=//p' "$f" | head -1
        return 0
    fi
    if command -v docker >/dev/null 2>&1; then
        docker compose exec -T api sh -c 'sed -n "s/^ACT=//p" /etc/vps_mobail/tokens.plain' 2>/dev/null \
            | tr -d '\r' | head -1
        return 0
    fi
    printf 'vmctl: no token. Set VPS_MOBAIL_TOKEN or write %s\n' "$f" >&2
    exit 2
}

req() {
    local method="$1" path="$2" body="${3:-}"
    local t
    t="$(token)"
    if [ -n "$body" ]; then
        curl -sS -X "$method" -H "Authorization: Bearer $t" \
            -H 'Content-Type: application/json' -d "$body" "$API$path"
    else
        curl -sS -X "$method" -H "Authorization: Bearer $t" "$API$path"
    fi
}

jbody() {
    python3 -c 'import json,sys
body = {}
for pair in sys.argv[1:]:
    key, _, value = pair.partition("=")
    body[key] = int(value) if value.isdigit() else value
print(json.dumps(body))' "$@"
}

cmd="${1:-}"
[ -n "$cmd" ] || { usage; exit 1; }
shift || true

case "$cmd" in
    health) req GET /health | python3 -m json.tool ;;
    apps) req GET /apps | python3 -m json.tool ;;
    ls | list) req GET /instances | python3 -m json.tool ;;
    get) req GET "/instances/${1:?id}" | python3 -m json.tool ;;
    create)
        prog="${1:?program id from: vmctl apps}"
        iid="${2:-}"
        if [ -n "$iid" ]; then
            req POST /instances "$(jbody "program=$prog" "id=$iid")" | python3 -m json.tool
        else
            req POST /instances "$(jbody "program=$prog")" | python3 -m json.tool
        fi
        ;;
    start | stop | restart) req POST "/instances/${1:?id}/$cmd" | python3 -m json.tool ;;
    rm | delete) req DELETE "/instances/${1:?id}" | python3 -m json.tool ;;
    shot | screenshot)
        iid="${1:?id}"
        out="${2:-$iid.png}"
        t="$(token)"
        curl -sS -H "Authorization: Bearer $t" "$API/instances/$iid/screenshot" -o "$out"
        printf '%s\n' "$out"
        ;;
    logs)
        iid="${1:?id}"
        lines="${2:-100}"
        t="$(token)"
        curl -sS -H "Authorization: Bearer $t" -H "X-Lines: $lines" \
            "$API/instances/$iid/logs" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("log",""))'
        ;;
    click)
        req POST "/instances/${1:?id}/click" "$(jbody "x=${2:?x}" "y=${3:?y}" "button=${4:-1}")"
        printf '\n'
        ;;
    type) req POST "/instances/${1:?id}/type" "$(jbody "text=${2:-}")"; printf '\n' ;;
    key) req POST "/instances/${1:?id}/key" "$(jbody "keys=${2:?keys}")"; printf '\n' ;;
    token) token; printf '\n' ;;
    -h | --help | help) usage ;;
    *) printf 'vmctl: unknown command %s\n\n' "$cmd" >&2; usage >&2; exit 1 ;;
esac
