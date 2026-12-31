#!/dis/sh.dis
#
# wm/rt told of files it cannot read or write, for
# tests/host/wm_rt_test.sh: bad.sh dir, where dir holds echo.dis.  It is
# opened; spoilt, and opened again, which fails; then written as a .s
# file from the module still there.
#
load std expr
D=$1
fn m { echo m $1 $2 $3 > /dev/pointer }
fn menu { m $1 14 1; sleep 1; m $1 $2 1; sleep 1; m $1 $2 0; sleep 1 }
# until there are $1 windows (wm/wm gives five words for each), 20 seconds at most
fn windows {
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
		w=`{cat /chan/wmwindows}
		if {! ~ $#w ${expr $1 5 '*'}} {sleep 1}
	}
}
# the one file, double-clicked
fn open {
	menu 20 34
	windows 2
	sleep 1
	# the panel is the first listed, wherever wm/wm has put it
	x=${expr ${index 2 $w} 310 +}
	y=${expr ${index 3 $w} 35 +}
	m $x $y 1; m $x $y 0; m $x $y 1; m $x $y 0
	windows $1
	sleep 1
}

cd $D
wm/rt &
windows 1
sleep 1
open 1
echo spoilt > echo.dis
open 1
echo R windows `{cat /chan/wmwindows}
scap $D/bad.img
menu 20 82
sleep 1
echo R done
echo halt > '#c/sysctl'
