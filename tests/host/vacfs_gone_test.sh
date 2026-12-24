#!/bin/sh
#
# tests/host/vacfs_gone_test.sh
#
# vacfs(4) when its venti server goes: a tree is mounted, ventisrv's
# whole group is killed (its connection closed), and then a directory
# never listed, a file never read and a directory below are asked for.
# Each fails with the venti client's error, none waiting for ever; and
# the root, listed once while venti was up, fails too when listed again:
# vacfs's BUGS entry ("directories appear empty") was styxservers
# dropping a navigator's error and ending the listing.  Under
# -c1 and -c0.
#
# vacfs does not dial its server again, and a server that stops
# answering without closing is waited for: nothing that must go on may
# run from it (docs/UPDATES.md: a release is copied to the disk first).
#
# Then a store that refuses one read, whichever it is, with an error of no text
# at all (tests/host/venti/emptyerr.py): a whole tree, or an error, and never a
# tree with files or directories cut out of it and nothing said.
#
# Skips (exit 77) when there is no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

rc=0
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
	errs=$(echo "$out" | grep '^returned ' | grep -cE ' err .*(eof reading message|write failed)')
	if [ "$n" = 3 ] && [ "$errs" = 3 ]; then
		echo "PASS: -c$c: a listing, a read and a deeper listing each fail with the venti client's error, none waiting"
	else
		echo "FAIL: -c$c: after venti went ($n of 3 returned, $errs with errors):"; echo "$out" | grep '^returned'; rc=1
	fi
	# the mount's root, listed before venti went: an error now, not an
	# empty directory (styxservers dropped a navigator's error)
	if echo "$out" | grep -qE '^root +err .*(eof reading message|write failed)'; then
		echo "PASS: -c$c: the root, listed again with venti gone, fails with the error, not an empty directory"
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
exit $rc
