#!/bin/sh
#
# tests/host/limbo_bigmp_test.sh
#
# A module whose data passes 64K, with a pointer global placed beyond
# it, and the program reaching through that pointer: p.a += 41 is
# addw $41, 0(o(mp)), and o, the global's offset, is held in 16 bits
# of the instruction.  Both compilers stopped there with "fatal limbo
# compiler error: big offset in ..." (appl/lib/web/style.b, which is
# at the edge, did so for one more string constant); they now move the
# pointer to a temporary of the frame first and reach through that.
#
# The test writes the module (9000 big globals, so that a ref global
# declared after them sits past 144K), compiles it with the compiler
# in C and with the compiler in Limbo (/dis/limbo.dis), checks the two
# give the same module byte for byte, that the assembly reaches
# through a frame temporary where it would have reached through the
# module data, and runs each under -c0 and -c1: loads, stores, string
# and list fields, a field of a field.
#
# Skips (exit 77) when there is no emulator, no native limbo, or no
# /dis/limbo.dis.
#
. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -x "$LIMBO" ] || { echo "SKIP: no native limbo at $LIMBO"; exit 77; }
[ -f dis/limbo.dis ] || { echo "SKIP: dis/limbo.dis not built"; exit 77; }

TIMEOUT=${TIMEOUT:-180}
rc=0
fail() { echo "FAIL: $*"; rc=1; }
pass() { echo "PASS: $*"; }

W=tmp/limbo_bigmp_test.$$
mkdir -p "$W" || { echo "SKIP: cannot make $ROOT/$W"; exit 77; }
trap 'rm -rf "$ROOT/$W"' EXIT INT TERM

N=9000
{
	cat <<'EOF'
implement Bigmp;

include "sys.m";
	sys: Sys;
include "draw.m";

Bigmp: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

P: adt {
	a:	int;
	s:	string;
	l:	list of int;
	n:	cyclic ref P;
};

EOF
	i=0
	while [ $i -lt $N ]; do echo "g$i: big;"; i=$((i + 1)); done
	cat <<EOF
p: ref P;

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	touch();
	p = ref P(1, "x", nil, nil);
	p.a += 41;
	p.s = p.s + "y";
	p.l = p.a :: p.l;
	p.n = ref P(7, "z", nil, nil);
	p.n.a = p.a * 2;
	p.n.l = p.l;
	if(p.a == 42 && p.s == "xy" && hd p.l == 42 && p.n.a == 84 && p.n.s == "z" && hd p.n.l == 42 && g1 == big 1 && g$((N - 1)) == big $((N - 1)))
		sys->print("ok\n");
	else
		sys->print("bad %d %s %d\n", p.a, p.s, p.n.a);
}

touch()
{
EOF
	i=0
	while [ $i -lt $N ]; do echo "	g$i = big $i;"; i=$((i + 1)); done
	echo "}"
} > "$W/bigmp.b"

if (cd "$W" && "$LIMBO" -I"$ROOT/module" -gw -o bigmp.native.dis bigmp.b >out.native 2>&1) && [ -s "$W/bigmp.native.dis" ]; then
	pass "the compiler in C compiles it"
else
	fail "the compiler in C: $(head -3 "$W/out.native" | tr '\n' ' ')"
fi
(cd "$W" && "$LIMBO" -I"$ROOT/module" -S bigmp.b >/dev/null 2>&1)
if [ -s "$W/bigmp.s" ]; then
	off=$(awk '/^	var	@mp,/{sub(/.*,/, ""); print}' "$W/bigmp.s")
	if [ "${off:-0}" -gt 65536 ] && grep -q '^	movw	[0-9][0-9][0-9][0-9][0-9][0-9]*(mp),[0-9]*(fp)$' "$W/bigmp.s" && grep -q '[0-9](fp))' "$W/bigmp.s"; then
		pass "its data is $off bytes and the pointer is reached through the frame"
	else
		fail "the module does not have the shape the test needs (data $off bytes)"
	fi
fi

out=$(with_timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "cd /$W; limbo -I/module -gw -o bigmp.hosted.dis bigmp.b; echo halt > /dev/sysctl" 2>&1 < /dev/null)
if [ -s "$W/bigmp.hosted.dis" ]; then
	pass "the compiler in Limbo compiles it"
	if cmp -s "$W/bigmp.native.dis" "$W/bigmp.hosted.dis"; then
		pass "the two compilers give the same module"
	else
		fail "the two compilers give different modules"
	fi
else
	fail "the compiler in Limbo: $(echo "$out" | grep -v '^fs: ' | head -3 | tr '\n' ' ' | cut -c1-300)"
fi

for c in native hosted; do
	[ -s "$W/bigmp.$c.dis" ] || continue
	for mode in -c0 -c1; do
		out=$(with_timeout "$TIMEOUT" "$EMU" $mode -r"$ROOT" /dis/sh.dis -c "/$W/bigmp.$c.dis; echo halt > /dev/sysctl" 2>&1 < /dev/null)
		if echo "$out" | grep -q '^ok$'; then
			pass "compiled by the $c compiler, $mode"
		else
			fail "compiled by the $c compiler, $mode: $(echo "$out" | grep -v '^fs: ' | head -3 | tr '\n' ' ')"
		fi
	done
done

exit $rc
