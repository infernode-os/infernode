#!/bin/bash
#
# tests/host/kfs_diskerror_test.sh
#
# disk/kfs whose disk refuses a write hangs up on its mount, so that what
# uses the file system is told.  It left its process broken with the mount
# open, and every program using the file system waited for ever.
# The disk is a file, and no file may be written past 1M.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/kfsdisk.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
N=t$$
rc=0
check() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2: $3"; rc=1; fi; }

mkdir "$D/m"
head -c 3000000 /dev/zero > "$D/disk"
head -c 900000 /dev/zero > "$D/big"
cat > "$D/make.sh" <<E2
load std
cd $T
mount -c {disk/kfs -r -n $N disk} m
echo keep > m/keep
disk/kfscmd -n $N sync
unmount m
echo halt > '#c/sysctl'
E2
cat > "$D/fill.sh" <<E2
load std
cd $T
mount -c {disk/kfs -n $N disk} m
cat m/keep
if {cp big m/one; cp big m/two; cp big m/three} {echo filled} {echo not filled}
if {cat m/keep} {echo still served} {echo hung up}
echo finished
echo halt > '#c/sysctl'
E2
with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/make.sh" < /dev/null > "$D/make.out" 2>&1
(trap '' XFSZ; ulimit -f 1024
	with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/fill.sh" < /dev/null 2>&1) > "$D/fill.out"
grep -q '^keep' "$D/fill.out"; check $? "the file system is served" "$(cat "$D/make.out" "$D/fill.out")"
grep -q 'kfs: panic: error writing block' "$D/fill.out"; check $? "the disk refuses a write" "$(tail -3 "$D/fill.out")"
grep -q '^not filled' "$D/fill.out"; check $? "the program writing is told" "$(tail -3 "$D/fill.out")"
grep -q '^hung up' "$D/fill.out" && grep -q '^finished' "$D/fill.out"; check $? "and so is the next" "$(tail -3 "$D/fill.out")"
(trap '' XFSZ; ulimit -f 0
	with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/make.sh" < /dev/null 2>&1) | cat > "$D/start.out"
grep -q "kfs: panic: can't ream disk" "$D/start.out" && grep -q 'mount failed' "$D/start.out"; check $? "a disk that refuses the first write fails the mount" "$(tail -3 "$D/start.out")"
[ $rc = 0 ] && echo "PASS: kfs_diskerror_test"
exit $rc
