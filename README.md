# vps_mobail — برامج وأندرويد على أي VPS بلا كرت شاشة

هذا المستودع يشغّل سطح مكتب وهمياً على خادم عادي، بلا شاشة ولا كرت شاشة، ويجعله
قابلاً للتحكم من المتصفح ومن أي وكيل (agent) عبر API و MCP.

الفكرة طبقتان:

1. **طبقة لينكس:** أي برنامج رسومي عادي (متصفح، محرر، أي شيء X11) يعمل على شاشة
   افتراضية خاصة به، وتشاهده من المتصفح، وتتحكم به بالماوس والكتابة.
2. **طبقة أندرويد:** Waydroid يشغّل أندرويد كاملاً داخل حاوية على نواة لينكس
   نفسها، بلا محاكي وبلا جهاز افتراضي كامل. كل تطبيق أندرويد يعمل ويظهر على نفس
   الشاشة الافتراضية.

وفوقهما **API** واحد و**MCP** رقيق فوقه، فيستطيع أي وكيل تشغيل برنامج، أخذ صورة
للشاشة، النقر، الكتابة، قراءة السجلات، وقياس صحة الجهاز — بأدوات لا بأوامر شل.

## ما في هذا المستودع

| الملف | ما يجيب عنه |
| --- | --- |
| `README.md` | هذا الملف: ما المشروع، وما يحتاجه، وكيف يُثبَّت ويُشغَّل ويُلغى |
| `MEASUREMENTS.md` | الأرقام المقاسة على جهاز حقيقي: ذاكرة، قرص، زمن إقلاع |
| `LIMITS.md` | ما لا يعمل، صريحاً، وما لم يُختبر إطلاقاً |
| `setup.sh` | تثبيت الطبقة الأولى، و`--android` يضيف Waydroid |
| `android-up.sh` | إقلاع جلسة أندرويد بلا شاشة: binderfs، sway، wayvnc، الجلسة |
| `api.py` | الـAPI: نسخ، صور، نقر، كتابة، سجلات، صحة |
| `mcp.py` | غلاف MCP رقيق فوق الـAPI ليربطه أي وكيل |
| `apps.json` | تعريفات البرامج المتاحة |
| `systemd/` | وحدتا الخدمة: الـAPI وجلسة أندرويد |
| `docker-compose.yml` | تشغيل الحزمة كاملة بأمر واحد: أندرويد (redroid) + الـAPI، مع الأحجام والمنافذ والفحص الصحي |
| `docker/` | `Dockerfile` لصورة الـAPI، و`preflight.sh` يفحص النواة وDocker قبل التشغيل، و`entrypoint.sh` ينشئ الرموز |
| `skills/vps-mobail/` | مهارة جاهزة لأي وكيل: `SKILL.md` يشرح التشغيل والحدود، ومعه `vmctl.sh` و`smoke.sh` |
| `LICENSE` | MIT |

## ما تم اختباره فعلاً (وليس نظرياً)

كل ما في هذا الملف نُفّذ على جهاز اختبار حقيقي: Debian 13، 4 vCPU، 8 غيغا رام،
قرص 24 غيغا + 20 غيغا، بلا كرت شاشة وبلا شاشة. الأرقام في [MEASUREMENTS.md](MEASUREMENTS.md)
مقاسة هناك، وما لا يعمل مذكور صراحة في [LIMITS.md](LIMITS.md).

## المتطلبات

- خادم Linux عادي: Debian 12/13 أو Ubuntu 22.04/24.04، بصلاحيات root.
- 2 vCPU و2 غيغا رام للطبقة الأولى وحدها. أندرويد يحتاج غيغا إضافية (3 غيغا رام
  في المجموع مريحة).
- 10 غيغا مساحة حرة على الأقل (صور أندرويد وحدها 2.3 غيغا).
- **لأندرويد فقط:** نواة فيها binder. هذا هو الشرط الوحيد الذي لا يُحلّ بحزمة.

### شرط النواة (binder) بالتفصيل

Waydroid لا يعمل إلا إذا كانت النواة تدعم binder:

```bash
zcat /proc/config.gz 2>/dev/null | grep -E 'CONFIG_ANDROID_BINDER'
# أو إن لم يوجد /proc/config.gz:
grep -E 'CONFIG_ANDROID_BINDER' /boot/config-$(uname -r)
```

المطلوب `CONFIG_ANDROID_BINDER_IPC=y` (أو `=m` مع `binder_linux`)، ويفضل
`CONFIG_ANDROID_BINDERFS=y`.

