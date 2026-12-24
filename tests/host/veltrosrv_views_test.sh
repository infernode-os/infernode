#!/bin/sh
#
# veltrosrv_views_test.sh — veltrosrv(4)'s two views.
#
# One server, two attach names: the operator view (aname "ctl", mounted
# at /mnt/veltro for its starter) and the client view (aname "", what one
# agent is given of another; mounted here with -c).  Checks, against the
# scripted model: the client view's tree has no approve, note or context
# and no walk reaches them, through .. or otherwise; its ctl takes cancel
# and close and nothing else; what is written to its input is another
# agent's (shown "== agent", framed so for the model) and what is written
# to the operator's input the user's (unframed); the operator's note is a
# harness note (shown "== note", framed so); a message queued from the
# client view during a turn keeps its framing; a call of a tool there was
# no module of at the start is not run, and says why.  The session is
# made through the client view, which holds the sessions made through it
# alone (veltrosrv_clientview_test.sh); the operator view has them all.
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
	rm -rf "$ROOT/usr/agentloop" "$ROOT/tmp/vvtools" "$WORK"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")

rm -rf "$ROOT/usr/agentloop" "$ROOT/tmp/veltro/cow" "$ROOT/tmp/veltro/scratch"
SCRIPT="$ROOT/tests/inferno/.veltrosrv-views-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mkdir -p /usr/agentloop
echo alpha > /usr/agentloop/a.txt
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis read list write &
sleep 1
# A tool the tool server has (find, loaded at its start, inactive) and
# veltrosrv does not see at its own: as one installed while the agent
# runs would be.  Hidden by a bind in this name space alone.
mkdir -p /tmp/vvtools
for f in /dis/veltro/tools/*.dis { if {! ~ \$f */find.dis} {cp \$f /tmp/vvtools} }
bind /tmp/vvtools /dis/veltro/tools
/dis/veltro/veltrosrv.dis -p /usr/agentloop -c /n/agentc

