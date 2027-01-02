#!/bin/sh
#
# tests/host/venti_copy_test.sh
#
# venti/copy (venti-copy(1)): an archive copied from one ventisrv to another
# reads back byte for byte under its own score, a directory of 500 among it,
# whose entries vacput(1) lets run from one block into the next (a copy that
# took each block for whole entries lost some and said nothing).  Then a few
# files change: -f writes what is new and no more, the new archive reads back,
# and a second -f writes nothing.  A copy cut short leaves no block without
# what it leads to: -f after it makes it whole.  A score that is nowhere is an
# error.  Under -c1 and -c0.
#
# Skips (exit 77) when there is no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

rc=0; srv=
trap 'kill -9 $srv 2>/dev/null' EXIT
trap 'exit 1' INT TERM HUP
ok() { if [ "$1" = 0 ]; then echo "PASS: -c$c: $2"; else echo "FAIL: -c$c: $2"; echo "$out" | tail -n 5; rc=1; fi; }
for c in 1 0; do
	T=ventcp$c; D=$ROOT/tmp/$T; rm -rf "${D:?}"; mkdir -p "$D/src/sub/many" "$D/src/sub/deep/er"
	echo hello > "$D/src/a"; : > "$D/src/empty"; head -c 100000 /dev/zero > "$D/src/zeros"
	head -c 1500000 /dev/urandom > "$D/src/sub/big"; cp "$D/src/sub/big" "$D/src/sub/deep/er/same"
	for i in $(seq 1 500); do echo $i > "$D/src/sub/many/file-$i"; done
	run() { with_timeout 120 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "load std; cd /tmp/$T; $1; echo halt > /dev/sysctl" 2>&1 < /dev/null; }
	# stores a and b, and d for the copy that is cut short
	port=$((17230+c*10))
	for s in a b d; do
		: > "$D/$s.data"; : > "$D/$s.index"
		"$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "ventisrv -d /tmp/$T/$s.data -i /tmp/$T/$s.index -r tcp!127.0.0.1!$port -w tcp!127.0.0.1!$((port+1)) 268435456 8192; sleep 100000" > "$D/$s.out" 2>&1 < /dev/null & srv="$srv $!"
		eval "$s=tcp!127.0.0.1!$((port+1))"; port=$((port+2))
	done
	sleep 3
	same() { rm -rf "${D:?}/got"; mkdir "$D/got"; out=$(run "cd got; vacget -a $1 $2"); diff -r "$D/src" "$D/got/src" > "$D/diff" 2>&1; }
	wrote() { echo "$out" | sed -n 's/^[0-9]* skipped, \([0-9]*\) written$/\1/p'; }
	one=$(run "vacput -a $a src" | grep '^vac:')
	out=$(run "venti/copy -v $a $b $one"); all=$(wrote)
	same $b $one; ok $? "an archive copied reads back, every file ($all blocks)"
	out=$(run "venti/copy -fv $a $b $one"); [ "$(wrote)" = 0 ]; ok $? "-f, with nothing new: nothing written"
	echo changed > "$D/src/sub/many/file-250"; echo new > "$D/src/sub/deep/new"; rm "$D/src/sub/many/file-3"
	two=$(run "vacput -a $a src" | grep '^vac:')
	out=$(run "venti/copy -fv $a $b $two"); n=$(wrote); [ -n "$n" ] && [ "$n" -gt 0 ] && [ "$n" -lt $((all/4)) ]; ok $? "-f, after a few changes: $n blocks written"
	same $b $two; ok $? "and what was copied reads back"
	out=$(run "venti/copy -v $a $d $two >[2=1] | sed 40q > /dev/null"); before=$(($(wc -c < "$D/d.data")))
	[ "$before" -gt 0 ] && [ "$before" -lt $(($(wc -c < "$D/b.data")/2)) ]; ok $? "a copy cut short, at $before bytes"
	out=$(run "venti/copy -fv $a $d $two"); same $d $two; ok $? "and made whole by -f"
	out=$(run "venti/copy -m $a $b $(echo $two | tr 0-9a-f 1-9a-f0) || echo refused"); echo "$out" | grep -q '^refused' && echo "$out" | grep -q 'could not find block'; ok $? "a score that is nowhere is an error"
	kill -9 $srv; wait $srv 2>/dev/null; srv=; [ $rc = 0 ] && rm -rf "${D:?}"
done
exit $rc