- نواة Ubuntu الرسمية فيها binder كوحدة `binder_linux` ضمن حزمة
  `linux-modules-extra-$(uname -r)`.
- نواة Debian الرسمية **ليست** كذلك افتراضياً في كثير من الإصدارات، فتحقق قبل أن
  تبدأ. على جهاز الاختبار كانت النواة نواة مزوّد فيها binder مدمج.
- إن لم تكن النواة تدعم binder فلا حيلة: غيّر النواة أو المزوّد. لا حزمة تضيفه.

الطبقة الأولى (لينكس فقط) لا تحتاج binder إطلاقاً، وتعمل على أي نواة.

### إن لم يكن في نواتك binder، بالترتيب

1. **Ubuntu 22.04/24.04:** الوحدة موجودة في حزمة إضافية:

   ```bash
   sudo apt-get install -y linux-modules-extra-$(uname -r)
   sudo modprobe binder_linux && lsmod | grep binder
   ```

   ثم أعد تشغيل الخادم وتأكد من `CONFIG_ANDROID_BINDER_IPC=m` مع تحميل الوحدة.
2. **Debian:** نواة التوزيع كثيراً ما تُبنى بلا binder. إن كان مزوّدك يعطي نواة بديلة
   فيها binder فاستخدمها (على جهاز الاختبار كانت نواة المزوّد بهذه الصفة).
3. **مزوّد آخر:** اسأل قبل الدفع. الأمر أعلاه على الجهاز نفسه هو الفصل الوحيد في
   القضية، ولا يقبل جدالاً.

لا حزمة تُضيف binder إلى نواة لم تُبنَ به. إن كانت نواتك بلا binder فالحل تغيير
النواة أو تغيير المزوّد، لا تغيير الحزمة.

## التركيب في عشر دقائق

```bash
git clone https://github.com/aminunx/vps_mobail.git
cd vps_mobail
sudo ./setup.sh            # الطبقة الأولى + API
sudo ./setup.sh --android  # ويضيف Waydroid وأندرويد
```

`setup.sh` يفعل ما فُعل على جهاز الاختبار بالضبط: حزم النظام، شاشة افتراضية، VNC،
noVNC، ثم الـAPI كخدمة systemd.

### الطبقة الأولى بيدك (ما يفعله السكربت)

```bash
sudo apt-get install -y xvfb x11vnc novnc websockify xdotool imagemagick xterm

# شاشة افتراضية
Xvfb :101 -screen 0 1024x768x24 -nolisten tcp &
# VNC على تلك الشاشة، محلي فقط
x11vnc -display :101 -rfbport 5901 -localhost -forever -shared -nopw -quiet &
# واجهة المتصفح فوق VNC
websockify --web /usr/share/novnc 6081 127.0.0.1:5901 &
# أي برنامج، على تلك الشاشة
DISPLAY=:101 xterm &
```

ثم افتح `http://127.0.0.1:6081/vnc.html` (عبر نفق SSH:
`ssh -L 6081:127.0.0.1:6081 user@server`). لا تفتح المنافذ على الإنترنت مباشرة.

### أندرويد (Waydroid) بلا شاشة

```bash
sudo ./setup.sh --android
sudo ./android-up.sh          # binderfs + sway بلا شاشة + wayvnc + جلسة waydroid
sudo waydroid status          # Session: RUNNING / Container: RUNNING
```

ثلاث عقبات حقيقية واجهناها، وكلها محلولة في `android-up.sh`:

1. **binderfs:** على نواة فيها binderfs لا يوجد `/dev/binder` عند الإقلاع. تُركّب
   `binderfs` ثم تُربط `/dev/binder` بـ`/dev/binderfs/anbox-binder`. بدون هذا
   تفشل الجلسة برسالة `container failed to start` أو `Can't open /dev/binder`.
2. **modprobe:** على Debian لا يوجد `modprobe` قبل تثبيت `kmod`، و`waydroid init`
   يفشل بـ`No such file or directory: 'modprobe'`. ثبّت `kmod` أولاً.
3. **صوت بلا صوت:** إعداد LXC في Waydroid يربط مقبس PulseAudio، والخادم بلا صوت.
   ننشئ ملفاً وهمياً في `/run/waydroid-runtime/pulse/native` وإلا رفض LXC الإقلاع.

### تثبيت تطبيق أندرويد

```bash
adb connect 127.0.0.1:5555
adb -s 127.0.0.1:5555 install -r app.apk     # هذا ما نجح
adb -s 127.0.0.1:5555 shell cmd package resolve-activity --brief org.example.app
adb -s 127.0.0.1:5555 shell am start -W -n org.example.app/....MainActivity
adb -s 127.0.0.1:5555 exec-out screencap -p > screen.png
```

