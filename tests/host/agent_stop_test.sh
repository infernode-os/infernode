#!/bin/sh
#
# agent_stop_test.sh — agents end with what they were made for
# (docs/AGENT-TREE.md), against the scripted model.
#
# The user's agent asks an agent, which asks one of its own, whose answer
# is half a minute away.  The user cancels: the turn ends at once, and
# both agents below stop (idle, though still there to be asked again).
# It waited for them: a live model's two went on for 147 seconds and
# 33,000 tokens after the cancel.  Another session of the same harness
# has none of these agents in its list and cannot close them.  An agent
# that is busy has one message waiting and no more: a second is refused,
# and taken once the turn has had the first; the operator's are not
# counted.  The session closed, its agents go and another session's stay.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/veltro/tools/agent.dis dis/llmsrv.dis dis/lib/post9p.dis; do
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
	rm -rf "$WORK"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")

SCRIPT="$ROOT/tests/inferno/.agent-stop-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis -b read,list,agent read list agent
/dis/veltro/veltrosrv.dis
V=/mnt/veltro
A=/mnt/toolctl/agents/ctl
fn settle {
	# settle <n>: until n agents are listed ready
	n=\$1
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
		if {! ~ \`{grep ' ready ' \$A | wc -l} \$n} {sleep 1}
	}
}
fn kids {
	# the state of the first agent, and of the one it made
	for k in 1 2 {
		echo \$k \`{cat /n/o\$k/[0-9]*/status}
	}
}
one=\`{cat \$V/new}
two=\`{cat \$V/new}
mkdir -p /n/o1 /n/o2 /n/c2

echo '@@ start'
echo 'SCENARIO:long_top go' > \$V/\$one/input
settle 1
spec=\`{grep '^1 ' \$A | sed 's/^.* #s(.*)\.[0-9]+\$/\1/'}
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 {
	if {! ftest -e '#s'\$spec.2/ctl} {sleep 1}
}
sleep 1
mount -A '#s'\$spec.1/ctl /n/o1
mount -A '#s'\$spec.2/ctl /n/o2
mount -A '#s'\$spec.2/fs /n/c2
kids

echo '@@ other'
echo 'SCENARIO:own_agents go' > \$V/\$two/input
cat \$V/\$two/text > /dev/null
cat \$V/\$two/log

echo '@@ flood'
k=\`{ls /n/c2 | grep '/[0-9]+\$' | sed 1q}
echo 'first while busy' > \$k/input
echo first \$status
sh -c 'echo second while busy > '^\$k^/input
o=\`{ls /n/o2 | grep '/[0-9]+\$' | sed 1q}
echo operator while busy > \$o/input
echo operator \$status

echo '@@ cancel'
t0=\`{date -n}
echo cancel > \$V/\$one/ctl
cat \$V/\$one/text > /dev/null
t1=\`{date -n}
echo took \`{echo \$t1 - \$t0 | calc}
sleep 1
kids
cat \$A

echo '@@ close'
echo 'SCENARIO:long_top go' > \$V/\$two/input
settle 2
echo close > \$V/\$one/ctl
sleep 1
cat \$A
echo '@@ closed'
echo cancel > \$V/\$two/ctl
cat \$V/\$two/text > /dev/null
echo close > \$V/\$two/ctl
sleep 1
cat \$A
echo '@@ end'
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
section() {
	awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"
}
expect() {	# description, section, pattern
	if section "$2" | grep -q -- "$3"; then echo "PASS: $1"; else
		echo "FAIL: $1 (section $2 lacks /$3/)"; FAILED=$((FAILED + 1)); fi
}
expectnot() {
	if section "$2" | grep -q -- "$3"; then
		echo "FAIL: $1 (section $2 has /$3/)"; FAILED=$((FAILED + 1)); else echo "PASS: $1"; fi
}
grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: driver did not finish"; tail -40 "$LOG"; exit 1; }

expectnot "an agent and the one it made are at work" start '^[12] idle'
expect "both of them seen" start '^2 [a-z]'
expect "another session's list has none of them" other 'done, no agents'
expect "a busy agent takes one message" flood '^first *$'
expect "and refuses the next, saying why" flood 'has not taken the last message yet'
expect "the operator's is taken all the same" flood '^operator *$'
took=$(section cancel | sed -n 's/^took //p')
if [ -n "$took" ] && [ "$took" -le 5 ]; then echo "PASS: cancelled, the turn ends at once ($took s)"; else
	echo "FAIL: cancelled, the turn ends at once (${took:-no answer} s)"; FAILED=$((FAILED + 1)); fi
expect "the agent it waited for has stopped" cancel '^1 idle'
expect "and the one that made" cancel '^2 idle'
expect "both are there still" cancel '^1 ready'
expectnot "a session closed takes its agent" close '^1 ready'
expect "and not another session's" close ' ready '
expectnot "which goes with its own" closed ' ready '

[ "$FAILED" -eq 0 ] || { tail -60 "$LOG"; echo "agent_stop_test: $FAILED failed"; exit 1; }
echo "agent_stop_test: PASS"
