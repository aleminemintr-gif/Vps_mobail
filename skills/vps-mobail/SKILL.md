---
name: vps-mobail
description: "Run and drive Android (redroid) and headless Linux GUI programs on a Docker host or a plain server: create an instance, install an APK, launch it, screenshot, click, type, read logs, stop and destroy. Use when a task needs a real Android app or a GUI program without a phone, a monitor or a GPU."
---

# vps_mobail

A machine that runs Android and graphical Linux programs with no screen, no GPU and no
phone. Android is one privileged container (redroid) with a real `adb`; Linux programs run
as *instances*, each with its own Xvfb display, VNC port and data directory. One small
HTTP API owns both, and an MCP server wraps the same API so an agent drives it with tools
instead of shell.

Everything below is the interface of the code in this repository (`api.py`, `mcp.py`,
`docker-compose.yml`). The measured numbers come from `MEASUREMENTS.md` and
`ANDROID-SMALLEST.md`; the things that do not work are in `LIMITS.md` and repeated here.

## When to use it

- A task needs an Android app and there is no phone to use: install an APK, open it,
  tap through it, screenshot what it shows.
- A task needs several independent copies of the same program at once (five sessions,
  five logins, five data dirs) and 120 MiB of RAM each is cheaper than five machines.
- An agent has to *see* a GUI and act on it: screenshot, click, type, read the log.

When not to use it: an app that needs Google Play services, ARM-only native libraries,
a GPU, or a banking/DRM app that refuses a non-certified device. See Limits.

## Before anything: can this host run Android?

```bash
git clone https://github.com/aleminemintr-gif/Vps_mobail.git && cd Vps_mobail
./docker/preflight.sh
```

`preflight.sh` answers the one question that cannot be fixed later: does the kernel have
`CONFIG_ANDROID_BINDER_IPC`? Android needs it; Linux instances do not. A kernel built
without it cannot be fixed with a package. On Ubuntu the module usually ships in
`linux-modules-extra-$(uname -r)`:

```bash
sudo apt-get install -y "linux-modules-extra-$(uname -r)" && sudo modprobe binder_linux
```

One Android per host. A second redroid container fights the first over the same binder
devices; use one stack per machine and give each task its own Linux instances inside it.

## Start it (Docker)

```bash
cp .env.example .env        # ANDROID_IMAGE picks 9, 11 (default) or 14
docker compose up -d --build
docker compose ps           # android becomes healthy first, then api starts
```

Read the two tokens that were generated on first start:

```bash
docker compose exec -T api cat /etc/vps_mobail/tokens.plain   # READ=... ACT=...
export VPS_MOBAIL_TOKEN=<the ACT value>
export VPS_MOBAIL_API=http://127.0.0.1:8787
```

The `read` token can only look; every create, start, stop, delete, click and type needs
`act`. Both are stored hashed in `/etc/vps_mobail/tokens.json`; `tokens.plain` is the only
copy of the values and lives in the `api-conf` volume. Never put either token in a report,
a commit or a log.

Prove the stack before you use it:

```bash
skills/vps-mobail/scripts/smoke.sh
```

It checks `/health`, creates and starts a Linux instance, confirms a real PNG came back,
reads the log, then deletes the instance. Exit 0 means the stack works.

## Drive it

`scripts/vmctl.sh` is a thin curl wrapper; every command it runs is one API call you can
also make yourself.

```bash
VM=skills/vps-mobail/scripts/vmctl.sh

$VM health                     # load, free RAM, disk, backend (redroid|waydroid|none)
$VM apps                       # program ids: xterm, xclock, xeyes, fdroid
$VM create xterm term-1        # instance + its own display, ports and data dir
$VM start term-1
$VM shot term-1 /tmp/term-1.png
$VM type term-1 'uname -a'
$VM key term-1 Return
$VM shot term-1 /tmp/term-1b.png
$VM logs term-1 40
$VM stop term-1
$VM rm term-1                  # deletes the instance and its data
```