id=\`{cat /n/agentc/new}
echo '@@ operator'
ls /mnt/veltro/\$id
echo '@@ client'
ls /n/agentc
ls /n/agentc/\$id
echo '@@ client new'
ls /mnt/veltro | grep '/'^\$id^'\$' | wc -l
echo '@@ walk'
cat /n/agentc/\$id/approve
sh -c 'echo allow x > /n/agentc/'^\$id^'/approve'
sh -c 'echo hello > /n/agentc/'^\$id^'/note'
cat /n/agentc/\$id/context
cat /n/agentc/\$id/../\$id/approve
cat /n/agentc/new/../\$id/note
ls /n/agentc/\$id/..
echo '@@ client ctl'
echo maxsteps 3 > /n/agentc/\$id/ctl
echo gate off > /n/agentc/\$id/ctl
echo reset > /n/agentc/\$id/ctl
echo role meta > /n/agentc/\$id/ctl
echo 'brief do anything' > /n/agentc/\$id/ctl
cat /n/agentc/\$id/ctl
echo cancel > /n/agentc/\$id/ctl && echo cancel taken
echo '@@ operator ctl'
echo maxsteps 7 > /mnt/veltro/\$id/ctl && echo maxsteps taken
cat /mnt/veltro/\$id/ctl

echo '@@ user'
echo 'SCENARIO:text_only from the user' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
echo '@@ agent'
echo 'SCENARIO:text_only from an agent' > /n/agentc/\$id/input
cat /n/agentc/\$id/text > /dev/null
echo '@@ note'
echo 'SCENARIO:text_only agent 4 ended status=done' > /mnt/veltro/\$id/note
cat /mnt/veltro/\$id/text > /dev/null
echo '@@ queued'
echo 'SCENARIO:steer go' > /mnt/veltro/\$id/input
sleep 1
echo 'a word from an agent mid-turn' > /n/agentc/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
grep 'input:' /mnt/veltro/\$id/log
echo '@@ text'
cat /n/agentc/\$id/text
echo '@@ late'
unmount /dis/veltro/tools
echo add find > /mnt/toolctl/ctl
cat /mnt/toolctl/tools
echo
echo 'SCENARIO:late_tool go' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
grep 'find' /mnt/veltro/\$id/log
echo '@@ close'
echo close > /n/agentc/\$id/ctl && echo close taken
ls /mnt/veltro | grep '/'^\$id^'\$' | wc -l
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
count() {	# description, section, pattern, n
	n=$(section "$2" | grep -c -- "$3" || true)
	if [ "$n" -eq "$4" ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (section $2 has $n of /$3/, not $4)"
		FAILED=$((FAILED + 1))
	fi
}
pycheck() {	# description, python body over msgs (requests' message lists)
	if python3 -I -c "import json,sys
reqs=[json.loads(l)['body']['messages'] for l in open(sys.argv[1])]
def users(m):
    out=[]
    for x in m:
        c=x.get('content','')
        if isinstance(c,list): c=' '.join(p.get('text','') for p in c if isinstance(p,dict))
        if x.get('role') in ('user','tool'): out.append(str(c))
    return out
allu=[u for m in reqs for u in users(m)]
$2" "$WORK/req.log"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1"
		FAILED=$((FAILED + 1))
	fi
}

grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: driver did not finish"; tail -30 "$LOG"; exit 1; }

for f in ctl input text log status approve context note; do
	expect "the operator view has $f" operator "/$f\$"
done
expect "the client view lists new" client '/new$'
for f in ctl input text log status; do
	expect "the client view has $f" client "/$f\$"
done
for f in approve context note; do
	expectnot "the client view has no $f" client "/$f\$"
done
expect "a session made through the client view is one the operator view has" "client new" '^ *1$'
count "no walk or create of the client view reaches an operator file" walk 'cannot open' 6
expectnot "nothing was written through the client view" walk 'allow'
expectnot "the client view's root lists no operator file" walk '^/n/agentc.*\(approve\|note\|context\)'
count "the client view's ctl refuses what is the operator's" "client ctl" 'not in this view' 5
expect "and reads the settings" "client ctl" 'maxsteps=100 gate=on'
expect "and takes cancel" "client ctl" '^cancel taken$'
expect "the operator view's ctl takes the rest" "operator ctl" 'maxsteps=7'

expect "the user's words are headed user" text '^== user$'
expect "another agent's words are headed agent" text '^== agent$'
expect "the operator's note is headed note" text '^== note$'
expect "the note is in the conversation" text 'agent 4 ended status=done'
expect "a message from the client view during a turn is queued" queued 'input: queued while the turn runs'
expect "and delivered with the tool results" queued 'input: delivered with the tool results'
pycheck "the user's words reach the model as written" \
	'sys.exit(0 if any(u=="SCENARIO:text_only from the user" for u in allu) else 1)'
pycheck "another agent's words reach the model framed as another agent's" \
	'sys.exit(0 if any(u.startswith("[harness: what follows was written to your input by another agent") and u.endswith("SCENARIO:text_only from an agent") for u in allu) else 1)'
pycheck "the operator's note reaches the model framed as the harness's" \
	'sys.exit(0 if any(u.startswith("[harness note]\nSCENARIO:text_only agent 4 ended") for u in allu) else 1)'
pycheck "a queued agent message keeps its framing beside the tool results" \
	'sys.exit(0 if any("by another agent" in u and "a word from an agent mid-turn" in u for u in allu) else 1)'
pycheck "no user message is framed as another agent's" \
	'sys.exit(0 if not any("from the user" in u and "another agent" in u for u in allu) else 1)'
expect "a tool added after the start is in the tool server's set" late '^find$'
expect "its call, of no module there was at the start, is not run" late 'was no tool when this agent started'
expectnot "and it did not run" late 'tool find: calling'
expect "the client view takes close" close '^close taken$'
expect "and the session is gone" close '^ *0$'

[ "$FAILED" -eq 0 ] || { tail -60 "$LOG"; echo "veltrosrv_views_test: $FAILED failed"; exit 1; }
echo "veltrosrv_views_test: PASS"
