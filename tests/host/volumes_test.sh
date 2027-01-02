#!/bin/sh
#
# volumes_test.sh — volumes(8), lib/sh/volumes: the encrypted volumes a
# machine opens, a list in $home/lib/volumes and what opens them, driven
# by tests/volumes/drive.sh under -c1 and -c0:
#
#  - new makes a volume of an empty device (gefs on it, or raw), prints
#    its two recovery keys and lists it; refused for a device listed
#    already, one that holds something, a directory taken, a file
#    system that is neither; add refused for what is no volume;
#  - open with no option opens only the volumes whose key factotum
#    keeps, and says which stay locked; -r opens one by a recovery key,
#    a wrong one refused; an unlisted device refused;
#  - a file written there is gone from the directory when the volume is
#    locked, back when it is opened by the kept key (the login's own
#    line), and is not in clear on the device;
#  - a raw volume gives its data file; rm stops listing one and add
#    lists it again;
#  - the login (lib/sh/session) runs it, in its own name space.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/disk/crypt.dis dis/disk/gefs.dis dis/auth/factotum.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
cd "$ROOT"
failed=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failed=1; }

modes="${1:-1 0}"
for m in $modes; do
	T=tmp/volumes_test.$$.$m
	D="$ROOT/$T"
	rm -rf "$D"; mkdir -p "$D"
	LOG="$D/log"
	truncate -s 200M "$D/a.img" "$D/c.img"
	truncate -s 8M "$D/b.img"
	truncate -s 8M "$D/used"; printf 'something kept here' | dd of="$D/used" conv=notrunc 2>/dev/null
	with_timeout 150 "$EMU" -c$m -r"$ROOT" /dis/sh.dis -c "bind -c /$T /tmp; sh /tests/volumes/drive.sh" </dev/null >"$LOG" 2>&1 || true
	want() { if grep -q "$2" "$LOG"; then pass "-c$m: $1"; else fail "-c$m: $1 (wanted: $2)"; fi; }
	wantnot() { if grep -q "$2" "$LOG"; then fail "-c$m: $1 (found: $2)"; else pass "-c$m: $1"; fi; }
	want "the driver finished" '^done$'
	want "no volumes at first" '^list0 0$'
	want "new: a volume made, two recovery keys printed" '^new  keys 2$'
	want "listed, locked, with gefs" '^list1 /tmp/a.img /tmp/ma gefs locked notkept$'
	want "a raw one listed" '^list1 /tmp/b.img /tmp/mb raw locked notkept$'
	want "a device listed already refused" '^again volumes: /tmp/a.img is listed already'
	want "a device that holds something refused" '^used .*not empty'
	want "a directory taken refused" '^samedir volumes: /tmp/ma is the directory of /tmp/a.img'
	want "add of what is no volume refused" '^notvol volumes: /tmp/c.img is not a volume'
	want "a file system that is neither refused" '^badfs volumes: the file system is gefs or raw'
	want "open of an unlisted device refused" '^unlisted volumes: /nowhere is not listed'
	want "with nobody there, a volume whose key is not kept stays locked" '^unattended /tmp/a.img locked: its key is not kept$'
	want "a wrong recovery key refused" '^badkey .*recovery key'
	want "opened by a recovery key" '^byrecovery /tmp/a.img opened at /tmp/ma$'
	want "listed open" '^list2 /tmp/a.img /tmp/ma gefs open notkept$'
	want "open again says so" '^already /tmp/a.img open at /tmp/ma$'
	want "locked" '^lock /tmp/a.img locked$'
	wantnot "its file gone from the directory when locked" 'STILL THERE'
	want "locking a locked one says so" '^lock2 /tmp/a.img is not open$'
	want "the login line opens the kept one" '^boot: volumes: /tmp/a.img opened at /tmp/ma$'
	want "and a kept raw one, its reader not left waiting" '^boot: volumes: /tmp/b.img opened at /tmp/mb$'
	want "which is locked again" '^rawkeptlock /tmp/b.img locked$'
	want "the file is back" '^file kept on an encrypted volume$'
	want "listed kept" '^list3 /tmp/a.img /tmp/ma gefs open kept$'
	want "the raw volume opened by its second recovery key" '^raw /tmp/b.img opened at /tmp/mb$'
	want "a raw volume opened by a password (open -p)" '^rawpw /tmp/b.img opened at /tmp/mb$'
	want "and not by another" '^rawpwbad .*that password opens none'
	want "a gefs volume opened by a password" '^gefspw /tmp/a.img opened at /tmp/ma$'
	want "its data file" '^rawfile --rw------- .*/tmp/mb/data$'
	want "and locked" '^rawlock /tmp/b.img locked$'
	want "rm of one no longer listed refused" '^rmagain volumes: /tmp/b.img is not listed'
	wantnot "rm stops listing it" '^list4 /tmp/b.img'
	want "the other still listed" '^list4 /tmp/a.img'
	want "add lists a volume again" '^list5 /tmp/b.img /tmp/mb raw locked notkept$'
	want "the login says a volume with a security key's slot waits for it" '^login /tmp/c.img waits for its security key$'
	want "and it is opened when the key is touched" '^list6 /tmp/c.img /tmp/mc gefs open notkept$'
	want "an unknown verb is usage" '^usage usage: volumes'
	if grep -q -a 'kept on an encrypted volume' "$D/a.img"; then fail "-c$m: the file is in clear on the device"; else pass "-c$m: the file is not in clear on the device"; fi
	if [ "$failed" = 0 ]; then rm -rf "$D"; else echo "--- $LOG"; sed -n 1,80p "$LOG"; fi
done
if grep -q 'sh -n /lib/sh/volumes login' lib/sh/session; then pass "the login opens the kept volumes in its own name space"; else fail "lib/sh/session does not run volumes login with sh -n"; fi
exit $failed
