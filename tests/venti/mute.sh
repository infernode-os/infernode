#!/dis/sh
# tests/host/vacfs_gone_test.sh: vacfs from stores that go quiet with their
# connection open (tests/host/venti/mute.py), and a good one asked for nothing
# for longer than an answer may take.  $1: a directory with src, data and
# index; $2: the store's port, its write address the next; $3: a port on which
# it says nothing at all, $4: nothing after some reads, $5: a byte now and then;
# $6: a port on which $4 is behind authentication, vacfs given the connection
load std
# a command in the background has arguments of its own: these are named first
d=$1; p=$2; all=$3; some=$4; drip=$5; auth=$6; w=`{echo $p | awk '{print $1+1}'}
ventisrv -b -d $d/data -i $d/index -r tcp!127.0.0.1!$p -w tcp!127.0.0.1!$w 67108864 8192 >[2] /dev/null
score=`{cd $d; vacput -a tcp!127.0.0.1!$w src}
auth/createsignerkey -f $d/signer store
for u in server alice {auth/mkauthinfo -k 'key='^$d^/signer $u $d/$u}
sh /tests/venti/front.sh $d/server tcp!127.0.0.1!$auth tcp!127.0.0.1!$some
fn try {
	(name port)=$*
	if {~ $name auth} {how=(-k $d/alice tcp!127.0.0.1!$port); from='#d/1'} {how=(); from=tcp!127.0.0.1!$port}
	mkdir $d/m.$name
	t=`{cat /dev/time}
	if {if {~ $#how 0} {mount {vacfs -a $from $score >[2] $d/err.$name} $d/m.$name} {dial $how {mount {vacfs -a $from $score >[2] $d/err.$name} $d/m.$name}} >[2] /dev/null} {
		if {~ $name idle} {cat $d/m.$name/src/a > /dev/null; sleep 80}
		# a name at a time: of a walk of several 9P gives only the first's error
		sh -c 'cd '^$d/m.$name^'; cd src; cd d1; cat g; cd d2; cat f' > /dev/null >[2] $d/err.$name
	}
	echo $name `{echo $t `{cat /dev/time} | awk '{print int(($2-$1)/1000000)}'} `{sed 1q $d/err.$name} > $d/said.$name
}
try all $all &
try some $some &
try drip $drip &
try idle $p &
try auth $auth &
while {! ~ `{ls $d/said.* >[2] /dev/null | wc -l} 5} {sleep 1}
sleep 1
cat $d/said.*
