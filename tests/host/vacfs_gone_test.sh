#!/bin/sh
#
# tests/host/vacfs_gone_test.sh
#
# vacfs(4) when its venti server goes: a tree is mounted, ventisrv's
# whole group is killed (its connection closed), and then a directory
# never listed, a file never read and a directory below are asked for.
# Each fails with the venti client's error, none waiting for ever; and
# the root, listed once while venti was up, is listed whole (vac(2) keeps the
# last blocks read, and a block is what its score says) or fails, and is never
# empty: vacfs's BUGS entry ("directories appear empty") was styxservers
# dropping a navigator's error and ending the listing.  Under
# -c1 and -c0.
#
# vacfs does not dial its server again: nothing that must go on may run
# from it (docs/UPDATES.md: a release is copied to the disk first).
#
# Then a store that refuses one read, whichever it is, with an error of no text
# at all (tests/host/venti/emptyerr.py): a whole tree, or an error, and never a
# tree with files or directories cut out of it and nothing said.
#
# And stores that keep the connection and stop answering (mute.py): from the
# start, after some reads, and a byte every five seconds.  Each is given a
# minute for a block, and hung up on; a good store asked for nothing meanwhile
# is not.  One is behind authentication (tests/venti/front.sh), vacfs given the
# connection dial(1) made: it finds the one under it to hang up.  These run beside the rest: they are waits.
#
# Skips (exit 77) when there is no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

rc=0
mkdir -p "$ROOT/tmp"
mute() {	# mode, first of five ports
	D=$ROOT/tmp/vacfsmute$1
	rm -rf "$D"; mkdir -p "$D/src/d1/d2"
	echo hello > "$D/src/a"; echo deep > "$D/src/d1/d2/f"; echo x > "$D/src/d1/g"
	: > "$D/data"; : > "$D/index"
	python3 -I "$ROOT/tests/host/venti/mute.py" $(($2+2)) $2 > "$D/all" 2>&1 & a=$!
	python3 -I "$ROOT/tests/host/venti/mute.py" $(($2+3)) $2 5 > "$D/some" 2>&1 & b=$!
	python3 -I "$ROOT/tests/host/venti/mute.py" -t $(($2+4)) $2 5 > "$D/drip" 2>&1 & d=$!
	i=0; while [ "$(cat "$D/all" "$D/some" "$D/drip" | grep -c ready)" != 3 ] && [ $i -lt 100 ]; do sleep .2; i=$((i+1)); done
	with_timeout 150 "$EMU" -c$1 -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/mute.sh /tmp/vacfsmute$1 $2 $(($2+2)) $(($2+3)) $(($2+4)) $(($2+5)); echo halt > /dev/sysctl" > "$D/out" 2>&1 < /dev/null
	kill $a $b $d 2>/dev/null; wait $a $b $d 2>/dev/null
	for k in all some drip auth; do
		if awk -v k=$k '$1 == k && $2 >= 55 && $2 <= 110 && /no answer in 60 seconds/ {ok = 1} END {exit !ok}' "$D/out"; then
			echo "PASS: -c$1: a store that stops answering is hung up on ($k)"
		else echo "FAIL: -c$1: a store that stops answering ($k):"; cat "$D/out"; fi
	done
	if grep -qE '^idle [0-9]+ *$' "$D/out"; then echo "PASS: -c$1: a good store asked for nothing for longer than that still serves"
	else echo "FAIL: -c$1: a good store left idle:"; cat "$D/out"; fi
	rm -rf "$D"
}
if command -v python3 > /dev/null; then
	mute 1 17410 > "$ROOT/tmp/vacfsmute1.said" & m1=$!
	mute 0 17420 > "$ROOT/tmp/vacfsmute0.said" & m0=$!
fi
for c in 1 0; do
	D=$ROOT/tmp/vacfsgone$c
	rm -rf "$D"
	mkdir -p "$D/src/d1/d2"
	echo hello > "$D/src/a"; echo deep > "$D/src/d1/d2/f"; echo x > "$D/src/d1/g"
	: > "$D/data"; : > "$D/index"
	out=$(with_timeout 90 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/gone.sh /tmp/vacfsgone$c; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q "^up .*src/a .*src/d1"; then
		echo "PASS: -c$c: the tree served while venti is up"
	else
		echo "FAIL: -c$c: not served while venti is up:"; echo "$out"; rc=1; continue
	fi
	n=$(echo "$out" | grep -c '^returned ')
	errs=$(echo "$out" | grep '^returned ' | grep -cE ' err .*(eof reading message|write failed|Connection reset)')
	if [ "$n" = 3 ] && [ "$errs" = 3 ]; then
		echo "PASS: -c$c: a listing, a read and a deeper listing each fail with the venti client's error, none waiting"
	else
		echo "FAIL: -c$c: after venti went ($n of 3 returned, $errs with errors):"; echo "$out" | grep '^returned'; rc=1
	fi
	# the mount's root, listed before venti went: whole or an error, not an
	# empty directory (styxservers dropped a navigator's error)
	if echo "$out" | grep -qE '^root (.*/mnt/src err *$| *err .*(eof reading message|write failed|Connection reset))'; then
		echo "PASS: -c$c: the root, listed again with venti gone, is whole or an error, not an empty directory"
	else
		echo "FAIL: -c$c: the root listed with venti gone:"; echo "$out" | grep '^root'; rc=1
	fi
	rm -rf "$D"

	command -v python3 > /dev/null || { echo "SKIP: -c$c: no python3"; continue; }
	mkdir -p "$D/src/many"; long=$(printf %200s '' | tr ' ' n)	# more than one block of a directory, and one reply
	for i in 1 2 3; do mkdir -p "$D/src/d$i/e"; echo $i > "$D/src/d$i/f"; echo $i > "$D/src/d$i/e/g"; done
	i=0; while [ $i -lt 35 ]; do echo $i > "$D/src/many/$long$i"; i=$((i+1)); done
	: > "$D/data"; : > "$D/index"
	python3 -I "$ROOT/tests/host/venti/emptyerr.py" 17397 17398 > "$D/liar" 2>&1 & liar=$!
	with_timeout 120 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/silent.sh /tmp/vacfsgone$c 17398 17397; echo halt > /dev/sysctl" > "$D/out" 2>&1 < /dev/null
	kill $liar 2>/dev/null; wait $liar 2>/dev/null
	if grep -q '^want 41$' "$D/out" && ! grep -q CUT "$D/out" && grep -q ' said ' "$D/out" && grep -q ' whole$' "$D/out"; then
		echo "PASS: -c$c: a read refused with an error of no text is an error, never a tree with something cut out"
	else
		echo "FAIL: -c$c: a read refused with an error of no text:"; grep -v ' whole$' "$D/out" | cut -c1-200; rc=1
	fi
	rm -rf "$D"
done
if [ -n "$m1" ]; then
	wait $m1 $m0
	cat "$ROOT/tmp/vacfsmute1.said" "$ROOT/tmp/vacfsmute0.said"
	[ "$(cat "$ROOT"/tmp/vacfsmute[10].said | grep -c '^PASS')" = 10 ] || rc=1
	rm -f "$ROOT/tmp/vacfsmute1.said" "$ROOT/tmp/vacfsmute0.said"
fi
exit $rc
