#!/bin/sh
#
# wm_man_test.sh — wm/man (appl/wm/man.b), the manual page viewer, under
# wm/wm, driven by keys and the pointer (tests/man/drive.sh) and read
# through its own files (#sman/fs): a page opens; Ctrl-F and typing, and
# Page Down, are shown at once, with no pointer event to bring a repaint
# (each was drawn only at the next one); a click on a reference follows
# it and Back returns to the page; with the pointer over one the status
# line says where it leads; button 2 posts the menu and button 3 on a
# reference follows it; a reference written as plain text is
# a link too, and Backspace goes back; a web address is a link to the
# plumber, sent without the punctuation after it; the window made narrower, the page is set
# again for its width; a title
# typed at the page opens it, one in several sections lists them, each
# a link; /text finds; ctl's open is done when its page is set, one for
# no page is refused, back goes back; Ctrl-Q leaves no window.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/man.dis dis/wm/wm.dis dis/lib/parseman.dis dis/lib/appfs.dis dis/plumber.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_man_test.$$
D="$ROOT/$T"
mkdir -p "$D"
LOG=$(mktemp)
trap 'rm -f "$LOG"; rm -rf "$D"' EXIT

# a page with a column of references where the drive clicks, the same
# as plain text under it, a line that fits the window until it is made
# narrower, and long enough to scroll
LONG='one line of the page while the window is as wide as it opens'
{
	printf '.TH MANTEST 1\n.SH NAME\nmantest \\- %s\n.SH DESCRIPTION\n' "$LONG"
	i=0
	while [ $i -lt 8 ]; do
		printf '.IR ls (1)\n.br\n'
		i=$((i+1))
	done
	i=0
	while [ $i -lt 8 ]; do
		printf 'cat(1)\n.br\n'
		i=$((i+1))
	done
	i=0
	while [ $i -lt 60 ]; do
		printf '.PP\nParagraph %d of a page made long enough to scroll.\n' $i
		i=$((i+1))
	done
} > "$D/page"
{
	printf '.TH URLS 1\n.SH NAME\nurls \\- web addresses\n.SH DESCRIPTION\n'
	i=0
	while [ $i -lt 20 ]; do
		printf 'See (https://example.org/a).\n.br\n'
		i=$((i+1))
	done
} > "$D/urls"

cd "$ROOT"
SDL_VIDEODRIVER=dummy with_timeout 150 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "wm/wm sh /tests/man/drive.sh /$T" </dev/null >"$LOG" 2>&1 || true

failed=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; failed=1; }
# what the drive printed for a step
step() { sed -n "/^R $1\$/,/^E $1\$/p" "$LOG"; }
page() { step "$1" | sed -n 's/^page //p'; }
yview() { step "$1" | sed -n 's/^yview \([^ ]*\).*/\1/p'; }

if ! grep -q '^R done' "$LOG"; then
	bad "the drive did not finish"
	cat "$LOG"
	exit 1
fi
if grep -q 'tk error' "$LOG"; then
	bad "Tk refused a command: $(grep 'tk error' "$LOG" | head -3)"
fi

set -- $(sed -n 's/^R windows //p' "$LOG") 0 0 0 0 0
dx=$(($4 - $2)) dy=$(($5 - $3))
[ "$dx" -ge 300 ] && [ "$dy" -ge 200 ] && ok "opens at ${dx}x${dy}" || bad "opens at ${dx}x${dy}"
[ "$(page open)" = "/$T/page" ] && ok "shows the file it was given" || bad "open: page is '$(page open)'"

# pixels that differ between two screens inside a rectangle
differ() {
	python3 -I - "$D/$1.img" "$D/$2.img" "$3" "$4" "$5" "$6" <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1]); b = p9img2png.load(sys.argv[2])
x0, y0, x1, y1 = map(int, sys.argv[3:7])
print(sum(1 for y in range(y0, y1) for x in range(x0, x1) if a.px(x, y) != b.px(x, y)))
PY
}
n=$(differ before find 80 8 400 30)
[ "$n" -ge 20 ] && ok "Ctrl-F and the word typed are drawn in the entry with no pointer event ($n pixels)" \
	|| bad "Ctrl-F and typing changed $n pixels of the entry: not drawn until something else paints"
