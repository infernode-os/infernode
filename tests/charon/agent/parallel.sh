#!/bin/sh
#
# parallel.sh - how page loads scale with browsers and emulators: E
# emulators at once, each with one headless Charon loading the same page
# L times (ctl's open, waited for in status), timed from the host.
#
#	tests/charon/agent/parallel.sh E L path
#
# path is the site's, e.g. /bench/200 (CPU: 200 KB to lay out) or
# '/bench/10?ms=1000' (network: a server that takes a second).  One
# emulator is one Dis VM, one core at most: E above 1 is what more cores
# (more emulators, or vm(1) on the native kernel) give.
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
EMU=${EMU:-$ROOT/emu/Linux/o.emu}
E=${1:-1}; L=${2:-5}; P=${3:-/bench/200}
W=$ROOT/tmp/agentgrind/par
mkdir -p "$W"
PORT=$((26000 + $$ % 3000))
python3 -I "$ROOT/tests/charon/agent/site.py" $PORT "$W/site.log" &
spid=$!
trap 'kill -9 $spid $(cat $W/pids 2>/dev/null) 2>/dev/null' EXIT INT TERM
i=0; until curl -s -o /dev/null "http://127.0.0.1:$PORT/"; do i=$((i+1)); [ $i -lt 50 ] || exit 1; sleep 0.1; done
U="http://127.0.0.1:$PORT$P"
case "$P" in *\?*) SEP='&';; *) SEP='?';; esac
cat > "$W/run.rc" <<RC
load std
bind -a '#I' /net
ndb/cs
wm/charon -h about:blank >[2] /dev/null &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }
mount -A '#scharon/fs' /mnt/charon
echo READY
read < /tmp/agentgrind/par/go
for i in \`{seq 1 $L} {
	u='$U${SEP}i='^\$i
	echo open \$u > /mnt/charon/ctl
	while {! ~ \`{cat /mnt/charon/url} \$u} { sleep 0 }
	while {! ~ \`{cat /mnt/charon/status} done*} { sleep 0 }
}
echo LOADED
RC
rm -f "$W/go" "$W/pids" "$W"/emu*.log; mkfifo "$W/go" 2>/dev/null || true
for e in $(seq 1 $E); do
	"$EMU" -c1 -r"$ROOT" sh -l /tmp/agentgrind/par/run.rc > "$W/emu$e.log" 2>&1 </dev/null &
	echo $! >> "$W/pids"
done
i=0; until [ $(cat "$W"/emu*.log 2>/dev/null | grep -c READY) -ge $E ]; do i=$((i+1)); [ $i -lt 300 ] || { echo not ready; exit 1; }; sleep 0.1; done
t0=$(date +%s.%N)
for e in $(seq 1 $E); do echo go > "$W/go" & done
until [ $(cat "$W"/emu*.log | grep -c LOADED) -ge $E ]; do sleep 0.05; done
t1=$(date +%s.%N)
python3 -c "w=$t1-$t0; n=$E*$L; print('E=%d L=%d %s: %.2f s for %d loads, %.0f ms a load, %.2f loads/s' % ($E,$L,'$P',w,n,1000*w/n,n/w))"
