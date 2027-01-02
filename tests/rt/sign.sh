#!/dis/sh.dis
#
# wm/rt's Sign module under wm/wm, for tests/host/wm_rt_test.sh: sign.sh dir,
# where dir holds echo.dis, and a file key if factotum is to have one.  Must
# compile is set, not written, and the module signed; then set back and written.
# Copies of the file are kept: signed.dis and changed.dis.
#
load std
D=$1
fn m { echo m $1 $2 $3 > /dev/pointer }
fn menu { m $1 14 1; sleep 1; m $1 $2 1; sleep 1; m $1 $2 0; sleep 1 }

if {ftest -e $D/key} {
	auth/factotum
	sleep 1
	echo 'genkey proto=sign service=audit alg=mldsa87 owner=zoe' > /mnt/factotum/ctl
	mkdir -p /mnt/audit
	mount {auditfs -f $D/log} /mnt/audit
	cat /mnt/audit/pubkey > $D/zoe.pub
}
mkdir $D/f
cp $D/echo.dis $D/f/echo.dis
cd $D/f
wm/rt &
sleep 2
menu 20 34
sleep 1
m 310 35 1; m 310 35 0; m 310 35 1; m 310 35 0; sleep 2
# a menu stays up once a check button of it is chosen
menu 100 34
m 100 102 1; sleep 1; m 100 102 0; sleep 3
# signing may take a busy machine longer
if {ftest -e $D/key} {
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
		u=`{auth/dissign -n -k $D/zoe.pub echo.dis >[2] /dev/null}
		if {! ~ $#u 0} {sleep 1}
	}
}
cp echo.dis $D/signed.dis
scap $D/signed.img
if {ftest -e $D/key} {echo R unsigned `{auth/dissign -n -k $D/zoe.pub $D/signed.dis $D/echo.dis}}

menu 100 34
menu 20 62; sleep 1
cp echo.dis $D/changed.dis
scap $D/changed.img
echo R done
echo halt > '#c/sysctl'
