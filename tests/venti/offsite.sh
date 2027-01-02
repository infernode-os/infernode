#!/dis/sh
# Inferno side of tests/host/offsite_test.sh.  $1 is the scratch
# directory, $2 a port, $3 the phase: a, the machine that archives and
# keeps copies; b, another that has only the copies and a recovery key.
load std expr
d=$1
a='tcp!127.0.0.1!'^$2
phase=$3
load expr
za='tcp!127.0.0.1!'^${expr $2 1 +}
o=(sh /lib/sh/offsite)
fn try {
	# name command...: ok or its complaint
	(n c)=$*
	if {$c > $d/out >[2] $d/err} {echo $n ok} {echo $n refused `{cat $d/err}}
}
fn blocks {
	f=$1
	ventiblocks $f | wc -l
}
fn plain {
	f=$1
	ventiblocks $f | grep ' -$' | wc -l
}
auth/factotum -m /mnt/factotum >[2] $d/factotum.err

if {~ $phase b} {
	# a machine with nothing but the two copies and a recovery key
	home=$d/homeb
	mkdir -p $d/b $d/b/get
	cat $d/usb/data.* > $d/b/data
	touch $d/b/index
	ventisrv -b -d $d/b/data -i $d/b/index -w $a 67108864 8192 >[2] $d/ventisrvb.err
	score=`{ventiblocks $d/b/data | awk '$3 == 1 && $7 != "-" {s = $5} END {print "vac:" s}'}
	echo b-score $score
	ventikeys=$d/usb/ventikeys
	cd $d/b/get
	try b-locked vacget -k -a $a $score
	ventikeys recover < $d/r2 >[2] /dev/null
	try b-get vacget -k -a $a $score
	echo halt > /dev/sysctl
}

home=$d/home
ventikeys=$d/ring
ventistore=$d/store
ventisrv -b -d $d/store/data -i $d/store/index -w $a 67108864 8192 >[2] $d/ventisrv.err
ventikeys init > $d/recovery >[2] $d/init.err
sed 1q $d/recovery > $d/r1
sed 1d $d/recovery > $d/r2
ventikeys class daily 30 60

# ventiblocks
s1=`{vacput -k daily -a $a $d/src}
echo s1 $s1
ventiblocks $d/store/data > $d/list1
echo list1 $status
echo blocks1 `{blocks $d/store/data} plain `{plain $d/store/data}
echo root1 vac:^`{awk '$3 == 1 {print $5}' $d/list1}
echo end1 `{tail -1 $d/list1 | awk '{print $2}'} size `{ls -l $d/store/data | awk '{print $6}'}
ventiblocks < $d/store/data > $d/list1in
if {cmp -s $d/list1 $d/list1in} {echo stdin same}
l5=`{sed -n 5p $d/list1 | awk '{print $1}'}
ventiblocks -o $l5 $d/store/data > $d/list1o
sed -n '5,$p' $d/list1 > $d/list1t
if {cmp -s $d/list1o $d/list1t} {echo offset same}
try midblock ventiblocks -o ${expr $l5 1 +} $d/store/data
{read 1000 < $d/store/data} > $d/torn
ventiblocks $d/torn > $d/out >[2] $d/err
echo torn $status `{wc -l < $d/out} `{cat $d/err}
{read $l5 < $d/store/data; echo junkjunkjunk} > $d/junk
ventiblocks $d/junk > $d/out >[2] $d/err
echo junk $status `{wc -l < $d/out} `{cat $d/err}
try nofile ventiblocks $d/nonesuch
try badoffset ventiblocks -o x $d/store/data

# a store that compresses, and one block changed
ventisrv -b -c -d $d/z/data -i $d/z/index -w $za 67108864 8192 >[2] $d/ventisrvz.err
z=`{vacput -a $za $d/text}
ventiblocks $d/z/data > $d/listz
echo listz $status `{wc -l < $d/listz}

# offsite: what is refused
try add-relative $o add store usb
try add-nodir $o add store $d/nonesuch
try add-itself $o add store $d/store
try add-ringitself $o add ring $d
try add-kind $o add keys $d/usb
try add-plainring $o add -p ring $d/usb
try sync-unlisted $o sync store $d/usb
try rm-unlisted $o rm store $d/usb
$o add store $d/vault
$o add store $d/usb
$o add ring $d/usb
try add-twice $o add ring $d/usb
echo listed `{$o | wc -l} never `{$o | grep ' never 0 ' | wc -l}

# the first copy
$o sync > $d/sync1 >[2] $d/sync1.err
echo sync1 $status `{wc -l < $d/sync1}
$o > $d/state1
echo current1 `{grep ' current ' $d/state1 | wc -l}
echo vault1 `{ls $d/vault}
echo usb1 `{ls $d/usb}
# nothing new, nothing written
$o sync > $d/sync1b >[2] $d/sync1b.err
echo sync1b $status `{wc -c < $d/sync1b} `{ls $d/vault | wc -l}

# more archived: the store's copies are behind, the ring's is not
echo more > $d/src/more
s2=`{vacput -k daily -a $a $d/src}
echo s2 $s2
$o > $d/state2
echo behind2 `{grep '^store .* behind ' $d/state2 | wc -l} ring `{grep '^ring .* current ' $d/state2 | wc -l}
$o sync store $d/vault > /dev/null
echo one `{ls $d/vault | wc -l} `{ls $d/usb | grep data | wc -l}
$o sync > /dev/null
echo vault2 `{ls $d/vault | wc -l} `{cat $d/vault/data.* | ventiblocks | wc -l} `{blocks $d/store/data}

# a copy made a few blocks a file is the same store
sed 's/^most=20000/most=7/' /lib/sh/offsite > $d/offsite7
home=$d/home7
sh $d/offsite7 add store $d/pieces
sh $d/offsite7 sync > /dev/null
echo pieces `{ls $d/pieces | wc -l} `{cat $d/pieces/data.* | ventiblocks | wc -l} `{blocks $d/store/data} `{sh $d/offsite7 | awk '{print $3}'}
home=$d/home

# the ring changes: its copy is behind, and then replaced
ventikeys class legal 365 5500
$o > $d/state3
echo ring3 `{grep '^ring .* behind ' $d/state3 | wc -l}
$o sync > /dev/null
if {cmp -s $d/ring $d/usb/ventikeys} {echo ring3 copied}
echo ring3 left `{ls $d/usb | grep -v '/data\.' | wc -l}

# a directory that takes no more: the good copy stays, nothing half made
mkdir -p $d/small
memfs -m 20000 $d/small
$o add ring $d/small
$o sync ring $d/small > /dev/null
ventikeys class extra 10 10
dd -if /dev/zero -of $d/small/fill -bs 1000 -count 30 > /dev/null >[2] /dev/null
cp $d/small/ventikeys $d/smallwas
try ringfull $o sync ring $d/small
if {cmp -s $d/small/ventikeys $d/smallwas} {echo ringfull kept}
echo ringfull left `{ls $d/small | grep 'new' | wc -l}
$o > $d/state4
echo ringfull `{grep '^ring '^$d^'/small behind' $d/state4 | wc -l}
$o rm ring $d/small
unmount $d/small
mkdir -p $d/small2
memfs -m 20000 $d/small2
$o add store $d/small2
try storefull $o sync store $d/small2
echo storefull left `{ls $d/small2 | wc -l}
$o rm store $d/small2
unmount $d/small2
$o sync > /dev/null

# a directory that is away
$o add store $d/away
mv $d/away $d/awaynot
try away $o sync
echo away others `{$o | grep ' current ' | wc -l}
$o rm store $d/away

# another store's copy
$o add store $d/other
try other $o sync store $d/other
$o rm store $d/other

# snapshot(8) seals when a class is named
bind $d/usr /usr
s=/usr/inferno/snapshots
before=`{blocks $d/store/data}
if {snapventi=$a; sh /lib/sh/snapshot now $d/src} {echo snap-plain ok} {echo snap-plain failed}
echo snap-plain status `{cat $s/status}
echo snap-plain blocks `{plain $d/store/data}
echo nosuch > $s/class
n0=`{blocks $d/store/data}
if {snapventi=$a; sh /lib/sh/snapshot now $d/src} {echo snap-noclass ok} {echo snap-noclass failed}
echo snap-noclass status `{cat $s/status}
echo snap-noclass added ${expr `{blocks $d/store/data} $n0 -}
echo daily > $s/class
p0=`{plain $d/store/data}
if {snapventi=$a; sh /lib/sh/snapshot now $d/src} {echo snap-sealed ok} {echo snap-sealed failed}
echo snap-sealed status `{cat $s/status}
echo snap-sealed plain ${expr `{plain $d/store/data} $p0 -}
echo snap-sealed log `{tail -1 $s/log}
if {snapclass=legal; snapventi=$a; sh /lib/sh/snapshot now $d/src} {echo snap-k ok} {echo snap-k failed}
echo snap-k log `{tail -1 $s/log}

# blocks not sealed are not given to a copy's keeper, unless asked
try plainstore $o sync store $d/vault
echo plainstore files `{ls $d/vault | wc -l}
$o add -p store $d/plainok
try plainok $o sync store $d/plainok
echo plainok `{cat $d/plainok/data.* | ventiblocks | wc -l} `{blocks $d/store/data}

# the security check
touch $s/on
rm $s/class
sh /lib/sh/security-check >[2] /dev/null | grep SNAPSHOTS > $d/sec1
echo daily > $s/class
$o sync ring $d/usb > /dev/null
sh /lib/sh/security-check >[2] /dev/null | grep SNAPSHOTS > $d/sec2
$o rm ring $d/usb
sh /lib/sh/security-check >[2] /dev/null | grep SNAPSHOTS > $d/sec3
echo done
echo halt > /dev/sysctl
