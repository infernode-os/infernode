#!/bin/sh
# /dev/cursor's write (os/port/devpointer.c, emu/port/devpointer.c): a
# cursor message is taken only if the bytes written are the bitmaps its
# header says, counted without wrapping.
#
# The header is the writer's: hotx[4] hoty[4] dx[4] dy[4], then dx/8 * dy
# bytes. Both kernels compared the bytes written with that product made
# in an int: dx = 8<<17 with dy = 1<<16 is 2^33, which is 0, so sixteen
# bytes and no bitmap passed, and the native frame buffer's drawcursor
# (os/fb/screen.c) then copied 32 rows from c->data + y*131072: the
# kernel's memory far past the write, painted as the cursor, or a fault.
# Negative sizes whose product was the count passed too; a hot spot near
# the largest int, added to the pointer's position, put the cursor's
# pixels outside the frame buffer; the hosted file asked for 8 bytes of
# header and read 16; the native one parsed into a Drawcursor every
# writer shared, with nothing held.
#
# cursorok is extracted from each kernel's source and run over the edges
# of an int for both sizes and both hot spots, with each count a wrapped
# product could equal: whatever it takes has sizes a cursor has, a count
# that is the bitmaps' in 64 bits, a hot spot no further than a cursor is
# wide, and every byte the frame buffer's drawcursor reads for it (the
# model below is its loop) is among those written. The values of the
# finding are refused by name. The rest is by the order of the source:
# the write asks cursorok before drawcursor, parses into a local, and
# calls drawcursor under a lock with a handler that lets it go; the frame
# buffer leaves a cursor wholly past the far edges undrawn.
#
# No emulator needed.

ROOT=${ROOT:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
OS=$ROOT/os/port/devpointer.c
EMU=$ROOT/emu/port/devpointer.c
FB=$ROOT/os/fb/screen.c
PASSED=0
FAILED=0

pass() { echo "PASS: $1"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED+1)); }

for f in "$OS" "$EMU" "$FB"; do
	if [ ! -f "$f" ]; then
		echo "ERROR: $f not found" >&2
		exit 1
	fi
done
CC=$(command -v cc 2>/dev/null || command -v clang 2>/dev/null)
if [ -z "$CC" ]; then
	echo "SKIP: no C compiler"
	exit 0
fi

BUILD=$(mktemp -d)
trap 'rm -rf "$BUILD"' EXIT HUP INT TERM

cat > "$BUILD/test.c" <<'EOT'
#include <stdio.h>
#include <limits.h>
typedef long long vlong;
#include "def.inc"
#include "fn.inc"

static const int edge[] = {
	INT_MIN, INT_MIN+1, INT_MIN+8, -(1<<30), -(8<<17), -(1<<16), -4096, -2048, -1025, -1024, -64, -32, -16, -9, -8, -2, -1,
	0, 1, 2, 7, 8, 9, 16, 24, 30, 31, 32, 33, 64, 128, 1016, 1024, 1025, 1032, 2046, 2048, 2050, 4096,
	1<<16, (1<<16)+8, 8<<17, 1<<19, 1<<20, 8*((1<<20)+1), 0x80008, 1<<24, 1<<28, 1<<30, INT_MAX-7, INT_MAX-1, INT_MAX,
};
#define N (int)(sizeof edge/sizeof edge[0])
static const int hot[] = { INT_MIN, -(1<<20), -1025, -1024, -16, -7, -1, 0, 1, 16, 1024, 1025, 1<<20, 0x7FFFFFF0, INT_MAX };
#define NH (int)(sizeof hot/sizeof hot[0])

enum { Curswid = 32, Curshgt = 32 };	/* os/fb/screen.c's */

/* the furthest byte, past the header, that os/fb/screen.c's drawcursor reads */
static vlong
fbreads(int dx, int dy)
{
	vlong h, bpl, w, sh, n, y, end, e;

	h = dy/2;
	bpl = dx/8;	/* bytesperline of a 1-bit image dx wide at 0 */
	w = dx > Curswid? Curswid: dx;
	sh = h > Curshgt? Curshgt: h;
	n = (w+7)/8;
	if(n > bpl)
		n = bpl;
	end = 0;
	for(y = 0; y < sh; y++){
		e = y*bpl + n;
		if(e > end) end = e;
		e = h*bpl + y*bpl + n;
		if(e > end) end = e;
	}
	return end;
}

static int bad, taken;

static void
try(long n, int hx, int hy, int dx, int dy)
{
	vlong bytes;

	if(!cursorok(n, hx, hy, dx, dy))
		return;
	taken++;
	bytes = (vlong)(dx/8) * dy;
	if(dx <= 0 || dy <= 0 || dx%8 != 0 || dy%2 != 0){
		if(bad++ < 10) printf("  taken: %d by %d\n", dx, dy);
		return;
	}
	if(n < 16 || (vlong)n - 16 != bytes){
		if(bad++ < 10) printf("  taken: %d by %d (%lld bytes of bitmap) in a write of %ld\n", dx, dy, bytes, n);
		return;
	}
	if(fbreads(dx, dy) > (vlong)n - 16){
		if(bad++ < 10) printf("  taken: %d by %d, and the frame buffer reads %lld of %ld bytes\n", dx, dy, fbreads(dx, dy), n-16);
		return;
	}
	if(hx > 1024 || hx < -1024 || hy > 1024 || hy < -1024)
		if(bad++ < 10) printf("  taken: hot spot %d,%d for %d by %d\n", hx, hy, dx, dy);
}

