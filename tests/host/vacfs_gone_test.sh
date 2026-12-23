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
done
exit $rc
