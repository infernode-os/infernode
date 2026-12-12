#!/bin/sh
#
# charon_heap_test.sh — a page's script that fills the heap is stopped,
# and only the script is refused memory.  The heap is the whole
# emulator's: a node cloned into itself forty times (a page
# tools/charon-fuzz made) took it to its limit, and every process's
# allocation was refused after, the browser's, a window manager's and
# the shell's ("emu stopped answering").  The realm runs restricted
# (prog(3)): its allocations stop at seven eighths of the heap, and the
# watchdog (browser.b) ends it.  The pages: the forty clones; an array
# of small objects grown for ever, its refusals caught by the script,
# which the watchdog's once a second did not stop in time; an array
# doubled until one allocation is larger than the heap; and a page that
# copies its own <html>, script and all, into its body: the copy of a
# script that has run does not run again (dom.js: a clone keeps
# "already started"), where it copied the document again from each
# copy until the heap was gone.
#
# Then tests/charon_memstop.dis: a node cloned into itself until its
# realm is refused, the page then zoomed, resized and painted.  What
# the scripts made was laid out by whoever asked next, a zoom in the
# browser's process and not restricted, in the eighth of the heap left
# to everything: Style was refused there and the session broke
# (charon-fuzz 355145).  It is laid out by the realm's layouter,
# restricted as the realm is; a refusal is its, and the page stays.
# Then the same page with the heap taken past seven eighths, by the test as the
# browser's own allocations take it, until the watchdog ends its realm,
# zoomed after: with no realm the layout ran in the browser's
# process, not restricted, took the last eighth of the heap and the
# browser was refused (charon-fuzz 851346).  It is laid out restricted
# whether or not the page has a realm.  Each is then read whole (text,
# links, forms) as its window's files are; a page of shadow hosts and
# buttons makes its forms reader build the flat tree.  Read in the
# reader's process, not restricted, it was refused there and the reader
# broke (charon-fuzz 880985); it reads restricted as the realm is.
# Then, the test holding all the heap but half a megabyte, a click and
# a node's shown text: a click made the whole flat tree (an array of
# every node) in the clicker's process to find the node's parent as
# shown, refused there (the second half of 880985); it walks up from
# the node, and the shown text is read restricted.
# Then the heap taken past the realm's share as the page opens and let
# go before the watchdog looks: the realm, restricted, was refused at
# its end before it let the session go, and every click waited two
# seconds on it (charon-fuzz 902248).  The watchdog lets go of a realm
# whose process has gone.
# Then a page with no scripts too large for the heap (200000 divs): it
# was parsed and laid out in the browser's loader, not restricted, and
# took the whole heap; its load is made restricted, as are its frames
# and its pictures, and is refused, to it alone.
#
# Runs tests/charon_fuzz.dis on the pages (the engine directly, then a
# session with scripts) in an emulator with a 256M heap; any refusal
# but the script's own fails: to a restricted Prog (the realm, in which
# the browser's callbacks run too), or one request of the script's
# larger than the heap.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/tests/charon_fuzz.dis dis/tests/charon_memstop.dis dis/lib/web/browser.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/charon_heap_test.$$
W="$ROOT/$T"
mkdir -p "$W"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT

page() {
	mkdir -p "$W/$1"
	printf '%s\n' "$2" > "$W/$1/index.html"
	echo "$1 file:///$T/$1/index.html 800 600 3" >> "$W/list"
}
page clone '<div id=a>x <b>y</b></div><a href="z">link</a>
<script>
var a = document.getElementById("a");
for (var i = 0; i < 40; i++) { try { a.appendChild(a.cloneNode(true)); } catch (e) {} }
</script>'
page small '<p>x</p><script>var a = []; for(;;) { try { a.push({x: "y".repeat(200) + a.length}); } catch (e) {} }</script>'
page double '<p>x</p><script>var a = ["x"]; for(;;) a = a.concat(a);</script>'
page selfcopy '<p>a <b>b</b></p><script>document.body.appendChild(document.documentElement.cloneNode(true));</script>'

# a document cloned into itself until the realm is refused
mkdir -p "$W/full"
printf '%s\n' '<div id=a>x <b>y</b></div><script>var a = document.getElementById("a"); for (var i = 0; i < 40; i++) { try { a.appendChild(a.cloneNode(true)); } catch (e) {} }</script>' > "$W/full/index.html"

