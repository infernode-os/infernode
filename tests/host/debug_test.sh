#!/bin/sh
#
# tests/host/debug_test.sh -- debugging is refused without emu -D, and
# works with it, under -c0 and -c1
#
# devprog.c's SECURE refuses prog(3)'s dbgctl and heap to everyone, so no
# program can stop another or read its memory; emu -D (emu(1)) turns that
# off, for an emu started to debug in. Checked from outside:
#
#   - without -D, opening a Prog's dbgctl and heap is "permission
#     denied", and tests/debug_test.b skips saying the kernel refuses;
#   - with -D both open, and tests/debug_test.b passes under -c0 and -c1:
#     debug(2) (a breakpoint by source line, the stack, locals of each
#     kind, globals, stepping in, out and over, exit, a nil dereference)
#     against tests/debug_target.b. On a 64-bit host debug(2) read the
#     stack at 32-bit columns, and dis(2)'s src read the type digests as
#     the source path; with SECURE, startprog waited for ever.
#
# Skips (exit 77) with no emulator, or the tests not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in debug_test debug_target; do
	[ -f "$ROOT/dis/tests/$f.dis" ] || { echo "SKIP: dis/tests/$f.dis not built"; exit 77; }
done
TIMEOUT=${TIMEOUT:-120}
rc=0

# a Prog's file opened for reading and writing (sh's <>), one per emu
probe() {
	with_timeout "$TIMEOUT" "$EMU" $1 -c0 -r"$ROOT" /dis/sh.dis -c "load std; p=\${pid}; {echo opened $2} <> /prog/\$p/$2; echo halt > /dev/sysctl" 2>&1 < /dev/null
}

for f in dbgctl heap; do
	out=$(probe "" $f)
	if echo "$out" | grep -q "^opened"; then
		echo "FAIL: without -D a Prog's $f opened"; rc=1
	elif echo "$out" | grep -q "$f: permission denied"; then
		echo "PASS: without -D, $f is refused"
	else
		echo "FAIL: without -D, $f not refused as expected:"; echo "$out" | head; rc=1
	fi
	out=$(probe -D $f)
	if echo "$out" | grep -q "^opened $f"; then
		echo "PASS: with -D, $f opens"
	else
		echo "FAIL: with -D, $f did not open:"; echo "$out" | head; rc=1
	fi
done

out=$(with_timeout "$TIMEOUT" "$EMU" -c0 -r"$ROOT" /dis/sh.dis -c "/dis/tests/debug_test.dis; echo halt > /dev/sysctl" 2>&1 < /dev/null)
if echo "$out" | grep -q "skip:the kernel refuses debugging"; then
	echo "PASS: without -D, debug(2) is told no and the test skips"
else
	echo "FAIL: without -D, debug_test did not skip for the refusal:"; echo "$out" | head; rc=1
fi

for c in 0 1; do
	out=$(with_timeout "$TIMEOUT" "$EMU" -D -c$c -r"$ROOT" /dis/sh.dis -c "/dis/tests/debug_test.dis -v; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q "^PASS$" && ! echo "$out" | grep -q -- '--- FAIL\|--- SKIP\|SEGV: addr=\|BUS: addr=\|panic:'; then
		echo "PASS: debug(2) under -D -c$c"
	else
		echo "FAIL: debug(2) under -D -c$c:"
		echo "$out" | grep -v sdl3 | head -30
		rc=1
	fi
done
exit $rc
