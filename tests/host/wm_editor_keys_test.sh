#!/bin/sh
#
# wm_editor_keys_test.sh — wm/editor (appl/wm/editor.b) under wm/wm
# with the SDL dummy driver, typed at through /dev/keyboard
# (tests/editor/keys.sh): the arrow keys and End move the caret, and
# keys that are not characters (F1, Insert, Page Up and Down) type
# nothing.  They were X11 keysyms in the editor, which keyboard.h's
# keys never matched, so each was typed as a private-use glyph.  A find
# says in the status line what it found, and that it found nothing, as
# Charon's and wm/man's do (the editor said nothing either way).
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/editor.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_editor_keys_test.$$
mkdir -p "$ROOT/$T"
LOG="$ROOT/$T/log"
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
# three bytes to a character, so reads of 4K and 8K end inside one
awk 'BEGIN { for(i = 0; i < 6000; i++) printf "€" }' > "$ROOT/$T/euros"
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tests/editor/keys.sh" \
	</dev/null >"$LOG" 2>&1 || true

grep -q '^R done' "$LOG" || { echo "FAIL: the driver did not finish"; tail -20 "$LOG"; exit 1; }
body=$(cat "$ROOT/$T/body" 2>/dev/null || true)
failed=0
if [ "$body" = abcde ]; then
	echo "PASS: the arrow keys and End move the caret, F1, Insert and the page keys type nothing"
else
	echo "FAIL: the document is not abcde: $(printf '%s' "$body" | od -c | head -3)"
	failed=1
fi
# the status line: the window's last 22 pixels, as wm/wm lists it
set -- $(sed -n 's/^R start //p' "$LOG") 0 0 0 0 0
differ() {
	python3 -I - "$ROOT/$T/$1.img" "$ROOT/$T/$2.img" "$3" "$4" "$5" "$6" <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1]); b = p9img2png.load(sys.argv[2])
x0, y0, x1, y1 = map(int, sys.argv[3:7])
print(sum(1 for y in range(y0, y1) for x in range(x0, x1) if a.px(x, y) != b.px(x, y)))
PY
}
n1=$(differ find0 find1 $(($2 + 4)) $(($5 - 26)) $(($4 - 4)) $(($5 - 4)))
n2=$(differ find1 find2 $(($2 + 4)) $(($5 - 26)) $(($4 - 4)) $(($5 - 4)))
if [ "$n1" -ge 100 ] && [ "$n2" -ge 100 ]; then
	echo "PASS: a find says in the status line what it found, and that it found nothing ($n1, $n2 pixels)"
else
	echo "FAIL: the status line did not say what the finds found ($n1, $n2 pixels changed)"
	failed=1
fi
n=$(grep -o '€' "$ROOT/$T/pasted" 2>/dev/null | wc -l | tr -d ' ')
bad=$(grep -o '�' "$ROOT/$T/pasted" 2>/dev/null | wc -l | tr -d ' ')
if [ "$n" = 6000 ] && [ "$bad" = 0 ]; then
	echo "PASS: 18000 bytes pasted are the characters they were"
else
	echo "FAIL: of 6000 characters pasted $n came through, and $bad replacement characters"
	failed=1
fi
[ $failed = 0 ] || exit 1
echo "wm_editor_keys_test: PASS"
