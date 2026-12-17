#!/dis/sh.dis
#
# wm/man driven by the keyboard and pointer (/dev/keyboard,
# /dev/pointer) under wm/wm, on the page $1/page (made by
# tests/host/wm_man_test.sh, which checks what this prints and the
# screens it saves; not a test: the runner runs every script in
# tests/inferno).  After each step it prints "R step" and then the
# viewer's own account of itself (its state file, #sman/fs).
#
# wm/wm puts the first window at 0 0: Back is at 22 18, the page's
# lines of references (ls(1), one a line) are under 60 220 and its
# lines of plain text "cat(1)" under 60 400; $1/urls has a web address
# on every line, its address under 200 250.
#
load std

d=$1
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn key { unicode -t $1 > /dev/keyboard }
fn type { echo -n $1 > /dev/keyboard; echo > /dev/keyboard; sleep 2 }
fn show { echo R $1; cat /mnt/man/state; echo E $1 }

wm/man -f $d/page &
sleep 5
echo R windows `{cat /chan/wmwindows}
mount -A '#sman/fs' /mnt/man
show open

# Ctrl-F and a word, with no pointer event after: both screens are
# taken with the pointer where it was
scap $d/before.img
key 0006
echo -n zzzz > /dev/keyboard
sleep 1
scap $d/find.img
key 001b

# Page Down, again with no pointer event
key e013
sleep 1
scap $d/down.img
show down
key e010

# a click on a reference follows it; Back comes back where it was
key e013
sleep 1
key e010
click 60 220
sleep 2
show link
click 22 18
sleep 2
show back

# the pointer over a reference: the status line says where it leads
# (wm/wm gives a window the pointer's motion once it has been clicked:
# the status line, where a click does nothing)
click 300 515
ptr 60 220 0
sleep 1
scap $d/hover.img
ptr 620 300 0
sleep 1

# button 2 posts the menu (taken down by Escape's click elsewhere)
ptr 300 300 2
sleep 1
scap $d/menu.img
ptr 300 300 0
sleep 1
key 001b
ptr 20 515 1; ptr 20 515 0
sleep 1

# button 3 on a reference follows it, as button 1 does
ptr 60 220 4; ptr 60 220 0
sleep 2
show look3
click 22 18
sleep 2

# a reference written as plain text is a link too; Backspace goes back
click 60 400
sleep 2
show plain
key 0008
sleep 2
show bskey

# the window made narrower by its right edge (button 1 on wm/wm's
# frame): the page is set again for the width
echo R wide; cat /mnt/man/view; echo E wide
ptr 686 250 1; ptr 420 250 1; ptr 420 250 0
sleep 3
echo R narrowwin `{cat /chan/wmwindows}
echo R narrow; cat /mnt/man/view; echo E narrow
ptr 420 250 1; ptr 686 250 1; ptr 686 250 0
sleep 3

# typed at the page: a title, a title in several sections, a find
type '1 cat'
show title
type intro
show list
echo R listview; cat /mnt/man/view; echo E listview
type '1 ls'
type '/SEE ALSO'
show find

# its files: an open is done when its page is set; one for no page is refused
echo open 1 cat > /mnt/man/ctl
echo R ctlview; cat /mnt/man/view; echo E ctlview
echo open nosuchpageatall > /mnt/man/ctl >[2] $d/refused
echo back > /mnt/man/ctl
show ctlback

key 0011
sleep 4
echo R quit `{cat /chan/wmwindows}
# what is left of it, if its window is: for a failure to say why
echo R quitps; ps; echo E quitps
# and, if its window is still there, every process's open files
if {! ~ `{cat /chan/wmwindows} ()} {
	echo R quitfd
	for p in /prog/[0-9]* {
		echo P $p `{cat $p/status}
		cat $p/fd
	}
	echo E quitfd
}
# a web address is a link to the plumber: one whose only rule sends any
# text to the port open, read into $d/plumbed
bind -bc '#splumber' /chan
echo 'kind is text
data matches ''.*''
plumb to open' > $d/plumbing
plumber $d/plumbing &
sleep 1
plumb -s open -d plumb start
{ cat /chan/plumb.open > $d/plumbed >[2] /dev/null } &
wm/man -f $d/urls &
sleep 5
click 200 250
sleep 2
echo R url `{cat /chan/wmwindows}
key 0011
sleep 3
echo R done
