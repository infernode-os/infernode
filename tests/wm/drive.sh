#!/dis/sh.dis
#
# wm/wm driven by the pointer (/dev/pointer): rio's button-3 menu (New,
# Resize, Move, Delete, Hide and the hidden windows), the frame's move
# and reshape, click to focus, and the background.  After each step it
# prints R, the step's name and the windows (a read of /chan/wmwindows:
# id minx miny maxx maxy, topmost first); tests/host/wm_test.sh checks
# them (not a test: the runner runs every script in tests/inferno).
#
# The menu opens with New under the pointer and its items are 20 pixels
# apart (the menu font's 18, Go's, and 2 between): from a press at y,
# Resize is at y+20, Move y+40, Delete y+60, Hide y+80, the first hidden
# window y+100.  Events follow each other with no motion between, as a trackpad
# sends them.
#
load std

fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn show { sleep 2; echo R $1 `{cat /chan/wmwindows} }
# button 3 pressed at x y, moved to y2, released: the item there
fn menu { ptr $1 $2 4; ptr $1 $3 4; ptr $1 $3 0 }
# a click of buttons b at x y
fn click { ptr $1 $2 $3; ptr $1 $2 0 }
# a drag of buttons b from x y to x2 y2
fn drag { ptr $2 $3 $1; ptr $4 $5 $1; ptr $4 $5 0 }

sleep 2
show start

# New, chosen by a click that never moves (New is under the pointer),
# then swept at once: the window is where it was swept
click 500 400 4
drag 4 100 100 400 300
show new-click

# New, held and moved a little within it, then swept
menu 700 600 601
ptr 450 350 0
drag 4 450 350 800 650
show new-held

# New, then button 1 instead of the sweep: no window
click 900 50 4
drag 1 600 60 700 100
show new-cancel

# New, then a sweep too small for a window: none
click 900 50 4
drag 4 600 60 640 80
show new-small

# button 1 and 2 on the background do nothing
click 900 750 1
click 900 750 2
show background

# button 1 in a window that is not current makes it current, on top
click 200 200 1
show focus

# button 3 on a window's frame moves it; button 1 on its edge reshapes
# from that edge alone
drag 4 250 101 300 151
show frame-move
drag 1 448 250 498 250
show frame-reshape

# a finger held on the frame, as a phone gives it: button 1, then 3
# where it was (draw-sdl3.c's long press), then the drag: it moves the
# window (it reshaped, button 1 having been taken at once); and back
ptr 300 151 1
ptr 300 151 4
drag 4 300 151 250 101
show frame-held
ptr 250 101 1
ptr 250 101 4
drag 4 250 101 300 151
show frame-held-back

# Move: the gunsight, then button 3 drags the window chosen
menu 900 100 140
drag 4 600 500 650 450
show menu-move

# Resize: choose the window, then sweep its new rectangle
menu 900 100 120
click 300 200 4
drag 4 100 450 400 700
show menu-resize

# Hide: chosen, it leaves the screen; chosen on the menu, it is back
menu 900 100 180
click 600 400 4
show menu-hide
menu 900 100 200
show menu-unhide

# Delete: the window chosen goes
menu 900 100 160
click 200 600 4
show menu-delete

# a click that never moves, then a button that cancels the gunsight
menu 900 100 160
click 600 400 1
show delete-cancel

# A finger held still on a touch screen: button 1, then button 3 in its
# place (touchgest(2), draw-sdl3.c on a phone).  wm/wm took the button 1
# and ignored the rest of the press, so a hold never showed a menu, and
# Delete's gunsight took the button 1 for a cancel.
fn hold { ptr $1 $2 1; ptr $1 $2 4 }
# New by a held finger, released on it; then a held finger sweeps
hold 900 700
ptr 900 700 0
hold 100 450
ptr 300 600 4
ptr 300 600 0
show touch-new
# Delete by a held finger, then a held finger on the window chooses it
hold 900 100
ptr 900 160 4
ptr 900 160 0
hold 150 500
ptr 150 500 0
show touch-delete

# an application that gives its window explicit colours (fractals sets
# the background of "."): its frame must follow a theme switch too
wm/fractals &
sleep 3
show fractals

# a theme switched (as Xenith's Theme does): the windows' frames and
# the menu follow.  The host gives /lib/lucifer/theme as a copy.
scap /tmp/wm-theme-0.img
echo -n halo > /lib/lucifer/theme/current
sleep 3
scap /tmp/wm-theme-1.img
ptr 900 100 4
sleep 1
scap /tmp/wm-theme-menu.img
ptr 990 790 4
ptr 990 790 0
show theme

echo R done
echo halt > '#c/sysctl'
