#!/bin/sh
#
# tests/host/limbo_refuse_test.sh
#
# The Limbo compilers, given what is not Limbo, refuse it and say why:
# the faults tools/limbofuzz found (its cases/*.b) through the native
# compiler and the one in Limbo (/dis/limbo.dis), which must agree;
# then what a source file alone cannot show, of the native one:
#
#	a directory whose name is past 255 bytes (it died of a nil
#	pointer compiling anything there)
#	-d with a module's name of 60 letters (it wrote past 32 bytes)
#	errors followed by a fatal one are a failure (it exited 0)
#
# Skips (exit 77) with no native limbo or no python3; the compiler in
# Limbo is left out, saying so, with no emulator.
#
. "$(dirname "$0")/common.sh"
cd "$ROOT" || exit 1
ROOT=$PWD; export ROOT

[ -x "$LIMBO" ] || { echo "SKIP: no native limbo at $LIMBO"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
case $LIMBO in /*) ;; *) LIMBO=$PWD/$LIMBO ;; esac

rc=0
fail() { echo "FAIL: $*"; rc=1; }
pass() { echo "PASS: $*"; }

hosted=
if [ -x "$EMU" ] && [ -f dis/limbo.dis ] && [ -f dis/tests/limbobatch.dis ]; then
	hosted="-H $EMU"
else
	echo "NOTE: no emulator, /dis/limbo.dis or limbobatch.dis: the native compiler alone"
fi
if python3 tools/limbofuzz/limbofuzz -c -l "$LIMBO" $hosted; then
	pass "the kept cases"
else
	fail "the kept cases"
fi

D=$(mktemp -d) || exit 1
trap 'rm -rf "$D"' EXIT INT TERM
src() { printf 'implement %s;\n%s: module { init: fn(); };\ninit() { %s }\n' "$1" "$1" "$2"; }

long=$(printf 'd%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20)
long=$long$long$long$long$long
(
	cd "$D" || exit 1
	for i in 1 2 3 4; do mkdir $long; cd $long || exit 1; done
	src X "" > x.b
	"$LIMBO" -o x.dis x.b && [ -s x.dis ]
) && pass "a long directory name" || fail "a long directory name"

name=$(printf 'M%.0s' 1 2 3 4 5 6 7 8 9 10 11 12)
name=$name$name$name$name$name
src $name "" > "$D/m.b"
(cd "$D" && "$LIMBO" -d $name m.b > m.out 2>&1) && grep -q "$name" "$D/m.out" \
	&& pass "-d with a long name" || fail "-d with a long name"

open= shut=
for i in 1 2 3 4 5 6 7 8; do
	open="$open { { { { { { { { { {"
	shut="$shut } } } } } } } } } }"
done
src X "y = 1; $open $shut" > "$D/e.b"
if (cd "$D" && "$LIMBO" -o e.dis e.b > e.out 2>&1); then
	fail "errors, then a fatal one, exited 0"
else
	pass "errors, then a fatal one, a failure"
fi
exit $rc
