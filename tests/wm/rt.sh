#!/dis/sh.dis
#
# wm/rt (the Dis module manager) under wm/wm, driven by the pointer
# and keyboard, for tests/host/wm_rt_test.sh (not a test: the runner
# runs every script in tests/inferno).  A copy of /dis/wc.dis is
# opened, Must compile ticked and the module written; opened again
# (the menu then shows the flag ticked), the box unticked and written
# again; then a .s listing written.  The copies are left in /tmp as
# t.dis.1 and t.dis.2 for the host to read; R lines report the
# windows and the module run after each write.
#
load std expr

fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn code { unicode -t $1 > /dev/keyboard }
# a point of the rt window, from its top left corner
fn at { click ${expr $wx $1 +} ${expr $wy $2 +} }

fn open {
	at 18 12
	at 50 32
	sleep 3
	# the file chooser is the topmost window; its name field is
	# along its bottom
	d=`{cat /chan/wmwindows}
	click ${expr ${index 2 $d} 200 +} ${expr ${index 5 $d} 14 -}
	echo -n /tmp/t.dis > /dev/keyboard
	sleep 1
	code a
	sleep 3
}
fn must { at 110 12; at 100 32 }
fn writedis { at 18 12; at 70 56; sleep 2 }
fn writes { at 18 12; at 70 74; sleep 2 }

cp /dis/wc.dis /tmp/t.dis
sleep 1
wm/rt &
sleep 4
w=`{cat /chan/wmwindows}
echo R start $w
wx=${index 2 $w}
wy=${index 3 $w}

open
must
writedis
cp /tmp/t.dis /tmp/t.dis.1
echo R run1 `{echo a b c | /tmp/t.dis}

open
must
writedis
cp /tmp/t.dis /tmp/t.dis.2
echo R run2 `{echo a b c | /tmp/t.dis}

writes
echo R done
