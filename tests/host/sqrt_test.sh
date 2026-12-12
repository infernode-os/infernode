#!/bin/bash
#
# tests/host/sqrt_test.sh
#
# libmath's square root ($Math's sqrt, and what acos, asin, hypot and
# the rest of fdlibm call): where the processor has the instruction it
# is used (libmath/fdlibm/e_sqrt.c), and gives the bits fdlibm's own
# code works out one at a time: 25 million inputs (random, denormals,
# every exponent's edges, perfect squares and their neighbours, zeros,
# infinities, negative numbers), and how long each takes.  It was the
# bit-by-bit code alone: 80 to 370 ns a call, and nn(2)'s training
# spent most of its time in it.
#
# No emulator needed.  Run from project root: ./tests/host/sqrt_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
CC=${CC:-cc}
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP: no C compiler"; exit 77; }
INC="-I$ROOT/$EMUHOST/$OBJTYPE/include -I$ROOT/include -I$ROOT/libmath/fdlibm -fno-strict-aliasing -w"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

cat > "$W/time.c" <<'C'
#include <stdio.h>
#include <time.h>
double __ieee754_sqrt(double);
double __ieee754_softsqrt(double);
static double now(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec/1e9; }
int main(void){
	volatile double s = 0; double t0, t1, t2; long i, n = 5000000;
	t0 = now(); for(i = 0; i < n; i++) s += __ieee754_sqrt(1.0 + i*0.37);
	t1 = now(); for(i = 0; i < n; i++) s += __ieee754_softsqrt(1.0 + i*0.37);
	t2 = now();
	printf("     %.1f ns a call by the instruction, %.1f bit by bit\n", (t1-t0)/n*1e9, (t2-t1)/n*1e9);
	/* whatever the machine, the instruction is many times quicker: if
	   it is not, __ieee754_sqrt is no longer the instruction */
	if((t2-t1) < 5*(t1-t0)){
		printf("FAIL: the square root in use is not 5 times quicker than the bit-by-bit one\n");
		return 1;
	}
	return 0;
}
C
if ! "$CC" -O $INC -o "$W/sqrttest" "$ROOT/tests/host/sqrt/sqrttest.c" "$ROOT/libmath/fdlibm/e_sqrt.c" 2>"$W/cc.err"; then
	if grep -q softsqrt "$W/cc.err"; then
		echo "SKIP: this machine's build has no square root instruction path (fdlibm's code is the only one)"
		exit 77
	fi
	cat "$W/cc.err"; echo "FAIL: does not compile"; exit 1
fi
"$W/sqrttest" || { echo "FAIL"; exit 1; }
"$CC" -O $INC -o "$W/time" "$W/time.c" "$ROOT/libmath/fdlibm/e_sqrt.c" 2>/dev/null || { echo "FAIL: the timing does not compile"; exit 1; }
"$W/time" || exit 1
echo PASS