# and one whose clones are shadow hosts and buttons: its forms read whole
# make the flat tree for the buttons' labels
mkdir -p "$W/shadow"
printf '%s\n' '<div id=a><span id=h>x</span> <button>b</button> <a href="z">l</a></div><script>document.getElementById("h").attachShadow({mode: "open"}).innerHTML = "<slot></slot>"; var a = document.getElementById("a"); for (var i = 0; i < 40; i++) { try { a.appendChild(a.cloneNode(true)); } catch (e) {} }</script>' > "$W/shadow/index.html"

# a page with no scripts too large for the heap: 200000 divs
mkdir -p "$W/static"
awk 'BEGIN { printf "<html><body>"; for(i = 0; i < 200000; i++) printf "<div class=c%d><span>x %d</span> <b>y</b></div>\n", i%7, i; print "</body></html>" }' > "$W/static/index.html"

# and one that loads, of lines enough that a selection of all of it
# and a find list many fragments
mkdir -p "$W/lines"
awk 'BEGIN { printf "<html><body>"; for(i = 0; i < 1500; i++) printf "<p>line %d of the text, <b>x</b> <i>y</i></p>\n", i; print "</body></html>" }' > "$W/lines/index.html"

# and one whose last line is a picture of no size, loaded lazily: shown
# at Session.images, it lays the page out again
mkdir -p "$W/pics"
awk 'BEGIN { printf "<html><body>"; for(i = 0; i < 3000; i++) printf "<p>line %d of the text, <b>x</b> <i>y</i></p>\n", i; print "<img loading=lazy src=p.png></body></html>" }' > "$W/pics/index.html"
cp "$ROOT/tests/imgload/rb.png" "$W/pics/p.png"

