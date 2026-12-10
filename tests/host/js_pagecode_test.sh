#!/bin/sh
#
# js_pagecode_test.sh — a page's scripts' code kept for the session's
# later pages (Js->Pagecode, appl/lib/js/jspagecode.b).  Two pages
# include one script (tests/js/pages/pagecode/lib.js, long enough that
# its functions are compiled when first called) and import one module,
# and call different functions of the script.  Loaded a, b, a in one
# session with /env/jspagecode 2, which has each realm number its atoms
# apart from the realm before and compare every function it takes with
# its own compile of it:
#
#   - each page's title is what its scripts computed;
#   - b takes the script and the module and parses neither, takes the
#     functions a called, and compiles for itself the ones only it calls;
#   - a, again, takes those too and compiles none;
#   - no kept function differs from the realm's own compile, and none
#     was refused;
#   - with /env/jspagecode 0 nothing is kept and the titles are the same.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "js_pagecode_test: SKIP (no emu)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "js_pagecode_test: SKIP (tests not built)"; exit 77; }

P=file:///tests/js/pages/pagecode
session() {
	SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
		"jstime=0; jspagecode=$1; /dis/tests/js/jspage.dis -w 1500 $P/a.html $P/b.html $P/a.html; echo halt > '#c/sysctl'" 2>&1
}
fail=0
bad() { echo "FAIL: $*"; fail=1; }

A='DONE 60025 Shape:3,Square:4,Odd:4 50 42 mod.js 2 8'
B='DONE 819240 0-1-4-9 a=1&trueaab 80 42 mod.js 2 8'
titles() {
	t1=$(echo "$1" | sed -n 's/^title: //p' | sed -n 1p)
	t2=$(echo "$1" | sed -n 's/^title: //p' | sed -n 2p)
	t3=$(echo "$1" | sed -n 's/^title: //p' | sed -n 3p)
	[ "$t1" = "$A" ] || bad "$2: the first page's title '$t1', not '$A'"
	[ "$t2" = "$B" ] || bad "$2: the second page's title '$t2', not '$B'"
	[ "$t3" = "$A" ] || bad "$2: the third page's title '$t3', not '$A'"
}
# the last report of the n'th page loaded: "scripts functions compiled-here not-kept"
kept() {
	echo "$1" | awk -v want="$2" '
		/^title: / { n++ }
		/kept code:/ && n == want { l = $0 }
		END {
			if(match(l, /kept code: [0-9]+ scripts and [0-9]+ functions taken, [0-9]+ functions compiled here in [0-9]+ ms, [0-9]+ not kept/)) {
				split(substr(l, RSTART, RLENGTH), f, " ")
				print f[3], f[6], f[9], f[16]
			}
		}'
}

out=$(session 2)
titles "$out" "kept and compared"
if echo "$out" | grep -q 'differs from this realm\|does not compile it'; then
	bad "kept code that is not what the realm compiles"
	echo "$out" | grep 'kept code of' | sed 's/^/    /' | head -5
fi
if echo "$out" | grep -q 'not kept:'; then
	bad "code refused"
	echo "$out" | grep 'not kept:' | sed 's/^/    /' | head -5
fi
set -- $(kept "$out" 1); a1s=${1:-x}; a1f=${2:-x}
set -- $(kept "$out" 2); bs=${1:-x}; bf=${2:-x}; bm=${3:-x}; bn=${4:-x}
set -- $(kept "$out" 3); as=${1:-x}; af=${2:-x}; am=${3:-x}; an=${4:-x}
[ "$a1s" = 0 ] && [ "$a1f" = 0 ] || bad "the first page took $a1s scripts and $a1f functions from an empty table"
[ "$bs" = 2 ] || bad "the second page took $bs scripts, not the script and the module"
[ "$bf" != x ] && [ "$bf" -ge 10 ] || bad "the second page took $bf functions, not the ones the first called"
[ "$bm" != x ] && [ "$bm" -ge 60 ] || bad "the second page compiled $bm functions for itself, not the 70 only it calls"
[ "$as" = 2 ] || bad "the third page took $as scripts, not 2"
[ "$af" != x ] && [ "$af" -ge 50 ] || bad "the third page took $af functions, not what the first compiled"
[ "$am" = 0 ] || bad "the third page compiled $am functions the first had kept"
[ "$bn" = 0 ] && [ "$an" = 0 ] || bad "code not kept: $bn, $an"

off=$(session 0)
titles "$off" "nothing kept"
if echo "$off" | grep -q 'kept code:'; then
	bad "/env/jspagecode 0 kept code all the same"
fi

if [ $fail = 0 ]; then
	echo "PASS: a script and a module kept: the second page took 2 scripts and $bf functions and compiled $bm, the third took $af and compiled none"
	exit 0
fi
[ -n "$t1" ] || echo "$out" | tail -20 | sed 's/^/    /'
exit 1
