#!/bin/sh
#
# gate_stack_test.sh — a CLI gateway under the whole headless agent stack
# (tools/gate-bench/CAMPAIGN.md, T3): claude-gate in mock mode (or, with
# GATE=codex, codex-gate in app-server mode on the scripted app-server
# tests/host/codex/fake_appserver.py), behind
# tools/gate-bench/relay.py to record each request, under llmsrv,
# tools9p and veltrosrv (/mnt/veltro), as Lucifer and the veltro command
# use it.  Deterministic and unbilled: the mock answers.
#
#   a turn answered; a tool call held in the gate across llmsrv's two
#   requests and its result returned; the next turn continuing the kept
#   conversation (only its new text sent); the session's think setting
#   reaching the gate as reasoning_effort, the gate's own default without
#   it; two sessions at once, each its own conversation; cancel through
#   /mnt/veltro stopping the gate's turn (llmsrv hangs up, the gate stops
#   the CLI's turn: it ran on for the 30 minutes of its hold before); the
#   gate and its port gone: the turn ends saying the model service did not
#   answer, and once it is back the same session is answered, its history
#   replayed to the new gate without the message that failed.
#
set -e
# Both gates unless GATE names one.
if [ -z "${GATE:-}" ]; then
	rc=0
	for g in claude codex; do
		GATE=$g sh "$0" || { r=$?; [ $r -eq 77 ] || rc=1; }
	done
	exit $rc
