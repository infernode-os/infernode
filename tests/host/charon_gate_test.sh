#!/bin/sh
#
# charon_gate_test.sh - the approval gate between an agent and a form
# it posts (charon(1), charonfs(2)'s request file; the Veltro charon
# tool's effect, read by veltrosrv's gate).  On a headless Charon with
# the gate on (tests/charongate.b, against tests/host/charon_gate/
# site.py, which logs each form it is sent):
#
# nothing posted by a submit or a click with no approval; the request
# file says what a command would post (method, URL, encoding, each
# field, a password masked) with an approval, and nothing for a GET
# form or a click that posts nothing; a GET form sent unasked; an
# approval sent with its request is taken once, refused when a field
# changed after it, when forged, when used again; a click on submit by
# its own approval; the tool's effect asks with the request, a password
# masked, and carries the browser's approval and not one the caller
# wrote; the tool's submit with none refused and as read sent; a page's
# script's post not sent, nor its fetch, XMLHttpRequest or sendBeacon
# that is not a GET or HEAD; "gate off" refused.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/wm/charon.dis dis/tests/charongate.dis dis/veltro/tools/charon.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

NAME="charon_gate.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W" || exit 1
epid=; spid=; mpid=
cleanup() {
	for p in $epid $spid $mpid; do kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
	[ -n "${KEEP:-}" ] || rm -rf "$W"
}
trap cleanup EXIT INT TERM

PORT=$((20000 + ($$ + 7) % 20000))
: > "$W/site.log"
python3 -I "$ROOT/tests/host/charon_gate/site.py" $PORT "$W/site.log" &
spid=$!
# the scripted model (tests/host/coordinator/mock.py) for the agent's path
python3 -I "$ROOT/tests/host/coordinator/mock.py" "$W/req.log" > "$W/mport" 2> "$W/mock.log" &
mpid=$!
i=0; while [ ! -s "$W/mport" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
MPORT=$(cat "$W/mport")

cat > "$W/run.sh" <<INFERNO
load std
bind -a '#I' /net
ndb/cs
wm/charon -h about:blank >[2] $T/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
/dis/tests/charongate.dis http://127.0.0.1:$PORT $T/site.log > $T/out >[2=1]

# the agent's path: a model's submit asked about by veltrosrv's gate
# with the request the browser will send; denied, nothing; allowed, sent
echo scripts off > /mnt/charon/ctl
echo open http://127.0.0.1:$PORT/form > /mnt/charon/ctl
sleep 1
llmsrv -b openai -u http://127.0.0.1:$MPORT/v1 -M mock &
sleep 1
/dis/veltro/tools9p.dis charon &
sleep 2
/dis/veltro/veltrosrv.dis
s=/mnt/veltro/\`{cat /mnt/veltro/new}
echo 'SCENARIO:charon_read go' > \$s/input
cat \$s/text > /dev/null
echo READ-APPROVE \`{cat \$s/approve} >> $T/agent
echo 'SCENARIO:charon_submit go' > \$s/input
echo ASK \`{cat \$s/approve} >> $T/agent
echo deny call_charon_submit_0_0 > \$s/approve
cat \$s/text > /dev/null
echo POSTS-AFTER-DENY \`{grep '^POST' $T/site.log | wc -l} >> $T/agent
echo open http://127.0.0.1:$PORT/form > /mnt/charon/ctl
sleep 1
echo 'SCENARIO:charon_submit go' > \$s/input
cat \$s/approve > /dev/null
echo allow call_charon_submit_0_0 > \$s/approve
cat \$s/text > /dev/null
echo POSTS-AFTER-ALLOW \`{grep '^POST' $T/site.log | wc -l} >> $T/agent
touch $T/done
INFERNO

OPENAI_API_KEY=test SDL_VIDEODRIVER=dummy "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -r"$ROOT" sh "$T/run.sh" </dev/null >"$W/log" 2>&1 &
epid=$!
i=0; while [ ! -e "$W/done" ] && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done

cat "$W/out" 2>/dev/null | grep -E '^(PASS|FAIL)'
ag() { grep "^$1" "$W/agent" 2>/dev/null | head -1; }
agent=0
a=$(ag ASK)
case "$a" in
*"send a form from the browser: POST http://127.0.0.1:$PORT/post"*"field pass ********"*)
	case "$a" in *s3cret*|*1.0000*) echo "FAIL: the gate's request shows the password or the model's approval: $a"; agent=1;;
	*) echo "PASS: veltrosrv asks with the browser's request: $a";; esac;;
*) echo "FAIL: veltrosrv did not ask with the request: $a"; agent=1;;
esac
case "$(ag READ-APPROVE)" in
"READ-APPROVE") echo "PASS: a read is not asked about";;
*) echo "FAIL: a read was asked about: $(ag READ-APPROVE)"; agent=1;;
esac
p0=$(grep -c '^POST' "$W/site.log")
case "$(ag POSTS-AFTER-DENY)" in
"POSTS-AFTER-DENY 3") echo "PASS: denied, nothing sent";;
*) echo "FAIL: denied: $(ag POSTS-AFTER-DENY)"; agent=1;;
esac
case "$(ag POSTS-AFTER-ALLOW)" in
"POSTS-AFTER-ALLOW 4") echo "PASS: allowed, sent";;
*) echo "FAIL: allowed: $(ag POSTS-AFTER-ALLOW) (site has $p0)"; agent=1;;
esac
if [ -e "$W/done" ] && [ $agent -eq 0 ] && grep -q '^DONE' "$W/out" && ! grep -q '^FAIL' "$W/out"; then
	echo "charon_gate_test: all passed"
	exit 0
fi
[ -e "$W/done" ] || echo "FAIL: the driver did not finish in 120 s"
echo "charon_gate_test: failed"
for f in out agent log charon.err site.log mock.log; do [ -s "$W/$f" ] && { echo "--- $f"; tail -15 "$W/$f"; }; done
exit 1