n=$(differ find down 30 40 600 500)
[ "$n" -ge 200 ] && ok "Page Down is drawn with no pointer event ($n pixels)" \
	|| bad "Page Down changed $n pixels of the page"
[ "$(yview down)" != 0 ] && [ -n "$(yview down)" ] && ok "Page Down scrolled (to $(yview down))" || bad "Page Down: yview '$(yview down)'"

[ "$(page link)" = "ls(1)" ] && ok "a click on a reference follows it" || bad "after the click: page is '$(page link)'"
[ "$(page back)" = "/$T/page" ] && ok "Back returns to the page" || bad "after Back: page is '$(page back)'"
n=$(differ hover menu 290 290 420 480)
[ "$n" -ge 300 ] && ok "button 2 posts the menu ($n pixels)" || bad "button 2 changed $n pixels where the menu posts"
[ "$(page look3)" = "ls(1)" ] && ok "button 3 on a reference follows it" || bad "after button 3 on ls(1): page is '$(page look3)'"
n=$(differ before hover 0 509 300 524)
[ "$n" -ge 20 ] && ok "the pointer over a reference: the status line says where it leads ($n pixels)" \
	|| bad "the status line did not change with the pointer over a reference ($n pixels)"
[ "$(page plain)" = "cat(1)" ] && ok "a reference written as plain text is a link" || bad "after the click on cat(1): page is '$(page plain)'"
[ "$(page bskey)" = "/$T/page" ] && ok "Backspace goes back" || bad "after Backspace: page is '$(page bskey)'"
set -- $(sed -n 's/^R narrowwin //p' "$LOG") 0 0 0 0 0
nx=$(($4 - $2))
if [ "$nx" -ge "$dx" ]; then
	bad "the window was not made narrower (${nx} wide)"
elif step wide | grep -q "$LONG" && ! step narrow | grep -q "$LONG" && step narrow | grep -q 'one line of the page'; then
	ok "narrower (${nx} wide), the page is set again: the long line is broken"
else
	bad "at ${nx} wide the page was not set again: $(step narrow | sed -n 4,8p)"
fi
[ "$(page title)" = "cat(1)" ] && ok "a section and title typed at the page open it" || bad "typed '1 cat': page is '$(page title)'"
[ "$(page list)" = intro ] && step listview | grep -q 'intro(1)' && step listview | grep -q 'intro(2)' \
	&& ok "a title in several sections lists them" || bad "typed 'intro': page '$(page list)', view: $(step listview | head -5)"
step find | grep -q '^search SEE ALSO$' && [ "$(yview find)" != 0 ] \
	&& ok "/text finds and shows the match" || bad "find: $(step find)"
step ctlview | grep -q 'CAT(1)' && step ctlview | grep -q NAME \
	&& ok "ctl open: the page is set when the write returns" || bad "view after ctl open: $(step ctlview | head -5)"
grep -q 'no manual page' "$D/refused" 2>/dev/null \
	&& ok "ctl open of no page is refused, saying so" || bad "ctl open nosuchpageatall: '$(cat "$D/refused" 2>/dev/null)'"
[ "$(page ctlback)" = "ls(1)" ] && ok "ctl back goes back" || bad "ctl back: page is '$(page ctlback)'"
# the windows left: the line "R quit" alone (not "R quitps")
quitwin=$(awk '$1 == "R" && $2 == "quit" { $1 = $2 = ""; print }' "$LOG" | tr -s ' ' | sed 's/^ //')
if [ -z "$quitwin" ]; then
	ok "Ctrl-Q leaves no window"
else
	bad "after Ctrl-Q: $quitwin; still running: $(step quitps | grep -v '^[RE] ' | tr '\n' '|')"
fi

if tr '\0' '\n' < "$D/plumbed" 2>/dev/null | grep -qx 'https://example.org/a'; then
	ok "a click on a web address plumbs it, without the punctuation after"
else
	bad "the web address was not plumbed as it is (got: $(tr '\0\n' '||' < "$D/plumbed" 2>/dev/null | head -c 200))"
fi

[ $failed = 0 ] || { cat "$LOG"; exit 1; }
echo "PASS"
