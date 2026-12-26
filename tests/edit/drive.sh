#!/dis/sh.dis
#
# wm/edit driven by the pointer and keys (/dev/pointer, /dev/keyboard),
# on files in $1 (made by tests/host/wm_edit_test.sh, which checks what
# this prints and what it writes; not a test: the runner runs every
# script in tests/inferno).  After each step it prints R, the step's name
# and the windows wm/wm lists (/chan/wmwindows: id minx miny maxx maxy,
# topmost first).
#
# wm/wm puts the first window at 0 0.  The File menu posts from its
# button at 20 12; its items, in Go (Tk's face), are New at y 36,
# Open... 56, Save 82, Save As... 102 and Exit 128, at x 25.
#
load std

d=$1
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn file { click 20 12; click 25 $1 }
fn show { sleep 2; echo R $1 `{cat /chan/wmwindows} }
New=36; Save=82; Exit=128

# read with the arrow and page keys, then Exit: nothing changed, so it
# leaves without asking
wm/edit $d/read.txt &
sleep 4
show open
scap $d/open.img
for k in e013 e013 e015 e017 e012 e010 {
	unicode -t $k > /dev/keyboard
}
sleep 1
file $Exit
show read-exit

# typed into at the end and saved, then Exit: saved, so it leaves
wm/edit $d/save.txt &
sleep 4
click 300 300
echo -n 'added' > /dev/keyboard
sleep 1
file $Save
show saved
file $Exit
show saved-exit

# a name that does not exist yet: a new file, written by Save
wm/edit $d/new.txt &
sleep 4
click 300 300
echo -n 'brand new' > /dev/keyboard
sleep 1
file $Save
file $Exit
show new-exit

# typed into and not saved: Exit asks, along the bottom of the window
# (Yes at 560 465, No at 616 465), which stays and is typed into with the
# question there
wm/edit $d/read.txt &
sleep 4
click 300 300
echo -n 'unsaved' > /dev/keyboard
sleep 1
file $Exit
show dirty-exit

scap $d/ask.img
echo -n ', more' > /dev/keyboard
sleep 1
click 616 465
show no
scap $d/no.img

# Yes to Open's asking brings its panel, which deleted from wm/wm's menu
# leaves the editor and its text
fn delete { ptr 900 700 4; ptr 900 760 4; ptr 900 760 0; sleep 1; ptr $1 $2 4; ptr $1 $2 0; sleep 1 }
file 56
click 560 465
show panel
delete 300 200
show open-deleted
file 102
echo $d/kept.txt > /dev/keyboard
sleep 2
echo -n z > /dev/keyboard
sleep 1
file $Exit
click 560 465
show yes
echo R done
echo halt > '#c/sysctl'
