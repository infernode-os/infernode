#!/bin/sh
#
# faulttrace_test.sh — emu -E: a program's own faults told with their
# stacks as they are raised, whoever catches them.
#
# Charon catches nearly every exception of its own, and a handler has the
# text alone: "dereference of nil" was seen in it for weeks with no way
# to say where.  tests/faulttrace.b raises five in one place and an index
# out of range in another, each caught by a "*" that says nothing: under
# -E, -c0 and -c1, the first is told three times, the second once, each
# with its stack, and an
# exception that is no fault not at all; without -E nothing is said.  The
# native kernel's faulttrace (docs/BAREMETAL.md) is the same code.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "faulttrace_test: SKIP (no emu)"; exit 77; }
[ -f dis/tests/faulttrace.dis ] || { echo "faulttrace_test: SKIP (dis/tests/faulttrace.dis not built)"; exit 77; }

rc=0
is() {	# what, got, want
	[ "$2" = "$3" ] || { echo "FAIL ($mode): $1: got $2, want $3"; rc=1; }
}
for mode in -c1 -c0; do
	out=$(with_timeout 30 "$EMU" $mode -E -r"$ROOT" /dis/tests/faulttrace.dis 2>&1 < /dev/null)
	is "the program ran" "$(echo "$out" | grep -c '^caught 7$')" 1
	is "nil dereferences told" "$(echo "$out" | grep -c '^fault: [0-9]* dereference of nil$')" 3
	is "bounds errors told" "$(echo "$out" | grep -c '^fault: [0-9]* array bounds error$')" 1
	is "nothing else told" "$(echo "$out" | grep -c '^fault: [0-9]')" 4
	is "ends" "$(echo "$out" | grep -c '^fault: end$')" 4
	is "stacks with the program in them" "$(echo "$out" | grep -c '^[0-9a-f]* [0-9a-f]* .* /dis/tests/faulttrace.dis$')" 4
	out=$(with_timeout 30 "$EMU" $mode -r"$ROOT" /dis/tests/faulttrace.dis 2>&1 < /dev/null)
	is "told without -E" "$(echo "$out" | grep -c '^fault: ')" 0
	is "the program ran without -E" "$(echo "$out" | grep -c '^caught 7$')" 1
	[ $rc = 0 ] && echo "PASS ($mode): each fault told with its stack, under -E alone"
done
exit $rc
