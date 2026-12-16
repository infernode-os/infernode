#!/usr/bin/env bash
#
# Records the Google Play review video for InferNode's restricted
# permissions (foreground service, location, SMS) on a booted emulator.
#
# Walks the first-run flow a reviewer sees on a release-signed build:
#   launch -> "What InferNode uses" notice -> Continue -> digital-assistant
#   request -> runtime permission prompts -> InferNode running ->
#   a text sent to the phone itself (the emulator loops it back as an
#   incoming text) -> phone locked with the "InferNode, Running"
#   notification on the lock screen.
#
# Output (demo/): rec-*.mp4 screen recordings, NN-step.png screenshots and
# NN-step.xml UI dumps for every step, logcat.txt, and demo.mp4 (the
# recordings joined) when ffmpeg is available.
#
# Called from .github/workflows/android-demo-video.yml as one command
# (the emulator action runs `script:` line by line).
set -uo pipefail

PKG=io.infernode
APK=${APK:-apk/app-release.apk}
OUT=demo
mkdir -p "$OUT"
N=10

log() { echo "== $*"; }

dump() {
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null 2>&1 || : > /tmp/ui.xml
}

shot() {
  local f; f="$OUT/$N-$1"
  adb exec-out screencap -p > "$f.png" 2>/dev/null || true
  dump; cp /tmp/ui.xml "$f.xml" 2>/dev/null || true
  N=$((N+1))
}

