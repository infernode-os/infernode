#!/bin/sh
#
# The USB device's per-device view (os/port/devusb.c, #1437): "#u3" is
# device 3's endpoints and nothing else of the bus, so that a class
# driver's name space holds its device and no other.
#
# usbviewnb and epseen are extracted and run: the bus for no spec; a
# device number for digits alone; every other spec refused (a sign, a
# blank, letters, a number followed by anything, 0, a number past any
# device's); a view sees its device's uid and no other, the bus sees
# all. By the order of the source: the view is of the device that has
# the number at the attach, by a uid given once to each device under
# the endpoints' lock (numbers are used again: a view kept by a driver
# whose device had gone would have been of the next thing plugged in);
# an attach to a number no device has is refused; both listings leave
# out endpoints the view does not see; and the bus's own files (ctl,
# which lists and controls every device) are in the bus's view alone.
#
# No emulator needed.
#
ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
SRCFILE=${REFSRC:-$ROOT/os/port/devusb.c}
PASSED=0
FAILED=0
pass() { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED+1)); }

CC=$(command -v cc 2>/dev/null || command -v clang 2>/dev/null)
if [ -z "$CC" ]; then
	echo "SKIP: no C compiler"
	exit 0
fi
BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM

for fn in usbviewnb epseen; do
	if ! grep -q "^$fn(" "$SRCFILE"; then
		fail "devusb.c has no $fn: #u has no per-device view"
		echo "Passed: $PASSED  Failed: $FAILED"
		exit 1
	fi
	{ echo 'static int'; awk "/^$fn\\(/,/^}/" "$SRCFILE"; } >> "$BUILD/fns.inc"
done

cat > "$BUILD/t.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#define nil ((void*)0)
typedef unsigned long ulong;
#include "fns.inc"
static int bad;
static void want(char *spec, int v)
{
	int g = usbviewnb(spec);
	if(g != v){ printf("usbviewnb(\"%s\") = %d, want %d\n", spec ? spec : "(nil)", g, v); bad++; }
}
int main(void)
{
	int i, j;
	want(nil, 0); want("", 0);
	want("1", 1); want("3", 3); want("127", 127); want("65536", 65536);
	want("0", -1); want("-1", -1); want("+3", -1); want(" 3", -1); want("3 ", -1);
	want("3x", -1); want("x3", -1); want("3.0", -1); want("ep3.0", -1); want("0x3", -1);
	want("16777216", -1); want("99999999999999999999", -1); want("4294967299", -1);
	want("3/../4", -1); want("*", -1);
	for(i = 0; i < 200; i++)
		for(j = 1; j < 200; j++)
			if(epseen(i, j) != (i == 0 || i == j)){ printf("epseen(%d, %d)\n", i, j); bad++; }
	return bad != 0;
}
EOF
if $CC -w -o "$BUILD/t" -I"$BUILD" "$BUILD/t.c" 2> "$BUILD/cc.err" && "$BUILD/t" > "$BUILD/out" 2>&1; then
	pass "a spec is the bus or one device's number and nothing else; a view sees its own device's uid alone"
else
	fail "usbviewnb or epseen: $(cat "$BUILD/cc.err" "$BUILD/out" 2>/dev/null | head -5 | tr '\n' ' ')"
fi

# the view is of the device, by a uid given once under the lock
awk '/^newdev\(/,/^}/' "$SRCFILE" > "$BUILD/newdev.c"
lk=$(grep -n 'qlock(&epslck)' "$BUILD/newdev.c" | head -1 | cut -d: -f1)
ul=$(grep -n 'd->uid = devuid' "$BUILD/newdev.c" | head -1 | cut -d: -f1)
un=$(grep -n 'qunlock(&epslck)' "$BUILD/newdev.c" | tail -1 | cut -d: -f1)
if [ -n "$lk" ] && [ -n "$ul" ] && [ -n "$un" ] && [ "$lk" -lt "$ul" ] && [ "$ul" -lt "$un" ] &&
   grep -q '++devuid' "$BUILD/newdev.c"; then
	pass "each device is given a uid of its own, once, under the endpoints' lock"
else
	fail "newdev does not give a device its own uid under epslck: a number used again would carry an old view"
fi

awk '/^usbattach\(/,/^}/' "$SRCFILE" > "$BUILD/attach.c"
if grep -q 'usbviewnb(spec)' "$BUILD/attach.c" && grep -q 'error(Ebadspec)' "$BUILD/attach.c" &&
   grep -q 'devuidof(view)' "$BUILD/attach.c" && grep -q 'error("no such usb device")' "$BUILD/attach.c" &&
   grep -q 'c->dev = view' "$BUILD/attach.c"; then
	pass "an attach keeps the device's uid in the channel; a bad spec and a number no device has are refused"
else
	fail "usbattach does not turn its spec into a kept view of one device"
fi

# both listings filter, and the bus's files are the bus's alone
awk '/^usbgen\(/,/^}/' "$SRCFILE" > "$BUILD/gen.c"
n=$(grep -c 'epseen(c->dev, ep->dev->uid)' "$BUILD/gen.c")
ud=$(grep -n '^	Usbdir:' "$BUILD/gen.c" | cut -d: -f1)
g0=$(awk -v s="${ud:-0}" 'NR > s && /if\(c->dev == 0\)\{/ { print NR; exit }' "$BUILD/gen.c")
tb=$(awk -v s="${ud:-0}" 'NR > s && /dir = &usbdir\[s\]/ { print NR; exit }' "$BUILD/gen.c")
if [ "$n" -eq 2 ] && [ -n "$ud" ] && [ -n "$g0" ] && [ -n "$tb" ] && [ "$g0" -lt "$tb" ]; then
	pass "#u and #u/usb list only the endpoints the view sees, and usb/ctl only in the bus's view"
else
	fail "usbgen shows a view another device's endpoints, or the bus's ctl (filters: $n of 2)"
fi

echo "Passed: $PASSED  Failed: $FAILED"
[ "$FAILED" -eq 0 ]
