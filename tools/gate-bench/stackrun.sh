#!/bin/sh
# stackrun.sh PORT MODEL OUT — three turns of a real Veltro session through
# the whole stack: veltro (resumed with -r last for turns 2 and 3), the
# harness's read, list and write tools, llmsrv -b openai against
# http://127.0.0.1:PORT/v1 (a gateway, or relay.py in front of one to log
# what each request cost).  The emulator's output goes to OUT.
# Needs a built tree (emu/Linux/o.emu and dis/).  LLMSRV_ARGS adds flags
# to llmsrv's (e.g. "-c 300" to compact the history mid-conversation).
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
PORT=$1; MODEL=$2; OUT=$3
EMU="${EMU:-$ROOT/emu/Linux/o.emu}"
LLMSRV_ARGS="${LLMSRV_ARGS:-}"
rm -rf "$ROOT/usr/stackrun"
SCRIPT="$ROOT/tests/inferno/.stackrun.$$.sh"
trap 'rm -f "$SCRIPT"' EXIT
cat > "$SCRIPT" <<EOS
#!/dis/sh.dis
load std
mkdir -p /usr/stackrun
echo 'The relay at Ashby holds forty crates of copper wire.' > /usr/stackrun/ashby.txt
echo 'Brindle station reports the copper wire was never delivered.' > /usr/stackrun/brindle.txt
echo 'Carver depot shipped forty crates of copper wire to Ashby on Monday.' > /usr/stackrun/carver.txt
bind -a '#I' /net
ndb/cs
llmsrv -b openai -u http://127.0.0.1:$PORT/v1 -M $MODEL $LLMSRV_ARGS &
sleep 1
/dis/veltro/tools9p.dis read list write &
sleep 1
echo '@@ turn1'
/dis/veltro/veltro.dis -y -p /usr/stackrun 'List /usr/stackrun, read every file in it, and tell me in two sentences whether the reports agree.'
echo '@@ turn2'
/dis/veltro/veltro.dis -y -r last 'Write a one-line summary of the discrepancy to /usr/stackrun/summary.txt.'
echo '@@ turn3'
/dis/veltro/veltro.dis -y -r last 'Read /usr/stackrun/summary.txt back and tell me exactly what it says.'
echo DRIVER_DONE
EOS
: > "$OUT"     # a DRIVER_DONE left from an earlier run would end this one at once
OPENAI_API_KEY=unused "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/tests/inferno/$(basename "$SCRIPT")" > "$OUT" 2>&1 &
EP=$!
i=0
while kill -0 $EP 2>/dev/null && [ $i -lt 1500 ]; do
	grep -q '^DRIVER_DONE$' "$OUT" && break
	sleep 2; i=$((i+2))
done
kill -9 $EP 2>/dev/null
rm -rf "$ROOT/usr/stackrun"
grep -q '^DRIVER_DONE$' "$OUT" || { echo "stackrun: did not finish (see $OUT)" >&2; exit 1; }
