#!/dis/sh
# Inferno side of tests/host/vacfs_gone_test.sh: a tree served by vacfs
# from ventisrv, then ventisrv's whole process group killed (the
# connection closed): what vacfs answers.  $1 is the scratch directory.
load std
d=$1
r='tcp!127.0.0.1!17398'
w='tcp!127.0.0.1!17399'
{pctl newpgrp; ventisrv -d $d/data -i $d/index -r $r -w $w 67108864 8192 >[2] /dev/null} &
vpid=$apid
sleep 2
s=`{vacput -a $w $d/src}
mkdir -p $d/mnt
mount {vacfs -a $r $s} $d/mnt
echo up `{ls $d/mnt/src}
echo killgrp > /prog/$vpid/ctl
sleep 1
# the last a name at a time: of a walk of several names 9P gives only the first's error
for c in 'ls '^$d^'/mnt/src/d1' 'cat '^$d^'/mnt/src/a' 'cd '^$d^'/mnt; cd src; cd d1; cd d2; ls' {
	{sh -c $c > $d/out >[2] $d/err; echo returned $status `{cat $d/out} err `{cat $d/err}} &
	sleep 3
}
{ls $d/mnt > $d/out >[2] $d/err; echo root `{cat $d/out} err `{cat $d/err}} &
sleep 3
echo alive `{cat $d/mnt/../mnt >[2] /dev/null; echo yes}
