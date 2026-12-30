#!/bin/sh
# Docker healthcheck: an authenticated GET /health inside this container.
# /health needs a token, so the check reads the act token from the token file.
set -eu

CONF="${VPS_MOBAIL_CONF:-/etc/vps_mobail}"
PORT="${VPS_MOBAIL_HEALTHCHECK_PORT:-8787}"

TOKEN="$(sed -n 's/^ACT=//p' "$CONF/tokens.plain" 2>/dev/null | head -1)"
[ -n "$TOKEN" ] || exit 1

python3 - "$PORT" "$TOKEN" <<'PY'
import sys
import urllib.request

port, token = sys.argv[1], sys.argv[2]
req = urllib.request.Request("http://127.0.0.1:%s/health" % port)
req.add_header("Authorization", "Bearer " + token)
with urllib.request.urlopen(req, timeout=4) as r:
    sys.exit(0 if r.status == 200 else 1)
PY
