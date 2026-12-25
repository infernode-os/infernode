#!/bin/sh
#
# wmshell_fuzz_test.sh — wm/shell and wm/sh (appl/wm/shell.b, sh.b) under
# wm/wm with the SDL dummy driver, an emulator each: the faults their
# fuzzer found (tests/wm/shfuzz.sh), then the fuzzer (tests/wmshell_fuzz.b),
# random keys, erasing, holding, raw mode and printing, what is shown and
# what is read held to a model.
#
# WMSHELL_FUZZ="-s seed -n ops" runs others.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/shell.dis dis/wm/sh.dis dis/tests/wmshell_fuzz.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wmshell_fuzz_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
session() {	# prog fuzz-options
	d=$T/$(basename "$1")
	mkdir -p "$d/m"
	python3 -I - "$d" <<'PY'
import sys
d = sys.argv[1]
open(d + '/runes', 'w').write('日本' * 4000 + '\n')
open(d + '/nul', 'wb').write(b'a\n\r\0b\n\r\bc\n')
open(d + '/lines', 'w').write(''.join('%d line\n' % i for i in range(1, 2501)))
PY
	echo "prog=$1; fuzz='$2'" > "$d/args"
	SDL_VIDEODRIVER=dummy with_timeout 150 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$d /tmp; wm/wm sh /tests/wm/shfuzz.sh" \
		</dev/null >"$d/log" 2>&1 || true
}
session wm/shell "${WMSHELL_FUZZ:--s 1 -n 300}" &
session wm/sh "-r ${WMSHELL_FUZZ:--s 1 -n 80}" &
wait

failed=0
same() {	# what file wanted
	if cmp -s "$2" "$3"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1: $(cmp "$2" "$3" 2>&1 | cut -c1-200)"
		failed=1
	fi
}
d=$T/shell
{ cat "$d/runes"; printf 'a\n\357\277\275b\nc\n'; } > "$d/want"
same "wm/shell: characters cut by a write's end, and a NUL after a newline and a return, shown" "$d/body" "$d/want"
for p in shell sh; do
	d=$T/$p
	echo first > "$d/first"
	same "wm/$p: 2500 lines pasted as a program prints all read" "$d/pasted" "$d/lines"
	same "wm/$p: a line goes to the reader there is, one before it killed" "$d/line" "$d/first"
	if grep -q '^fuzz: ok' "$d/fuzz" 2>/dev/null && ! grep 'Broken' "$d/log"; then
		echo "PASS: wm/$p: random use agrees with the model"
	else
		echo "FAIL: wm/$p: random use:"
		head -50 "$d/fuzz" 2>/dev/null || tail -20 "$d/log"
		failed=1
	fi
done
[ $failed = 0 ] || exit 1
echo "wmshell_fuzz_test: PASS"
