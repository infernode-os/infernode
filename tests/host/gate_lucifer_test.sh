#!/bin/sh
#
# gate_lucifer_test.sh — Lucifer, the GUI, on a CLI gateway
# (tools/gate-bench/CAMPAIGN.md, T4).  A full Lucifer boot under SDL's
# dummy driver, its LLM set in the user's lib/ndb/llm as Settings writes
# it (backend=cli, the gate's URL), driven through /mnt/ui as a user's
# typing is: a chat answered, a tool round trip, the next message
# continuing the kept conversation, /stop ending a long turn and the
# gate's turn with it, a second activity, and the screen captured.
#
# By default the gate is claude-gate in mock mode (deterministic, no
# billing).  LIVE=claude runs the real claude-gate on this machine's
# login (model haiku); LIVE=codex codex-gate in app-server mode on
# CODEX_HOME_COPY (a copy: it is written to), CODEX_GATE_BIN the CLI.
#
# Needs the SDL emulator; skips on a headless build.
#
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
strings "$EMU" 2>/dev/null | grep -q SDL_CreateWindow || { echo "SKIP: $EMU is not the SDL build"; exit 77; }
python3 -c "import aiohttp" 2>/dev/null || { echo "SKIP: aiohttp not available"; exit 77; }

LIVE="${LIVE:-}"
GPORT=21545
RPORT=21546
# Another run on these ports would answer for this one's gate (a gate
# that cannot bind dies, and the emulator reaches the other's).
for p in $GPORT $RPORT; do
	if python3 -c "import socket,sys; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('127.0.0.1', $p))" 2>/dev/null; then :; else
		echo "gate_lucifer_test: port $p is in use (another run?)" >&2
		exit 1
	fi
