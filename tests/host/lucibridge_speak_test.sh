#!/bin/sh
#
# lucibridge_speak_test.sh — an answer is said as it is written.
#
# lucibridge -s gives speech(4) each whole sentence of the answer when it
# has it, so the answer begins to be heard at the end of its first
# sentence and not of its last (speakstream; on a phone the whole of a
# short answer was waited for, 8 to 9.5 s after the question).  Here a
# mock model sends a first sentence and, five seconds on, a second:
# three seconds in, the engine has been given the first and not the
# second; at the end both, each once.  And an answer with a code block
# is left to its end, where the block is dropped.  speech(4) is the real
# one over the tests' engine (tests/speechfake.b), answers aloud.
#
# Usage: tests/host/lucibridge_speak_test.sh [emu]
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/tools9p.dis dis/lucibridge.dis dis/luciuisrv.dis dis/llmsrv.dis \
	dis/veltro/speech9p.dis tests/speechfake.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

HERE="$ROOT/tests/host/lucibridge"
WORK="$(mktemp -d)"
PRIV="$ROOT/tmp/lbspeak.$$"
SERVER_PID=
EMU_PID=
SCRIPT=
cleanup() {
	[ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp "$WORK"/*.log "$KEEP"/ 2>/dev/null || true; }
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	[ -z "$SCRIPT" ] || rm -f "$SCRIPT"
	rm -rf "$WORK" "$PRIV"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")
rm -rf "$PRIV"; mkdir -p "$PRIV"

SCRIPT="$ROOT/tests/inferno/.lucibridge-speak-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
bind -c /tmp/lbspeak.$$ /tmp
mkdir -p /tmp/lbtest/ndb /tmp/lbtest/veltro
echo 'mode=local' > /tmp/lbtest/ndb/llm
echo 'backend=openai' >> /tmp/lbtest/ndb/llm
echo 'url=http://127.0.0.1:$PORT/v1' >> /tmp/lbtest/ndb/llm
bind -bc /tmp/lbtest/ndb /lib/ndb
echo > /tmp/lbtest/veltro/welcome_shown
echo > /tmp/lbtest/veltro/tour_offered
bind -bc /tmp/lbtest/veltro /lib/veltro
bind -a '#I' /net
ndb/cs
: > /tmp/script
mkdir -p /mnt/speechengine /mnt/speech
/tests/speechfake.dis /mnt/speechengine /tmp/script
/dis/veltro/speech9p.dis -E /mnt/speechengine -s /tmp/settings
echo answer aloud > /mnt/speech/ctl
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
luciuisrv
echo 'activity create Main' > /mnt/ui/ctl
/dis/veltro/tools9p -v -m /tool -b read,list read list
lucibridge -v -s -a 0 >[2] /tmp/lbtest/luci0.log &
sleep 3
fn said { grep '^said' /mnt/speechengine/ctl }

echo 'SCENARIO:spoken go' > /mnt/ui/activity/0/conversation/input
sleep 3
echo '@@ early'
said
sleep 7
echo '@@ late'
said
echo 'SCENARIO:spoken_code go' > /mnt/ui/activity/0/conversation/input
sleep 2
echo '@@ code early'
said
sleep 6
echo '@@ code late'
said
echo '@@ end'
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

INFERNODE_AUDIO_FAKE=1 SDL_VIDEODRIVER=dummy OPENAI_API_KEY=test "$EMU" -c1 -pheap=512m -pmain=512m -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" \
	</dev/null > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 120 ]; do
	grep -q '^DRIVER_DONE$' "$WORK/emu.log" 2>/dev/null && break
	sleep 1
	i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
wait "$EMU_PID" 2>/dev/null || true
EMU_PID=

LOG="$WORK/emu.log"
FAILED=0
grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: the driver did not finish"; tail -8 "$LOG"; FAILED=1; }
section() { awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"; }
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILED=1; }

e=$(section early); l=$(section late)
echo "$e" | grep -q 'The first sentence of the answer is here' && ! echo "$e" | grep -q 'second one' &&
	pass "the first sentence is given to be said while the rest is still to come" ||
	fail "three seconds into a slow answer the engine had: $e"
echo "$l" | grep -q 'second one follows it' && [ "$(echo "$l" | grep -o 'The first sentence' | wc -l)" = 1 ] &&
	pass "the rest is said at the end, and the first sentence not again" ||
	fail "at the end the engine had: $l"
ce=$(section "code early"); cl=$(section "code late")
! echo "$ce" | grep -q 'ls -l' && echo "$cl" | grep -q 'That lists the files' && ! echo "$cl" | grep -q 'ls -l' &&
	pass "an answer with a code block: the block is not said" ||
	fail "the code answer: early '$ce', late '$cl'"
exit $FAILED
