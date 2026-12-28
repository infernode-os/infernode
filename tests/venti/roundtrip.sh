#!/dis/sh
# Inferno side of tests/host/venti_roundtrip_test.sh: a tree archived to
# ventisrv with vacput, read back with vacget and through vacfs.
# $1 is the scratch directory (under /tmp), $2 the phase: put, get, sizes
# or full.
load std
d=$1
r='tcp!127.0.0.1!17198'
w='tcp!127.0.0.1!17199'
ventisrv -d $d/data -i $d/index -r $r -w $w 67108864 8192 >[2] $d/ventisrv.err &
sleep 2
if {~ $2 sizes} {
	# a tree each block size, and its modes kept
	for b in 512 8192 {
		mkdir -p $d/out$b
		cd $d/out$b
		if {s=`{vacput -a $w -b $b $d/$b}} {
			if {vacget -p -a $r $s >[2] $d/vacget$b.err} {echo sizes $b ok} {echo sizes $b vacget failed}
		} {echo sizes $b vacput failed}
	}
	if {vacput -a $w -b 56 $d/512 >[2] $d/vacput56.err} {echo small taken} {echo small $status}
	raise ''
}
if {~ $2 full} {
	# a store with room for less and less of the tree
	load expr
	mkdir -p $d/small
	echo hello > $d/small/a; echo bye > $d/small/b
	for n in `{seq 100 50 1000} {
		cp /dev/null $d/fdata; cp /dev/null $d/findex
		p='tcp!127.0.0.1!'^${expr 17200 $n +}
		ventisrv -d $d/fdata -i $d/findex -r 'tcp!127.0.0.1!'^${expr 18300 $n +} -w $p $n 256 >[2] /dev/null &
		sleep 1
		if {vacput -a $p $d/small >[2] /dev/null} {echo full $n kept} {echo full $n $status}
	}
	raise ''
}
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
