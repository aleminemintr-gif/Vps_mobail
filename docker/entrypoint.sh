#!/usr/bin/env bash
# Container entrypoint: make the token file once, then hand the process to api.py.
# The token values are written to $VPS_MOBAIL_CONF/tokens.plain (mode 0600) and never printed.
set -euo pipefail

CONF="${VPS_MOBAIL_CONF:-/etc/vps_mobail}"
ROOT="${VPS_MOBAIL_ROOT:-/var/lib/vps_mobail}"
LOG_DIR="$(dirname "${VPS_MOBAIL_LOG:-/var/log/vps_mobail/api.log}")"

mkdir -p "$CONF" "$ROOT/instances" "$LOG_DIR"

if [ ! -s "$CONF/apps.json" ]; then
    printf '%s\n' '{"programs": []}' >"$CONF/apps.json"
fi

if [ ! -s "$CONF/tokens.json" ]; then
    python3 - "$CONF" <<'PY'
import base64, hashlib, json, os, secrets, sys

conf = sys.argv[1]


def rand():
    raw = base64.b64encode(secrets.token_bytes(18)).decode()
    return raw.replace("+", "").replace("/", "").replace("=", "")


read = os.environ.get("VPS_MOBAIL_TOKEN_READ") or rand()
act = os.environ.get("VPS_MOBAIL_TOKEN_ACT") or rand()
tokens = {"tokens": {
    hashlib.sha256(read.encode()).hexdigest(): {"name": "readonly", "scope": "read"},
    hashlib.sha256(act.encode()).hexdigest(): {"name": "agent-act", "scope": "act"},
}}
with open(os.path.join(conf, "tokens.json"), "w") as f:
    json.dump(tokens, f, indent=2)
os.chmod(os.path.join(conf, "tokens.json"), 0o600)
with open(os.path.join(conf, "tokens.plain"), "w") as f:
    f.write("READ=%s\nACT=%s\n" % (read, act))
os.chmod(os.path.join(conf, "tokens.plain"), 0o600)
print("vps_mobail: created %s/tokens.json and tokens.plain" % conf, flush=True)
PY
else
    echo "vps_mobail: keeping the token file already in $CONF"
fi

exec python3 /opt/vps_mobail/api.py "$@"
