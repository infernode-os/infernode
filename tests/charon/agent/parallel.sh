#!/bin/sh
#
# parallel.sh - how Charon's page loads scale with browsers and VMs, from
# the host's clock: N headless Charons each load the same page L times
# (ctl's open, waited for until url and status say it is done), all at once.
#
#	tests/charon/agent/parallel.sh emus N L path      # N emulators, a Charon each
#	tests/charon/agent/parallel.sh sessions N L path  # one emulator, N Charons (-n)
#
# One emulator is one Dis VM, at most a core: N emulators is what more
# cores give (as vm(1) would on the native kernel, or other machines
# mounted); N sessions in one emulator is what several browsers, or tabs,
# in one VM give.  path is the site's: /bench/200 (CPU: 200 KB to lay out)
# or '/bench/10?ms=1000' (network: a server that takes a second).  Prints
# loads a second and the emulators' resident memory after the loads.
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
EMU=${EMU:-$ROOT/emu/Linux/o.emu}
MODE=${1:-emus}; N=${2:-1}; L=${3:-5}; P=${4:-/bench/200}
W=$ROOT/tmp/agentgrind/par
mkdir -p "$W"
PORT=$((26000 + $$ % 3000))
python3 -I "$ROOT/tests/charon/agent/site.py" $PORT "$W/site.log" &
spid=$!
rm -f "$W"/go* "$W/pids" "$W"/emu*.log
trap 'kill -9 $spid $(cat $W/pids 2>/dev/null) 2>/dev/null' EXIT INT TERM
i=0; until curl -s -o /dev/null "http://127.0.0.1:$PORT/"; do i=$((i+1)); [ $i -lt 50 ] || exit 1; sleep 0.1; done
U="http://127.0.0.1:$PORT$P"
case "$P" in *\?*) SEP='&';; *) SEP='?';; esac

# one Charon's loop: K names its session and its mount
loop() {	# a Charon's loads, each waited for in its event file (no polling)
	cat <<RC
{
	for i in \`{seq 1 $L} {
		u='$U${SEP}s=$1&i='^\$i
		rescue loaded {} {
			{
				echo open \$u > /n/c$1/ctl
				getlines { if {~ \$line 'done '^\$u} {raise loaded} }
			} < /n/c$1/event
		}
	}
	echo LOADED $1
} &
RC
}
start() {	# the Charon named $1, mounted at /n/c$1
	cat <<RC
wm/charon -h -n s$1 about:blank >[2] /dev/null &
for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon.s$1/fs'} { sleep 1 } }
mkdir -p /n/c$1
mount -A '#scharon.s$1/fs' /n/c$1
RC
}

if [ "$MODE" = sessions ]; then E=1; K=$N; else E=$N; K=1; fi
for e in $(seq 1 $E); do
	mkfifo "$W/go$e"
	{
		echo "load std"; echo "bind -a '#I' /net"; echo "ndb/cs"
		for k in $(seq 1 $K); do start $e$k; done
		echo "echo READY"
		echo "read < /tmp/agentgrind/par/go$e"
		for k in $(seq 1 $K); do loop $e$k; done
	} > "$W/run$e.rc"
	"$EMU" -c1 $EMUFLAGS -r"$ROOT" sh -l /tmp/agentgrind/par/run$e.rc > "$W/emu$e.log" 2>&1 </dev/null &
	echo $! >> "$W/pids"
done
i=0; until [ $(cat "$W"/emu*.log 2>/dev/null | grep -c READY) -ge $E ]; do i=$((i+1)); [ $i -lt 600 ] || { echo "not ready"; exit 1; }; sleep 0.1; done
t0=$(date +%s.%N)
for e in $(seq 1 $E); do echo go > "$W/go$e" & done
i=0; until [ $(cat "$W"/emu*.log | grep -c LOADED) -ge $N ]; do i=$((i+1)); [ $i -lt 6000 ] || { echo "timed out"; break; }; sleep 0.05; done
t1=$(date +%s.%N)
rss=$(for p in $(cat "$W/pids"); do ps -o rss= -p $p; done | awk '{s+=$1} END {printf "%.0f", s/1024}')
python3 -c "w=$t1-$t0; n=$N*$L; print('%-8s N=%d L=%d %-18s %6.2f s for %3d loads  %4.0f ms a load  %5.2f loads/s  %4s MB resident' % ('$MODE',$N,$L,'$P',w,n,1000*w/n,n/w,'$rss'))"
