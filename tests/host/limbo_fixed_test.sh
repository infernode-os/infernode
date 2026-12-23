#!/bin/sh
#
# tests/host/limbo_fixed_test.sh
#
# Fixed point types (fixed(s), the Limbo addendum's) as both compilers
# compile them. A product, quotient or conversion is an instruction
# (mulx, divx, cvtxx and their 0 and 1 forms, libinterp/xec.c) with a
# shift and a 31-bit constant the compiler works out from the scales;
# the VM truncates toward zero. The compiler's scheme (limbo/types.c,
# appl/cmd/limbo/types.b: fixmul, fixdiv) used 1<<m for 2^m with m
# negative and 1<<31 for 2^31: undefined in C (x86 takes the count mod
# 32) and in Dis the count mod 64, so the two compilers set different
# rounding bits for one program, and neither bit was what the VM
# wants: a divide's v adds a whole unit to the quotient. Of this test's
# 3203 results the compiler in C had 619 wrong, the compiler in Limbo
# 1196 (-8 at scale 0.01 converted to scale 0.003 was -27; its value
# is -26.67). And the power-of-two forms, which have no correction for
# a right shift, floored a negative value: -1/-1 at scale 1/2 was 1.
#
# tests/host/limbo_fixed/gen.py writes a program of twenty scales, each
# with products, quotients and conversions to every other scale of
# operands from 10 to 2^31 (a third exact multiples), printing every
# operand and result as the integer the type holds; check.py holds
# each result to the exact answer truncated toward zero, one off
# allowed only where the exact value is within 2^-28 of an integer
# relative to its size (where a 31-bit constant cannot tell). The test
# compiles it with the compiler in C and the compiler in Limbo
# (/dis/limbo.dis), checks the two give the same module byte for byte,
# and runs each under -c0 and -c1.
#
# Skips (exit 77) when there is no emulator, no native limbo, no
# /dis/limbo.dis or no python3.
#
. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -x "$LIMBO" ] || { echo "SKIP: no native limbo at $LIMBO"; exit 77; }
[ -f dis/limbo.dis ] || { echo "SKIP: dis/limbo.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

TIMEOUT=${TIMEOUT:-180}
SEED=${LIMBO_FIXED_SEED:-1}
rc=0
fail() { echo "FAIL: $*"; rc=1; }
pass() { echo "PASS: $*"; }

D=tests/host/limbo_fixed
W=tmp/limbo_fixed_test.$$
mkdir -p "$W" || { echo "SKIP: cannot make $ROOT/$W"; exit 77; }
trap 'rm -rf "$ROOT/$W"' EXIT INT TERM

python3 -I "$D/gen.py" "$SEED" > "$W/fixed.b" || { fail "gen.py"; exit 1; }

if (cd "$W" && "$LIMBO" -I"$ROOT/module" -gw -o fixed.native.dis fixed.b >out.native 2>&1) && [ -s "$W/fixed.native.dis" ]; then
	pass "the compiler in C compiles it"
else
	fail "the compiler in C: $(head -3 "$W/out.native" | tr '\n' ' ')"
fi

out=$(with_timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "cd /$W; limbo -I/module -gw -o fixed.hosted.dis fixed.b; echo halt > /dev/sysctl" 2>&1 < /dev/null)
if [ -s "$W/fixed.hosted.dis" ]; then
	pass "the compiler in Limbo compiles it"
	if cmp -s "$W/fixed.native.dis" "$W/fixed.hosted.dis"; then
		pass "the two compilers give the same module"
	else
		fail "the two compilers give different modules"
	fi
else
	fail "the compiler in Limbo: $(echo "$out" | grep -v '^fs: ' | head -3 | tr '\n' ' ' | cut -c1-300)"
fi

for c in native hosted; do
	[ -s "$W/fixed.$c.dis" ] || continue
	for mode in -c0 -c1; do
		with_timeout "$TIMEOUT" "$EMU" $mode -r"$ROOT" /dis/sh.dis -c "/$W/fixed.$c.dis; echo halt > /dev/sysctl" > "$W/out.$c$mode" 2>&1 < /dev/null
		res=$(python3 -I "$D/check.py" "$W/out.$c$mode")
		if [ $? -eq 0 ]; then
			pass "compiled by the $c compiler, $mode: $(echo "$res" | head -1)"
		else
			fail "compiled by the $c compiler, $mode: $(echo "$res" | head -4 | tr '\n' ' ')"
		fi
	done
done

exit $rc
