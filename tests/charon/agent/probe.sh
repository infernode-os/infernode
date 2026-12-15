#!/bin/sh
#
# probe.sh - the charon tool's view of the grind's pages, no model:
# each -p call made through tools9p and its whole result printed.
#
#	tests/charon/agent/probe.sh [on|off] 'charon navigate {B}/s04' 'charon read forms' ...
#
# {B} is the site's base.  Scripts on or off (default off, as Charon ships).
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
EMU=${EMU:-$ROOT/emu/Linux/o.emu}
ADDR=${BENCH_ADDR:-11.22.33.44}
JS=off
case "$1" in on|off) JS=$1; shift;; esac
W=$ROOT/tmp/agentgrind
mkdir -p "$W"
PORT=$((24000 + $$ % 3000))
python3 -I "$ROOT/tests/charon/agent/site.py" $PORT "$W/probe-site.log" &
spid=$!; epid=
trap 'kill -9 $spid $epid 2>/dev/null' EXIT INT TERM
i=0; until curl -s -o /dev/null "http://$ADDR:$PORT/"; do i=$((i+1)); [ $i -lt 50 ] || exit 1; sleep 0.1; done
B=http://$ADDR:$PORT
{
echo "load std"
echo "bind -a '#I' /net"
echo "ndb/cs"
echo "wm/charon -h about:blank >[2] /tmp/agentgrind/probe-charon.err &"
echo "for i in 1 2 3 4 5 6 7 8 9 10 { if {! ftest -e '#scharon/fs'} { sleep 1 } }"
echo "mount -A '#scharon/fs' /mnt/charon"
echo "echo scripts $JS > /mnt/charon/ctl"
echo "/dis/veltro/tools9p.dis charon &"
echo "sleep 2"
printf '/dis/tests/charon_toolbench.dis'
for c in "$@"; do printf " -p '%s'" "$(echo "$c" | sed "s#{B}#$B#g")"; done
echo
echo "echo PROBEDONE"
} > "$W/probe.rc"
"$EMU" -c1 -r"$ROOT" sh -l /tmp/agentgrind/probe.rc > "$W/probe.out" 2>&1 </dev/null &
epid=$!
i=0; until grep -q PROBEDONE "$W/probe.out"; do i=$((i+1)); [ $i -lt 600 ] || break; sleep 0.2; done
grep -v -E '^(fs: fsqid|PROBEDONE)' "$W/probe.out"