int
main(void)
{
	int i, j, k, l;
	long n;
	unsigned int prod;

	for(i = 0; i < N; i++)
	for(j = 0; j < N; j++){
		/* the product as an int had it, which is what a count had to equal */
		prod = (unsigned int)(edge[i]/8) * (unsigned int)edge[j];
		for(k = 0; k < NH; k++)
		for(l = 0; l < NH; l++){
			try(16 + (long)(int)prod, hot[k], hot[l], edge[i], edge[j]);
			try(16 + (long)prod, hot[k], hot[l], edge[i], edge[j]);
			try(16, hot[k], hot[l], edge[i], edge[j]);
			for(n = 0; n < 16; n++)
				try(n, hot[k], hot[l], edge[i], edge[j]);
		}
	}
	if(bad){
		printf("%d taken that are no cursor\n", bad);
		return 1;
	}
	/* the finding's own */
	if(cursorok(16, 0, 0, 8<<17, 1<<16)){ printf("  taken: 8<<17 by 1<<16 with no bitmap\n"); return 1; }
	if(cursorok(16+65536, 0, 0, 0x80008, 0x10000)){ printf("  taken: a product that wraps to its count\n"); return 1; }
	if(cursorok(16+2, 0, 0, -8, -2)){ printf("  taken: -8 by -2\n"); return 1; }
	if(cursorok(16+64, 0x7FFFFFF0, 0, 16, 32)){ printf("  taken: a hot spot of 0x7FFFFFF0\n"); return 1; }
	if(cursorok(8, 0, 0, 16, 32)){ printf("  taken: half a header\n"); return 1; }
	/* and what programs set */
	if(!cursorok(16+64, -7, -7, 16, 32)){ printf("  refused: a 16 by 16 cursor\n"); return 2; }
	if(!cursorok(16+2, 0, 0, 8, 2)){ printf("  refused: the smallest cursor\n"); return 2; }
	if(!cursorok(16+4*64, -16, -16, 32, 64)){ printf("  refused: a 32 by 32 cursor\n"); return 2; }
	if(!cursorok(16+128*2048, -1024, -1024, 1024, 2048)){ printf("  refused: the largest cursor\n"); return 2; }
	if(taken < 8){ printf("  only %d of the edge cases taken: nothing was tested\n", taken); return 2; }
	printf("%d taken, each a cursor\n", taken);
	return 0;
}
EOT

for k in os emu; do
	if [ $k = os ]; then src=$OS; name="the native kernel's"; else src=$EMU; name="the hosted kernel's"; fi
	{ echo 'static int'; awk '/^cursorok\(/,/^}/' "$src"; } > "$BUILD/fn.inc"
	awk '/^enum \{/,/^};/' "$src" | awk '/Maxcurs/' | sed 's/^/enum { /; s/,.*$/ };/' > "$BUILD/def.inc"
	if ! grep -q '^cursorok(' "$BUILD/fn.inc" || ! grep -q Maxcurswid "$BUILD/def.inc"; then
		fail "$name devpointer.c has no cursorok to run: a cursor's sizes are multiplied as written"
		continue
	fi
	if ! $CC -O1 -Wall -o "$BUILD/t.$k" -I"$BUILD" "$BUILD/test.c" 2>"$BUILD/cc.$k"; then
		cat "$BUILD/cc.$k"
		fail "$name cursorok does not compile alone"
		continue
	fi
	if out=$("$BUILD/t.$k"); then
		pass "$name cursorok: $out"
	else
		echo "$out"
		fail "$name cursorok takes what is no cursor, or refuses one"
	fi
	# by the order of the source
	wr=$(awk '/^pointerwrite\(/,/^}/' "$src")
	if echo "$wr" | awk '/case Qcursor:/{c=1} c && /cursorok\(/{ok=1} c && /drawcursor\(/{ if(!ok) bad=1; d=1 } END{ exit !(d && ok && !bad) }'; then
		pass "$name write asks cursorok before any drawcursor"
	else
		fail "$name write gives drawcursor a header cursorok has not seen"
	fi
	if echo "$wr" | grep -q 'n-4\*4 != (cur.maxx/8 \* cur.maxy)'; then
		fail "$name write still multiplies the sizes in an int"
	else
		pass "$name write no longer multiplies the sizes itself"
	fi
	if echo "$wr" | grep -q '^[[:space:]]*Drawcursor cur;' && ! grep -q '^static Drawcursor' "$src"; then
		pass "$name write parses into a Drawcursor of its own"
	else
		fail "$name write parses into a Drawcursor its writers share"
	fi
	if echo "$wr" | awk '/case Qcursor:/{c=1} c && /qlock\(&curlk\)/{q=1} c && q && /waserror\(\)/{w=1} c && w && /qunlock\(&curlk\)/{u++} c && w && /drawcursor\(/{d=1} c && d && /poperror\(\)/{p=1} END{ exit !(q && w && d && p && u >= 2) }'; then
		pass "$name write calls drawcursor under a lock its handler lets go"
	else
		fail "$name write does not serialise drawcursor, or keeps the lock on an error"
	fi
done

if awk '/^swcurson\(/,/^}/' "$FB" | awk '/p\.x >= \(int\)screenfb->width \|\| p\.y >= \(int\)screenfb->height/{g=1} /p\.x \+ swc\.sw >/{ if(!g) bad=1; s=1 } END{ exit !(g && s && !bad) }'; then
	pass "the frame buffer leaves a cursor past the far edges undrawn, before it adds to its place"
else
	fail "the frame buffer adds the cursor's size to a place it has not bounded"
fi

echo "Passed: $PASSED  Failed: $FAILED"
[ $FAILED -eq 0 ]
