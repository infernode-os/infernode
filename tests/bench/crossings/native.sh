# native.sh [DIS LIB] -- every case the board's other scripts measure, in one
# run, on a native kernel: the local crossings, jitbench v1 and v2 (jit.sh),
# 9P on the loopback (loop.sh), over sdg (sdg.sh) and the plumber
# (plumb.sh). DIS and LIB, when given, are bound over /dis and /lib first,
# so a tree copied beside the card's (dis.new, lib.new) is the one measured.
# The scripts and crossbench.dis must be in /tmp/xb; output goes to
# /tmp/xb/*.txt, and /tmp/xb/nativedone says it finished.
load std
if {! ~ $#* 0} {
	bind $1 /dis
	bind $2 /lib
}
mkdir -p /tmp/xb
rm -f /tmp/xb/nativedone
{
	cat /dev/sysname
	sha1sum /dev/bootimage
	cat /dev/jit
	cat /dev/bootargs
} > /tmp/xb/versions.txt >[2=1]
/tmp/xb/crossbench.dis run /tmp/xb > /tmp/xb/local.txt >[2=1]
sh /tmp/xb/jit.sh
sh /tmp/xb/keys.sh > /tmp/xb/keys.txt >[2=1]
sh /tmp/xb/loop.sh > /tmp/xb/loop.txt >[2=1]
sh /tmp/xb/sdg.sh > /tmp/xb/sdg.txt >[2=1]
sh /tmp/xb/plumb.sh > /tmp/xb/plumb.txt >[2=1]
echo nativedone > /tmp/xb/nativedone
