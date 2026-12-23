#!/dis/sh
# Inferno side of tests/host/venti_roundtrip_test.sh: a tree archived to
# ventisrv with vacput, read back with vacget and through vacfs.
# $1 is the scratch directory (under /tmp), $2 the phase: put or get.
load std
d=$1
r='tcp!127.0.0.1!17198'
w='tcp!127.0.0.1!17199'
ventisrv -d $d/data -i $d/index -r $r -w $w 67108864 8192 >[2] $d/ventisrv.err &
sleep 2
if {~ $2 put} {
	s=`{vacput -a $w $d/src}
	echo score $s
	echo $s > $d/score
} {
	s=`{cat $d/score}
	mkdir -p $d/out
	cd $d/out
	if {vacget -a $r $s >[2] $d/vacget.err} {echo vacget ok} {echo vacget failed}
	cd /
	mkdir -p $d/mnt
	if {mount {vacfs -a $r $s} $d/mnt >[2] $d/vacfs.err} {
		if {cmp $d/mnt/src/sub/big $d/src/sub/big >[2] /dev/null} {echo vacfs same} {echo vacfs differs}
		echo vacfs lists `{ls $d/mnt/src/many | wc -l}
	} {echo vacfs mount failed}
}
