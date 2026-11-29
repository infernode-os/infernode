#!/bin/sh
#
# tests/host/subfont_free_test.sh
#
# A display closed gives back its subfonts whole: freeallsubfonts freed
# each subfont but not the name allocsubfont had copied, 641 bytes for
# every display a program opened and closed with a font (a Pi Zero 2 W
# lost 203 names an hour to drawbench).  Runs tests/subfont_free_test.b
# under -c0 and -c1 on the SDL dummy display; each must print the
# framework's PASS line with nothing skipped and no crash signature.
#
# Skips (exit 77) when there is no emulator or the test is not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/subfont_free_test.dis" ] || { echo "SKIP: dis/tests/subfont_free_test.dis not built"; exit 77; }
mkdir -p "$ROOT/tmp"

TIMEOUT=${TIMEOUT:-180}
rc=0
for c in 0 1; do
	out=$(SDL_VIDEODRIVER=dummy with_timeout "$TIMEOUT" "$EMU" -c$c -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -a '#i' /dev; /dis/tests/subfont_free_test.dis -v; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q "^PASS$" && echo "$out" | grep -q '^1 passed$' &&
	   ! echo "$out" | grep -q -- '--- FAIL\|SEGV: addr=\|BUS: addr=\|panic:\|STUCK'; then
		echo "PASS: a closed display gives back its subfonts under -c$c"
		echo "$out" | grep 'bytes a display' | sed 's/^/    /'
	elif echo "$out" | grep -q 'no display'; then
		echo "SKIP: no display under -c$c (a headless emulator)"
		[ $rc = 0 ] && rc=77
	else
		echo "FAIL: a closed display kept memory under -c$c:"
		echo "$out" | grep -v sdl3 | head -20
		rc=1
	fi
done
exit $rc
