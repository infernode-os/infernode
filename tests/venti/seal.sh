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
try twice ventikeys init
ventikeys class daily 30 60
ventikeys class legal 365 5500
try noclass vacput -k weekly -a $a $d/src
s1=`{vacput -k daily -a $a $d/src}
s1b=`{vacput -k daily -a $a $d/src2/src}
echo keys-first `{ventikeys ls | grep '^key' | wc -l}
size1=`{ls -l $d/data | awk '{print $6}'}
s3=`{vacput -k daily -a $a $d/src}
size2=`{ls -l $d/data | awk '{print $6}'}
echo grew ${expr $size2 $size1 -}
l=`{vacput -k legal -a $a $d/src}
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

# a new period, a new key; the old one still reads
at 1802678400
s2=`{vacput -k daily -a $a $d/src}
echo keys-second `{ventikeys ls | grep '^key' | wc -l}
try oldkey vacget -k -a $a $s1

# 90 days and a little: the first key is past its time
at 1807900000
echo due `{ventikeys expire | wc -l}
try stillreads vacget -k -a $a $s1
k1=`{ventikeys ls | awk '$1 == "key" && $3 == "daily" {print $2; exit}'}
ventikeys hold 'Smith v. Jones' daily
ventikeys hold audit $k1
echo due-held `{ventikeys expire -y | wc -l}
try destroyheld ventikeys destroy $k1
ventikeys release audit
echo due-held `{ventikeys expire -y | wc -l}
ventikeys release 'Smith v. Jones'
cp $d/ring $d/ring.before
echo destroyed `{ventikeys expire -y | wc -l}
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
{echo -n 'delkey proto=pass service=ventikeys'} > /mnt/factotum/ctl
try lost vacget -k -a $a $s2
try badcode ventikeys recover < $d/badrecovery
sed 1q $d/recovery > $d/r1
sed 1d $d/recovery > $d/r2
try code ventikeys recover < $d/r1
try found vacget -k -a $a $s2
fn lose {echo -n 'delkey proto=pass service=ventikeys' > /mnt/factotum/ctl}
lose
try code2 ventikeys recover < $d/r2

# its slots: a device (tests/fakekey.b), and keys taken away
mkdir -p $d/key
bind -c '#ssealkey' $d/key
/dis/tests/fakekey.dis touch one $d/key
try toofew ventikeys slot rm recovery1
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
echo done
