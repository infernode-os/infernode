#!/dis/sh.dis
#
# wm/charon under wm/wm, driven by /dev/pointer and /dev/keyboard, for
# tests/host/charon_select_test.sh (not a test: the runner runs every
# script in tests/inferno).  page.html's first line is 300 pixels tall
# and wm/wm gives Charon the screen, its page from about (18, 32), past
# the scroll bar on the left: a drag
# along y 100 selects the line, a double-click on its first word that
# word, Ctrl-C copies each to /chan/snarf; a click in the field below
# and Ctrl-V pastes into it.  After each step it prints R, the step and
# the snarf buffer or the field's value; the screen after the drag is
# written to $1/drag.img.  Then Tab from the page goes to the field, and
# + five times zooms to 200% ($1/zoom.img) and 0 back ($1/unzoom.img),
# and the pointer goes over a link and off it; a drag held below the
# view scrolls to the end; History in the menu goes back two pages; the
# pointer over a menu shows its list, the wheel scrolls the box under
# it, and Right goes across a page wider than the window.
#
load std
E=$1

fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn code { unicode -t $1 > /dev/keyboard }
fn snarf { echo -n R $1 '['; cat /chan/snarf; echo ']' }

wm/charon file:///tests/charon/select/page.html &
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {! ftest -e '#scharon/fs'} { sleep 1 }
}
mkdir -p /tmp/charonsel
mount -A '#scharon/fs' /tmp/charonsel
sleep 3

echo -n start > /chan/snarf
# a click on the text, no drag: nothing selected, nothing copied
ptr 60 100 1; ptr 60 100 0
sleep 1
code 3
sleep 1
snarf click

# a drag along the line, past its end
ptr 19 100 1; ptr 44 100 1; ptr 600 100 1; ptr 900 100 1; ptr 900 100 0
sleep 1
code 3
sleep 1
snarf drag
scap $E/drag.img

# a double-click on the first word: two plain presses, as SDL sends them
ptr 40 182 1; ptr 40 182 0; ptr 40 182 1; ptr 40 182 0
sleep 1
code 3
sleep 1
snarf word

# Ctrl-A, Ctrl-C: the page
code 1
sleep 1
code 3
sleep 1
snarf all

# into the field: a click, Ctrl-V, Enter
echo -n 'pasted words' > /chan/snarf
ptr 100 355 1; ptr 100 355 0
sleep 1
code 16
sleep 1
echo > /dev/keyboard
sleep 2
echo R field; cat /tmp/charonsel/forms

# Tab from the page: the field, typed into at its end
ptr 700 600 1; ptr 700 600 0
sleep 1
code 9
sleep 1
echo -n ' tabbed' > /dev/keyboard
echo > /dev/keyboard
sleep 2
echo R tab; cat /tmp/charonsel/forms

# + five times: 200%, the line's text twice as wide
ptr 700 600 1; ptr 700 600 0
sleep 1
for i in 1 2 3 4 5 { echo -n + > /dev/keyboard; sleep 1 }
sleep 2
scap $E/zoom.img
echo -n 0 > /dev/keyboard
sleep 2
scap $E/unzoom.img

# the pointer over the link below the field, then off it: the hand
# cursor and the arrow (tests/host/charon_select_test.sh's shim logs them)
ptr 30 398 0
sleep 1
echo R hover-link
ptr 700 600 0
sleep 1
echo R hover-off

# a drag from the first line held below the view: it scrolls to the
# page's end, and the selection with it
ptr 19 100 1; ptr 44 100 1; ptr 300 790 1
sleep 5
ptr 300 790 0
sleep 1
code 3
sleep 1
snarf autoscroll

# two pages more, then button 2's History and its first page: two back
# at once (the menu is posted at the press, History its fourth item,
# 18 pixels each; its pages to the right, the furthest back first)
echo open file:///tests/charon/browser/a.html > /tmp/charonsel/ctl
sleep 2
echo open file:///tests/charon/browser/b.html > /tmp/charonsel/ctl
sleep 2
ptr 500 400 2; sleep 1
ptr 520 464 2; sleep 1
ptr 700 464 2; sleep 1
ptr 760 464 2; sleep 1
ptr 760 464 0
sleep 3
echo R history `{cat /tmp/charonsel/url}

# the pointer over a menu whose list :hover shows, then off it
echo open file:///tests/charon/browser/hover.html > /tmp/charonsel/ctl
sleep 2
ptr 40 40 0; sleep 2
echo R menu `{grep submenu /tmp/charonsel/text | wc -l}
ptr 500 600 0; sleep 2
echo R menuoff `{grep submenu /tmp/charonsel/text | wc -l}

# the wheel (buttons 4 and 5) over a box that scrolls scrolls it, by
# two lines a notch, and the page once it is at its end
echo open file:///tests/charon/browser/wheel.html > /tmp/charonsel/ctl
sleep 2
scap $E/wheel0.img
ptr 60 80 16; ptr 60 80 0
sleep 1
scap $E/wheel1.img

# a page wider than the window: Right scrolls it across
echo open file:///tests/charon/browser/wide.html > /tmp/charonsel/ctl
sleep 2
ptr 500 400 1; ptr 500 400 0
sleep 1
scap $E/wide0.img
code e015; code e015
sleep 1
scap $E/wide1.img
echo R done
echo halt > '#c/sysctl'
