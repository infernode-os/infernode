#!/bin/sh
#
# tests/host/venti_roundtrip_test.sh
#
# Venti with SHA-384 scores, end to end through the real programs: a
# tree written to ventisrv by vacput has a vac: score of 96 hex digits,
# vacget gives back every file byte for byte, and vacfs serves the same
# bytes, and lists every file of a directory of 500.  Then one byte of a stored block is changed on disk and the
# server started again: the block is refused, never served
# (ventisrv checks what it reads, and the client checks what it is
# given: tests/venti_verify_test.b).  Under -c1 and -c0.
#
# Files of lengths round each place where a pointer block of 512 bytes (10
# scores) fills, one and two deep, and one of 8192 (170), come back
# whole: vacput kept only the last block of a file with one block more
# than fill its pointer blocks, and said it had stored it.  With -p a
# directory not to be written in is filled first (vacget stopped at it).
# A block size too small for venti is refused (an array bounds error).
#
# A store that fills up at any point of a backup is reported (vacput
# crashed if it was near the end).
#
# Skips (exit 77) when there is no emulator.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }

TIMEOUT=${TIMEOUT:-120}
rc=0
for c in 1 0; do
	D=$ROOT/tmp/ventirt$c
	rm -rf "$D"
	mkdir -p "$D/src/sub"
	echo hello > "$D/src/a"
	head -c 300000 /dev/urandom > "$D/src/sub/big"
	mkdir -p "$D/src/many"; for i in $(seq 1 500); do echo $i > "$D/src/many/file-with-a-longish-name-$i"; done
	: > "$D/data"; : > "$D/index"
	run() {
		with_timeout "$TIMEOUT" "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "sh /tests/venti/roundtrip.sh /tmp/ventirt$c $1; echo halt > /dev/sysctl" 2>&1 < /dev/null
	}
	out=$(run put)
	score=$(echo "$out" | sed -n 's/^score vac://p')
	if [ ${#score} -eq 96 ]; then
		echo "PASS: -c$c: vacput's score is SHA-384 (96 hex digits)"
	else
		echo "FAIL: -c$c: vacput's score: '$score'"; echo "$out" | head; rc=1; continue
	fi
	out=$(run get)
	if echo "$out" | grep -q '^vacget ok' && diff -r "$D/src" "$D/out/src" >/dev/null; then
		echo "PASS: -c$c: vacget gives back the tree byte for byte"
	else
		echo "FAIL: -c$c: vacget:"; echo "$out"; cat "$D/vacget.err" 2>/dev/null; rc=1
	fi
	if echo "$out" | grep -q '^vacfs lists 500$'; then
		echo "PASS: -c$c: vacfs lists all 500 files of a directory (one at each reply's end was lost)"
	else
		echo "FAIL: -c$c: vacfs's listing of 500:"; echo "$out" | grep 'lists'; rc=1
	fi
	if echo "$out" | grep -q '^vacfs same'; then
		echo "PASS: -c$c: vacfs serves the same bytes"
	else
		echo "FAIL: -c$c: vacfs:"; echo "$out" | grep vacfs; cat "$D/vacfs.err" 2>/dev/null; rc=1
	fi

	# change one byte of the large file's data in the store
	python3 - "$D/data" "$D/src/sub/big" <<'PY'
import sys
data = bytearray(open(sys.argv[1], 'rb').read())
needle = open(sys.argv[2], 'rb').read()[1000:1032]
i = data.find(needle)
if i < 0:
    sys.exit("block not found in the store (compressed?)")
data[i + 5] ^= 0xff
open(sys.argv[1], 'wb').write(data)
PY
	rm -rf "$D/out" "$D/mnt"
	out=$(run get)
	if echo "$out" | grep -q '^vacget failed' && ! cmp -s "$D/src/sub/big" "$D/out/src/sub/big" 2>/dev/null; then
		echo "PASS: -c$c: a block changed in the store is refused, not served"
	else
		echo "FAIL: -c$c: a changed block:"; echo "$out"; rc=1
	fi

	python3 - "$D" <<'PY'
import os, random, sys
D = sys.argv[1] + '/512/'
random.seed(1)
os.makedirs(D + 'ro')
data = random.randbytes(341 * 8192)
def f(n):
	open(D + 'f%d' % n, 'wb').write(data[:n])
for k in [*range(23), *range(98, 103)]:
	f(k * 512)
f(10 * 512 + 1)
f(100 * 512 + 1)
D = sys.argv[1] + '/8192/'
os.makedirs(D + 'ro')
for n in (170 * 8192 - 1, 170 * 8192, 171 * 8192 - 1, 171 * 8192, 340 * 8192):
	f(n)
open(D + 'zeros', 'wb').write(bytes(100000))
for D in (sys.argv[1] + '/512/', D):
	open(D + 'ro/f', 'w').write('inside')
	os.chmod(D + 'ro/f', 0o444)
	os.chmod(D + 'ro', 0o555)
PY
	: > "$D/data"; : > "$D/index"
	out=$(run sizes)
	for b in 512 8192; do
		if echo "$out" | grep -q "^sizes $b ok" && diff -r "$D/$b" "$D/out$b/$b" >/dev/null; then
			echo "PASS: -c$c: files of lengths round a full pointer block back whole, blocks of $b"
		else
			echo "FAIL: -c$c: files by length, blocks of $b:"; echo "$out" | grep "^sizes $b"; cat "$D/vacget$b.err" 2>/dev/null; rc=1
		fi
		if [ "$(ls -ld "$D/out$b/$b/ro" 2>/dev/null | cut -c1-10)" = dr-xr-xr-x ]; then
			echo "PASS: -c$c: -p keeps a directory's mode"
		else
			echo "FAIL: -c$c: -p and a directory's mode"; rc=1
		fi
	done
	if echo "$out" | grep -q '^small bad block size'; then
		echo "PASS: -c$c: a block size too small refused"
	else
		echo "FAIL: -c$c: a block size of 56:"; echo "$out" | grep "small\|array"; rc=1
	fi
	out=$(run full)
	if [ "$(echo "$out" | grep -c '^full [0-9]* .*data file full$')" = 19 ]; then
		echo "PASS: -c$c: a store that fills up at any point of a backup is said"
	else
		echo "FAIL: -c$c: a store that fills up:"; echo "$out" | grep '^full' | grep -v 'file full$'; rc=1
	fi
	chmod u+w "$D/512/ro" "$D/8192/ro" "$D/out512/512/ro" "$D/out8192/8192/ro" 2>/dev/null
	rm -rf "$D"
done
exit $rc
