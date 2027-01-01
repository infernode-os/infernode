#!/dis/sh
# tests/host/distwatch_test.sh: the signers, the store and the server of the
# releases, in one emulator.  $1: a directory with rel1, rel2 ... (each a
# dis and a lib, and their list); $2: the server's port, the store's the next, its write address the
# one after; $3: the signers' names, a,b (with none, a server of what was
# there: one started again).  Then a line of dir/req is a command:
#	publish n	archived, signed for by each, and told
#	archive n; sign k n; tell k n	those parts: tell is a line with no signature
#	wake | current	an event with nothing new; a dated line, signed
#	swap k file	what is served as k's log
#	change k n name=hash ...	the keys' next set, signed by k
#	signers k ...	who signs for a release from here on
#	signdis k n	every module of release n signed by k (dissign), and its list made again
#	half h file	what is served as the public key of that hash
# $4: names of more keys, a,b, that do not sign for releases yet
# Each signer has a factotum and a log of its own (a redirected {} is a
# process, with a name space it can fork).
load std file2chan
d=$1; port=$2; signers=$3; more=$4
store=tcp!127.0.0.1!^`{echo $port | awk '{print $1+1}'}
write=tcp!127.0.0.1!^`{echo $port | awk '{print $1+2}'}
# with certificates the store is behind listen(1), as the server is
if {ftest -e $d/keys/server} {
	front=$store
	store=tcp!127.0.0.1!^`{echo $port | awk '{print $1+3}'}
	sh /tests/venti/front.sh $d/keys/server $front $store
}
mkdir -p $d/state /tmp/pub.^$port
srv=/tmp/pub.^$port
memfs $srv
mkdir -p $d/state/releases
mkdir $srv/releases
if {ftest -e $d/state/a.log} {cp $d/state/releases/* $srv/releases}
if {! ftest -e $d/state/data} {> $d/state/data; > $d/state/index}
ventisrv -b -d $d/state/data -i $d/state/index -r $store -w $write 4294967296 8192 >[2] /dev/null
ks=`{echo $signers | sed 's/,/ /g'}
others=`{echo $more | sed 's/,/ /g'}
mkdir $srv/keys
for k in $ks $others {
	mkdir -p /mnt/$k
	{
		pctl forkns
		auth/factotum -s factotum.$k	# the name is the emulator's: one each
		sleep 1
		echo 'genkey proto=sign service=audit alg=mldsa87 owner='^$k > /mnt/factotum/ctl
		mount {auditfs -f $d/state/$k.log} /mnt/$k
		post sign$k /mnt/$k &
		sleep 1
	} < /dev/null
	mount -A '#ssign'^$k^/fs /mnt/$k
	cat /mnt/$k/pubkey > $d/$k.pub
	h=`{sha1sum -2 384 < $d/$k.pub}
	cp $d/$k.pub $srv/keys/$h
	> $srv/releases/$k
}
logfile -64 $srv/event
post -r pub$port $srv &
sleep 1
# what machines report, each line with whose machine it is, is kept in $d/reports;
# with $d/keys/server the server takes only machines its signer has certified
mkdir -p /n/pub /n/rep
mount -A '#spub'^$port^/fs /n/pub
> $d/reports
chmod 666 $d/reports	# with keys the next runs as the user certified
auth=-A
if {ftest -e $d/keys/server} {auth=(-k $d/keys/server)}
listen $auth tcp!127.0.0.1!$port {
	load std file2chan
	pctl forkns	# listen's connections share one name space
	memfs /n/rep
	who=$"user
	file2chan /n/rep/report {rread ''} {echo $"who `{fetchwdata} >> $d/reports}
	bind -a /n/rep /n/pub
	export /n/pub
}

fn put {cat /mnt/$1/chain > $srv/releases/$1; cp $srv/releases/$1 $d/state/releases/$1}
fn sign {
	k=$1; f=$d/state/score$2; echo dist release $2 `{cat $f} > /mnt/$1/log
	echo checkpoint > /mnt/$1/ctl
	put $1
}
fn wake {echo $1 > $srv/event}
fn flood {n=$1; for i in `{seq $n} {echo $i > $srv/event}}
fn archive {cd $d/rel$1; vacput -a $write `{sed -n 's,^([a-z]+)$,\1,p' lib/dist/parts} list > $d/state/score$1}
fn publish {archive $1; for k in $ks {sign $k $1}; wake $1}
# a release in the log and no signature over it
fn tell {k=$1; f=$d/state/score$2; echo dist release $2 `{cat $f} > /mnt/$1/log; put $1}
fn current {
	for k in $ks {echo dist current > /mnt/$k/log; echo checkpoint > /mnt/$k/ctl; put $k}
	wake current
}
fn change {
	k=$1; echo dist keys ${tl $*} > /mnt/$k/log
	echo checkpoint > /mnt/$k/ctl
	put $k
}
fn signdis {
	k=$1; t=$d/rel$2
	{
		pctl forkns
		bind '#sfactotum.'^$k /mnt/factotum
		auth/dissign `{fs print '{select {and {not {mode +d}} {match -ar ''\.dis$''}} {walk '^$t^'/dis}}'}
	} < /dev/null
	sh /lib/sh/dist $d list $t `{sed -n 's,^([a-z]+)$,\1,p' $t/lib/dist/parts} > $t/list
}
fn signers {ks=$*}
fn half {if {~ $2 -} {rm $srv/keys/$1} {cp $2 $srv/keys/$1}}
fn swap {if {~ $2 -} {rm $srv/releases/$1} {cp $2 $srv/releases/$1}; wake swap}
# an error of the server's own wording, with a terminal's escape in it
fn rude {
	esc=`{echo x | tr x '\033'}
	file2chan $srv/releases/$1 {rerror $esc^'[2Jrude'} {}
	wake rude
}
# a log that never ends
fn endless {
	page=`{cat /lib/sh/dist | sed 's/[^a-z]//g' | tr -d '\012' | sed 's/^(........*)$/\1/'}
	file2chan $srv/releases/$1 {rread $page} {}
	wake endless
}
echo ready
getlines {l=`{echo $line}; $l; echo did $l} < $d/req
