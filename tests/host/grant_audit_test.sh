#!/bin/sh
#
# grant_audit_test.sh — a change of an agent's grants while it runs is an
# audit record (#1777), through tests/grants/audit.sh and caps.sh.
#
#  - bindpath, setperm, unbindpath, add, remove, budget-add and
#    budget-remove each seal one 'grant' record: what, the permission
#    before and after, who, and for a path whether a tool call now has it
#    (a grant of what is not there says no); there was none, and a read
#    under a grant since revoked was of a path no record named;
#  - a path granted as the server starts with no permission named (tools9p
#    -p /path) is read-only, and setperm and unbindpath change it as any
#    other (unbindpath was reported done and the agent kept it);
#  - the record is before the call made under the grant;
#  - a path is written as one word (its % encoded);
#  - a change refused is not recorded; where auditing is required one that
#    cannot be recorded is refused and not made; with no audit log
#    changes are made as ever;
#  - a grant on a machine that has stopped answering is recorded as
#    unknown in time, the server answering meanwhile;
#  - the harness seals a new nscaps record when the capabilities have
#    changed, before a turn and in the middle of one before the next
#    step's calls, and none when they have not;
#  - the log verifies.
#
set -e
. "$(dirname "$0")/common.sh"
. "$(dirname "$0")/freeport.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 77; }
for f in dis/veltro/veltrosrv.dis dis/veltro/tools9p.dis dis/auditfs.dis dis/auditverify.dis dis/ventisrv.dis dis/auditget.dis dis/llmsrv.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/grant_audit_test.$$
D="$ROOT/$T"
mkdir -p "$D/a" "$D/c"
PIDS=
cleanup() {
	[ -z "$PIDS" ] || kill $PIDS 2>/dev/null || true
	[ -n "${KEEP:-}" ] || rm -rf "$D"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

python3 -I "$ROOT/tests/host/agentloop/mock_openai.py" "$D/req.log" > "$D/llmport" 2> "$D/mock.log" &
PIDS="$!"
# To the port in farport; nothing more passes once stall is there.
cat > "$D/relay.py" <<'EOF'
import os, socket, sys, threading, time
d = sys.argv[1]
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(5)
print(s.getsockname()[1], flush=True)
def pump(a, b):
    while True:
        b1 = a.recv(65536)
        while os.path.exists(d + "/stall"):
            time.sleep(1)
        if not b1:
            return
        b.sendall(b1)
while True:
    c, _ = s.accept()
    f = socket.create_connection(("127.0.0.1", int(open(d + "/farport").read())))
    for p in ((c, f), (f, c)):
        threading.Thread(target=pump, args=p, daemon=True).start()
EOF
python3 -I "$D/relay.py" "$D/a" > "$D/relayport" 2> "$D/relay.log" &
PIDS="$PIDS $!"
i=0
while { [ ! -s "$D/llmport" ] || [ ! -s "$D/relayport" ]; } && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$D/llmport" ] && [ -s "$D/relayport" ] || { echo "FAIL: the scripted model or the relay did not start"; exit 1; }

cd "$ROOT"
port=$(freeport)
vport=$(freeport)
with_timeout 60 "$EMU" -r"$ROOT" /dis/sh.dis -c "bind -c /$T/a /tmp
port=$port
relay=$(cat "$D/relayport")
run /tests/grants/audit.sh" </dev/null >"$D/a.log" 2>&1 &
APID=$!
OPENAI_API_KEY=test with_timeout 60 "$EMU" -r"$ROOT" /dis/sh.dis -c "bind -c /$T/c /tmp
vport=$vport
llm=http://127.0.0.1:$(cat "$D/llmport")/v1
run /tests/grants/caps.sh" </dev/null >"$D/c.log" 2>&1 || true
wait "$APID" || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
one() { tr '\n' '|' < "$D/$1" 2>/dev/null | cut -c1-400; }
has() { grep -qE -- "$2" "$D/$1" 2>/dev/null; }
# hasnt wants the file to have something in it
hasnt() { [ -s "$D/$1" ] && ! has "$1" "$2"; }
grants() { awk '$4 == "grant" { $1 = $2 = $3 = $4 = $5 = ""; sub(/^ +/, ""); print }' "$D/$1"; }

for l in a c; do
	grep -q '^R done' "$D/$l.log" || { fail "driver $l did not finish"; tail -30 "$D/$l.log"; exit 1; }
done

grants a/chain.grants | sed 's/^tools=\/tool activity=0 //; s/ by=[^ ]*.*$//' > "$D/got"
cat > "$D/want" <<'EOF'
op=setperm path=/n/began was=ro now=rw reachable=yes
op=unbindpath path=/n/began was=rw now=none reachable=no
op=bindpath path=/n/branch was=none now=ro reachable=yes
op=setperm path=/n/branch was=ro now=rw reachable=yes
op=unbindpath path=/n/branch was=rw now=none reachable=no
op=bindpath path=/n/branch/absent was=none now=ro reachable=no
op=unbindpath path=/n/branch/absent was=ro now=none reachable=no
op=bindpath path=/n/branch/x%2520y was=none now=rw reachable=yes
op=unbindpath path=/n/branch/x%2520y was=rw now=none reachable=no
op=add tool=write was=off now=on
op=remove tool=write was=on now=off
op=budget-add tool=write was=off now=on
op=budget-remove tool=write was=on now=off
EOF
if diff "$D/want" "$D/got"; then
	pass "each change is one record: what, before, after, and whether a call has it; none of a change refused"
else
	fail "the grant records differ from those wanted"
fi
if [ "$(grants a/chain.grants | grep -cE ' by=[^ =]+')" = "$(grep -c . "$D/want")" ]; then
	pass "each says who made it"
else
	fail "by=: $(grants a/chain.grants | head -2)"
fi
if awk '/ op=bindpath path=\/n\/branch /{b=NR} / nsrestrict /&&b&&!c{c=NR} / op=unbindpath path=\/n\/branch /{u=NR} END{exit !(b&&c>b&&u>c)}' "$D/a/chain.grants" &&
   has a/r.granted 'note$' && hasnt a/r.revoked 'note$'; then
	pass "the grant is recorded before the call it lets read, the revocation after"
else
	fail "granted: $(one a/r.granted); revoked: $(one a/r.revoked)"
fi
if has a/r.began '^/n/began ro$' && has a/r.first 'note$' &&
   hasnt a/r.beganend '/n/began' && hasnt a/r.ended 'note$'; then
	pass "a path granted at the start is taken back by unbindpath"
else
	fail "began: $(one a/r.began) $(one a/r.first); end: $(one a/r.beganend) $(one a/r.ended)"
fi
if has a/e.privileged 'not bindable' && has a/e.nosuch 'unknown tool' && has a/e.notbound 'not bound' &&
   hasnt a/r.end '/n/|^write$'; then
	pass "what is refused is refused as before, and the changes are made"
else
	fail "refusals: $(one a/e.privileged) $(one a/e.nosuch) $(one a/e.notbound); end: $(one a/r.end)"
fi
if has a/r.nosink '^/n/branch ro$'; then
	pass "with no audit log a change is made"
else
	fail "no sink: $(one a/r.nosink)"
fi
if has a/e.required 'required audit record' && has a/e.requiredtool 'required audit record' &&
   hasnt a/r.required '/n/branch|^write$'; then
	pass "where auditing is required, a change that cannot be recorded is refused and not made"
else
	fail "required: $(one a/e.required) $(one a/e.requiredtool); state: $(one a/r.required)"
fi
if has a/r.far note && [ ! -e "$D/a/r.early" ] && has a/r.meanwhile '^read$' && has a/r.fardone done && hasnt a/r.farend '/n/far' &&
   has a/chain.far 'op=bindpath path=/n/far/note.txt was=none now=ro reachable=unknown' &&
   has a/chain.far 'op=unbindpath path=/n/far/note.txt was=ro now=none reachable=(no|unknown)'; then
	pass "a machine that has stopped answering holds neither the record nor the server"
else
	fail "far: $(grants a/chain.far | tail -2); meanwhile: $(one a/r.meanwhile); early: $(one a/r.early)"
fi

caps() { grep -c '^/usr/agentloop ro$' "$D/c/caps.$1" 2>/dev/null || true; }
awk '$4 == "nscaps" || $4 == "prompt" || $4 == "agentdone" { print $4 }
	$4 == "toolcall" { for(i = 5; i <= NF; i++) if($i ~ /^(step|tool)=/) w = w " " $i; print $4 w; w = "" }
	$4 == "grant" { for(i = 5; i <= NF; i++) if($i ~ /^op=/) print $i }' "$D/c/chain" > "$D/order"
cat > "$D/wantorder" <<'EOF'
nscaps
prompt
agentdone
prompt
agentdone
op=bindpath
nscaps
prompt
toolcall step=1 tool=read
agentdone
op=unbindpath
nscaps
prompt
toolcall step=1 tool=write
op=bindpath
nscaps
toolcall step=2 tool=read
agentdone
EOF
if diff "$D/wantorder" "$D/order"; then
	pass "a new nscaps record before the first call under changed grants, between turns and within one, and no other"
else
	fail "the harness's records are not in the order wanted"
fi
if [ "$(caps 1)$(caps 2)$(caps 3)$(caps 4)" = 0101 ]; then
	pass "each holds the grants then in force"
else
	fail "grants in the nscaps records: $(caps 1)$(caps 2)$(caps 3)$(caps 4)"
fi

for c in a/chain.far c/chain; do
	if with_timeout 60 "$EMU" -r"$ROOT" /dis/sh.dis -c "auditverify /$T/$c; echo halt > '#c/sysctl'" </dev/null 2>&1 | tee "$D/v" | grep -q '^ok'; then
		pass "$c verifies"
	else
		fail "$c: $(one v)"
	fi
done

if [ $failed != 0 ]; then
	echo "--- emulators' output:"
	tail -n 20 "$D/a.log"
	tail -n 20 "$D/c.log"
	exit 1
fi
echo "grant_audit_test: PASS"