# Print "x y" of the centre of the first node whose text or
# content-desc matches the regex in $1 (case-insensitive).
find_text() {
  python3 - "$1" <<'PY'
import re, sys, xml.etree.ElementTree as ET
pat = re.compile(sys.argv[1], re.I)
try:
    root = ET.parse('/tmp/ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    if any(pat.search(t.strip()) for t in (n.get('text') or '', n.get('content-desc') or '') if t.strip()):
        m = re.findall(r'\d+', n.get('bounds', ''))
        if len(m) == 4:
            x1, y1, x2, y2 = map(int, m)
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
}

wait_text() {   # $1 regex, $2 seconds
  local i
  for ((i = 0; i < $2; i += 2)); do
    dump
    if find_text "$1" >/dev/null; then return 0; fi
    sleep 2
  done
  return 1
}

tap_text() {    # $1 regex
  dump
  local xy; xy=$(find_text "$1") || { log "no '$1' on screen"; return 1; }
  log "tap '$1' at $xy"
  adb shell input tap $xy
}

# Screen recording, in back-to-back segments (screenrecord stops at 180 s).
record() {
  local i
  for i in 1 2 3 4 5 6; do
    adb shell screenrecord --bit-rate 6000000 --time-limit 170 "/data/local/tmp/rec-$i.mp4" || break
    [ -f "$OUT/.stop" ] && break
  done
}

# A real phone's screen: the emulator's own default is 320x640 at mdpi,
# where the app's phone-sized text overflows (the workflow sets the
# 720x1600 skin; at 280 dpi that is the same 411 dp wide layout as a
# 1080x2400 Pixel at 420 dpi, and lighter for a software GPU).
adb shell wm size 720x1600 || true
adb shell wm density 280 || true
# No ANR dialogs over the recording (System UI is slow on a software GPU).
adb shell settings put global hide_error_dialogs 1 || true
log "screen $(adb shell wm size | tr -d '\r' | tail -1), $(adb shell wm density | tr -d '\r' | tail -1)"

log "install $APK"
adb install -r "$APK"
adb shell settings put system screen_off_timeout 600000
adb shell svc power stayon true
adb shell settings put global stay_on_while_plugged_in 7 || true
adb shell settings put secure lock_screen_allow_private_notifications 1 || true
adb shell settings put secure lock_screen_show_notifications 1 || true
adb shell settings put secure lock_screen_show_silent_notifications 1 || true
# A position fix for the GPS stream (Chiang Rai).
adb emu geo fix 99.8325 19.9105 || true
adb logcat -c

# Awake and unlocked before recording (the PIN is set only for the
# lock-screen step at the end, so nothing locks the phone mid-run).
awake() {
  adb shell input keyevent KEYCODE_WAKEUP
  adb shell wm dismiss-keyguard || true
  adb shell input keyevent 82 || true
  sleep 2
  log "power: $(adb shell dumpsys power | grep -m1 mWakefulness= | tr -d '\r ')"
}
noanr() {      # tap Wait on any "isn't responding" dialog
  dump
  if find_text "isn't responding" >/dev/null; then
    log "ANR dialog: tapping Wait"
    tap_text '^Wait$' || true
    sleep 2
  fi
}
awake
adb shell input keyevent KEYCODE_HOME
record &
REC=$!
sleep 3
shot home

awake
log "launch InferNode"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
if wait_text 'What InferNode uses' 120; then
  shot disclosure
  sleep 6            # let the viewer read the notice
  noanr
  tap_text '^Continue$' || { noanr; tap_text '^Continue$'; } || true
else
  log "disclosure did not appear"
  shot no-disclosure
fi

sleep 5
noanr
shot after-continue

resumed() { adb shell dumpsys activity activities | grep -m1 -E 'mResumedActivity|topResumedActivity' ; }

# Texting: InferNode explains, then opens Settings > Digital assistant app.
if wait_text 'Let InferNode handle texts' 30; then
  shot assistant-offer
  sleep 6
  noanr
  tap_text '^Open settings$' || { noanr; tap_text '^Open settings$'; } || true
  sleep 4
  shot settings
  tap_text '^Default digital assistant app$' || tap_text '^Assist app$' || true
  sleep 3
  shot assistant-picker
  tap_text '^InferNode$' || log "InferNode is not offered as a digital assistant app"
  sleep 3
  shot assistant-confirm
  tap_text '^OK$|^Agree$|^Yes$|^Set as default$' || true
  sleep 3
  shot assistant-chosen
  for i in 1 2 3 4; do
    resumed | grep -qE "$PKG/|GrantPermissionsActivity" && break
    adb shell input keyevent KEYCODE_BACK
    sleep 3
  done
else
  log "assistant offer did not appear"
  shot no-assistant-offer
fi
log "assistant holder: $(adb shell cmd role get-role-holders android.app.role.ASSISTANT 2>&1)"
log "resumed: $(resumed)"

# Runtime permission prompts: microphone, phone, SMS, camera, location,
# notifications. Prefer the "while using the app" / precise answers.
for i in $(seq 1 12); do
  sleep 3
  dump
  if find_text 'Allow .*InferNode|InferNode.* to ' >/dev/null; then
    shot permission
    sleep 2
    tap_text '^Precise$' >/dev/null 2>&1 || true
    tap_text 'While using the app|^Allow$|^Allow all' || tap_text 'Only this time' || true
  else
    break
  fi
done
shot after-permissions
log "granted: $(adb shell dumpsys package $PKG | grep -E 'permission\.(SEND_SMS|RECEIVE_SMS|READ_SMS|CAMERA|ACCESS_FINE_LOCATION|RECORD_AUDIO|POST_NOTIFICATIONS): granted=true' | tr -d ' ' | tr '\n' ' ')"

# Let InferNode come up (first run extracts its runtime, then the logon).
sleep 35
noanr
shot logon
W=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | tail -1); SW=${W%x*}; SH=${W#*x}
adb shell input tap $((SW / 2)) $((SH * 50 / 100))
sleep 1
adb shell input text 'review2580'
adb shell input keyevent KEYCODE_ENTER
sleep 4
shot logon-2
adb shell input text 'review2580'
adb shell input keyevent KEYCODE_ENTER
sleep 20
noanr
shot running

# A text to the phone's own number: the emulator delivers it back as an
# incoming text, which InferNode's SMS receiver picks up.
adb emu sms send 5554 "Hello from InferNode review: is the generator on?" || true
sleep 8
shot sms-in
adb shell cmd statusbar expand-notifications
sleep 5
shot notifications
adb shell cmd statusbar collapse
sleep 2

adb shell locksettings set-pin 2580 || true
log "lock the phone"
adb shell input keyevent KEYCODE_SLEEP
sleep 6
adb shell input keyevent KEYCODE_WAKEUP
sleep 6
shot locked
sleep 10

adb shell dumpsys activity services "$PKG" > "$OUT/services.txt" 2>&1 || true
log "foreground service: $(grep -E 'isForeground|foregroundServiceType|types=' "$OUT/services.txt" | head -5 | tr '\n' ' ')"

touch "$OUT/.stop"
adb shell pkill -INT screenrecord || true
sleep 4
kill "$REC" 2>/dev/null || true
wait "$REC" 2>/dev/null || true

for i in 1 2 3 4 5 6; do
  adb pull "/data/local/tmp/rec-$i.mp4" "$OUT/rec-$i.mp4" >/dev/null 2>&1 || break
done
adb logcat -d > "$OUT/logcat.txt" 2>&1 || true

if command -v ffmpeg >/dev/null; then
  ls "$OUT"/rec-*.mp4 2>/dev/null | sort -V | sed "s|^$OUT/|file '|; s|$|'|" > "$OUT/list.txt"
  ffmpeg -loglevel error -f concat -safe 0 -i "$OUT/list.txt" -c copy "$OUT/demo.mp4" || true
fi
ls -la "$OUT"
exit 0
