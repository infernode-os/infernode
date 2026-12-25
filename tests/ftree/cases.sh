#!/dis/sh.dis
#
# wm/ftree shown /tmp/t, for tests/host/ftree_fuzz_test.sh, which makes
# /tmp and names one case in $1.  Each prints C, its name and what came
# of it.  wm/wm puts the window at 0 0; rows are 22 pixels apart, the
# first's middle at 16; button 2's menu has its corner at the pointer
# and its items 20 apart, the first 12 below it.  Not a test: the runner
# runs every script in tests/inferno.
#
load std expr
sleep 1
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 0; ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn menu { ptr 100 $1 0; ptr 100 $1 2; sleep 1; ptr 130 $2 2; sleep 1; ptr 130 $2 0; sleep 1 }
fn tell { rescue '*' {} {echo -n $* > /tmp/m/ctl} }
fn try { if {echo -n $* > /tmp/m/ctl} {tried=taken} {tried=refused} }
fn ft { wm/ftree /tmp/t & sleep 4; mkdir /tmp/m; mount -A '#sftree/fs' /tmp/m }
fn field { sed -n 's/^'^$1^' //p' /tmp/m/state }

case=$1
if {~ $case names} {
	echo precious > /tmp/t/precious
	echo other > /tmp/t/other
	> '/tmp/t/a}; bind .main.lb <ButtonRelease-1> {send act sel %x; send act mremove}; bind .prompt <FocusIn> {.prompt insert end yes; send act promptdone}; label .q -text {'
	ft
	sleep 1
	click 100 38
	sleep 1
	click 100 38
	sleep 2
	echo C names `{ls /tmp/t | wc -l}
}
if {~ $case row} {
	for i in a 'b}' c d {echo $i > /tmp/t/$i}
	ft
	scap /tmp/s.img
}
if {~ $case self} {
	mkdir /tmp/t/x /tmp/t/x/y
	echo one > /tmp/t/x/one
	ft
	tell select /tmp/t/x
	menu 38 70
	tell expand
	tell select /tmp/t/x/y
	menu 60 112
	sleep 2
	scap /tmp/s.img
	echo C self `{cat /tmp/t/x/y/x/one} `{cat /tmp/t/x/one} `{du -a /tmp/t/x | wc -l}
}
if {~ $case prompt click} {
	mkdir /tmp/t/x /tmp/t/y /tmp/theme
	echo > /tmp/theme/theme
	ft
	tell select /tmp/t/x
	unicode -t 0002 > /dev/keyboard
	sleep 1
	if {~ $case click} {click 200 60}
	echo /tmp/theme > /dev/keyboard
	sleep 1
	echo > /dev/keyboard
	sleep 1
	tell select /tmp/t/x
	tell expand
	echo C $case `{sed -n 's/^      ([a-z]*) .*/\1/p' /tmp/m/view}
}
if {~ $case loop} {
	ft
	menu 14 86
	sleep 3
	echo C loop answers `{field items}
}
if {~ $case hidden} {
	mkdir /tmp/t/x /tmp/t/x/deep /tmp/t/y /tmp/theme
	echo > /tmp/t/y/one
	echo > /tmp/theme/theme
	ft
	tell select /tmp/t/y
	tell bind /tmp/theme /tmp/t/x/deep
	tell expand
	v=`{sed -n 's/^      ([a-z]*) .*/\1/p' /tmp/m/view}
	try cd /nosuch; r=$tried
	try bind /nosuch /tmp/t/y; r=($r $tried)
	try unmount /tmp/t/y; r=($r $tried)
	echo C hidden $v $r
}
if {~ $case fuzz} {
	ft
	/dis/tests/ftree_fuzz.dis `{cat /tmp/args} /tmp/t /tmp/m
}
echo halt > '#c/sysctl'
