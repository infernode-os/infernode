#!/bin/sh
#
# bench.sh - Charon against webfetch, tool calls alone (no model):
# tests/charon_toolbench.dis through tools9p on a headless Charon, on
# pages of 1, 10, 50 and 200 KB of text served by site.py.
#
#	tests/charon/agent/bench.sh [reps]   # default 7
#
# webfetch refuses loopback and private addresses (publicnet(2)), so
# the site is reached at a public-range address aliased on the host's
# loopback: BENCH_ADDR (default 11.22.33.44; `ip addr add
# 11.22.33.44/32 dev lo` as root).  Nothing leaves the machine.
# Output: tmp/agentgrind/bench.tsv (tool url step ms bytes first-line).
#
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
EMU=${EMU:-$ROOT/emu/Linux/o.emu}
ADDR=${BENCH_ADDR:-11.22.33.44}
REPS=${1:-7}
W=$ROOT/tmp/agentgrind
mkdir -p "$W"
PORT=$((21000 + $$ % 5000))
: > "$W/bench-site.log"
python3 -I "$ROOT/tests/charon/agent/site.py" $PORT "$W/bench-site.log" &
spid=$!
epid=
trap 'kill -9 $spid $epid 2>/dev/null' EXIT INT TERM
i=0; until curl -s -o /dev/null "http://$ADDR:$PORT/"; do i=$((i+1)); [ $i -lt 50 ] || { echo "site not up at $ADDR"; exit 1; }; sleep 0.1; done

B=http://$ADDR:$PORT
cat > "$W/bench.rc" <<EOF
load std
bind -a '#I' /net
ndb/cs
wm/charon -h about:blank >[2] /tmp/agentgrind/charon.err &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
/dis/veltro/tools9p.dis charon webfetch &
sleep 2
echo scripts off > /mnt/charon/ctl
/dis/tests/charon_toolbench.dis -n $REPS $B/bench/1 $B/bench/10 $B/bench/50 $B/bench/200 $B/s01 > /tmp/agentgrind/bench.tsv >[2=1]
echo BENCHDONE
EOF
mkdir -p "$ROOT/tmp/agentgrind"
"$EMU" -c1 -r"$ROOT" sh -l /tmp/agentgrind/bench.rc > "$W/bench.emu.log" 2>&1 </dev/null &
epid=$!
i=0; until grep -q BENCHDONE "$W/bench.emu.log" 2>/dev/null; do i=$((i+1)); [ $i -lt 1800 ] || { echo "timed out"; break; }; sleep 0.5; done
python3 "$ROOT/tests/charon/agent/benchsum.py" "$W/bench.tsv"
