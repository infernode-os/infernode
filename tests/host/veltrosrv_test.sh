#!/bin/sh
#
# veltrosrv_test.sh — the contract of /mnt/veltro.
#
# Boots the agent stack against the scripted model (agentloop/mock_openai.py)
# and checks what veltrosrv(4) promises: the files a session has; that text
# and log end when the session is idle and follow a turn while it runs;
# that input is refused while a turn runs; that cancel stops a turn; that
# ctl validates; and that the agent's tools cannot see /mnt/veltro at all,
# which is what makes approve and ctl safe.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

HERE="$ROOT/tests/host/agentloop"
WORK="$(mktemp -d)"
SERVER_PID=
EMU_PID=
SCRIPT=
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	[ -z "$SCRIPT" ] || rm -f "$SCRIPT"
	[ -z "${KEEP:-}" ] || cp "$WORK"/*.log "$KEEP"/ 2>/dev/null || true
	rm -rf "$ROOT/usr/agentloop" "$WORK"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")

rm -rf "$ROOT/usr/agentloop" "$ROOT/tmp/veltro/cow" "$ROOT/tmp/veltro/scratch"
SCRIPT="$ROOT/tests/inferno/.veltrosrv-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mkdir -p /usr/agentloop
echo alpha > /usr/agentloop/a.txt
echo 'Answer the user in plain words.' > /usr/agentloop/AGENTS.md
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis read list write &
sleep 1
/dis/veltro/veltrosrv.dis -p /usr/agentloop

echo '@@ root'
ls /mnt/veltro
id=\`{cat /mnt/veltro/new}
echo '@@ session'
echo \$id
ls /mnt/veltro/\$id
echo '@@ ctl'
cat /mnt/veltro/\$id/ctl
echo '@@ idle text'
cat /mnt/veltro/\$id/text
echo '@@ idle approve'
cat /mnt/veltro/\$id/approve
echo '@@ status'
cat /mnt/veltro/\$id/status
echo '@@ bad ctl'
echo nonsense > /mnt/veltro/\$id/ctl
echo gate sideways > /mnt/veltro/\$id/ctl
echo persona ../../etc > /mnt/veltro/\$id/ctl
echo maxsteps 3 > /mnt/veltro/\$id/ctl
echo '@@ ctl after'
cat /mnt/veltro/\$id/ctl

echo '@@ turn'
echo 'SCENARIO:single_read go' > /mnt/veltro/\$id/input
echo '@@ busy'
echo 'another' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
echo '@@ text'
cat /mnt/veltro/\$id/text
echo '@@ status after'
cat /mnt/veltro/\$id/status

echo '@@ status reading'
load file2chan
slowdone=0
file2chan /chan/slowfile {if {~ \$slowdone 1} {rread ''} {sleep 5; slowdone=1; rread 'slow answer'}} {}
touch /usr/agentloop/slow
bind /chan/slowfile /usr/agentloop/slow
echo 'SCENARIO:slow_read go' > /mnt/veltro/\$id/input
sleep 2
cat /mnt/veltro/\$id/status
sleep 1
cat /mnt/veltro/\$id/status
cat /mnt/veltro/\$id/text > /dev/null
unmount /usr/agentloop/slow

echo '@@ cancel read'
slowdone=0
file2chan /chan/slowfile2 {if {~ \$slowdone 2} {rread ''} {sleep 15; slowdone=2; rread 'late'}} {}
touch /usr/agentloop/slow
bind /chan/slowfile2 /usr/agentloop/slow
echo 'before' \`{ps | grep Bufio | wc -l}
t0=\`{date -n}
echo 'SCENARIO:slow_read go' > /mnt/veltro/\$id/input
sleep 2
echo 'during' \`{ps | grep Bufio | wc -l}
echo cancel > /mnt/veltro/\$id/ctl
cat /mnt/veltro/\$id/text > /dev/null
t1=\`{date -n}
echo elapsed \`{echo \$t1 - \$t0 | calc}
sleep 1
echo 'after' \`{ps | grep Bufio | wc -l}
grep 'tool read' /mnt/veltro/\$id/log | tail -3
unmount /usr/agentloop/slow

echo '@@ steer'
echo 'SCENARIO:steer go' > /mnt/veltro/\$id/input
sleep 1
echo 'and read it carefully' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text
grep 'input:' /mnt/veltro/\$id/log

echo '@@ flaky'
echo 'SCENARIO:flaky go' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text

echo '@@ paths'
mkdir -p /usr/agentloop/more
echo 'In this folder, files are never deleted.' > /usr/agentloop/more/AGENTS.md
echo bindpath /usr/agentloop/more > /mnt/toolctl/ctl
echo 'SCENARIO:single_read go' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
grep 'namespace changed' /mnt/veltro/\$id/log

echo '@@ cancel'
echo maxsteps 100 > /mnt/veltro/\$id/ctl
echo 'SCENARIO:slow_loop go' > /mnt/veltro/\$id/input
sleep 1
echo cancel > /mnt/veltro/\$id/ctl
cat /mnt/veltro/\$id/text > /dev/null
echo '@@ cancelled'
grep 'turn done' /mnt/veltro/\$id/log

echo '@@ cancel slow'
t0=\`{date -n}
echo 'SCENARIO:slow go' > /mnt/veltro/\$id/input
sleep 1
echo cancel > /mnt/veltro/\$id/ctl
cat /mnt/veltro/\$id/text > /dev/null
t1=\`{date -n}
echo elapsed \`{echo \$t1 - \$t0 | calc}
cat /mnt/veltro/\$id/text | tail -3
grep 'turn done' /mnt/veltro/\$id/log | tail -1

echo '@@ probe'
echo 'SCENARIO:probe_mount go' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
grep 'tool list: done' /mnt/veltro/\$id/log

echo '@@ close'
echo close > /mnt/veltro/\$id/ctl
ls /mnt/veltro
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

OPENAI_API_KEY=test "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" > "$WORK/emu.log" 2>&1 &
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
check() {	# description, grep pattern (in the whole log)
	if grep -q -- "$2" "$LOG"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (no /$2/)"
		FAILED=$((FAILED + 1))
	fi
}
section() {	# name: the lines between @@ name and the next @@
	awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"
}
expect() {	# description, section, pattern
	if section "$2" | grep -q -- "$3"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (section $2 lacks /$3/)"
		FAILED=$((FAILED + 1))
	fi
}
expectnot() {
	if section "$2" | grep -q -- "$3"; then
		echo "FAIL: $1 (section $2 has /$3/)"
		FAILED=$((FAILED + 1))
	else
		echo "PASS: $1"
	fi
}

grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: driver did not finish"; tail -30 "$LOG"; exit 1; }

expect "root lists new" root '/new$'
for f in ctl input text log status approve; do
	expect "session has $f" session "/$f\$"
done
expect "ctl reads settings" ctl 'persona= role= think=0 maxsteps=100 gate=on llm= busy=0'
expectnot "idle text is empty" "idle text" '.'
expectnot "idle approve is empty" "idle approve" '.'
expect "status idle" status '^idle$'
expect "unknown ctl refused" "bad ctl" 'unknown control request'
expect "bad gate refused" "bad ctl" 'gate on|off'
expect "persona name validated" "bad ctl" 'bad persona name'
expect "maxsteps applied" "ctl after" 'maxsteps=3'
expectnot "input written while busy is taken" busy 'busy'
expect "the message written while busy is in the conversation" text '^another$'
expect "a message written during a turn is queued" steer 'input: queued while the turn runs'
expect "and delivered with the tool results" steer 'input: delivered with the tool results'
expect "the model read it before its next step" steer '^Read, and heard you.$'
expect "text has the user message" text '^== user$'
expect "text has the reply" text '^Read it.$'
expect "status idle after turn" "status after" '^idle$'
# read is read-only, so it runs in a group with others of its step: the
# group said "working" throughout (a spawn of subagents at work for
# minutes could not be told from the model thinking).
expect "status names a read-only tool while it runs" "status reading" '^read$'
# Cancel while a read-only call runs: the call is stopped, not waited for
# (a cancelled spawn ran its subagents to the end), and tools9p ends it.
expect "a read-only call is stopped by cancel" "cancel read" 'tool read: done, error: stopped: the user stopped the turn'
elr=$(section "cancel read" | sed -n 's/^elapsed //p')
[ -n "$elr" ] && [ "$elr" -lt 6 ] && echo "PASS: cancel does not wait for a read-only call (${elr}s)" ||
	{ echo "FAIL: cancel does not wait for a read-only call (${elr:-?}s)"; FAILED=$((FAILED + 1)); }
b=$(section "cancel read" | sed -n 's/^before //p')
a=$(section "cancel read" | sed -n 's/^after //p')
d=$(section "cancel read" | sed -n 's/^during //p')
# the call blocked in its read is a proc in Bufio; once stopped, gone
[ -n "$b" ] && [ "$a" = "$b" ] && [ "$d" -gt "$b" ] && echo "PASS: tools9p ends the call its caller gave up" ||
	{ echo "FAIL: tools9p ends the call its caller gave up ($b procs in Bufio before, $d during, $a after)"; FAILED=$((FAILED + 1)); }
expect "cancel stops the turn" cancelled 'stop=cancelled'
expect "a model service overloaded once is tried again" flaky '^Answered after a retry.$'
# The model service saw the same request twice: refused, then answered.
python3 -I -c 'import json,sys
n=sum(1 for l in open(sys.argv[1]) if str(json.loads(l)["body"]["messages"][-1].get("content",""))=="SCENARIO:flaky go")
sys.exit(0 if n==2 else 1)' "$WORK/req.log" && echo "PASS: the refused request was sent again, once" ||
	{ echo "FAIL: the refused request was sent again, once"; FAILED=$((FAILED + 1)); }
expect "a path bound mid-session is noted" paths 'namespace changed: the model is told'
# A folder's own instructions: the one given at the start in the system
# prompt, the one given later with the next message.
python3 -I -c 'import json,sys
first=None; later=0
for l in open(sys.argv[1]):
    m=json.loads(l)["body"]["messages"]
    if first is None and m and m[0].get("role")=="system": first=m[0]["content"]
    for x in m:
        if x.get("role")=="user" and "files are never deleted" in str(x.get("content","")): later=1
ok = first and "== Project Instructions ==" in first and "Answer the user in plain words" in first and later
sys.exit(0 if ok else 1)' "$WORK/req.log" &&
	echo "PASS: a folder's AGENTS.md is in the prompt, and a later folder's comes with the next message" ||
	{ echo "FAIL: a folder's AGENTS.md is in the prompt, and a later folder's comes with the next message"; FAILED=$((FAILED + 1)); }
# The system prompt the model was given at the start is the one every
# later request carries (a rewritten one loses the cache, and a current
# Claude's thinking); the change rides on the next message.
python3 -I -c 'import json,sys
sysp=set(); noted=0
for l in open(sys.argv[1]):
    m=json.loads(l)["body"]["messages"]
    if m and m[0].get("role")=="system": sysp.add(m[0]["content"])
    for x in m:
        if x.get("role")=="user" and "your namespace has changed" in str(x.get("content","")) and "/usr/agentloop/more" in str(x.get("content","")): noted=1
sys.exit(0 if len(sysp)==1 and noted else 1)' "$WORK/req.log" &&
	echo "PASS: the system prompt is never rewritten; the change goes with the next message" ||
	{ echo "FAIL: the system prompt is never rewritten; the change goes with the next message"; FAILED=$((FAILED + 1)); }
expectnot "a cancelled generation's late answer is not shown" "cancel slow" 'Too late.'
expect "a cancelled generation ends the turn" "cancel slow" 'stop=cancelled'
el=$(section "cancel slow" | sed -n 's/^elapsed //p')
[ -n "$el" ] && [ "$el" -lt 10 ] && echo "PASS: cancel does not wait for the model (${el}s)" ||
	{ echo "FAIL: cancel does not wait for the model (${el:-?}s)"; FAILED=$((FAILED + 1)); }
expect "the tool cannot see /mnt/veltro" probe "does not exist"
expectnot "close removes the session" close "^0\$"

[ "$FAILED" -eq 0 ] || { tail -40 "$LOG"; echo "veltrosrv_test: $FAILED failed"; exit 1; }
echo "veltrosrv_test: PASS"