fi
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
python3 -c "import aiohttp" 2>/dev/null || { echo "SKIP: aiohttp not available"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

GPORT=21535
RPORT=21536
WORK="$(mktemp -d)"
GATE_PID=
RELAY_PID=
EMU_PID=
SCRIPT=
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$RELAY_PID" ] || kill "$RELAY_PID" 2>/dev/null || true
	[ -z "$GATE_PID" ] || kill "$GATE_PID" 2>/dev/null || true
	[ -z "$SCRIPT" ] || rm -f "$SCRIPT"
	[ -z "${KEEP:-}" ] || cp "$WORK"/* "$KEEP"/ 2>/dev/null || true
	rm -rf "$ROOT/usr/gatestack" "$WORK"
}
trap cleanup EXIT HUP INT TERM

case "$GATE" in
claude)
	start_gate() {
		CLAUDE_GATE_MOCK=1 CLAUDE_GATE_PORT=$GPORT python3 "$ROOT/tools/claude-gate/claude_gate.py" \
			>> "$WORK/gate.log" 2>&1 </dev/null &
		GATE_PID=$!
	}
	# The mock's words, and its answers.
	SAY_TOOL='MOCK_TOOL_CALL read {"path":"/usr/gatestack/a.txt"}'
	SAY_E1='MOCK_EFFORT one'; SAY_E2='MOCK_EFFORT two'; SAY_SLOW='MOCK_SLEEP 120'
	A_PLAIN='MOCK_REPLY: hello gate'
	A_TOOL='TOOL_RESULT_WAS: .*copper wire forty crates'
	A_NEXT='MOCK_REPLY: and then?$'
	A_E1='MOCK_EFFORT: low'; A_E2='MOCK_EFFORT: high'
	A_FIRST='MOCK_REPLY: first session speaks'; A_SECOND='MOCK_REPLY: second session speaks'
	A_BACK='MOCK_REPLY: '
	;;
codex)
	mkdir -p "$WORK/cxwork"
	start_gate() {
		CODEX_GATE_PORT=$GPORT CODEX_GATE_BIN="$ROOT/tests/host/codex/fake_appserver.py" \
			CODEX_GATE_APPSERVER=1 CODEX_GATE_WORKDIR="$WORK/cxwork" \
			python3 "$ROOT/tools/codex-gate/codex_gate.py" >> "$WORK/gate.log" 2>&1 </dev/null &
		GATE_PID=$!
	}
	SAY_TOOL='CALL read {"path":"/usr/gatestack/a.txt"}'
	SAY_E1='effort one'; SAY_E2='effort two'; SAY_SLOW='HANG'
	A_PLAIN='ECHO: .*hello gate'
	A_TOOL='RESULT: .*copper wire forty crates.* success=True'
	# only the new text: a replay would carry the history before it
	A_NEXT='ECHO: and then? effort=none$'
	A_E1='ECHO: effort one effort=none'; A_E2='ECHO: effort two effort=high'
	A_FIRST='ECHO: .*first session speaks'; A_SECOND='ECHO: .*second session speaks'
	A_BACK='ECHO: '
	;;
*)	echo "FAIL: GATE is claude or codex"; exit 1 ;;
esac
start_relay() {
	python3 "$ROOT/tools/gate-bench/relay.py" "http://127.0.0.1:$GPORT" $RPORT "$WORK/req.jsonl" \
		>> "$WORK/relay.log" 2>&1 </dev/null &
	RELAY_PID=$!
}
wait_up() {
	i=0
	until curl -sf -m 1 "http://127.0.0.1:$GPORT/health" >/dev/null 2>&1 &&
		curl -sf -m 1 "http://127.0.0.1:$RPORT/v1/models" >/dev/null 2>&1; do
		i=$((i + 1)); [ $i -lt 50 ] || { echo "FAIL: gate or relay did not start"; cat "$WORK"/*.log; exit 1; }
		sleep 0.2
	done
}
start_gate
start_relay
wait_up

rm -rf "$ROOT/usr/gatestack"
SCRIPT="$ROOT/tests/inferno/.gatestack.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mkdir -p /usr/gatestack
echo 'copper wire forty crates' > /usr/gatestack/a.txt
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$RPORT/v1 -M sonnet &
sleep 1
/dis/veltro/tools9p.dis read list write &
sleep 1
/dis/veltro/veltrosrv.dis -p /usr/gatestack
id=\`{cat /mnt/veltro/new}

echo '@@ plain'
echo 'hello gate' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text

echo '@@ tool'
echo '$SAY_TOOL' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text | tail -4

echo '@@ next'
echo 'and then?' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text | tail -2

echo '@@ effort default'
echo '$SAY_E1' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text | tail -2

echo '@@ effort think'
id2=\`{cat /mnt/veltro/new}
echo think 30000 > /mnt/veltro/\$id2/ctl
echo '$SAY_E2' > /mnt/veltro/\$id2/input
cat /mnt/veltro/\$id2/text > /dev/null
cat /mnt/veltro/\$id2/text | tail -2

echo '@@ two at once'
a=\`{cat /mnt/veltro/new}
b=\`{cat /mnt/veltro/new}
echo 'first session speaks' > /mnt/veltro/\$a/input
echo 'second session speaks' > /mnt/veltro/\$b/input
cat /mnt/veltro/\$a/text > /dev/null
cat /mnt/veltro/\$b/text > /dev/null
echo A; cat /mnt/veltro/\$a/text | tail -2
echo B; cat /mnt/veltro/\$b/text | tail -2

echo '@@ cancel'
c=\`{cat /mnt/veltro/new}
t0=\`{date -n}
echo '$SAY_SLOW' > /mnt/veltro/\$c/input
sleep 3
echo cancel > /mnt/veltro/\$c/ctl
cat /mnt/veltro/\$c/text > /dev/null
t1=\`{date -n}
echo elapsed \`{echo \$t1 - \$t0 | calc}
cat /mnt/veltro/\$c/status
echo CANCELLED
sleep 8

echo '@@ gate down'
d=\`{cat /mnt/veltro/new}
echo 'before it goes' > /mnt/veltro/\$d/input
cat /mnt/veltro/\$d/text > /dev/null
echo GATE_STOP
while {! ftest -e /usr/gatestack/gate.down} {sleep 1}
t0=\`{date -n}
echo 'while it is down' > /mnt/veltro/\$d/input
cat /mnt/veltro/\$d/text > /dev/null
t1=\`{date -n}
echo elapsed \`{echo \$t1 - \$t0 | calc}
echo status \`{cat /mnt/veltro/\$d/status}
cat /mnt/veltro/\$d/text | tail -3
echo GATE_START
while {! ftest -e /usr/gatestack/gate.up} {sleep 1}
echo '@@ gate back'
echo 'after it is back' > /mnt/veltro/\$d/input
cat /mnt/veltro/\$d/text > /dev/null
cat /mnt/veltro/\$d/text
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

SDL_VIDEODRIVER=dummy OPENAI_API_KEY=unused "$EMU" -c1 -r"$ROOT" /dis/sh.dis \
	"/tests/inferno/$(basename "$SCRIPT")" > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
HEALTH=
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 400 ]; do
	if [ -z "$HEALTH" ] && grep -q '^CANCELLED$' "$WORK/emu.log" 2>/dev/null; then
		# What the gate is doing a few seconds after the cancel, while the
		# 120-second turn would still be running had it not been stopped.
		sleep 5
		HEALTH=$(curl -sf "http://127.0.0.1:$GPORT/health")
	fi
	if [ ! -f "$ROOT/usr/gatestack/gate.down" ] && grep -q '^GATE_STOP$' "$WORK/emu.log" 2>/dev/null; then
		# The gate and the port llmsrv dials go away, as when the
		# gate is stopped or has crashed.
		kill "$GATE_PID" "$RELAY_PID" 2>/dev/null; wait "$GATE_PID" "$RELAY_PID" 2>/dev/null || true
		touch "$ROOT/usr/gatestack/gate.down"
	fi
	if [ ! -f "$ROOT/usr/gatestack/gate.up" ] && grep -q '^GATE_START$' "$WORK/emu.log" 2>/dev/null; then
		start_gate; start_relay; wait_up
		touch "$ROOT/usr/gatestack/gate.up"
	fi
	grep -q '^DRIVER_DONE$' "$WORK/emu.log" 2>/dev/null && break
	sleep 0.5
	i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
wait "$EMU_PID" 2>/dev/null || true
EMU_PID=

LOG="$WORK/emu.log"
FAILED=0
section() { awk -v s="@@ $1" '$0 == s {p=1; next} /^@@ / {p=0} p' "$LOG"; }
expect() {
	if section "$2" | grep -q -- "$3"; then echo "PASS: $1"
	else echo "FAIL: $1 (section $2 lacks /$3/)"; FAILED=$((FAILED + 1)); fi
}
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }

grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: driver did not finish"; tail -30 "$LOG"; tail -20 "$WORK/gate.log"; exit 1; }

expect "a turn answered through the gate" plain "$A_PLAIN"
expect "a tool call held in the gate, its result returned" tool "$A_TOOL"
expect "the next turn continues the kept conversation (only its text sent)" next "$A_NEXT"
expect "with no think setting, the gate's default effort" "effort default" "$A_E1"
expect "think 30000 reaches the gate as reasoning_effort high" "effort think" "$A_E2"
expect "two sessions at once: the first answered with its own text" "two at once" "$A_FIRST"
expect "two sessions at once: the second answered with its own text" "two at once" "$A_SECOND"
el=$(section cancel | sed -n 's/^elapsed //p')
if [ -n "$el" ] && [ "$el" -lt 30 ]; then ok "cancel ends the turn (${el}s)"; else bad "cancel did not end the turn (elapsed '$el')"; fi
case "$HEALTH" in
*'"mock_running": 1'*|*'"mock_running": 2'*)
	bad "cancel left the gate's turn running ($HEALTH)" ;;
*'"busy": 0'*'"held_turns": 0'*|*'"held_turns": 0'*'"busy": 0'*)
	ok "cancel stops the gate's turn too ($(echo "$HEALTH" | cut -c1-120))" ;;
*)	bad "cancel left the gate's conversation busy or held ($HEALTH)" ;;
esac
# The gate gone: the user is told, within a minute, and nothing hangs;
# back, the same session is answered (the new gate replays its history).
el=$(section "gate down" | sed -n 's/^elapsed //p')
if [ -n "$el" ] && [ "$el" -lt 60 ]; then ok "with the gate down, the turn ends (${el}s)"; else bad "with the gate down, the turn did not end (elapsed '$el')"; fi
section "gate down" | sed -n '/^status /,$p' | grep -qi 'error\|refused\|connect\|unreachable\|failed' &&
	ok "with the gate down, the user is told: $(section "gate down" | sed -n '/^status /,$p' | tr '\n' ' ' | cut -c1-160)" ||
	bad "with the gate down, no error shown ($(section "gate down" | tr '\n' ' ' | cut -c1-300))"
expect "the gate back, the same session answered" "gate back" "$A_BACK"
# The new gate kept nothing: it is sent the session's history, which has
# what was said before and not the message that failed.
tail -n 1 "$WORK/req.jsonl" | grep 'before it goes' | grep 'after it is back' | grep -vq 'while it is down' &&
	ok "the gate back, the history replayed to it, the failed message not in it" ||
	bad "the gate back, the request was not the history ($(tail -n 1 "$WORK/req.jsonl" | cut -c1-300))"
section "gate back" | grep -qi 'error' && bad "the gate back, still an error ($(section "gate back" | tr '\n' ' '))"

# The relay's record: tool round trip as two requests, the continuation
# after it sent whole by llmsrv (the gate sends the CLI only the new text).
n=$(wc -l < "$WORK/req.jsonl")
[ "$n" -ge 8 ] && ok "the relay saw $n requests" || bad "only $n requests reached the gate"
grep -q '"finish": "tool_calls"' "$WORK/req.jsonl" && ok "a tool_calls answer reached llmsrv" || bad "no tool_calls answer"
grep -q '"effort": "high"' "$WORK/req.jsonl" && ok "llmsrv sent reasoning_effort high" || bad "no reasoning_effort sent"
grep -q 'Traceback' "$WORK/gate.log" && { bad "the gate logged a traceback"; grep -A12 Traceback "$WORK/gate.log" | head -30; }

[ "$FAILED" -eq 0 ] || { echo "--- emu"; tail -60 "$LOG"; echo "--- req"; cat "$WORK/req.jsonl"; exit 1; }
echo "gate_stack_test ($GATE): all passed"
