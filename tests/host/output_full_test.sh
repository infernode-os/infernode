#!/bin/bash
#
# tests/host/output_full_test.sh
#
# A command whose output cannot be written says so and fails.  sort, uniq,
# grep, sed, awk, tr, cut, comm, fmt, ls, wc, xd and more reported success
# with part of their output, or none, on a disk that was full.  Each is run
# here twice: its output to a file, which must work, and to a file that
# refuses every write, which must fail with that file's reason; and the ones
# that make much, to a disk too small for it.  esort(1), which works through
# files in /tmp: a disk too small for those is a failure too (it was
# success, with nothing written), its order is stable whatever the number of
# runs, -r reverses and a last line without a newline is a line.  limbo(1),
# here and on the host, and yacc(1): a file cut short was a success.
#
# Skips (exit 77) when there is no emulator or no python3.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/full.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
mkdir "$D/small" "$D/tiny1" "$D/tiny2"
python3 - "$D" <<'EOF'
import random, sys
random.seed(1); d = sys.argv[1]
# 125000 lines are 13 of esort's runs, more than it merges at once
L = ['%d line%d\n' % (random.randrange(-300, 300), i) for i in range(125000)]
open(d + '/many', 'w').writelines(L)
open(d + '/big', 'w').writelines(L[:12000])
key = lambda l: int(l.split()[0])
open(d + '/want', 'w').writelines(sorted(L, key=key))
open(d + '/wantr', 'w').writelines(sorted(L, key=key, reverse=True))
open(d + '/one', 'w').write('some words here\n')
open(d + '/names', 'w').write('mount tcp!pi!styx /n/pi\n')
open(d + '/proto', 'w').write('lib\n\tkeyboard\n')
open(d + '/db.pag', 'w'); open(d + '/db.dir', 'w')
open(d + '/none', 'w').write('')
open(d + '/net', 'w').write('nn 1\ninputs 1\ndense 1 linear\nw\n2\nb\n0\n')
open(d + '/ex', 'w').write('1 3\n2 5\n')
open(d + '/num', 'w').write('1 # a\n2 # b\n')
open(d + '/ev', 'w').write('k one\nk two\n')
open(d + '/nonl', 'w').write('b\nc\na')
EOF
cat > "$D/cmds" <<'EOF'
sort one
uniq one
grep words one
sed s/a/b/ one
awk '{print $1}' one
tr a b < one
cut -f1 one
comm one none
fmt one
ls one
wc one
md/fmt one
ns2mmd < names
tokenize a:b :
randpass
dbm/keys db
dbm/list db
auth/getpk ai
install/proto2list proto
xd one
strings one
freq one
seq 3
stream one
raw2iaf one
sdr/rawiq -r 240000 < one
mc one
m4 one
tcs one
dcr < one
esort one
tail one
look -d some one
tsort < one
cal 1 2000
disdump /dis/echo.dis
man2txt /man/1/echo
man2html /man/1/echo
date
pwd
ns
ps
env
basename /a/b
basename -d /a/b
cleanname a/../b
calc 1+1
ndb/query -f /lib/ndb/common tcp http
nn/apply net num
nn/loss net ex
nn/group num
nn/odd -a num num
nn/events one
nn/pairs ev < ev
nn/window ev ev
EOF
{
	cat <<EOF
load std file2chan
cd $T
echo 'k v' | dbm/store db
auth/createsignerkey -f sk signer; auth/mkauthinfo -k 'key='^$T/sk me ai
bind -a '#s' /chan
file2chan /chan/full {} {rerror 'no room at all'} {}
memfs -m 60000 $T/small
fn try {n=\$1; if {sh -c \$2 >[2] \$n.err} {echo \$n ok} {echo \$n failed}}
EOF
	n=0
	while read -r c; do
		n=$((n+1)); q=${c//\'/\'\'}
		echo "try w$n '$q > w$n.out'"
		echo "try f$n '$q > /chan/full'"
	done < "$D/cmds"
	cat <<EOF
try a1 'awk ''{print > "/chan/full"}'' one'
try s1 'sed ''s/o/x/w /chan/full'' one'
try b1 'sort big > small/out'
try b2 'tr a b < big > small/out'
try b3 'grep line big > small/out'
try b4 'awk ''{print \$2}'' big > small/out'
# in a name space of its own, for the binds; its input is opened out here
if {sh -c 'load std; bind -c $T/small /tmp; esort' < many >[2] e1.err > /dev/null} {echo e1 ok} {echo e1 failed}
esort -n many > got; esort -nr many > gotr; esort nonl > gotnl
# room for the start of a compiler's output
memfs -m 9000 $T/tiny1; memfs -m 9000 $T/tiny2
try l1 'limbo -o tiny1/x.dis /appl/cmd/ed.b'
try y1 'yacc -o tiny2/y.b /appl/cmd/rng.y'
try l2 'limbo -o x.dis /appl/cmd/ed.b'
try y2 'yacc -o y.b /appl/cmd/rng.y'
try d1 'dict/mkindex -d nosuch'
echo END
echo halt > '#c/sysctl'
EOF
} > "$D/run.sh"
SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/run.sh" </dev/null >"$D/out" 2>&1
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }
has() { grep -q "$1" "$D/out"; }
n=0
while read -r c; do
	n=$((n+1))
	has "^w$n ok\$" && [ -s "$D/w$n.out" ]
	check $? "$c: works" "$(cat "$D/w$n.err")"
	has "^f$n failed\$" && grep -q 'no room at all' "$D/f$n.err"
	check $? "$c: fails when it cannot be written" "$(cat "$D/f$n.err")"
done < "$D/cmds"
for t in "a1 awk's print to a file" "s1 sed's w" "b1 sort on a small disk" "b2 tr on a small disk" \
	"l1 limbo on a small disk" "y1 yacc on a small disk" "b3 grep on a small disk" "b4 awk on a small disk" "e1 esort with a small /tmp"; do
	has "^${t%% *} failed\$" && [ -s "$D/${t%% *}.err" ]
	check $? "${t#* } fails, saying so" "$(cat "$D/${t%% *}.err")"
done
cmp "$D/want" "$D/got"; check $? "esort -n is stable" "another order"
cmp "$D/wantr" "$D/gotr"; check $? "esort -nr reverses, and is stable" "another order"
[ "$(cat "$D/gotnl")" = $'a\nb\nc' ]; check $? "esort of a last line with no newline" "$(cat "$D/gotnl")"
has '^l2 ok$' && has '^y2 ok$'; check $? "limbo and yacc with room" "$(cat "$D/l2.err" "$D/y2.err")"
# the host's limbo, its output held to 4K: more than that is a write refused
if [ -x "$LIMBO" ]; then
	(trap '' XFSZ; ulimit -f 4; "$LIMBO" -I "$ROOT/module" -o "$D/host.dis" "$ROOT/appl/cmd/ed.b") 2>"$D/host.err"
	[ $? != 0 ] && grep -q "can't write" "$D/host.err" && [ ! -e "$D/host.dis" ]
	check $? "the host's limbo when its output is cut short" "$(cat "$D/host.err")"
fi
has '^d1 failed$'; check $? "dict/mkindex with no dictionary fails" "$(cat "$D/d1.err")"
has '^END$'; check $? "every command ended" "$(tail -3 "$D/out")"
[ $rc = 0 ] && echo "PASS: output_full_test"
exit $rc
