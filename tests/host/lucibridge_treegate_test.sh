#!/bin/sh
#
# lucibridge_treegate_test.sh — who answers an agent's gated call when the
# agent was made by another agent.
#
# A call the harness gates (a write outside the agent's grants, sms, dial)
# waits on the session's approve file, in the operator view, until it is
# answered.  The operator view of an agent another agent made is in no
# agent's name space (it is posted in #s, which a confined process cannot
# attach), so only the root's presenter can answer: its tools9p is told of
# each call waiting anywhere in the tree (the agents' tools9p pass the
# event up their tree files), and lucibridge asks the user in the root's
# tab and writes the answer.  Before, nothing read a child's approve file:
# the call waited for ever, and its maker for its answer.
#
# Boots luciuisrv, tools9p and lucibridge for activity 0 against the
# scripted model (lucibridge/mock.py), and checks:
#   - a child's gated call, while the root waits on it (agent ask), is
#     asked about in the root's tab, naming the agent, and a Deny reaches
#     the child (its write is refused, it answers, the root's turn ends);
#   - a grandchild's call (two agents down) is asked about the same way,
#     and an Allow reaches it;
#   - a child's call between the root's turns (agent send) is asked about,
#     the user's next words are its answer and not a turn of the root's,
#     and the root's wait then has the child's answer;
#   - no mount point of the presenter's is left behind.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/veltro/tools/agent.dis \
	dis/veltro/tools/write.dis dis/lucibridge.dis dis/luciuisrv.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

HERE="$ROOT/tests/host/lucibridge"
WORK="$(mktemp -d)"
PRIV="$ROOT/tmp/lbtreegate.$$"		# the emulator's /tmp for this run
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

rm -rf "$PRIV"
mkdir -p "$PRIV"

SCRIPT="$ROOT/tests/inferno/.lucibridge-treegate-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
bind -c /tmp/lbtreegate.$$ /tmp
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
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
luciuisrv
echo 'activity create Main' > /mnt/ui/ctl
/dis/veltro/tools9p -v -m /tool -b read,list,write,agent read list write agent
lucibridge -v -a 0 >[2] /tmp/lbtest/luci0.log &
sleep 3

fn waitfor {
	# waitfor <text>: until a message of activity 0 holds it
	t=\$1
	echo 'waiting for' \$t
	n=''
	found=0
	while {! ~ \$found 1} {
		if {grep -s \$t /mnt/ui/activity/0/conversation/[0-9]* >[2] /dev/null} {
			found=1
		} {
			n=\`{echo \$n | sed 's/.*/&x/'}
			if {~ \$n xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx} {
				echo 'timed out waiting for' \$t
				found=1
			}
			sleep 1
		}
	}
}
fn conv {
	for f in /mnt/ui/activity/0/conversation/[0-9]* { cat \$f; echo }
}

# 1. A child's call while the root waits on it.
echo 'SCENARIO:tree_ask go' > /mnt/ui/activity/0/conversation/input
waitfor 'agent 1, write'
echo '@@ asked child'
conv
echo Deny > /mnt/ui/activity/0/conversation/input
waitfor 'Tree ask done'
echo '@@ after child'
conv

# 2. A grandchild's.
echo 'SCENARIO:tree_deep go' > /mnt/ui/activity/0/conversation/input
waitfor 'agent 3, write'
echo '@@ asked grandchild'
conv
echo Allow > /mnt/ui/activity/0/conversation/input
waitfor 'Tree deep done'
echo '@@ after grandchild'
conv

# 3. A child's call between the root's turns.
echo 'SCENARIO:tree_send go' > /mnt/ui/activity/0/conversation/input
waitfor 'Sent it'
waitfor 'agent 4, write'
echo '@@ asked between'
cat /mnt/ui/activity/0/status
conv
echo Allow > /mnt/ui/activity/0/conversation/input
sleep 3
echo '@@ after between'
conv
echo 'SCENARIO:tree_wait go' > /mnt/ui/activity/0/conversation/input
waitfor 'Waited for it'
echo '@@ mounts'
ls /tmp/veltro | grep approve
echo '@@ end'
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

OPENAI_API_KEY=test "$EMU" -c1 -pheap=512m -pmain=512m -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" \
	</dev/null > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 300 ]; do
	grep -q '^DRIVER_DONE$' "$WORK/emu.log" 2>/dev/null && break
	sleep 1
	i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
wait "$EMU_PID" 2>/dev/null || true
EMU_PID=

LOG="$WORK/emu.log"
REQ="$WORK/req.log"
FAILED=0
grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: the driver did not finish"; FAILED=1; }
section() { awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"; }
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
check() {
	d=$1; shift
	if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
checknot() {
	d=$1; shift
	if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi
}
has() { section "$1" | grep -q -- "$2"; }

# The result the model was given for one of its tool calls.
result() {	# call id
	python3 -I - "$REQ" "$1" <<'PY'
import json, sys
out = None
for line in open(sys.argv[1]):
    for m in json.loads(line)["body"]["messages"]:
        if m.get("role") == "tool" and m.get("tool_call_id") == sys.argv[2]:
            out = str(m.get("content"))
if out is None:
    sys.exit(2)
print(out)
PY
}
says() {	# description, call id, text the result holds
	r=$(result "$2") || { bad "$1 (no result for $2)"; return; }
	case "$r" in
	*"$3"*) ok "$1" ;;
	*) bad "$1 (got: $r)" ;;
	esac
}

check "a child's gated call is asked about in the root's tab, naming the agent" has "asked child" 'agent 1, write:'
check "with the call" has "asked child" '/dev/null'
check "the Deny is shown" has "after child" 'Denied'
says "and reached the child, whose answer the root's ask has" call_tree_ask_1_0 'Write was handled'
check "the root's turn ends" has "after child" 'Tree ask done'
check "a grandchild's gated call is asked about in the root's tab" has "asked grandchild" 'agent 3, write:'
check "the Allow is shown" has "after grandchild" 'Allowed'
says "and its answer comes up through its maker" call_mid_gate_1_0 'Write was handled'
check "a child's call between the root's turns is asked about" has "asked between" 'agent 4, write:'
check "the Allow is shown" has "after between" 'Allowed'
checknot "and was not taken for a turn of the root's" sh -c "grep -c '\"content\": \"Allow\"' '$REQ' | grep -qv '^0$'"
says "the root's wait has the child's answer" call_tree_wait_0_0 'Write was handled'
checknot "no mount point of the presenter's is left" sh -c "awk -v s='@@ mounts' '\$0 == s {p=1; next} /^@@ / {p=0} p' '$LOG' | grep -q approve"

if [ "$FAILED" -ne 0 ]; then
	echo "--- emu.log (tail) ---"
	tail -60 "$LOG"
	echo "lucibridge_treegate_test: $FAILED failed"
	exit 1
fi
echo "lucibridge_treegate_test: PASS"