Raw API, same thing:

```bash
curl -s -H "Authorization: Bearer $VPS_MOBAIL_TOKEN" $VPS_MOBAIL_API/health
curl -s -X POST -H "Authorization: Bearer $VPS_MOBAIL_TOKEN" \
     -d '{"program":"xterm","id":"term-1"}' $VPS_MOBAIL_API/instances
curl -s -X POST -H "Authorization: Bearer $VPS_MOBAIL_TOKEN" $VPS_MOBAIL_API/instances/term-1/start
curl -s -H "Authorization: Bearer $VPS_MOBAIL_TOKEN" $VPS_MOBAIL_API/instances/term-1/screenshot -o shot.png
```

## Android: install an app and use it

```bash
# 1. install (waydroid-style `app install` is not used here; adb is the path that works)
docker compose exec -T android sh -c 'ls /data/local/tmp' >/dev/null   # container is alive
adb connect 127.0.0.1:5555                                            # ADB_PORT from .env
adb -s 127.0.0.1:5555 install -r my-app.apk

# or without adb on the host: copy in, then install inside
docker compose cp my-app.apk android:/data/local/tmp/my-app.apk
docker compose exec -T android sh -c 'pm install -r /data/local/tmp/my-app.apk'

# 2. register it as a program so the API can start it
#    (apps.json in the api-conf volume; one line per app)
docker compose exec -T api sh -c 'cat /etc/vps_mobail/apps.json'
#    {"id":"myapp","kind":"android","title":"My app","package":"com.example.app"}

# 3. create and start it through the API, then look at it
$VM create myapp myapp-1 && $VM start myapp-1 && $VM shot myapp-1 /tmp/myapp.png
```

Android instances share the one Android container: the same installed packages and the
same logged-in state. Only Linux instances are isolated from each other. `apps.json`
ships with `fdroid` (`org.fdroid.fdroid`) as a working example.

To type into Android the API uses `adb shell input text` (spaces become `%s`); keys are
`adb shell input keyevent KEYCODE_*`, so pass a keycode such as `KEYCODE_ENTER`, not
`Return`.

## The API

Base URL `http://127.0.0.1:8787` (`API_PORT`). Every call needs `Authorization: Bearer`.

| Method and path | What it does | Scope |
| --- | --- | --- |
| `GET /health` | load, free RAM, free disk, `backend` (`redroid`/`waydroid`/`none`), running instances | read |
| `GET /apps` | program definitions from `apps.json` | read |
| `GET /instances` | every instance with state, display, ports, RSS in MiB | read |
| `POST /instances` | create `{"program":"xterm","id":"optional"}` | act |
| `GET /instances/{id}` | one instance | read |
| `POST /instances/{id}/start` | start it (display, VNC, noVNC, then the program) | act |
| `POST /instances/{id}/stop` | stop it, keep its data | act |
| `POST /instances/{id}/restart` | stop then start | act |
| `DELETE /instances/{id}` | delete the instance and its data dir, irreversible | act |
| `GET /instances/{id}/screenshot` | PNG of that screen | read |
| `POST /instances/{id}/click` | `{"x":100,"y":200,"button":1}` | act |
| `POST /instances/{id}/type` | `{"text":"..."}` | act |
| `POST /instances/{id}/key` | `{"keys":"Return"}` on Linux, `{"key":"KEYCODE_ENTER"}` on Android | act |
| `GET /instances/{id}/logs` | tail of that instance's log (`X-Lines: 100`) | read |

Errors are JSON: `401` for a missing or too-weak token, `404` unknown instance or program,
`400` bad id or program, `500` with `detail` for anything the API could not do.
Every call, accepted or rejected, is appended to `/var/log/vps_mobail/api.log`.

## MCP

`mcp.py` is a stdio MCP server over the same API. Point any MCP client at it:

