#!/bin/sh
#
# wm_names_test.sh — a name that comes from outside a program (a key's
# attribute, a wallet's account, a model an LLM server lists, a path, a
# composition's file) is shown in its window and not run as Tk commands
# (tests/wm/names.sh): each name here would resize its window, or
# destroy the list it is in.  An emulator each, under wm/wm with the SDL
# dummy driver.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in wm/wm wm/keyring wm/wallet wm/settings wm/matrix matrix/comp-list memfs auth/factotum; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_names_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
run() {
	mkdir -p "$T/$1"
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T/$1 /tmp; wm/wm sh /tests/wm/names.sh $1" \
		</dev/null >"$T/$1/log" 2>&1 || true
}
run wallet & run models & run paths &
wait
run matrix & run keyring &
wait

failed=0
for c in wallet models paths matrix; do
	w=$(sed -n 's/^N //p' "$T/$c/log")
	case "$w" in
	"0 0 0 308 208")
		echo "FAIL: $c: a name was run as Tk commands"
		failed=1 ;;
	"0 0 0 "*)
		echo "PASS: $c: a name is only shown" ;;
	*)
		echo "FAIL: $c: no window: $w"
		cat "$T/$c/log"
		failed=1 ;;
	esac
done
n=$(python3 -I - "$T/keyring/s.img" <<'PY' || echo 0
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1])
bg = a.px(400, 300)
print(sum(1 for y in range(8, 25) for x in range(6, 15) if a.px(x, y) != bg))
PY
)
if [ "$n" -ge 10 ]; then
	echo "PASS: keyring: a key's attribute is only shown"
else
	echo "FAIL: keyring: the list has gone ($n pixels)"
	failed=1
fi
[ $failed = 0 ] || exit 1
echo "wm_names_test: PASS"
