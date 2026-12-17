#!/dis/sh.dis
#
# wm/keyring and wm/wallet under wm/wm, driven by /dev/keyboard and
# /dev/pointer, for tests/host/wm_repaint_test.sh (not a test: the
# runner runs every script in tests/inferno).  Each step is a key, or a
# menu item chosen, with no pointer event after it, and the screen is
# written to $1/NAME.img: what the step changed must be drawn without
# anything else bringing a repaint.
#
# wm/wm puts each window at 0 0.  wm/keyring's first key is the row at
# y 14; its button 2 menu, posted at 200 150, has Refresh at y 280.
# wm/wallet's, posted at 100 100, has New Ethereum Account at y 110.
#
load std expr

d=$1
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn key { unicode -t $1 > /dev/keyboard; sleep 2 }
# button 2 pressed at x y, released over the item at y2, 30 pixels in
# (the menu's corner is at the press: its border there is no item)
fn menu { ptr $1 $2 2; sleep 1; x=${expr $1 30 +}; ptr $x $3 2; ptr $x $3 0; sleep 2 }
fn shot { scap $d/$1.img; echo R $1 }

# a factotum of its own, holding one key, at /mnt/factotum
auth/factotum
if {! ftest -e /mnt/factotum/rpc} { echo R nofactotum; exit }
echo 'key proto=pass service=repainttest user=u !password=p' > /mnt/factotum/ctl
wm/keyring &
sleep 5
kpid=$apid

# a key selected, then Escape: the selection goes
click 40 14
shot kselected
key 1b
shot kescape

# selected again, then Delete: the key goes, and the status says so
click 40 14
shot kselected2
key 7f
shot kdelete

# the menu's Refresh: the status says so
menu 200 150 280
shot krefresh

kill -g $kpid
sleep 2

wm/wallet &
sleep 6
shot wstart

# the menu's New Ethereum Account: the form
menu 100 100 110
shot wform

# Tab: the next field has the keyboard
key 09
shot wtab

# Enter with no name: the status says one is needed
key 0a
shot wenter

echo R done
