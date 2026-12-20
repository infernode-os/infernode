#!/bin/sh
#
# mountflags_test.sh -- every copy of the mount flags (each platform's
# include/lib9.h, os/port/lib.h, include/kern.h) against module/sys.m,
# and each MMASK the OR of them all. The rules and the reason are in
# tools/mountflags.py. Then the checker itself, on scratch copies of two
# of the tree's headers with the masks the tree has had (0x17 in the
# native kernel's, which refused every read-only bind; 0x0f in
# Solaris's) and one with MREADONLY taken out: each must fail, naming
# the file and line.
#
cd "$(dirname "$0")/../.." || exit 1
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; echo "Passed: 0  Failed: 0  Skipped: 1"; exit 0; }

pass=0
fail=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

out=$(ROOT=. python3 tools/mountflags.py --check)
rc=$?
echo "$out"
if [ $rc -eq 0 ]; then
	pass=$((pass+1))
else
	fail=$((fail+$(echo "$out" | grep -c '^FAIL')))
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/mountflags.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT INT TERM

# scratch DIR: a root with sys.m and two of the tree's headers
scratch() {
	mkdir -p "$1/module" "$1/os/port" "$1/Linux/arm64/include" &&
	cp module/sys.m "$1/module/" &&
	cp os/port/lib.h "$1/os/port/" &&
	cp Linux/arm64/include/lib9.h "$1/Linux/arm64/include/"
}
# lineno FILE NAME: the line that defines NAME
lineno() { grep -n "^#define[[:space:]]*$2[[:space:]]" "$1" | head -1 | cut -d: -f1; }
# setdef FILE NAME VALUE
setdef() {
	sed "s/^\(#define[[:space:]]*$2[[:space:]]\{1,\}\)[0-9a-fx]*/\1$3/" "$1" >"$1.new" && mv "$1.new" "$1"
}
# refused DIR WHAT PATTERN: the checker fails on DIR with a line matching PATTERN
refused() {
	o=$(ROOT="$1" python3 tools/mountflags.py --check)
	r=$?
	if [ $r -eq 1 ] && echo "$o" | grep -q "^FAIL: $3"; then
		ok "$2: $(echo "$o" | grep "^FAIL: $3" | head -1 | sed 's/^FAIL: //')"
	else
		bad "$2: wanted exit 1 and a line matching '$3'; exit $r:"
		echo "$o" | sed 's/^/    /'
	fi
}

# the copies as they are in the tree pass
scratch "$T/good"
o=$(ROOT="$T/good" python3 tools/mountflags.py --check)
if [ $? -eq 0 ] && echo "$o" | grep -q "^PASS: 2 copies"; then
	ok "two headers copied as they are: $o"
else
	bad "two headers copied as they are: $o"
fi

# the native kernel's old mask
scratch "$T/k17"
setdef "$T/k17/os/port/lib.h" MMASK 0x0017
refused "$T/k17" "os/port/lib.h with MMASK 0x17" \
	"os/port/lib.h:$(lineno "$T/k17/os/port/lib.h" MMASK): MMASK is 0x17, not 0x1f: it leaves out MREADONLY"
[ "$(ROOT="$T/k17" python3 tools/mountflags.py --check | grep -c '^FAIL')" = 1 ] ||
	bad "os/port/lib.h with MMASK 0x17: the unchanged header beside it was failed too"

# Solaris's
scratch "$T/s0f"
setdef "$T/s0f/Linux/arm64/include/lib9.h" MMASK 0x000f
refused "$T/s0f" "lib9.h with MMASK 0x0f" \
	"Linux/arm64/include/lib9.h:$(lineno "$T/s0f/Linux/arm64/include/lib9.h" MMASK): MMASK is 0xf, not 0x1f: it leaves out MCACHE"

# a mask with MREADONLY in it and no MREADONLY to name it
scratch "$T/noro"
l=$(lineno "$T/noro/os/port/lib.h" MORDER)	# the first of them
grep -v "^#define[[:space:]]*MREADONLY[[:space:]]" "$T/noro/os/port/lib.h" >"$T/noro/lib.h.new" &&
	mv "$T/noro/lib.h.new" "$T/noro/os/port/lib.h"
refused "$T/noro" "os/port/lib.h with no MREADONLY" "os/port/lib.h:$l: defines .* and not MREADONLY"

# a flag with another value
scratch "$T/val"
setdef "$T/val/Linux/arm64/include/lib9.h" MCREATE 0x0008
refused "$T/val" "lib9.h with MCREATE 0x8" \
	"Linux/arm64/include/lib9.h:$(lineno "$T/val/Linux/arm64/include/lib9.h" MCREATE): MCREATE is 0x8, and module/sys.m's Sys->MCREATE is 0x4"

echo ""
echo "Passed: $pass  Failed: $fail  Skipped: 0"
[ $fail -eq 0 ]
