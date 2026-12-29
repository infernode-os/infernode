#!/bin/bash
#
# tests/host/kfs_diskerror_test.sh
#
# disk/kfs whose disk refuses a write hangs up on its mount, so that what
# uses the file system is told.  It left its process broken with the mount
# open, and every program using the file system waited for ever.
# The disk is a file, and no file may be written past 1M.
# A block it cannot read is an error too, not a hole or a directory's end.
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

# A disk with its end gone: the blocks there cannot be read.  A file's
# were given as zeros, and a directory's taken for its end, so that one
# with files in it was removed.
head -c 3000000 /dev/zero > "$D/disk"
head -c 100000 /dev/urandom > "$D/some"
cat > "$D/make2.sh" <<E2
load std
cd $T
mount -c {disk/kfs -r -n $N disk} m
cp some m/some; mkdir m/dir; echo keep > m/dir/keep
disk/kfscmd -n $N sync
unmount m
echo halt > '#c/sysctl'
E2
cat > "$D/read.sh" <<E2
load std
cd $T
mount -c {disk/kfs -P -W -n $N cut} m
if {cat m/some > got} {echo read} {echo not read}
if {ls m/dir} {echo listed} {echo not listed}
if {rm m/dir} {echo removed} {echo not removed}
echo finished
echo halt > '#c/sysctl'
E2
with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/make2.sh" < /dev/null > "$D/make.out" 2>&1
head -c 80000 "$D/disk" > "$D/cut"
with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/read.sh" < /dev/null > "$D/read.out" 2>&1
grep -q '^finished' "$D/read.out"; check $? "a disk with its end gone is served" "$(cat "$D/make.out" "$D/read.out")"
grep -q '^not read' "$D/read.out"; check $? "a file that cannot be read is an error" "$(cat "$D/read.out")"
grep -q '^not listed' "$D/read.out"; check $? "and a directory that cannot" "$(cat "$D/read.out")"
grep -q '^not removed' "$D/read.out"; check $? "which is not removed as an empty one" "$(cat "$D/read.out")"

# Addresses and names that are not what they should be.  An address less
# than nothing, and a name that is no UTF-8 at a check, ended kfs with
# "array bounds error"; it waited for itself at a block of addresses that
# held its own.  Its mount was left open, so all that used it waited.
head -c 3000000 /dev/zero > "$D/disk"
head -c 100000 /dev/urandom > "$D/some"
cat > "$D/make3.sh" <<E2
load std
cd $T
mount -c {disk/kfs -r -n $N disk} m
cp some m/negative; cp some m/noname; cp some m/itself; cp some m/keep
disk/kfscmd -n $N sync
unmount m
echo halt > '#c/sysctl'
E2
cat > "$D/bad.sh" <<E2
load std
cd $T
fn try {n=\$1; if {sh -c \$2 >[2] /dev/null > /dev/null} {echo \$n ok} {echo \$n failed}}
disk=\$1
mount -c {disk/kfs -P -W -n $N \$disk} m
try first 'cp some m/first'
try negative 'cat m/negative'
try check 'disk/kfscmd -n $N ''check q'''
try itself 'rm m/itself'
try write 'cp some m/new'
try keep 'cmp some m/keep'
echo finished
echo halt > '#c/sysctl'
E2
with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/make3.sh" < /dev/null > "$D/make.out" 2>&1
python3 - "$D" <<'E3'
import struct, sys
d = sys.argv[1]
b = bytearray(open(d+"/disk", "rb").read())
at = lambda name: b.index(name.encode() + bytes(28-len(name)))	# its directory entry
get = lambda o: struct.unpack_from("<i", b, o)[0]
free = bytearray(b)
struct.pack_into("<i", b, at("negative")+48, -5)	# its first block
i = get(at("itself")+72)				# its block of addresses
struct.pack_into("<i", b, i*1024+40, i)
o = at("noname")
b[o:o+27] = b"\xff"*27
open(d+"/bad", "wb").write(b)
struct.pack_into("<i", free, 1024+32+4*get(1024+32), -5)	# the next free block
open(d+"/badfree", "wb").write(free)
E3
for i in bad badfree; do
	with_timeout 20 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "$T/bad.sh" $i < /dev/null > "$D/$i.out" 2>&1
	grep -q '^finished' "$D/$i.out" && grep -q '^keep ok' "$D/$i.out"; check $? "$i: a damaged disk is still served" "$(cat "$D/make.out" "$D/$i.out")"
done
grep -q '^negative failed' "$D/bad.out"; check $? "a file whose block is less than nothing is an error" "$(cat "$D/bad.out")"
grep -q '^check ok' "$D/bad.out"; check $? "a check goes past a name that is none" "$(cat "$D/bad.out")"
grep -q '^itself ok' "$D/bad.out"; check $? "a file that is part of itself is removed" "$(cat "$D/bad.out")"
grep -q '^write ok' "$D/bad.out"; check $? "and another written" "$(cat "$D/bad.out")"
grep -q '^first ok' "$D/bad.out" && grep -q '^first failed' "$D/badfree.out"; check $? "nothing is written at an address the free list cannot have" "$(cat "$D/badfree.out")"
[ $rc = 0 ] && echo "PASS: kfs_diskerror_test"
exit $rc