done
WORK="$(mktemp -d)"
GATE_PID=
RELAY_PID=
cleanup() {
	[ -z "$RELAY_PID" ] || kill "$RELAY_PID" 2>/dev/null || true
	[ -z "$GATE_PID" ] || kill "$GATE_PID" 2>/dev/null || true
	[ -z "${KEEP:-}" ] || cp -r "$WORK"/* "$KEEP"/ 2>/dev/null || true
	rm -rf "$WORK"
}
trap cleanup EXIT HUP INT TERM

case "$LIVE" in
'')	MODEL=sonnet
	CLAUDE_GATE_MOCK=1 CLAUDE_GATE_PORT=$GPORT python3 "$ROOT/tools/claude-gate/claude_gate.py" \
		> "$WORK/gate.log" 2>&1 &
	GATE_PID=$! ;;
claude)	MODEL=haiku
	env -u ANTHROPIC_API_KEY CLAUDE_GATE_PORT=$GPORT python3 "$ROOT/tools/claude-gate/claude_gate.py" \
		> "$WORK/gate.log" 2>&1 &
	GATE_PID=$! ;;
codex)	MODEL=default
	env -u OPENAI_API_KEY CODEX_GATE_PORT=$GPORT CODEX_GATE_CODEX_HOME="$CODEX_HOME_COPY" \
		python3 "$ROOT/tools/codex-gate/codex_gate.py" > "$WORK/gate.log" 2>&1 &
	GATE_PID=$! ;;
*)	echo "LIVE=claude or codex"; exit 2 ;;
esac
python3 "$ROOT/tools/gate-bench/relay.py" "http://127.0.0.1:$GPORT" $RPORT "$WORK/req.jsonl" \
	> "$WORK/relay.log" 2>&1 &
RELAY_PID=$!
i=0
until curl -sf -m 1 "http://127.0.0.1:$GPORT/health" >/dev/null 2>&1 &&
	curl -sf -m 1 "http://127.0.0.1:$RPORT/v1/models" >/dev/null 2>&1; do
	i=$((i + 1)); [ $i -lt 100 ] || { echo "FAIL: gate or relay did not start"; cat "$WORK"/*.log; exit 1; }
	sleep 0.2
done

# The user's home, as a first boot makes it, with the LLM Settings writes.
mkdir -p "$WORK/home/.infernode/lib/ndb"
cat > "$WORK/home/.infernode/lib/ndb/llm" <<EOF
mode=local
backend=cli
url=http://127.0.0.1:$RPORT/v1
model=$MODEL
EOF

if [ -z "$LIVE" ]; then
	SAY_HELLO='MOCK_SAY hellolucifer'
	TOOLCALL='MOCK_TOOL_CALL list {"path":"/"}'
	TOOLWANT='TOOL_RESULT_WAS'
	NEXT='MOCK_SAY secondmessage'
	NEXTWANT='MOCK_SAID: secondmessage'
	SLOW='MOCK_SLEEP 120'
	# a task whose agent lists / with its own tool and reports
	DELEG='MOCK_TOOL_CALL task {"command":"create","args":"label=Child tools=list brief=MOCK_TOOL_CALL list {\"path\":\"/\"}"}'
	CHILDWANT='TOOL_RESULT_WAS'
else
	SAY_HELLO='Reply with exactly the word PINEAPPLE.'
	TOOLCALL='Use the list tool on /, then reply with the word LISTED and one name it showed.'
	TOOLWANT='LISTED'
	NEXT='What fruit did you name first? One word.'
	NEXTWANT='PINEAPPLE\|[Pp]ineapple'
	SLOW='Write a 2000-word essay on the history of lighthouses, in full.'
	DELEG='Use the task tool once, with command create and args: label=Child tools=list brief=Use the list tool on / then reply with the word REPORTED and the names it showed. After creating it, reply STARTED.'
	CHILDWANT='REPORTED'
fi

if [ -z "$LIVE" ]; then
	W1='MOCK_SAID: hellolucifer'; W2='TOOL_RESULT_WAS'; W3='MOCK_SAID: secondmessage'; W3N='1 2 3'
else
	# the third answer is the second to name the fruit
	W1='PINEAPPLE'; W2='LISTED'; W3='[Pp][Ii][Nn][Ee][Aa][Pp][Pp][Ll][Ee]'; W3N='2 3 4'
fi
# The driver, an Inferno shell script, run in the boot's own shell so it
# has /mnt/ui (rc quoting: single quotes only).
SCRIPT="$ROOT/tests/inferno/.gatelucifer.$$.sh"
trap 'rm -f "$SCRIPT"; cleanup' EXIT HUP INT TERM
cat > "$SCRIPT" <<DRV
# waitfor activity pattern count...: until as many of the agent's
# entries (role=veltro) hold the pattern as one of the counts given, or
# a minute has gone.
fn waitfor {
	(a t want) = \$*
	n=()
	found=0
	while {! ~ \$found 1} {
		m=()
		for f in /mnt/ui/activity/\$a/conversation/[0-9]* {
			if {grep -s '^role=veltro' \$f} {
				if {grep -s \$t \$f} { m=(\$m x) }
			}
		}
		if {~ \$#m \$want} {
			found=1
		} {
			n=(\$n x)
			if {~ \$#n 60} {
				echo TIMEOUT \$t
				found=1
			}
			sleep 1
		}
	}
}
echo R_BOOT_BEGIN
ls /mnt/ui/activity
echo R_BOOT_END
echo '$SAY_HELLO' > /mnt/ui/activity/0/conversation/input
waitfor 0 '$W1' 1 2 3
echo '$TOOLCALL' > /mnt/ui/activity/0/conversation/input
sleep 2
waitfor 0 '$W2' 1 2 3
echo '$NEXT' > /mnt/ui/activity/0/conversation/input
sleep 2
waitfor 0 '$W3' $W3N
echo R_CONV_BEGIN
for f in /mnt/ui/activity/0/conversation/[0-9]* { echo ---; cat \$f; echo }
echo R_CONV_END
scap /tmp/gatelucifer.img
echo R_STOP_BEGIN
echo '$SLOW' > /mnt/ui/activity/0/conversation/input
sleep 4
echo /stop > /mnt/ui/activity/0/conversation/input
sleep 3
cat /mnt/ui/activity/0/status
echo STOPPED
sleep 10
echo R_STOP_END
echo 'activity create Second' > /mnt/ui/ctl
lucibridge -a 1 -v >[2] /tmp/lucibridge1.log &
sleep 5
echo R_ACT2_BEGIN
ls /mnt/ui/activity
echo '$SAY_HELLO' > /mnt/ui/activity/1/conversation/input
waitfor 1 '$W1' 1 2 3
for f in /mnt/ui/activity/1/conversation/[0-9]* { echo ---; cat \$f; echo }
echo R_ACT2_END
echo R_DELEG_BEGIN
echo '/tools +task' > /mnt/ui/activity/0/conversation/input
sleep 3
echo '$DELEG' > /mnt/ui/activity/0/conversation/input
waitfor 2 '$CHILDWANT' 1 2 3
sleep 20
ls /mnt/ui/activity
echo R_CHILD
for f in /mnt/ui/activity/2/conversation/[0-9]* { echo ---; cat \$f; echo }
echo R_PARENT
for f in /mnt/ui/activity/0/conversation/[0-9]* { echo ---; cat \$f; echo }
echo R_DELEG_END
echo DRIVER_DONE
DRV

LOG="$WORK/emu.log"
HOME="$WORK/home" SDL_VIDEODRIVER=dummy "$EMU" -c1 \
	-pheap=1024m -pmain=1024m -pimage=1024m -g1024x768 -r"$ROOT" \
	/dis/sh.dis -l -c "skiplogon=1; run /lib/lucifer/boot.sh & sleep 45; run /tests/inferno/$(basename "$SCRIPT")" \
	</dev/null > "$LOG" 2>&1 &
EP=$!
HEALTH=
i=0
while kill -0 $EP 2>/dev/null && [ $i -lt 1200 ]; do
	if [ -z "$HEALTH" ] && grep -q '^STOPPED$' "$LOG" 2>/dev/null; then
		sleep 6
		HEALTH=$(curl -sf "http://127.0.0.1:$GPORT/health")
	fi
	grep -q '^DRIVER_DONE$' "$LOG" 2>/dev/null && break
	sleep 0.5; i=$((i + 1))
done
kill -9 $EP 2>/dev/null; wait $EP 2>/dev/null

FAILED=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
sect() { sed -n "/^R_$1_BEGIN/,/^R_$1_END/p" "$LOG"; }
# the agent's entries of a section alone (the user's own text may hold
# the words looked for)
veltro() { sect "$1" | awk '/^---/{v=0} /^role=veltro/{v=1} v'; }

grep -q '^DRIVER_DONE$' "$LOG" || { bad "the driver did not finish"; tail -40 "$LOG"; }
grep '^TIMEOUT' "$LOG" && bad "the driver waited a minute for an answer"
veltro CONV | grep -q "$( [ -z "$LIVE" ] && echo 'MOCK_SAID: hellolucifer' || echo 'PINEAPPLE')" &&
	ok "a chat message answered through the gate" || bad "no answer to the first message"
veltro CONV | grep -q "$TOOLWANT" && ok "a tool round trip through the gate" || bad "no tool result in the conversation"
[ "$(veltro CONV | grep -ci "$NEXTWANT")" -ge "$( [ -z "$LIVE" ] && echo 1 || echo 2)" ] && ok "the next message answered (the kept conversation)" || bad "the next message not answered"
grep -q '"finish": "tool_calls"' "$WORK/req.jsonl" && ok "the gate answered with tool calls" || bad "no tool_calls reached llmsrv"
if [ -z "$LIVE" ]; then
	# llmsrv's third request carries the whole history; the gate is sent
	# only the new text, which the mock echoes alone.
	grep -q '"content": "MOCK_SAID: secondmessage"' "$WORK/req.jsonl" &&
		ok "the continuation sent the CLI only the new text" || bad "the continuation replayed the history"
fi
case "$HEALTH" in
*'"busy": 0'*) ok "/stop ended the gate's turn ($(echo "$HEALTH" | tr -d '\n' | cut -c1-160))" ;;
*)	bad "/stop left the gate's turn running ($HEALTH)" ;;
esac
veltro ACT2 | grep -q "$( [ -z "$LIVE" ] && echo 'MOCK_SAID: hellolucifer' || echo 'PINEAPPLE')" &&
	ok "a second activity answered through the gate" || bad "the second activity got no answer"
# Delegation through the gate: activity 0's task tool makes activity 2,
# whose own agent uses its own tool through the gate and reports; activity
# 0 is then sent a turn of its own (its request after the task's answer).
deleg() { sed -n '/^R_DELEG_BEGIN/,/^R_DELEG_END/p' "$LOG"; }
deleg | grep -q '^/mnt/ui/activity/2$' && ok "the task tool made a task activity" ||
	bad "no task activity after the task tool"
deleg | sed -n '/^R_CHILD/,/^R_PARENT/p' | awk '/^---/{v=0} /^role=veltro/{v=1} v' | grep -q "$CHILDWANT" &&
	ok "the task agent used its own tool through the gate and answered" ||
	bad "the task agent did not answer ($(deleg | sed -n '/^R_CHILD/,/^R_PARENT/p' | tr '\n' ' ' | cut -c1-300))"
python3 - "$WORK/req.jsonl" "$CHILDWANT" <<'PY' && ok "activity 0 was given the task's end and answered through the gate" || bad "activity 0 was not given a turn after the task"
import json, re, sys
reqs = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
want = re.compile(sys.argv[2].replace("\\|", "|"))
# The task agent was given its budget (tools=list), fewer tools than
# activity 0's: its requests are the ones with fewer.
most = max(r.get("ntools", 0) for r in reqs)
done = [i for i, r in enumerate(reqs)
        if r.get("ntools", 0) < most and want.search(r.get("content") or "")]
# the task's answer, then activity 0 answering
sys.exit(0 if done and any(r.get("ntools") == most and r.get("finish") == "stop"
                           for r in reqs[done[0] + 1:]) else 1)
PY
IMG="$WORK/home/tmp/gatelucifer.img"
[ -f "$IMG" ] || IMG="$WORK/home/.infernode/tmp/gatelucifer.img"
if [ -f "$IMG" ]; then
	python3 "$ROOT/tools/p9img2png.py" "$IMG" "$WORK/lucifer.png" >/dev/null 2>&1 &&
		ok "the screen captured ($(wc -c < "$WORK/lucifer.png") bytes of PNG)" ||
		bad "the capture did not decode"
	[ -z "${SHOT:-}" ] || cp "$WORK/lucifer.png" "$SHOT"
else
	bad "no screen capture at $IMG"
fi
grep -q Traceback "$WORK/gate.log" && { bad "the gate logged a traceback"; grep -B2 -A14 Traceback "$WORK/gate.log" | head -40; }

[ "$FAILED" -eq 0 ] || { echo "--- emu"; tail -80 "$LOG"; echo "--- requests"; cat "$WORK/req.jsonl"; exit 1; }
echo "gate_lucifer_test${LIVE:+ ($LIVE)}: all passed"
