#!/bin/sh
#
# gate_stack_test.sh — a CLI gateway under the whole headless agent stack
# (tools/gate-bench/CAMPAIGN.md, T3): claude-gate in mock mode, behind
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
#   the CLI's turn: it ran on for the 30 minutes of its hold before).
#
set -e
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

CLAUDE_GATE_MOCK=1 CLAUDE_GATE_PORT=$GPORT python3 "$ROOT/tools/claude-gate/claude_gate.py" \
	> "$WORK/gate.log" 2>&1 &
GATE_PID=$!
python3 "$ROOT/tools/gate-bench/relay.py" "http://127.0.0.1:$GPORT" $RPORT "$WORK/req.jsonl" \
	> "$WORK/relay.log" 2>&1 &
RELAY_PID=$!
i=0
until curl -sf -m 1 "http://127.0.0.1:$GPORT/health" >/dev/null 2>&1 &&
	curl -sf -m 1 "http://127.0.0.1:$RPORT/v1/models" >/dev/null 2>&1; do
	i=$((i + 1)); [ $i -lt 50 ] || { echo "FAIL: gate or relay did not start"; cat "$WORK"/*.log; exit 1; }
	sleep 0.2
done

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
echo 'MOCK_TOOL_CALL read {"path":"/usr/gatestack/a.txt"}' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text | tail -4

echo '@@ next'
echo 'and then?' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text | tail -2

echo '@@ effort default'
echo 'MOCK_EFFORT one' > /mnt/veltro/\$id/input
cat /mnt/veltro/\$id/text > /dev/null
cat /mnt/veltro/\$id/text | tail -2

echo '@@ effort think'
id2=\`{cat /mnt/veltro/new}
echo think 30000 > /mnt/veltro/\$id2/ctl
echo 'MOCK_EFFORT two' > /mnt/veltro/\$id2/input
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
echo 'MOCK_SLEEP 120' > /mnt/veltro/\$c/input
sleep 3
echo cancel > /mnt/veltro/\$c/ctl
cat /mnt/veltro/\$c/text > /dev/null
t1=\`{date -n}
echo elapsed \`{echo \$t1 - \$t0 | calc}
cat /mnt/veltro/\$c/status
echo CANCELLED
sleep 8
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT"

SDL_VIDEODRIVER=dummy OPENAI_API_KEY=unused "$EMU" -c1 -r"$ROOT" /dis/sh.dis \
	"/tests/inferno/$(basename "$SCRIPT")" > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
HEALTH=
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 240 ]; do
	if [ -z "$HEALTH" ] && grep -q '^CANCELLED$' "$WORK/emu.log" 2>/dev/null; then
		# What the gate is doing a few seconds after the cancel, while the
		# 120-second turn would still be running had it not been stopped.
		sleep 5
		HEALTH=$(curl -sf "http://127.0.0.1:$GPORT/health")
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

expect "a turn answered through the gate" plain 'MOCK_REPLY: hello gate'
expect "a tool call held in the gate, its result returned" tool 'TOOL_RESULT_WAS: .*copper wire forty crates'
expect "the next turn continues the kept conversation (only its text sent)" next 'MOCK_REPLY: and then?$'
expect "with no think setting, the gate's default effort" "effort default" 'MOCK_EFFORT: low'
expect "think 30000 reaches the gate as reasoning_effort high" "effort think" 'MOCK_EFFORT: high'
expect "two sessions at once: the first answered with its own text" "two at once" 'MOCK_REPLY: first session speaks'
expect "two sessions at once: the second answered with its own text" "two at once" 'MOCK_REPLY: second session speaks'
el=$(section cancel | sed -n 's/^elapsed //p')
if [ -n "$el" ] && [ "$el" -lt 30 ]; then ok "cancel ends the turn (${el}s)"; else bad "cancel did not end the turn (elapsed '$el')"; fi
case "$HEALTH" in
*'"mock_running": 0'*'"busy"'*|*'"busy": 0'*'"mock_running": 0'*)
	echo "$HEALTH" | grep -q '"busy": 0' && ok "cancel stops the gate's turn too ($HEALTH)" ||
		bad "cancel left the gate's conversation busy ($HEALTH)" ;;
*)	bad "cancel left the gate's turn running ($HEALTH)" ;;
esac
# The relay's record: tool round trip as two requests, the continuation
# after it sent whole by llmsrv (the gate sends the CLI only the new text).
n=$(wc -l < "$WORK/req.jsonl")
[ "$n" -ge 8 ] && ok "the relay saw $n requests" || bad "only $n requests reached the gate"
grep -q '"finish": "tool_calls"' "$WORK/req.jsonl" && ok "a tool_calls answer reached llmsrv" || bad "no tool_calls answer"
grep -q '"effort": "high"' "$WORK/req.jsonl" && ok "llmsrv sent reasoning_effort high" || bad "no reasoning_effort sent"
grep -q 'Traceback' "$WORK/gate.log" && { bad "the gate logged a traceback"; grep -A12 Traceback "$WORK/gate.log" | head -30; }

[ "$FAILED" -eq 0 ] || { echo "--- emu"; tail -60 "$LOG"; echo "--- req"; cat "$WORK/req.jsonl"; exit 1; }
echo "gate_stack_test: all passed"