ملاحظة مقاسة: `waydroid app install` لم يفعل شيئاً بصمت على النسخة 1.6.3 عندنا،
بينما `adb install` نجح. لذلك السكربتات تستخدم adb.

## الـAPI

يعمل على `127.0.0.1:8787` افتراضياً (لا يُفتح على الشبكة إلا بطلب صريح
`--host 0.0.0.0`). كل طلب يحتاج رمزاً، وكل طلب يُسجَّل في
`/var/log/vps_mobail/api.log`.

الرموز في `/etc/vps_mobail/tokens.json` بصيغة تجزئة SHA-256، ولكل رمز نطاق:

- `read`: الصحة، القوائم، الصور، السجلات. لا يغيّر شيئاً.
- `act`: كل ما فوقه، ويضيف الإنشاء والتشغيل والإيقاف والحذف والنقر والكتابة.

```bash
# صحة الجهاز
curl -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8787/health

# أنشئ نسخة من برنامج ثم شغّلها
curl -X POST -H "Authorization: Bearer $TOKEN" -d '{"program":"xterm","id":"term-1"}' \
     http://127.0.0.1:8787/instances
curl -X POST -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8787/instances/term-1/start

# صورة الشاشة، والنقر، والكتابة
curl -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8787/instances/term-1/screenshot -o s.png
curl -X POST -H "Authorization: Bearer $TOKEN" -d '{"x":100,"y":200}' \
     http://127.0.0.1:8787/instances/term-1/click
curl -X POST -H "Authorization: Bearer $TOKEN" -d '{"text":"echo hi"}' \
     http://127.0.0.1:8787/instances/term-1/type
```

| الطريق | الوظيفة |
| --- | --- |
| `GET /health` | حمل، ذاكرة حرة، قرص، حالة Waydroid، عدد النسخ العاملة |
| `GET /apps` | تعريفات البرامج المتاحة |
| `GET /instances` | النسخ: الحالة، الشاشة، المنافذ، الذاكرة |
| `POST /instances` | إنشاء نسخة `{program, id?}` |
| `POST /instances/{id}/start\|stop\|restart` | تشغيل وإيقاف |
| `DELETE /instances/{id}` | حذف النسخة وبياناتها |
| `GET /instances/{id}/screenshot` | صورة PNG |
| `POST /instances/{id}/click\|type\|key` | ماوس وكتابة ومفاتيح |
| `GET /instances/{id}/logs` | آخر سطور السجل |

## نسخ غير محدودة من نفس البرنامج

النسخة (instance) هي الوحدة، لا البرنامج. كل نسخة لها:

- شاشة Xvfb خاصة بها (`:101`, `:102`, ...)
- منفذ VNC ومنفذ noVNC خاصان بها
- مجلد بيانات خاص بها (`/var/lib/vps_mobail/instances/<id>/home`)
- سجل خاص بها (`/var/log/vps_mobail/<id>.log`)

لذلك تيليجرام في نسخة وتيليجرام في نسخة أخرى لا يتشاركان جلسة ولا تسجيل دخول.
لا يوجد حدّ مبرمج في التصميم: الحد الحقيقي هو الرام والقرص وأرقام الشاشات.
على جهاز الاختبار عملت **10 نسخ** من نفس البرنامج في وقت واحد بـ**1.19 غيغا**
(~119 ميجا للنسخة). الرقم العملي: كل نسخة ~120 ميجا رام.

## MCP — كيف يتحكم وكيل بالجهاز

`mcp.py` غلاف رقيق فوق نفس الـAPI: تنفيذ واحد، ووجهان. لا يضيف قدرة غير موجودة
في الـAPI ولا يخفي أثراً جانبياً.

أضفه إلى أي عميل MCP (Claude، Hermes، غيره) كنقل stdio:

```json
{
  "mcpServers": {
    "vps_mobail": {
      "command": "python3",
      "args": ["/opt/vps_mobail/mcp.py"],
      "env": {
        "VPS_MOBAIL_API": "http://127.0.0.1:8787",
        "VPS_MOBAIL_TOKEN": "<رمز النطاق act>"
      }
    }
  }
}
```

الأدوات: `health`, `list_apps`, `list_instances`, `create_instance`,
`start_instance`, `stop_instance`, `restart_instance`, `delete_instance`,
`screenshot`, `click`, `type_text`, `press_key`, `get_logs`. كلها تحمل معرّف
النسخة، فيستطيع الوكيل أن يعمل على نسخة بعينها.

