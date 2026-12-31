#!/dis/sh.dis
#
# wm/edit where it lost text, for tests/host/wm_edit_test.sh, which
# binds a directory of its own on /tmp and names the case in $1; what is
# printed after C is what came of it.  Coordinates as in drive.sh; the
# Options menu's button is at 145 12, its Limbo item at 150 36.  Not a
# test: the runner runs every script in tests/inferno.
#
load std expr
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 0; ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn file { click 20 12; click 25 $1 }
sleep 1
case=$1
if {~ $case open} {
	# a file that is not there opened, then Save
	echo precious > /tmp/f
	wm/edit /tmp/f &
	sleep 4
	file 56
	sleep 1
	echo /nosuch > /dev/keyboard
	sleep 2
	w=`{cat /chan/wmwindows}
	file 82
	echo C open $#w `{cat /tmp/f}
}
if {~ $case limbo} {
	# Limbo's mode: a new line, then a } typed at the end of another
	{echo 'one();'; echo 'two();'} > /tmp/f
	wm/edit /tmp/f &
	sleep 4
	click 145 12
	click 150 36
	click 300 300
	echo > /dev/keyboard
	sleep 1
	click 300 56
	echo -n '}' > /dev/keyboard
	sleep 1
	file 82
	echo C limbo `{cat /tmp/f}
}
if {~ $case replace} {
	# Find..., Replace with..., then Find and Replace All; not saved,
	# Exit asks, so there is a window still; then Save
	echo one two three two > /tmp/f
	wm/edit /tmp/f &
	sleep 4
	click 90 12; click 95 36
	echo two > /dev/keyboard
	sleep 1
	click 90 12; click 95 56
	echo TWO > /dev/keyboard
	sleep 1
	file 128
	w=`{cat /chan/wmwindows}
	click 616 465
	click 90 12; click 95 116
	file 82
	echo C replace `{cat /tmp/f} ${expr $#w 5 /}
}
if {~ $case badsave} {
	wm/edit &
	sleep 4
	echo -n kept > /dev/keyboard
	sleep 1
	file 82
	echo /nosuch/f > /dev/keyboard
	sleep 2
	file 82
	echo /tmp/g > /dev/keyboard
	sleep 2
	w=`{cat /chan/wmwindows}
	echo C badsave ${expr $#w 5 /} `{cat /tmp/g}
}
if {~ $case read} {
	# a file whose second read fails
	load std file2chan
	memfs /tmp
	mkdir /tmp/d
	file2chan /tmp/bad {
		if {~ ${rget offset} 0} {echo first part | putrdata} {rerror 'disk error'}
	} {}
	wm/edit /tmp/bad &
	sleep 4
	file 82
	echo /tmp/d/h > /dev/keyboard
	sleep 2
	echo C read `{wc -c < /tmp/d/h}
}
echo halt > '#c/sysctl'
