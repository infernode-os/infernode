#!/bin/sh
#
# agent_lend_test.sh — an agent on another machine, lent by the user
# (tools9p(8)'s ctl "lend"), against the scripted model: two emulators.
#
# The peer's exports the client view of its harness (veltrosrv -c) on the
# loopback; the user mounts it at /n/lab and lends it.  The agent lists it
# with its path, asks it and has its answer, made with the peer's own
# tool; it cannot close it, and has no other way to it (a path grant of
# the mount staged the writes in an overlay, and the peer was never
# called).  Sent a message, the agent's list says when it is answered, and
# so does event.  Cancelled while it waits, the peer stops.  An operator's
# view is refused, a path that is no agent too, and one lent twice;
# unlent, or its machine gone, it is listed no more.  Each of these is a
# grant record in the audit log, and where one is required and there is
# none it is not lent.  The mount is
# authenticated by a certificate of a signer made for the test, and
# encrypted; one with no certificate is refused.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/veltro/tools/agent.dis dis/llmsrv.dis dis/listen.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

HERE="$ROOT/tests/host/agentloop"
WORK="$(mktemp -d)"
SERVER_PID=
EMU_PID=
PEER_PID=
SCRIPT="$ROOT/tests/inferno/.agent-lend-test.$$.sh"
PEER="$ROOT/tests/inferno/.agent-lend-peer.$$.sh"
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	[ -z "$PEER_PID" ] || kill -9 "$PEER_PID" 2>/dev/null || true
	[ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null || true
	rm -f "$SCRIPT" "$PEER"
	[ -z "${KEEP:-}" ] || cp "$WORK"/*.log "$KEEP"/ 2>/dev/null || true
	rm -rf "$WORK" "$ROOT/usr/lendtest" "$ROOT/usr/lendkeys"
}
trap cleanup EXIT HUP INT TERM

python3 -I "$HERE/mock_openai.py" "$WORK/req.log" > "$WORK/port" 2> "$WORK/server.log" &
SERVER_PID=$!
i=0
while [ ! -s "$WORK/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$WORK/port" ] || { echo "FAIL: mock backend did not start"; exit 1; }
PORT=$(cat "$WORK/port")
LPORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')

mkdir -p "$ROOT/usr/lendtest" "$ROOT/usr/lendkeys/inferno/audit"
echo "the peer's file" > "$ROOT/usr/lendtest/where.txt"

cat > "$PEER" <<EOF
#!/dis/sh.dis
load std
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis -p /usr/lendtest:ro read list
user=\`{cat /dev/user}
auth/createsignerkey -f /usr/lendkeys/signer lend-signer
auth/mkauthinfo -k 'key=/usr/lendkeys/signer' \$user /usr/lendkeys/k
mkdir -p /n/client
/dis/veltro/veltrosrv.dis -p /usr/lendtest:ro -c /n/client
listen -k /usr/lendkeys/k 'tcp!127.0.0.1!$LPORT' {export /n/client} &
sleep 1
echo PEER_READY
sleep 120
EOF

cat > "$SCRIPT" <<EOF
#!/dis/sh.dis
load std
bind -a '#I' /net
ndb/cs
mount -A {mntgen} /mnt
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M mock &
sleep 1
V=/mnt/veltro
C=/mnt/toolctl/ctl
A=/mnt/toolctl/agents/ctl
mkdir -p /n/lab
echo '@@ nokey'
mount -A 'tcp!127.0.0.1!$LPORT' /n/lab
ls /n/lab
mount -k /usr/lendkeys/k 'tcp!127.0.0.1!$LPORT' /n/lab
/dis/veltro/tools9p.dis -b read,list,write,agent read list write agent
/dis/veltro/veltrosrv.dis
cat /mnt/toolctl/event > /tmp/lendevents.$$ &
one=\`{cat \$V/new}

echo '@@ lent'
echo lend /n/lab > \$C
cat \$A
echo '@@ twice'
echo lend /n/lab > \$C
echo '@@ refused'
echo lend /mnt/veltro > \$C
echo lend /usr/lendtest > \$C
cat \$A

echo '@@ ask'
echo 'SCENARIO:lent_ask go' > \$V/\$one/input
cat \$V/\$one/text > /dev/null
cat \$V/\$one/log

echo '@@ send'
echo 'SCENARIO:lent_send go' > \$V/\$one/input
cat \$V/\$one/text > /dev/null
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {! grep -s answered \$A} {sleep 1}
}
cat \$A

echo '@@ cancel'
echo 'SCENARIO:lent_long go' > \$V/\$one/input
sleep 4
echo during \`{cat /n/lab/[0-9]*/status}
t0=\`{date -n}
echo cancel > \$V/\$one/ctl
cat \$V/\$one/text > /dev/null
t1=\`{date -n}
echo took \`{echo \$t1 - \$t0 | calc}
sleep 1
echo after \`{cat /n/lab/[0-9]*/status}

echo '@@ unlent'
echo unlend /n/lab > \$C
cat \$A
# lent and unlent with an audit log, and where one is required and there
# is none; the turns below have none (their harness would want a store)
bind -b /usr/lendkeys/inferno /usr/inferno
echo '@@ required'
echo on > /usr/inferno/audit/on
echo lend /n/lab > \$C
cat \$A
rm /usr/inferno/audit/on
echo '@@ recorded'
mount {auditfs} /mnt/audit
echo lend /n/lab > \$C
echo lend /usr/lendtest > \$C
echo unlend /n/nosuch > \$C
echo unlend /n/lab > \$C
cat /mnt/audit/chain
unmount /mnt/audit

echo '@@ again'
echo lend /n/lab > \$C
cat \$A
mount {auditfs} /mnt/audit
echo READY_FOR_LOSS
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 {
	if {grep -s /n/lab \$A} {sleep 1}
}
echo '@@ gone'
cat \$A
echo '@@ gonerecord'
sleep 1
cat /mnt/audit/chain
unmount /mnt/audit
echo '@@ events'
cat /tmp/lendevents.$$
rm -f /tmp/lendevents.$$
echo '@@ end'
echo DRIVER_DONE
EOF
chmod +x "$SCRIPT" "$PEER"

OPENAI_API_KEY=test "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$PEER")" < /dev/null > "$WORK/peer.log" 2>&1 &
PEER_PID=$!
sleep 1
i=0
while ! grep -q '^PEER_READY$' "$WORK/peer.log" && [ "$i" -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
OPENAI_API_KEY=test "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" < /dev/null > "$WORK/emu.log" 2>&1 &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 90 ]; do
	grep -q '^DRIVER_DONE$' "$WORK/emu.log" 2>/dev/null && break
	if [ -n "$PEER_PID" ] && grep -q '^READY_FOR_LOSS$' "$WORK/emu.log" 2>/dev/null; then
		kill -9 "$PEER_PID" 2>/dev/null || true
		wait "$PEER_PID" 2>/dev/null || true
		PEER_PID=
	fi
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
hasnt() {
	if section "$2" | grep -q -- "$3"; then bad "$1"; else ok "$1"; fi
}
# The result the model was given for one of its tool calls.
result() {
	python3 -I - "$WORK/req.log" "$1" <<'PY'
import json, sys
out = "(none)"
for line in open(sys.argv[1]):
    for m in json.loads(line)["body"]["messages"]:
        if m.get("role") == "tool" and m.get("tool_call_id") == sys.argv[2]:
            out = str(m.get("content"))
print(out)
PY
}
says() {	# description, call id, text
	r=$(result "$2")
	case "$r" in
	*"$3"*) ok "$1" ;;
	*) bad "$1 (got: $r)" ;;
	esac
}

hasnt "a mount with no certificate is not served" nokey "/n/lab/"
has "an operator's view is not lent" refused "operator's view"
has "nor a path that is no agent" refused '/usr/lendtest is no agent'
if [ "$(section refused | grep -c " ready ")" = 1 ]; then ok "and neither is listed"; else bad "and neither is listed"; fi
has "the peer lent is listed with its path" lent ' ready /n/lab [0-9]'
has "it is not lent twice" twice 'lent already'
says "the agent lists it" call_lent_ask_0_0 '/n/lab'
says "asks it and has its answer" call_lent_ask_1_0 'Peer says hello'
if grep -q "the peer's file" "$WORK/req.log"; then ok "which the peer made with its own tool"; else bad "which the peer made with its own tool"; fi
says "it cannot close it" call_lent_ask_2_0 'lent by the user'
says "a write to the mount is refused, not staged" call_lent_ask_3_0 'error'
if grep -q "SCENARIO:around" "$WORK/req.log" && ! python3 -I - "$WORK/req.log" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    for m in json.loads(line)["body"]["messages"]:
        if m.get("role") == "user" and "SCENARIO:around" in str(m.get("content")):
            sys.exit(1)
PY
then bad "and reaches no agent"; else ok "and reaches no agent"; fi
has "sent a message, the list says it has answered" send ' answered /n/lab '
has "and event does" events '^agent [0-9]* [0-9]* answered /n/lab'
has "the peer works while it is waited for" cancel '^during'
hasnt "(not idle)" cancel '^during idle$'
took=$(section cancel | sed -n 's/^took //p')
if [ -n "$took" ] && [ "$took" -le 3 ]; then ok "a cancel ends the wait at once (${took}s)"; else bad "a cancel ends the wait at once ($took)"; fi
has "and stops the peer" cancel '^after.*idle'
hasnt "unlent, it is not listed" unlent '/n/lab'
has "and may be lent again" again ' ready /n/lab'
hasnt "its machine gone, it is not listed" gone '/n/lab'
has "where auditing is required and there is no log, it is not lent" required 'required audit record'
hasnt "nor listed" required ' ready '
got=$(section recorded | sed -n 's/.* grant .*\(op=.*\) agent=[0-9][0-9]* by=[^ =][^ =]*.*/\1/p' | tr '\n' '|')
if [ "$got" = 'op=lend path=/n/lab was=off now=on|op=unlend path=/n/lab was=on now=off|' ]; then
	ok "lend and unlend are each an audit record, and none of one refused"
else
	bad "lend and unlend are each an audit record, and none of one refused (got: $got)"
fi
has "and its machine gone is one" gonerecord 'grant .*op=gone path=/n/lab was=on now=off agent=[0-9]* by='

if [ "$FAILED" -ne 0 ]; then
	echo "--- emu.log (tail) ---"
	tail -70 "$LOG"
	echo "--- peer.log (tail) ---"
	tail -15 "$WORK/peer.log"
	echo "agent_lend_test: $FAILED failed"
	exit 1
fi
echo "agent_lend_test: PASS"