### مثال عملي كامل (ما نُفّذ فعلاً)

الوكيل يطلب `create_instance` بـ`{"program":"xterm","id":"term-a"}`، ثم
`start_instance` بـ`{"id":"term-a"}`، ثم `type_text` بـ
`{"id":"term-a","text":"echo hello from term-a; uname -r"}`، ثم `press_key`
بـ`{"id":"term-a","keys":"Return"}`، ثم `screenshot` بـ`{"id":"term-a"}`.
النتيجة: صورة PNG فيها مخرجات الأمر داخل نافذة xterm. هذا مسار كامل بلا شل.

## التشغيل الدائم بعد قطع الاتصال

كل شيء يعمل كخدمات systemd، فلا يتوقف عند إغلاق نفق SSH:

```bash
sudo systemctl enable --now vps-mobail-api     # الـAPI
sudo systemctl enable --now waydroid-container # حاوية أندرويد
sudo ./android-up.sh                           # الجلسة والشاشة (أو وحدة vps-mobail-android)
```

## ما لا يعمل بعد

انظر [LIMITS.md](LIMITS.md). باختصار: تطبيقات ARM على خادم x86 لا تعمل، تطبيقات
تعتمد على كرت شاشة أو Google Play ناقصة، الإشعارات لا تصل إلى خارج أندرويد،
وجلسة أندرويد واحدة لكل جهاز (تعدد جلسات Waydroid لم يُنجز هنا).

## إلغاء التثبيت

بالترتيب. كل ما أضافه `setup.sh` مذكور هنا، ولا شيء آخر.

**١) أوقف الخدمات وأزل وحداتها**

```bash
sudo systemctl disable --now vps-mobail-android vps-mobail-api
sudo systemctl disable --now waydroid-container 2>/dev/null || true
sudo rm -f /etc/systemd/system/vps-mobail-api.service \
           /etc/systemd/system/vps-mobail-android.service
sudo systemctl daemon-reload
sudo systemctl reset-failed
```

**٢) اقتل ما أطلقته الخدمة من عمليات، إن بقي**

الشاشات تبدأ من `:101`، وكل نسخة لها شاشتها ومنفذها.

```bash
sudo pkill -f 'waydroid session' 2>/dev/null || true
sudo pkill -f 'wayvnc 127.0.0.1' 2>/dev/null || true
sudo pkill -f 'sway -c /tmp/empty-sway.conf' 2>/dev/null || true
sudo pkill -f 'Xvfb :10' 2>/dev/null || true
sudo pkill -f 'x11vnc -display :10' 2>/dev/null || true
sudo pkill -f 'websockify --web /usr/share/novnc' 2>/dev/null || true
```

**٣) احذف الملفات والبيانات**

`/etc/vps_mobail/tokens.plain` فيه رموزك بصريحها. لا تحذفه قبل أن تتأكد أنك لا
تحتاجه، واحذفه مع الباقي حين تنتهي.

```bash
sudo rm -rf /opt/vps_mobail /etc/vps_mobail /var/lib/vps_mobail /var/log/vps_mobail
```

**٤) أزل أندرويد وصورته (٢٫٣ غيغا)**

```bash
sudo waydroid session stop 2>/dev/null || true
sudo rm -rf /var/lib/waydroid
sudo umount /dev/binderfs 2>/dev/null || true
sudo rm -rf /run/waydroid-runtime /dev/binderfs
sudo rm -f /dev/binder /dev/hwbinder /dev/vndbinder
sudo rm -f /tmp/empty-sway.conf /tmp/sway.log /tmp/wayvnc.log \
           /tmp/dbus.out /tmp/waydroid-session.log
```

**٥) أزل مستودع Waydroid من apt** (إن أضفته بـ`setup.sh --android`)

```bash
sudo rm -f /etc/apt/sources.list.d/waydroid.list /usr/share/keyrings/waydroid.gpg
sudo apt-get update -qq
```

**٦) الحزم، إن أردت** — تحقّق أولاً أن غيرك لا يستخدمها:

```bash
sudo apt-get purge -y waydroid sway wayvnc xvfb x11vnc novnc websockify xdotool xterm
sudo apt-get autoremove -y
```

**٧) تحقّق أن شيئاً لم يبق**

```bash
systemctl list-units --all | grep -i vps-mobail   # يجب ألا يطبع شيئاً
ls /opt/vps_mobail /etc/vps_mobail /var/lib/vps_mobail 2>&1   # لا شيء
ss -ltnp | grep -E '8787|5901|6081'               # لا شيء يستمع
```

## الترخيص

MIT.
