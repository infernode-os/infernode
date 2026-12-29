#!/bin/sh
#
# wm_edit_test.sh — wm/edit (appl/wm/edit.b), Inferno's own editor,
# under wm/wm, driven by the pointer and keys (tests/edit/drive.sh): it
# opens at a size that shows it on the theme's background (upstream's
# was white, under the theme's light text), reading a file with the
# arrow and page keys leaves it unchanged (Exit does not ask), text typed
# and saved is the file with it added and nothing more, a name that does
# not exist is a new file written by Save, and text not saved makes Exit
# ask.  Then where it lost text (tests/edit/cases.sh): an Open that fails
# leaves the text, a } typed in Limbo mode leaves the line it ends, and a
# file that cannot be read whole is refused.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/edit.dis dis/wm/wm.dis dis/lib/dialog.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_edit_test.$$
D="$ROOT/$T"
mkdir -p "$D"
LOG=$(mktemp)
trap 'rm -f "$LOG"; rm -rf "$D"' EXIT
printf 'line one\nline two\n' > "$D/read.txt"
printf 'line one\nline two\n' > "$D/save.txt"
cd "$ROOT"
for c in open limbo read replace badsave; do
	mkdir "$D/$c"
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T/$c /tmp; wm/wm sh /tests/edit/cases.sh $c" \
		</dev/null >"$D/$c/log" 2>&1 &
done
SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "wm/wm sh /tests/edit/drive.sh /$T" </dev/null >"$LOG" 2>&1 || true
wait

failed=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; failed=1; }
windows() { sed -n "s/^R $1 *//p" "$LOG" | head -1; }
reached() { grep -q "^R $1\( \|\$\)" "$LOG"; }

if ! reached done; then
	bad "the drive did not finish"
	cat "$LOG"
	exit 1
fi

# id minx miny maxx maxy: wider and taller than its frame, as
# wm_size_test asks of every program
set -- $(windows open) 0 0 0 0 0
dx=$(($4 - $2)) dy=$(($5 - $3))
if [ "$dx" -ge 300 ] && [ "$dy" -ge 200 ]; then
	ok "opens at ${dx}x${dy}"
else
	bad "opens at ${dx}x${dy}, too small to edit in"
fi

# the text's background, two thirds of the way into the window (below
# the text and the menu): the theme's, not white
px=$(python3 -I - "$D/open.img" $(($2 + dx * 2 / 3)) $(($3 + dy * 2 / 3)) <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
im = p9img2png.load(sys.argv[1])
print(im.px(int(sys.argv[2]), int(sys.argv[3])))
PY
)
if [ "$px" = FFFFFF ]; then
	bad "the text's background is white, not the theme's"
else
	ok "the text's background is the theme's ($px)"
fi

[ -z "$(windows read-exit)" ] \
	&& ok "read with the arrow and page keys, Exit leaves without asking" \
	|| bad "Exit after only moving asked (windows: $(windows read-exit)): the keys marked it changed"

if [ "$(cat "$D/save.txt")" = "$(printf 'line one\nline two\nadded')" ]; then
	ok "saved: the file with the typed text added and nothing more"
else
	bad "saved file is '$(od -c "$D/save.txt" | head -3)'"
fi
[ -z "$(windows saved-exit)" ] \
	&& ok "Exit after Save leaves without asking" \
	|| bad "Exit after Save asked (windows: $(windows saved-exit))"

if [ -f "$D/new.txt" ] && [ "$(cat "$D/new.txt")" = "brand new" ]; then
	ok "a name that did not exist: a new file, written by Save"
else
	bad "new.txt not written as typed"
fi

# the question is in the editor's own window: its sign's red in the
# strip at the bottom left
red() {
	python3 -I - "$D/$1.img" <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
im = p9img2png.load(sys.argv[1])
n = 0
for y in range(448, 484):
    for x in range(8, 32):
        p = im.px(x, y)
        r, g = int(p[0:2], 16), int(p[2:4], 16)
        n += r > 120 and r > 2*g
print(n)
PY
}
set -- $(windows dirty-exit)
if [ $# -eq 5 ] && [ "$(red ask)" -gt 10 ]; then
	ok "Exit with text not saved asks, in the window"
else
	bad "Exit with text not saved did not ask in the window (windows: $*)"
fi
set -- $(windows no)
[ $# -eq 5 ] && [ "$(red no)" -eq 0 ] && ok "answered No, the editor stays and the question goes" \
	|| bad "answered No, the windows are '$*', the question's sign $(red no) pixels"
# Open's panel deleted: the editor alone is left, with the text
set -- $(windows panel)
[ $# -eq 10 ] && ok "answered Yes, Open's panel comes" \
	|| bad "Open answered Yes, the windows are '$*'"
set -- $(windows open-deleted)
[ $# -eq 5 ] && ok "Open's panel deleted, the editor stays" \
	|| bad "Open's panel deleted, the windows are '$*', not the editor alone"
grep -q 'unsaved, more' "$D/kept.txt" 2>/dev/null \
	&& ok "and has the text typed, before the question and with it there, to save" \
	|| bad "the text saved is '$(cat "$D/kept.txt" 2>/dev/null)'"
[ -z "$(windows yes)" ] && ok "Exit answered Yes leaves" || bad "Exit answered Yes did not leave"
grep -q z "$D/kept.txt" && bad "what was discarded was saved" || ok "with nothing saved"
[ "$(cat "$D/read.txt")" = "$(printf 'line one\nline two')" ] \
	&& ok "the file not saved is unchanged" \
	|| bad "read.txt changed: '$(cat "$D/read.txt")'"

came() { sed -n "s/^C $1 //p" "$D/$1/log"; }
[ "$(came open)" = "5 precious" ] \
	&& ok "an Open that fails says so in the window and leaves the text" \
	|| bad "a failed Open, then Save, wrote '$(came open)', not '5 precious'"
[ "$(came replace)" = "one TWO three TWO 1" ] \
	&& ok "text found and replaced, one and then all; Exit then asks" \
	|| bad "find and replace: '$(came replace)'"
[ "$(came badsave)" = "1 kept" ] \
	&& ok "a Save As that fails keeps the text, and its next name writes it" \
	|| bad "a Save As that fails, then one that does not: '$(came badsave)'"
[ "$(came limbo)" = "one();} two();" ] \
	&& ok "a } in Limbo mode at the end of a line leaves the line" \
	|| bad "a } typed after one(); left '$(came limbo)'"
# Save asks for a name, the text being no file's, and there is none
if [ "$(came read)" = 0 ]; then
	ok "a file that cannot be read whole is not shown as if it had been"
else
	bad "a file whose second read fails was opened (saved: $(came read) bytes)"
fi

exit $failed
