#!/bin/sh
#
# sam_large_test.sh — wm/sam's engine (tests/samprobe.b runs it, with no
# window) on large files: a file of 6MB is read (the buffer grew by each
# read and filled the heap with holes: "out of memory", the engine gone
# and the window with it); a substitution at 100000 lines is made in a
# few seconds (each copied the whole file: 25 s here); and a command
# too large for the heap is refused, the text as it was, still edited
# and saved (it ended the engine: every file's unsaved text lost).
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in lib/sam/samengine lib/sam/samrx tests/samprobe; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

T=tmp/sam_large_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
mkdir -p "$ROOT/$T"
cd "$ROOT"
lines() { awk "BEGIN { for(i = 0; i < $1; i++) print \"the quick brown fox\" }"; }
run() {
	with_timeout "$2" "$EMU" -c1 -pheap="$3" -r"$ROOT" /dis/sh.dis -c \
		"cd /$T; /tests/samprobe.dis $1.in $1.cmd > $1.txt; echo halt > '#c/sysctl'" \
		</dev/null >"$T/$1.log" 2>&1 || true
}

failed=0
bad() { echo "FAIL: $1"; cut -c1-200 "$T/$2.log" | tail -5; failed=1; }

lines 300000 >"$T/read.in"
printf '1s/the/THE/\n' >"$T/read.cmd"
run read 60 512m
if [ "$(wc -c <"$T/read.txt")" -eq 6000000 ] && [ "$(sed 1q "$T/read.txt")" = "THE quick brown fox" ]; then
	echo "PASS: a file of 6MB is read, edited and written"
else
	bad "a file of 6MB came back as $(wc -c <"$T/read.txt") bytes" read
fi

lines 100000 >"$T/subst.in"
printf ',s/fox/cat/g\n' >"$T/subst.cmd"
run subst 15 512m
if [ "$(grep -c '^the quick brown cat$' "$T/subst.txt")" = 100000 ]; then
	echo "PASS: 100000 substitutions in one command"
else
	bad "100000 substitutions were not made in 15 s" subst
fi

# the first is kept; the second needs far more than 100MB
lines 100000 >"$T/full.in"
printf '1s/the/THE/\n\001,s/./&&/g\n' >"$T/full.cmd"
run full 60 100m
if [ "$(wc -c <"$T/full.txt")" -eq 2000000 ] && [ "$(sed 1q "$T/full.txt")" = "THE quick brown fox" ] &&
   grep -q '?out of memory' "$T/full.log"; then
	echo "PASS: a command too large for the heap is refused, and the file saved after it"
else
	bad "after a command too large for the heap the file was not whole" full
fi
[ $failed = 0 ] || exit 1
echo "sam_large_test: PASS"
