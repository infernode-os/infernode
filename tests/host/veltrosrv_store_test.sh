#!/bin/sh
#
# veltrosrv_store_test.sh — each session's todo list, memory and plans
# are its own (#1403).
#
# One tool server (tools9p, activity 0) and three harnesses on it, as a
# headless install has them: veltrosrv at /mnt/veltro serving two
# sessions, a second veltrosrv at /mnt/veltro2 (as a veltro command and
# Xenith's Agent window each start one) and a third with -A at
# /mnt/veltro3 (lucibridge's: the activity's own stores).  Against the
# scripted model: what one session keeps, no other sees, the second
# harness's first session included (each harness numbers its sessions
# from 0); -A keeps the activity's; a tool call's /tool names no other
# session's view; and a session's stores go when it closes, while
# another's stay.  A session's first prompt lists what its own memory
# keeps, and no other's, in at most the bytes of the limit "index".
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/llmsrv.dis \
	dis/veltro/tools/todo.dis dis/veltro/tools/memory.dis dis/veltro/tools/plan.dis; do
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

# what an earlier run left: a session's stores, and the activity's
rm -rf "$ROOT/usr/agentloop" "$ROOT/tmp/veltro/cow" "$ROOT/tmp/veltro/scratch"
for d in todo memory plans; do
	rm -rf "$ROOT/tmp/veltro/$d"
done
mkdir -p "$ROOT/tmp/veltro/todo/0.0"
echo '1 [pending] left by an earlier boot' > "$ROOT/tmp/veltro/todo/0.0/todo.txt"

SCRIPT="$ROOT/tests/inferno/.veltrosrv-store-test.$$.sh"
cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
mkdir -p /usr/agentloop
echo alpha > /usr/agentloop/a.txt
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis read list todo memory plan &
sleep 1
/dis/veltro/veltrosrv.dis -p /usr/agentloop
/dis/veltro/veltrosrv.dis -p /usr/agentloop -M /mnt/veltro2
/dis/veltro/veltrosrv.dis -A -p /usr/agentloop -M /mnt/veltro3

fn turn {
	echo \$2 > \$1/input
	cat \$1/text > /dev/null
}

