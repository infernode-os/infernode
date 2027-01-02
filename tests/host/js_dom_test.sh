#!/bin/sh
#
# js_dom_test.sh — tests/js/pages/dom.html, the DOM a page's scripts see
# (lib/js/dom.js), loaded in a browsing session with its scripts on.  The
# page checks itself and sets its title to "PASS n" or "FAIL k n", and
# writes each failure to its console.
#
# Then tests/js/pages/web.html, the same way: CSS values as they are
# written, computed and part way (declared.b, animate.js), the CSS rule
# objects (cssrules.js, typedom.js), forms, tables, popovers and SVG
# (forms.js, tables.js, popover.js, svg.js), when scripts put in run,
# and that transitions and animations are told of: a page that waits for
# an animationend, as Microsoft's sign-in does, gets one.
#
# Then tests/js/pages/ui.html: what a person's use of a page is told of
# and does (clicks and their activation, details of one name, focus into
# a shadow tree, drag data, ElementInternals, a form control's validity),
# sheets loaded, changed and told of, contain-intrinsic-size's kept
# sizes, stretch, if(), XML written out, text as shown.
#
# Then tests/js/pages/svg.html: SMIL's timing and values (smil.js,
# smil.b), where an svg's shapes and characters are, what is on a stroke;
# and values.html: images loaded and chosen, computed values and
# animations part way, dataset, events made, what observes sizes and what
# shows (observers.js) told of each change; and page.html: a page's
# history (entries made by a script, back, forty addresses in one task),
# modules that wait, a script whose integrity is not its own refused,
# clicks on what is turned, round or inert, a form a table is in the way
# of, all: unset, scroll snapping when what it rested on moves.
#
# dom.html is loaded twice in the one session: the first page's realm
# compiles the engine's start-up scripts and leaves them as an image
# (Js->Shared), and the second runs from that image, as every page after
# a session's first does.  Both must pass, the first having made the
# image and the second having used it.

. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "js_dom_test: SKIP (no emu)"; exit 77; }
[ -f dis/tests/js/jspage.dis ] || { echo "js_dom_test: SKIP (tests not built)"; exit 77; }

# localStorage: the page counts its loads there and writes a value with
# every character the store escapes; the second load must read both back
# (the store is read when a page first uses it, and a changed key's line
# alone is escaped again when it is written)
store() { find usr/*/lib/charon/store -name local -path '*file*' 2>/dev/null; }
for f in $(store); do rm -f "$f"; done

out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
	"jstime=0; /dis/tests/js/jspage.dis -w 4000 file:///tests/js/pages/dom.html file:///tests/js/pages/dom.html; echo halt > '#c/sysctl'" 2>&1)
title=$(echo "$out" | sed -n 's/^title: //p' | sed -n 1p)
title2=$(echo "$out" | sed -n 's/^title: //p' | sed -n 2p)
made=$(echo "$out" | grep -c "and making the session's image")
used=$(echo "$out" | grep -c "from the session's image")
case "$title/$title2" in
"PASS "*/"$title")
	if echo "$out" | grep -q 'no image of the prelude'; then
		echo "FAIL: dom.html: the start-up scripts' image was not made"
		echo "$out" | grep 'no image' | sed 's/^/    /'
		exit 1
	fi
	if [ "$made" -lt 1 ] || [ "$used" -lt 1 ]; then
		echo "FAIL: dom.html: image made by $made realms and used by $used, not by the first and then the second"
		echo "$out" | grep 'time: prelude' | sed 's/^/    /'
		exit 1
	fi
	kept=$(cat $(store) /dev/null 2>/dev/null)
	if ! printf '%s\n' "$kept" | grep -q '^dom-test-loads	2$' ||
	   ! printf '%s\n' "$kept" | grep -qF 'dom-test-kept	a\tb\nc\\d\\te\\\\n \\'; then
		echo "FAIL: dom.html: localStorage not kept from the first load to the second"
		printf '%s\n' "$kept" | sed 's/^/    /'
		exit 1
	fi
	echo "PASS: dom.html, $title, in a session's first realm and from its image"
	out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
		"/dis/tests/js/jspage.dis -w 6000 file:///tests/js/pages/web.html; echo halt > '#c/sysctl'" 2>&1)
	title=$(echo "$out" | sed -n 's/^title: //p' | sed -n 1p)
	case "$title" in
	"PASS "*)
		echo "PASS: web.html, $title"
		out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
			"/dis/tests/js/jspage.dis -w 4000 file:///tests/js/pages/ui.html; echo halt > '#c/sysctl'" 2>&1)
		title=$(echo "$out" | sed -n 's/^title: //p' | sed -n 1p)
		case "$title" in
		"PASS "*)
			echo "PASS: ui.html, $title"
			for page in svg.html values.html page.html apis.html batch.html trees.html write.html carets.html invalid.html boxes.html drawn.html shown.html fitted.html; do
				out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g800x600 -r"$ROOT" /dis/sh.dis -c \
					"/dis/tests/js/jspage.dis -w 15000 file:///tests/js/pages/$page; echo halt > '#c/sysctl'" 2>&1)
				title=$(echo "$out" | sed -n 's/^title: //p' | sed -n 1p)
				case "$title" in
				"PASS "*)
					echo "PASS: $page, $title"
					continue ;;
				esac
				echo "FAIL: $page, title '${title:-none}'"
				echo "$out" | grep 'FAIL' | sed 's/^/    /'
				[ -n "$title" ] || echo "$out" | tail -20 | sed 's/^/    /'
				exit 1
			done
			exit 0 ;;
		esac
		echo "FAIL: ui.html, title '${title:-none}'"
		echo "$out" | grep 'FAIL' | sed 's/^/    /'
		[ -n "$title" ] || echo "$out" | tail -20 | sed 's/^/    /'
		exit 1 ;;
	esac
	echo "FAIL: web.html, title '${title:-none}'"
	echo "$out" | grep 'FAIL' | sed 's/^/    /'
	[ -n "$title" ] || echo "$out" | tail -20 | sed 's/^/    /'
	exit 1 ;;
esac
echo "FAIL: dom.html, titles '${title:-none}' and '${title2:-none}'"
echo "$out" | grep 'FAIL' | sed 's/^/    /'
[ -n "$title" ] || echo "$out" | tail -20 | sed 's/^/    /'
exit 1