fail=0
for mode in c1 c0; do
	with_timeout 600 "$EMU" -$mode -pheap=256m -pmain=512m -pimage=512m -r"$ROOT" \
		/dis/tests/charon_fuzz.dis -t 120000 "/$T/list" > "$W/log.$mode" 2>&1 < /dev/null
	f=0
	if ! grep -q '^end' "$W/log.$mode"; then
		echo "FAIL: -$mode: the pages did not finish"; tail -5 "$W/log.$mode"; f=1
	elif grep 'cannot allocate' "$W/log.$mode" | grep -v 'restricted Prog' | grep -qv 'asked by Js '; then
		echo "FAIL: -$mode: memory refused to more than the script"
		grep 'cannot allocate' "$W/log.$mode" | grep -v 'restricted Prog' | grep -v 'asked by Js ' | head -2; f=1
	elif grep -qE '^(broken|hung|internal) ' "$W/log.$mode"; then
		echo "FAIL: -$mode: $(grep -E '^(broken|hung|internal) ' "$W/log.$mode" | head -1)"; f=1
	fi
	for p in clone small double selfcopy; do
		grep -q "^ok $p " "$W/log.$mode" || { echo "FAIL: -$mode: $p: not ok"; f=1; }
	done
	# the copy of a script that has run does not run: the page is done at once
	t=$(sed -n 's/^ok selfcopy \([0-9]*\)$/\1/p' "$W/log.$mode")
	if [ -n "$t" ] && [ "$t" -gt 20000 ]; then
		echo "FAIL: -$mode: selfcopy took $t ms: the copied script ran again"; f=1
	fi
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis "file:///$T/full/index.html" > "$W/stop.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/stop.$mode"; then
		echo "FAIL: -$mode: zoomed at the realm's limit: $(grep -E '^fail' "$W/stop.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/stop.$mode" | grep -qv 'restricted Prog'; then
		echo "FAIL: -$mode: zoomed at the realm's limit, memory refused to more than the realm"
		grep 'cannot allocate' "$W/stop.$mode" | grep -v 'restricted Prog' | head -2; f=1
	fi
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis -w 3 "file:///$T/full/index.html" > "$W/spin.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/spin.$mode"; then
		echo "FAIL: -$mode: zoomed after its realm was ended: $(grep -E '^fail' "$W/spin.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/spin.$mode" | grep -qv 'restricted Prog'; then
		echo "FAIL: -$mode: zoomed after its realm was ended, memory refused to more than the page"
		grep 'cannot allocate' "$W/spin.$mode" | grep -v 'restricted Prog' | head -2; f=1
	fi
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis "file:///$T/shadow/index.html" > "$W/shadow.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/shadow.$mode"; then
		echo "FAIL: -$mode: read whole at the realm's limit: $(grep -E '^fail' "$W/shadow.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/shadow.$mode" | grep -qv 'restricted Prog'; then
		echo "FAIL: -$mode: read whole at the realm's limit, memory refused to more than the page"
		grep 'cannot allocate' "$W/shadow.$mode" | grep -v 'restricted Prog' | head -2; f=1
	fi
	# the heap filled by the test itself, short of the whole, then a
	# click and the shown text of a node: what the click looks up
	# (the node's parent as shown) is the browser's, not restricted
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis -c "file:///$T/shadow/index.html" > "$W/click.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/click.$mode"; then
		echo "FAIL: -$mode: clicked with the heap all but full: $(grep -E '^fail' "$W/click.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/click.$mode" | grep -v 'restricted Prog' | grep -qv 'asked by CharonMemstop'; then
		echo "FAIL: -$mode: clicked with the heap all but full, memory refused to more than the page"
		grep 'cannot allocate' "$W/click.$mode" | grep -v 'restricted Prog' | grep -v 'asked by CharonMemstop' | head -2; f=1
	fi
	# the heap past the realm's share as the page opens, let go before
	# the watchdog looks: the realm, refused, is let go, and the load
	# and a click after it do not wait on it
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis -s "file:///$T/full/index.html" > "$W/start.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/start.$mode"; then
		echo "FAIL: -$mode: opened with the heap past the realm's share: $(grep -E '^fail' "$W/start.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/start.$mode" | grep -v 'restricted Prog' | grep -qv 'asked by CharonMemstop'; then
		echo "FAIL: -$mode: opened with the heap past the realm's share, memory refused to more than the page"
		grep 'cannot allocate' "$W/start.$mode" | grep -v 'restricted Prog' | grep -v 'asked by CharonMemstop' | head -2; f=1
	fi
	# a page with no scripts too large for the heap: its load is
	# refused, and to the restricted process that parses it alone (it
	# was parsed in the browser's loader, and took the whole heap)
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis -e "file:///$T/static/index.html" > "$W/static.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/static.$mode"; then
		echo "FAIL: -$mode: a page too large for the heap: $(grep -E '^fail' "$W/static.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/static.$mode" | grep -qv 'restricted Prog'; then
		echo "FAIL: -$mode: a page too large for the heap, memory refused to more than its loader"
		grep 'cannot allocate' "$W/static.$mode" | grep -v 'restricted Prog' | head -2; f=1
	fi
	# the heap held by the test to its last 64K, then the whole page
	# selected and searched: the fragments are listed restricted (they
	# were listed in the asker's process: the browser refused, 924192)
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis -p -c "file:///$T/lines/index.html" > "$W/select.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/select.$mode"; then
		echo "FAIL: -$mode: selected with the heap all but full: $(grep -E '^fail' "$W/select.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/select.$mode" | grep -v 'restricted Prog' | grep -qv 'asked by CharonMemstop'; then
		echo "FAIL: -$mode: selected with the heap all but full, memory refused to more than the page"
		grep 'cannot allocate' "$W/select.$mode" | grep -v 'restricted Prog' | grep -v 'asked by CharonMemstop' | head -2; f=1
	fi
	# a picture placed with the heap just under the mark: the page laid
	# out again restricted (it was laid out in the session's process,
	# which took the last eighth: charon-fuzz 982283)
	with_timeout 300 "$EMU" -$mode -pheap=128m -pmain=256m -pimage=256m -r"$ROOT" \
		/dis/tests/charon_memstop.dis -p -i "file:///$T/pics/index.html" > "$W/pics.$mode" 2>&1 < /dev/null
	if ! grep -q '^ok ' "$W/pics.$mode"; then
		echo "FAIL: -$mode: a picture placed with the heap at its mark: $(grep -E '^fail' "$W/pics.$mode" | head -1)"; f=1
	elif grep 'cannot allocate' "$W/pics.$mode" | grep -v 'restricted Prog' | grep -qv 'asked by CharonMemstop'; then
		echo "FAIL: -$mode: a picture placed, memory refused to more than the page"
		grep 'cannot allocate' "$W/pics.$mode" | grep -v 'restricted Prog' | grep -v 'asked by CharonMemstop' | head -2; f=1
	fi
	# a refused layout leaves the page as it was, and nothing after it
	# trips over that (Pg.wanted read the styles a zoom had dropped)
	for l in "$W/stop.$mode" "$W/spin.$mode" "$W/shadow.$mode" "$W/click.$mode" "$W/start.$mode" "$W/static.$mode" "$W/select.$mode" "$W/pics.$mode"; do
		if grep -E '^charon: .*(dereference of nil|array bounds)' "$l"; then
			echo "FAIL: -$mode: $(basename "$l"): an exception after the refusal"; f=1
		fi
	done
	[ $f = 0 ] && echo "PASS: -$mode: each script stopped, nothing but it refused memory, its page laid out within its share"
	[ $f = 0 ] || fail=1
done
[ $fail = 0 ] && echo "ALL PASS"
exit $fail