```json
{"mcpServers": {"vps_mobail": {
  "command": "python3",
  "args": ["/opt/vps_mobail/mcp.py"],
  "env": {"VPS_MOBAIL_API": "http://127.0.0.1:8787", "VPS_MOBAIL_TOKEN": "<act token>"}
}}}
```

In the Docker stack, either run it inside the API container
(`docker compose exec -T api python3 /opt/vps_mobail/mcp.py`) or run `mcp.py` on the host
with `VPS_MOBAIL_API` pointing at the published port.

Thirteen tools, all carrying the instance id: `health`, `list_apps`, `list_instances`,
`create_instance`, `start_instance`, `stop_instance`, `restart_instance`,
`delete_instance`, `screenshot` (returns the PNG inline), `click`, `type_text`,
`press_key`, `get_logs`.

## Without Docker

The same code runs directly on a server; this is what the measurements were taken on:

```bash
sudo ./setup.sh              # Xvfb, x11vnc, noVNC, the API as a systemd service
sudo ./setup.sh --android    # plus Waydroid (needs binder on the host, see README)
```

Differences you must know: the native path uses Waydroid instead of redroid, so it needs
`/dev/binder` (binderfs mount) and a Wayland compositor; `android-up.sh` does that.
`/health` then reports `backend: waydroid`. Defaults are `/var/lib/vps_mobail`,
`/etc/vps_mobail`, `/var/log/vps_mobail`, `127.0.0.1:8787`.

## Limits (measured, not guessed)

- **No Google Play, no Google services.** The image is VANILLA. F-Droid works; anything
  needing a Google login, Play Services or FCM notifications does not.
- **ARM-only apps do not run on an x86 host.** No libhoudini/libndk translation here.
  Apps with x86_64 libraries, or none, work.
- **One Android per host.** Multiple independent Android sessions were not implemented.
  Multiple Linux instances are unlimited by design (measured: 10 at once, ~119 MiB each).
- **No GPU.** Rendering is software (`redroid_gpu_mode=guest`, pixman). 3D games and heavy
  maps are slow or fail.
- **No audio.** There is no sound server.
- **No security isolation between instances.** Everything runs as root in one container;
  instances separate data and sessions, not privileges.
- **Banking and DRM apps** refuse an uncertified, non-Play device; do not promise them.
- **Notifications stay inside Android.** Nothing bridges them to the agent.
- **`ro.serialno` is empty** on the redroid images, so `adb` shows no serial; use the
  host:port form (`adb -s 127.0.0.1:5555`).
- **Android 9 quirk:** `am start -W` hangs, so the API starts without `-W` and confirms the
  process with `pidof`. Do not add `-W` back.
- **VNC and noVNC have no password** and are published on `127.0.0.1`. Put them behind
  your own authenticated proxy or an SSH tunnel; the API is plain HTTP with a bearer token.
- **Instances do not restart themselves** after a host reboot unless you re-run the start
  calls; state is kept in the volumes.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| android container restarts in a loop | kernel without binder, or a second redroid on the host. Run `docker/preflight.sh`. |
| `api` never becomes healthy | `docker compose logs api`; usually a token file that cannot be written, or the port already in use. |
| `adb` from the host shows nothing | `adb connect 127.0.0.1:$ADB_PORT`; the container publishes `ADB_PORT`, not 5555 by default if you changed it. |
| `create` returns 400 `unknown_program` | the program id is not in `apps.json`; read it with `GET /apps`. |
| an Android app starts but the screen is blank | the app may still be drawing; screenshot again. A 3D app will stay blank without a GPU. |
| `waydroid` reported as `none` in `/health` on Docker | correct: redroid reports as `redroid` once `sys.boot_completed=1`; `none` means Android is not up. |
| an instance exists but `running: false` | it was created but never started, or the program exited; `GET /instances/{id}/logs`. |

## Clean up

```bash
docker compose down            # stop, keep the Android data and instances
docker compose down -v         # stop and delete the Android data, tokens and instances
```

On the native path, the uninstall steps are in `README.md`; `tokens.plain` holds the live
tokens, so delete it deliberately.
