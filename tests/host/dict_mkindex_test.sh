#!/bin/bash
#
# tests/host/dict_mkindex_test.sh
#
# dict/mkindex of a Wikipedia file cut off inside a title, as a download
# that stopped is: the entries before it are indexed and it ends (it read
# the end of the file for ever, into a title that grew until memory was
# gone).  And of a whole one: each title at its offset.
#
# Skips (exit 77) when there is no emulator.
#
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
mkdir -p "$ROOT/tmp"
D=$(mktemp -d "$ROOT/tmp/mkindex.XXXXXX")
trap 'rm -rf "$D"' EXIT
T=/tmp/${D##*/}
rc=0
try() {	# what, the file, the index wanted
	printf "$2" > "$D/wikipedia"
	got=$(with_timeout 15 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "bind $T /lib/dict
dict/mkindex -d wp > $T/index
echo END
echo halt > '#c/sysctl'" </dev/null 2>&1 | grep '^END$')
	if [ "$got" = END ] && [ "$(cat "$D/index")" = "$(printf "$3")" ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1: ended: ${got:-no}; index: $(head -c 200 "$D/index")"
		rc=1
	fi
}
try "a whole file" '<page><title>One</title></page>\n<page><title>Two</title></page>\n' '6\tOne\n38\tTwo\n'
try "a file cut off in a title" '<page><title>One</title></page>\n<page><title>Tw' '6\tOne\n'
[ $rc = 0 ] && echo "PASS: dict_mkindex_test"
exit $rc
