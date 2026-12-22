#!/bin/sh
# sheet.sh OUT.png TESTS: one.sh on each test, and one picture of them all:
# a row each, test | reference | difference, cropped to where they differ.
# W as for one.sh.
. "$(dirname "$0")/env.sh"
export W
o=$1; shift
rm -rf "$G/sheet"; mkdir -p "$G/sheet"
i=100; fs=
for t; do
	rm -f "$G/one.png"
	sh tests/charon/grind/one.sh "$t" 1 | sed -n 1p
	f=$G/sheet/$i-$(basename "$t").png
	[ -f "$G/one.png" ] && cp "$G/one.png" "$f" && fs="$fs $f"
	i=$((i+1))
done
python3 tests/charon/grind/sheet.py "$o" $fs
