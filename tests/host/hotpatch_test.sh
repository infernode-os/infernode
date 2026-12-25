#!/bin/sh
#
# tests/host/hotpatch_test.sh
#
# A crypto module updated on a running machine, as an update
# would deliver it: tests/hotpatch_test.b with the patched suite
# (tests/hotpatch/aes-256-gcm-sha384.b) built here into
# $ROOT/tmp/hotpatch/patch -- an update's content, never dis/ -- and
# the test run under -c0 and -c1.  Each run must print the framework's
# PASS line and no crash signature; a FINDING line is printed as is.
#
# Skips (exit 77) when there is no emulator, compiler or built test.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/hotpatch_test.dis" ] || { echo "SKIP: dis/tests/hotpatch_test.dis not built"; exit 77; }
# the native compiler: on PATH, or where the tree's build puts it
LIMBO=$(command -v limbo)
[ -n "$LIMBO" ] || LIMBO=$(ls "$ROOT/$EMUHOST"/*/bin/limbo 2>/dev/null | head -1)
[ -x "$LIMBO" ] || { echo "SKIP: no native limbo (on PATH or under $ROOT/$EMUHOST)"; exit 77; }

H="$ROOT/tmp/hotpatch"
rm -rf "$H"
mkdir -p "$H/patch"
"$LIMBO" -I"$ROOT/module" -o "$H/patch/aes-256-gcm-sha384.dis" \
	"$ROOT/tests/hotpatch/aes-256-gcm-sha384.b" || { echo "FAIL: the patched suite does not compile"; exit 1; }

TIMEOUT=${TIMEOUT:-180}
rc=0
for c in 0 1; do
	out=$(with_timeout "$TIMEOUT" "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "/dis/tests/hotpatch_test.dis -v; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	echo "$out" | grep -E '^(FINDING|NOTE):' | sort -u
	if echo "$out" | grep -q "^PASS$" && ! echo "$out" | grep -q -- '--- FAIL\|SEGV: addr=\|BUS: addr=\|panic:'; then
		echo "PASS: a crypto module updated under live connections, -c$c"
	else
		echo "FAIL: under -c$c:"
		echo "$out" | grep -v sdl3 | head -40
		rc=1
	fi
done
rm -rf "$H"
exit $rc
