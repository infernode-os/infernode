#!/dis/sh.dis
#
# wm/rt under wm/wm, for tests/host/wm_rt_test.sh: drive.sh dir, where
# dir holds one module.  It is opened, set Must compile and written, and
# its data shown.
#
load std
D=$1
fn m { echo m $1 $2 $3 > /dev/pointer }
fn menu { m $1 14 1; sleep 1; m $1 $2 1; sleep 1; m $1 $2 0; sleep 1 }

cd $D
wm/rt &
sleep 2
# File, Open module; the one file, double-clicked
menu 20 34
sleep 1
m 310 35 1; m 310 35 0; m 310 35 1; m 310 35 0; sleep 2
# Properties, Must compile; File, Write .dis module
menu 100 34
menu 20 62
# View, Data segment
menu 60 74; sleep 1

echo R done
echo halt > '#c/sysctl'
