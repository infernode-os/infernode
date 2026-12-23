#!/dis/sh
# tests/host/vacfs_gone_test.sh: a tree listed and read through a store whose
# Nth connection has its Nth read answered with an error of no text
# (tests/host/venti/emptyerr.py): the first reads each, most of them of
# directories, then some, until one is past the last.  $1: a directory with src, data and index;
# $2: the store's port, its write address the next; $3: the port of the liar
load std
d=$1; p=$2; w=`{echo $p | awk '{print $1+1}'}; liar=$3
ventisrv -b -d $d/data -i $d/index -r tcp!127.0.0.1!$p -w tcp!127.0.0.1!$w 67108864 8192 >[2] /dev/null
score=`{cd $d; vacput -a tcp!127.0.0.1!$w src}
mkdir $d/m
memfs $d/m
cd $d/m
mkdir v
fn list {cd $1; fs exec -n 5000 @{load std; sha1sum -2 384 $file} {select {not {mode +d}} {entries {walk .}}}}
{pctl forkns; list $d/src} >[2=1] | sort > want
echo want `{wc -l < want}
for n in `{seq 1 400} {
	if {! mount {vacfs -a tcp!127.0.0.1!$liar $score >[2] err} v >[2] /dev/null} {echo $n nomount} {
		{pctl forkns; list v/src} >[2] err > unsorted
		sort unsorted > got
		if {cmp -s got want} {echo $n whole; echo halt > /dev/sysctl} {ftest -s err} {echo $n said `{sed 1q err}} {echo $n CUT `{wc -l < got}}
		unmount v
	}
}