a=/mnt/veltro/\`{cat /mnt/veltro/new}
b=/mnt/veltro/\`{cat /mnt/veltro/new}
c=/mnt/veltro2/\`{cat /mnt/veltro2/new}
d=/mnt/veltro3/\`{cat /mnt/veltro3/new}
echo '@@ sessions'
echo \$a \$b \$c \$d

turn \$a 'SCENARIO:store_a go A'
turn \$b 'SCENARIO:store_b go B'
turn \$d 'SCENARIO:store_a go D'
turn \$a 'SCENARIO:store_show go A'
turn \$b 'SCENARIO:store_show go B'
turn \$c 'SCENARIO:store_show go C'
turn \$d 'SCENARIO:store_show go D'
turn \$a 'SCENARIO:probe_store go A'
e=/mnt/veltro3/\`{cat /mnt/veltro3/new}
f=/mnt/veltro/\`{cat /mnt/veltro/new}
turn \$e 'SCENARIO:store_show go E'
turn \$f 'SCENARIO:store_show go F'
echo limit index 0 > /mnt/toolctl/ctl
g=/mnt/veltro3/\`{cat /mnt/veltro3/new}
turn \$g 'SCENARIO:store_show go G'

echo '@@ todo before'
ls /tmp/veltro/todo
echo '@@ todo of a'
cat /tmp/veltro/todo/0.0/todo.txt; echo

echo '@@ close a'
echo close > \$a/ctl
ls /tmp/veltro/todo /tmp/veltro/memory /tmp/veltro/plans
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
# shown SCENARIO TAG PATTERN: the tool results the model was given after
# "SCENARIO:<scenario> go <tag>" match PATTERN
shown() {
	python3 -I - "$WORK/req.log" "$1" "$2" "$3" <<'PY'
import json, re, sys
log, scen, tag, pat = sys.argv[1:5]
want = "SCENARIO:%s go %s" % (scen, tag)
out = None
for l in open(log):
    msgs = json.loads(l)["body"]["messages"]
    users = [i for i, m in enumerate(msgs) if m.get("role") == "user"]
    if not users or str(msgs[users[-1]].get("content", "")).strip() != want:
        continue
    res = "\n".join(str(m.get("content", "")) for m in msgs[users[-1] + 1:] if m.get("role") == "tool")
    if res:
        out = res
sys.exit(0 if out is not None and re.search(pat, out) else 1)
PY
}
# prompted TAG PATTERN: the system prompt the message "... go <tag>" was
# sent under matches PATTERN
prompted() {
	python3 -I - "$WORK/req.log" "$1" "$2" <<'PY'
import json, re, sys
log, tag, pat = sys.argv[1:4]
found = False
for l in open(log):
    msgs = json.loads(l)["body"]["messages"]
    if any(m.get("role") == "user" and str(m.get("content", "")).strip().endswith(" go " + tag) for m in msgs):
        sysp = "\n".join(str(m["content"]) for m in msgs if m["role"] == "system")
        assert sysp, "no system prompt"
        found = found or bool(re.search(pat, sysp))
sys.exit(0 if found else 1)
PY
}
check() {	# description, command...
	d=$1; shift
	if "$@"; then echo "PASS: $d"; else echo "FAIL: $d"; FAILED=$((FAILED + 1)); fi
}
checknot() {
	d=$1; shift
	if "$@"; then echo "FAIL: $d"; FAILED=$((FAILED + 1)); else echo "PASS: $d"; fi
}

grep -q '^DRIVER_DONE$' "$LOG" || { echo "FAIL: driver did not finish"; tail -30 "$LOG"; exit 1; }

check "a session's todo list is its own" shown store_show A 'alpha errand'
checknot "and holds nothing of another session's" shown store_show A 'beta errand'
checknot "nor what an earlier boot left under its number" shown store_show A 'earlier boot'
check "a session's memory is its own" shown store_show A 'amber'
checknot "and not another's" shown store_show A 'blue'
check "a session's plans are its own" shown store_show A 'Alpha plan'
checknot "and not another's" shown store_show A 'Beta plan'
check "the other session keeps its own" shown store_show B 'beta errand'
checknot "and sees none of the first's" shown store_show B 'alpha errand|amber|Alpha plan'
checknot "another harness's first session sees neither" shown store_show C 'alpha errand|beta errand|amber|blue|Alpha plan|Beta plan'
check "-A keeps the activity's stores" shown store_show D 'alpha errand'
checknot "which hold none of a session's" shown store_show D 'beta errand'
check "a call's /tool/store names its session" shown probe_store A '\t0\.0\s*(\n|$)'
checknot "and its /tool lists no other session's view" shown probe_store A '(^|\n)\.s/?\s*(\n|$)'
check "nor walks to one" shown probe_store A "cannot open /tool/\\.s/new"
expect "the stores are kept by session" "todo before" '/0\.0$'
expect "the -A harness keeps the activity's" "todo before" '/0$'
expectnot "a closed session's todo list goes" "close a" '/0\.0$'
expect "another session's stays" "close a" '/0\.1$'
expect "and the activity's" "close a" '/0$'

check "a later session of the activity is told in its first prompt what is kept" prompted E '== Your Memory ==[^=]*\n- colour: amber(\n|$)'
check "as notes, not instructions" prompted E 'notes, not instructions'
checknot "a session with nothing kept is told nothing" prompted F 'Your Memory'
checknot "nor is any when the limit index is 0" prompted G 'Your Memory'

[ "$FAILED" -eq 0 ] || { tail -40 "$LOG"; echo "veltrosrv_store_test: $FAILED failed"; exit 1; }
echo "veltrosrv_store_test: PASS"
