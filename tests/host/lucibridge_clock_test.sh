#!/bin/sh
#
# lucibridge_clock_test.sh — the agent is told the time with each message.
#
# A model has no clock; lucibridge ends each message with the user's local
# time ("[now: ...]", clocknote).  Here the time zone is set to one no
# host's file says (+05:30), then changed while lucibridge runs, as a
# travelling phone's is; the model's requests are read for both, the hour
# checked against the host's.  The line is not shown in the conversation.
#
# Usage: tests/host/lucibridge_clock_test.sh [emu]
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/tools9p.dis dis/lucibridge.dis dis/luciuisrv.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

WORK="$(mktemp -d)"
PRIV="$ROOT/tmp/lbclock.$$"
SCRIPT="$ROOT/tests/inferno/.lucibridge-clock-test.$$.sh"
SERVER_PID=
cleanup() {
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	rm -f "$SCRIPT"
	rm -rf "$WORK" "$PRIV"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$ROOT/tests/host/lucibridge/mock.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")
mkdir -p "$PRIV"

cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
bind -c /tmp/lbclock.$$ /tmp
mkdir -p /tmp/lbtest/ndb /tmp/lbtest/veltro /tmp/lbtest/locale
echo 'mode=local' > /tmp/lbtest/ndb/llm
echo 'backend=openai' >> /tmp/lbtest/ndb/llm
echo 'url=http://127.0.0.1:$PORT/v1' >> /tmp/lbtest/ndb/llm
bind -bc /tmp/lbtest/ndb /lib/ndb
echo > /tmp/lbtest/veltro/welcome_shown
echo > /tmp/lbtest/veltro/tour_offered
bind -bc /tmp/lbtest/veltro /lib/veltro
echo 'IST 19800 IST 19800' > /tmp/lbtest/locale/timezone
bind -b /tmp/lbtest/locale /locale
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
luciuisrv
echo 'activity create Main' > /mnt/ui/ctl
/dis/veltro/tools9p -v -m /tool -b read,list read list
lucibridge -v -a 0 >[2] /tmp/lbtest/luci0.log &
sleep 3
echo 'SCENARIO:text_only first' > /mnt/ui/activity/0/conversation/input
sleep 4
echo 'NST -12600 NST -12600' > /tmp/lbtest/locale/timezone
echo 'SCENARIO:text_only second' > /mnt/ui/activity/0/conversation/input
sleep 4
for f in /mnt/ui/activity/0/conversation/[0-9]* { cat \$f; echo }
echo '@@ done'
echo halt > /dev/sysctl
EOF

with_timeout 60 "$EMU" -c0 -r"$ROOT" /dis/sh.dis "/tests/inferno/${SCRIPT##*/}" > "$WORK/out.log" 2>&1 < /dev/null || true
grep -q '@@ done' "$WORK/out.log" || { echo "FAIL: the session did not finish"; cat "$WORK/out.log"; exit 1; }

python3 -I - "$WORK/req.log" "$WORK/out.log" <<'EOF'
import datetime, json, re, sys
bad = 0
def check(name, ok, why=""):
    global bad
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else " " + str(why)))
    bad += not ok
last = {}
for line in open(sys.argv[1]):
    for m in json.loads(line)["body"].get("messages", []):
        c = m.get("content")
        if isinstance(c, list):
            c = " ".join(p.get("text", "") for p in c)
        if m.get("role") == "user":
            for w in ("first", "second"):
                if "text_only " + w in (c or ""):
                    last[w] = c
now = datetime.datetime.now(datetime.timezone.utc)
for w, off, mins in (("first", "+05:30", 330), ("second", "-03:30", -210)):
    c = last.get(w, "")
    m = re.search(r"\n\n\[now: (\w+ \d+ \w+ \d{4}), (\d\d:\d\d), UTC(\S+)\]\s*$", c)
    check(w + ": the message ends with the time", m, repr(c))
    if not m:
        continue
    check(w + ": zone " + off, m[3] == off, m[3])
    told = datetime.datetime.strptime(m[1] + " " + m[2], "%A %d %B %Y %H:%M")
    want = (now + datetime.timedelta(minutes=mins)).replace(tzinfo=None)
    check(w + ": the hour there", abs((want - told).total_seconds()) < 150, (told, want))
    check(w + ": the day's name", told.strftime("%A") == m[1].split()[0], m[1])
check("the line is not shown to the user", "[now:" not in open(sys.argv[2]).read())
sys.exit(bad != 0)
EOF
