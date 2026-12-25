#!/bin/sh
# A table edited with too little memory to set it again
# (tests/inferno/xenith_tablemem_test.sh, run inside a headless Xenith
# whose emulator has a small heap): said, and nothing frozen or lost.
. "$(dirname "$0")/common.sh"
. "$(dirname "$0")/xenith_inside.sh"
cd "$ROOT"
mkdir -p tmp
F=tmp/xenith_tablemem.tsv
trap 'rm -f "$F"' EXIT
awk 'BEGIN {
	print "id\tname\tnote"
	for(i = 0; i < 120000; i++) print i "\tsome name\ta note"
}' > "$F"
XENITH_INSIDE_EMU="-c1 -pheap=${TABLEMEM_HEAP:-40m}" \
XENITH_INSIDE_TIMEOUT=${XENITH_INSIDE_TIMEOUT:-110} \
xenith_inside xenith_tablemem /tests/inferno/xenith_tablemem_test.sh
