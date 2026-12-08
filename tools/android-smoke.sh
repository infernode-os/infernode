#!/usr/bin/env bash
#
# Android launch smoke test. Installs the debug APK on an already-running
# emulator, revokes every runtime permission (the fresh-install state a
# Play tester hits), launches InfernodeSDLActivity, and fails if the launch
# produces a startup-crash signature.
#
# Why it asserts on the LOGCAT SIGNATURE, not process liveness: when the
# onCreate permission crash fires, Android instantly restarts the activity,
# so `pidof` reports a live PID even on the broken build — a liveness check
# would falsely pass. The signature is definitive. (Verified both ways on a
# real emulator: passes on the fix, fails on the reverted fix.)
#
# This lives in a file, not inline in the workflow, because
# reactivecircus/android-emulator-runner runs its `script:` input
# line-by-line (each line a separate `sh -c`), which breaks multi-line
# shell constructs. Invoked as a single command — `bash tools/android-smoke.sh`
# — bash reads the whole file, so loops and conditionals work.
#
# Expects: adb on PATH (provided by the action), a booted emulator, and the
# APK at apk/app-debug.apk (downloaded by the workflow before this runs).
set -euo pipefail

PKG=io.infernode
APK=apk/app-debug.apk
SIG='UnsatisfiedLink|nativePermissionResult|FATAL EXCEPTION'

echo "Installing $APK ..."
adb install -r "$APK"

# Fresh-install state: revoke every runtime perm so onCreate's permission
# requests actually fire. A device with perms already granted never calls
# requestPermissions and never exercises the crash path.
for p in RECORD_AUDIO CALL_PHONE SEND_SMS RECEIVE_SMS READ_SMS; do
  adb shell pm revoke "$PKG" "android.permission.$p" 2>/dev/null || true
done

adb logcat -c
adb shell am start -n "$PKG/.InfernodeSDLActivity"

# Give the cold start + ~48MB asset extraction time to complete on the
# (slower, swiftshader) CI emulator. The crash, if present, fires during
# onCreate — well inside this window.
sleep 15

adb logcat -d > launch.log 2>&1 || true
if grep -qiE "$SIG" launch.log; then
  echo "::error::InfernodeSDLActivity crashed on fresh-install launch — startup regression"
  grep -iE "$SIG|InfernodeSDL" launch.log | head -40
  exit 1
fi
echo "Launch smoke OK: no crash signature on fresh-install launch."

# Share into InferNode (InfernodeShareActivity): text shared as text is
# kept in the durable home's Shared folder, as a WhatsApp chat exported as
# text is; a file: URI (which would have this app copy its own files,
# keys among them, into Shared) is refused. run-as reads the app's files:
# the APK is a debug build.
adb logcat -c
adb shell run-as "$PKG" mkdir -p files/home
adb shell run-as "$PKG" sh -c "'echo secret > files/home/not-for-sharing'"
adb shell am start -n "$PKG/.InfernodeShareActivity" -a android.intent.action.SEND -t text/plain \
  --es android.intent.extra.SUBJECT "'WhatsApp Chat with Dana'" \
  --es android.intent.extra.TEXT "'Dana: Thursday 2pm at Kopi Tiam?'"
sleep 8
adb shell am start -n "$PKG/.InfernodeShareActivity" -a android.intent.action.SEND -t text/plain \
  --eu android.intent.extra.STREAM "file:///data/data/$PKG/files/home/not-for-sharing"
sleep 5
adb logcat -d > share.log 2>&1 || true
cat share.log >> launch.log
LIST=$(adb shell run-as "$PKG" ls files/home/Shared 2>&1 || true)
echo "Shared: $LIST"
if grep -qiE "$SIG" share.log; then
  echo "::error::sharing to InferNode crashed"
  grep -iE "$SIG|InfernodeShare" share.log | head -40
  exit 1
fi
if ! echo "$LIST" | grep -q '^WhatsApp Chat with Dana .*\.txt$'; then
  echo "::error::shared text was not kept in files/home/Shared"
  grep -iE 'InfernodeShare' share.log | head -20
  exit 1
fi
F=$(echo "$LIST" | grep '^WhatsApp Chat with Dana ' | head -1 | tr -d '\r')
BODY=$(adb shell run-as "$PKG" cat "'files/home/Shared/$F'" | tr -d '\r')
if [ "$BODY" != "Dana: Thursday 2pm at Kopi Tiam?" ]; then
  echo "::error::shared text kept as '$BODY'"
  exit 1
fi
if [ "$(echo "$LIST" | grep -c .)" -ne 1 ]; then
  echo "::error::a file: URI was copied into Shared: $LIST"
  exit 1
fi
echo "Share smoke OK: text kept in Shared, a file: URI refused."
