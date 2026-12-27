#!/bin/sh
#
# editor_unsaved_test.sh — wm/editor and text that is not saved, as Acme
# has it: asked to go (its window deleted, Ctrl-Q, its tab closed in
# Lucifer) it says so and stays, asked again it goes, and a change
# between is refused anew; a client's open or new is refused however
# often it asks.  Nothing is written that the user did not save.
#
# Deleting the window lost the text with no word of it, and so did open
# and new; Ctrl-Q wrote the file, which nobody had asked for.  In Lucifer
# the tab went before the app was asked, so one that stayed (wm/edit, its
# box asking) ran on with no tab to reach it by; Close asks first now, and
# kill ends the process.
#
# tests/editor/unsaved.sh drives it, once under wm/wm and once in Lucifer.
#
set -u
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/editor.dis dis/lucifer.dis dis/scap.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/editor_unsaved.$$
W="$ROOT/$T"
mkdir -p "$W/home"
trap 'rm -rf "$W"' EXIT
cd "$ROOT" || exit 1
failed=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failed=1; }
is() {	# description, step, what it must have printed
	got=$(sed -n -e "s/^R $2 //p" -e "s/^R $2\$//p" "$LOG")
	if [ "$got" = "$3" ]; then pass "$1"; else fail "$1 ($2: '$got', not '$3')"; fi
}
unwritten() {
	if [ "$(cat "$1/a.txt")" = original ]; then pass "$2: the file is as it was"; else
		fail "$2: the file was written: $(head -c 60 "$1/a.txt")"; fi
}
for d in wm ui; do
	mkdir -p "$W/$d/ed"
	echo original > "$W/$d/a.txt"
	echo other > "$W/$d/b.txt"
done
SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T/wm /tmp; wm/wm sh /tests/editor/unsaved.sh" </dev/null >"$W/wm.log" 2>&1 &
HOME="$W/home" SDL_VIDEODRIVER=dummy with_timeout 240 "$EMU" -c1 \
	-pheap=1024m -pmain=1024m -pimage=1024m -g1280x800 -r"$ROOT" \
	/dis/sh.dis -l -c "skiplogon=1; run /lib/lucifer/boot.sh & run /tests/editor/unsaved.sh /$T/ui" \
	</dev/null >"$W/lucifer.log" 2>&1
wait

LOG="$W/wm.log"
grep -q '^R done' "$LOG" || { echo "FAIL: the driver did not finish"; tail -20 "$LOG"; exit 1; }
is "text typed is not saved" typed "1 /tmp/a.txt 1"
for s in open.status new.status new.again; do
	if grep -q "^R $s ..*error" "$LOG"; then pass "a client's ${s%.*} is refused"; else
		fail "$s: $(grep "^R $s" "$LOG")"; fi
done
is "and the text is still there" asked "1 /tmp/a.txt 1"
is "the window deleted: the editor stays" deleted "1 /tmp/a.txt 1"
is "deleted again: it goes" deleted.again ""
is "Ctrl-Q: it stays" quit "1 /tmp/a.txt 1"
is "changed since, Ctrl-Q: it stays" quit.changed "1 /tmp/a.txt 1"
is "Ctrl-Q again: it goes" quit.again ""
is "with nothing changed it goes at once" quit.clean ""
if cmp -s "$W/wm/before.img" "$W/wm/after.img"; then fail "nothing on the screen says why it stayed"; else
	pass "the screen says why it stayed"; fi
unwritten "$W/wm" "under wm/wm"

LOG="$W/lucifer.log"
grep -q '^R done' "$LOG" || { echo "FAIL: the driver did not finish in Lucifer"; tail -20 "$LOG"; exit 1; }
is "its tab closed in Lucifer: the editor stays" close "1 /$T/ui/a.txt 1"
P=/mnt/ui/activity/0/presentation/editor
is "and so does its tab" close.tab "$P"
is "closed again: both go" close.later ""
is "closed twice at once: both go" close.twice ""
is "killed: the tab goes" kill ""
is "and the process with it" kill.procs ""
unwritten "$W/ui" "in Lucifer"

[ $failed = 0 ] || { grep -v 'sdl3' "$W/lucifer.log" | tail -15; exit 1; }
echo "editor_unsaved_test: PASS"
