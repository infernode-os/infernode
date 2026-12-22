#!/bin/sh
#
# agent_report_test.sh — a task that hands its work to an agent of its own
# with "agent send" and ends its turn (lucibridge, tools9p), against the
# scripted model.  Its budget is the tools it was given, so it may give
# read on.  While its agent works the task is "working", and activity 0 is
# told nothing; when the agent has answered the task is told so by the
# harness, not in the user's words, takes the answer, is "complete" and
# reports once.  A tabbed agent was not told, and its first turn's end,
# with nothing done, was the report.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/lucibridge.dis dis/luciuisrv.dis dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/veltro/tools/agent.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

HERE="$ROOT/tests/host/agentloop"
WORK="$(mktemp -d)"
SERVER_PID=
EMU_PID=
SCRIPT="$ROOT/tests/inferno/.agent-report-test.$$.sh"
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	rm -f "$SCRIPT"
	[ -z "${KEEP:-}" ] || cp "$WORK"/*.log "$KEEP"/ 2>/dev/null || true
	rm -rf "$WORK" "$ROOT/tmp/reporttest"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")

cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mkdir -p /tmp/reporttest/ndb /tmp/reporttest/veltro
{echo 'mode=local'; echo 'backend=openai'; echo 'url=http://127.0.0.1:$PORT/v1'} > /tmp/reporttest/ndb/llm
bind -bc /tmp/reporttest/ndb /lib/ndb
echo > /tmp/reporttest/veltro/welcome_shown
echo > /tmp/reporttest/veltro/tour_offered
bind -bc /tmp/reporttest/veltro /lib/veltro
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
luciuisrv
echo 'activity create Main' > /mnt/ui/ctl
/dis/veltro/tools9p -v -m /tool -b read,list,agent read list task
lucibridge -v -a 0 >[2] /tmp/reporttest/luci0.log &
sleep 2
U=/mnt/ui/activity
fn waitfor {
	# waitfor <activity> <text>
	a=\$1
	t=\$2
	n=x
	while {and {! grep -s \$t \$U/\$a/conversation/[0-9]* >[2] /dev/null} {! ~ \$n xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx}} {
		sleep 1
		n=\$n^x
	}
}
echo 'SCENARIO:report_delegate go' > \$U/0/conversation/input
waitfor 1 'nothing to report yet'
sleep 1
echo '@@ meanwhile'
echo status \`{cat \$U/1/status}
echo reports \`{grep 'human: .task-event' /tmp/reporttest/luci0.log | wc -l}
waitfor 0 'The user is told'
sleep 2
echo '@@ after'
echo status \`{cat \$U/1/status}
echo reports \`{grep 'human: .task-event' /tmp/reporttest/luci0.log | wc -l}
echo '@@ end'
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

OPENAI_API_KEY=test "$EMU" -c1 -pheap=512m -pmain=512m -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" < /dev/null > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 90 ]; do
	grep -q '^DRIVER_DONE$' "$WORK/emu.log" 2>/dev/null && break
	sleep 1
	i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
wait "$EMU_PID" 2>/dev/null || true
EMU_PID=

LOG="$WORK/emu.log"
FAILED=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
grep -q '^DRIVER_DONE$' "$LOG" || bad "the driver finished"
section() { awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"; }
has() {	# description, section, text
	if section "$2" | grep -q -- "$3"; then ok "$1"; else bad "$1"; fi
}
has "while its agent works the task is working" meanwhile '^status working'
has "and has reported nothing" meanwhile '^reports 0$'
if python3 -I - "$WORK/req.log" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    d = json.loads(line)
    for m in d["body"]["messages"]:
        c = str(m.get("content"))
        if m.get("role") == "user" and "has answered your last message" in c:
            sys.exit(0 if "harness" in c else 2)
sys.exit(1)
PY
then ok "the task is told its agent has answered, by the harness"; else bad "the task is told its agent has answered, by the harness"; fi
if grep -q 'The answer is forty-two' "$WORK/req.log"; then ok "its report has the answer"; else bad "its report has the answer"; fi
if grep -q 'Its report:.nSent it' "$WORK/req.log"; then bad "and not its first turn's end"; else ok "and not its first turn's end"; fi
has "the task is complete" after '^status complete'
has "and reported once" after '^reports 1$'

if [ "$FAILED" -ne 0 ]; then
	echo "--- emu.log (tail) ---"
	tail -60 "$LOG"
	echo "agent_report_test: $FAILED failed"
	exit 1
fi
echo "agent_report_test: PASS"
