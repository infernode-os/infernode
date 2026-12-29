#!/dis/sh
# tests/host/vacfs_gone_test.sh: vacfs from stores that go quiet with their
# connection open (tests/host/venti/mute.py), and a good one asked for nothing
# for longer than an answer may take.  $1: a directory with src, data and
# index; $2: the store's port, its write address the next; $3: a port on which
# it says nothing at all, $4: nothing after some reads, $5: a byte now and then
load std
# a command in the background has arguments of its own: these are named first
d=$1; p=$2; all=$3; some=$4; drip=$5; w=`{echo $p | awk '{print $1+1}'}
ventisrv -b -d $d/data -i $d/index -r tcp!127.0.0.1!$p -w tcp!127.0.0.1!$w 67108864 8192 >[2] /dev/null
score=`{cd $d; vacput -a tcp!127.0.0.1!$w src}
fn try {
	(name port)=$*
	mkdir $d/m.$name
	t=`{cat /dev/time}
	if {mount {vacfs -a tcp!127.0.0.1!$port $score >[2] $d/err.$name} $d/m.$name >[2] /dev/null} {
		if {~ $name idle} {cat $d/m.$name/src/a > /dev/null; sleep 80}
		cat $d/m.$name/src/d1/d2/f $d/m.$name/src/d1/g > /dev/null >[2] $d/err.$name
	}
	echo $name `{echo $t `{cat /dev/time} | awk '{print int(($2-$1)/1000000)}'} `{sed 1q $d/err.$name} > $d/said.$name
}
try all $all &
try some $some &
try drip $drip &
try idle $p &
while {! ~ `{ls $d/said.* >[2] /dev/null | wc -l} 4} {sleep 1}
sleep 1
cat $d/said.*
