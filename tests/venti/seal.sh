#!/dis/sh
# Inferno side of tests/host/venti_seal_test.sh.  $1 is the scratch
# directory, $2 a port, $3 the phase.  The time is a file bound over
# /dev/time, so a key's years pass at once.
load std expr
d=$1
a='tcp!127.0.0.1!'^$2
ventikeys=$d/ring
bind $d/time /dev/time
fn at {echo -n $1^000000 > $d/time}
fn try {
	# name command...: ok or its complaint
	(n c)=$*
	if {$c > $d/out >[2] $d/err} {echo $n ok} {echo $n refused `{cat $d/err}}
}
auth/factotum -m /mnt/factotum >[2] $d/factotum.err
ventisrv -b -d $d/data -i $d/index -w $a 67108864 8192 >[2] $d/ventisrv.err

at 1800000000
try nosecret ventikeys ls
ventikeys init > $d/recovery >[2] $d/init.err
sed 1q $d/recovery > $d/r1
sed 1d $d/recovery > $d/r2
ventikeys lock
try twice ventikeys init
ventikeys class daily 30 60
ventikeys class legal 365 5500
ventikeys class sensor 0 365
try noclass vacput -k weekly -a $a $d/src
s1=`{vacput -k daily -a $a $d/src}
s1b=`{vacput -k daily -a $a $d/src2/src}
echo keys-first `{ventikeys ls | grep '^key' | wc -l}
size1=`{ls -l $d/data | awk '{print $6}'}
s3=`{vacput -k daily -a $a $d/src}
size2=`{ls -l $d/data | awk '{print $6}'}
echo grew ${expr $size2 $size1 -}
l=`{vacput -k legal -a $a $d/src}
b1=`{vacput -k sensor -a $a $d/src}
b2=`{vacput -k sensor -a $a $d/src}
echo sensorkeys `{ventikeys ls | grep '^key.* sensor .* live$' | wc -l}
p=`{vacput -a $a $d/pub}

mkdir -p $d/get $d/mnt
cd $d/get
try get vacget -k -a $a $s1
cd /
mount {vacfs -k -a $a $s1} $d/mnt
if {cmp $d/mnt/src/big $d/src/big} {echo vacfs same}
unmount $d/mnt
cd $d/get
try nokey vacget -a $a $s1
try plain vacget -a $a $p
try plainkeys vacget -k -a $a $p

cp $d/ring $d/ring.p1
# a new period, a new key; the old one still reads
at 1802678400
s2=`{vacput -k daily -a $a $d/src}
echo keys-second `{ventikeys ls | grep '^key.* daily ' | wc -l}
try newkey vacget -k -a $a $s2
# and not to this machine alone, nor what it never kept
try oldlocked vacget -k -a $a $s1
try sensorlocked vacget -k -a $a $b1
cp $d/ring $d/ring.now
cp $d/ring.p1 $d/ring
try oldcopy vacget -k -a $a $s1
cp $d/ring.now $d/ring
ventikeys recover < $d/r1 >[2] /dev/null
try oldkey vacget -k -a $a $s1
try sensor vacget -k -a $a $b1

# 90 days and a little: the first key is past its time
at 1807900000
echo due `{ventikeys expire | wc -l}
try stillreads vacget -k -a $a $s1
k1=`{ventikeys ls | awk '$1 == "key" && $3 == "daily" {print $2; exit}'}
ventikeys hold 'Smith v. Jones' daily
ventikeys hold audit $k1
ventikeys lock
echo due-held `{ventikeys expire -y | wc -l}
try destroyheld ventikeys destroy $k1
ventikeys release audit
echo due-held `{ventikeys expire -y | wc -l}
ventikeys release 'Smith v. Jones'
cp $d/ring $d/ring.before
echo destroyed `{ventikeys expire -y | wc -l}
ventikeys recover < $d/r1 >[2] /dev/null
try expired vacget -k -a $a $s1
try other vacget -k -a $a $s2
try legal vacget -k -a $a $l
ventikeys ls > $d/ls

# the clock put back
at 1700000000
try clockback ventikeys class daily 30 60
at 1807900000

# a ring changed by hand, and one being changed
cp $d/ring $d/ring.good
sed 's/^class legal 365 5500/class legal 365 1/' $d/ring.good > $d/ring
try edited ventikeys ls
cp $d/ring.good $d/ring
echo > $d/ring.new
try locked ventikeys class x 1 1
rm $d/ring.new

# factotum lost, and the ring recovered by what was written down
fn lose {
	ventikeys lock
	echo -n 'delkey proto=pass service=ventikeys' > /mnt/factotum/ctl
}
lose
try lost vacget -k -a $a $s2
try badcode ventikeys recover < $d/badrecovery
try code ventikeys recover < $d/r1
try found vacget -k -a $a $s2
lose
try code2 ventikeys recover < $d/r2

# its slots: a device (tests/fakekey.b), and keys taken away
mkdir -p $d/key
bind -c '#ssealkey' $d/key
/dis/tests/fakekey.dis touch one $d/key
try toofew ventikeys slot rm recovery1
ventikeys lock
try addlocked ventikeys slot add yubi $d/key
ventikeys recover < $d/r2 >[2] /dev/null
try addslot ventikeys slot add yubi $d/key
try sameslot ventikeys slot add yubi $d/key
lose
echo slots `{ventikeys slot | wc -l}
try stilllost ventikeys ls
try unlock ventikeys unlock
try unlocked vacget -k -a $a $s2
try rmslot ventikeys slot rm recovery1
lose
try oldcode ventikeys recover < $d/r1
try unlockname ventikeys unlock yubi
try unlocknone ventikeys unlock recovery2
ventikeys slot recovery safe > $d/r3
lose
try newcode ventikeys recover < $d/r3
ventikeys ls | grep '^slot' > $d/slots

# a slot's line changed by hand: its directory another's
cp $d/ring $d/ring.good
mkdir -p $d/key2
bind -c '#ssealkey2' $d/key2
/dis/tests/fakekey.dis touch one $d/key2
ventikeys slot add other $d/key2
cp $d/ring $d/ring.good
sed '/^slot other/s;/key2 ;/key ;' $d/ring.good > $d/ring
lose
try editslot ventikeys unlock other
cp $d/ring.good $d/ring
mkdir -p $d/key3
bind -c '#ssealkey3' $d/key3
/dis/tests/fakekey.dis hang one $d/key3
ventikeys unlock other >[2] /dev/null
try nobody ventikeys slot add -t 1 slow $d/key3

# the public key made somebody else's: seen by whoever unlocks it
ventikeys lock
cp $d/ring $d/ring.good
awk '$1 == "public" {c = substr($2, length($2)); $0 = substr($0, 1, length($0)-1) (c == "0" ? "1" : "0")} {print}' $d/ring.good > $d/ring
try pubkey ventikeys unlock yubi
cp $d/ring.good $d/ring

# a change of the machine's secret that stopped before its file: factotum
# has the next one already, and it is not the one the next change makes
g=`{awk '{print $4; exit}' $d/ring}
id=`{awk '{print $3; exit}' $d/ring}
ventikeys class temp 1 1
z=0000000000000000
echo -n 'key proto=pass service=ventikeys user='^$id^' gen='^${expr $g 1 +}^' !password='^$z^$z^$z^$z > /mnt/factotum/ctl
vacput -k temp -a $a $d/pub > /dev/null
ventikeys destroy `{ventikeys ls | awk '$3 == "temp" && / local$/ {print $2}'} > /dev/null
try stopped ventikeys ls
echo gens ${expr `{awk '{print $4; exit}' $d/ring} $g -}

# a period that ends with nothing more archived: expire has it forgotten
vacput -k temp -a $a $d/pub > /dev/null
echo temp-local `{ventikeys ls | awk '$3 == "temp" && / local$/' | wc -l}
t=`{sed 's/000000$//' $d/time}
at ${expr $t 90000 +}
ventikeys expire > /dev/null
echo temp-later `{ventikeys ls | awk '$3 == "temp" && / local$/' | wc -l}
echo temp-kept `{ventikeys ls | awk '$3 == "temp" && !/destroyed/' | wc -l}

# read while keys are made and destroyed, and the secret with each
fn churn {
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 {
		vacput -k temp -a $a $d/pub > /dev/null
		ventikeys destroy `{ventikeys ls | awk '$3 == "temp" && / local$/ {print $2}'} > /dev/null
	}
	echo > $d/churned
}
churn &
cat < /dev/null > $d/races
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
	for j in 1 2 3 {or {ventikeys ls > /dev/null >[2] $d/err} {cat $d/err >> $d/races}}
}
while {! ftest -e $d/churned} {sleep 1}
echo raced `{cat $d/races | wc -l} of 60
echo done
