#!/bin/sh
# one.sh TEST [MARGIN]: render one test and its reference at full size;
# print PASS or FAIL and the box they differ in, and write
# tmp/grind/one.png: test | reference | difference, cropped to it.
# The pictures themselves are tmp/one/png/0-0.png (test), 0-1.png (ref).
. "$(dirname "$0")/env.sh"
rm -rf tmp/one
WPTFULL=1 python3 tools/ref/wptrun.py -j 1 --keep 5 -o tmp/one "$W" "$1" > /dev/null 2>&1
cat tmp/one/results.txt
python3 tests/charon/grind/show.py tmp/one "$1" "$G/one.png" ${2:-20}
