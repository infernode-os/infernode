#!/dis/sh
# Inferno side of tests/host/diskcrypt_test.sh.  $1 is the scratch
# directory, which has an empty img (and gimg, for gefs) and pyimg, a
# volume Python made, with its recovery key in pyrec.
load std expr
d=$1
fn try {
	# name command...: ok or its complaint
	(n c)=$*
	if {$c > $d/out >[2] $d/err} {echo $n ok} {echo $n refused `{cat $d/err}}
}
auth/factotum -m /mnt/factotum >[2] $d/factotum.err
mkdir $d/m $d/m2 $d/g $d/ga $d/gd

# a volume: made once, not over anything
try nothing disk/crypt ls $d/img
try used disk/crypt init $d/used
disk/crypt init $d/img > $d/rec >[2] $d/init.err
sed 1q $d/rec > $d/r1
sed 1d $d/rec > $d/r2
echo keys `{cat $d/rec | wc -l}
try twice disk/crypt init $d/img
try twiceforced disk/crypt init -f $d/img
disk/crypt ls $d/img | sed 's/^/ls /'

# opened by a recovery key, and by nothing else
echo 0000-1111 > $d/bad
try badkey disk/crypt -r $d/img $d/m < $d/bad
try nokey disk/crypt $d/img $d/m
disk/crypt -r $d/img $d/m < $d/r1
echo opened $status
ls -l $d/m | sed 's/  */ /g' | sed 's/^/file /'
grep '^(mode|slots|kept|unit) ' $d/m/status | sed 's/^/status /'

# what is written is read back, at offsets that are not a unit's
cp $d/plain $d/m/data
read 1000035 < $d/m/data > $d/back
cmp $d/plain $d/back && echo whole same
echo -n 'in the middle of a unit' | dd -bs 1 -oseek 70001 -of $d/m/data >[2] /dev/null
fn mid {echo $1 `{read -o 70001 23 < $d/m/data}}
mid mid
unmount $d/m
echo unmounted $status
sleep 1
echo servers `{ps | grep Diskcryptcmd | wc -l}

# the other key opens it, to read only: writes refused
disk/crypt -R -r $d/img $d/m < $d/r2
mid again
try rowrite cp $d/plain $d/m/data
grep '^mode ' $d/m/status | sed 's/^/status /'
unmount $d/m

# kept in factotum, it opens with nobody there; forgotten, it does not
try keepnokey disk/crypt keep $d/img
disk/crypt keep -r $d/img < $d/r1
disk/crypt ls $d/img | grep kept | sed 's/^/ls /'
try keptopen disk/crypt $d/img $d/m
grep '^kept ' $d/m/status | sed 's/^/status /'
unmount $d/m
disk/crypt forget $d/img
try forgotten disk/crypt $d/img $d/m

# slots: a device (tests/fakekey.b), a third recovery key, one taken away
mkdir $d/key
bind -c '#sdiskcryptkey' $d/key
/dis/tests/fakekey.dis touch one $d/key
try addnokey disk/crypt slot add $d/img yubi $d/key
disk/crypt slot add -r $d/img yubi $d/key < $d/r1 >[2] /dev/null
echo addslot $status
try sameslot disk/crypt slot add -r $d/img yubi $d/key < $d/r1
try device disk/crypt $d/img $d/m
mid bydevice
unmount $d/m
disk/crypt slot recovery -k yubi $d/img third > $d/r3 >[2] /dev/null
echo third `{cat $d/r3 | wc -l}
try thirdopens disk/crypt -r $d/img $d/m < $d/r3
unmount $d/m
disk/crypt slot rm -r $d/img recovery2 < $d/r3
try removed disk/crypt -r -k recovery2 $d/img $d/m < $d/r2
try oldkey disk/crypt -r $d/img $d/m < $d/r2
disk/crypt slot rm -r $d/img third < $d/r1
try toofew disk/crypt slot rm -r $d/img yubi < $d/r1
echo slots `{disk/crypt ls $d/img | grep '^slot' | wc -l}

# a password's slot: the recovery key's line, then the new password's
{cat $d/r1; echo short} > $d/in
try pwshort disk/crypt slot password -r $d/img word < $d/in
{cat $d/r1; echo 'a pass phrase'} > $d/in
disk/crypt slot password -r $d/img word < $d/in >[2] /dev/null
echo pwslot $status
disk/crypt ls $d/img | grep '^slot word' | sed 's/^/ls /'
echo 'a pass phrase' > $d/pw
echo 'a pass phrasf' > $d/pwbad
try pwopen disk/crypt -P $d/img $d/m < $d/pw
mid bypassword
unmount $d/m
try pwwrong disk/crypt -P $d/img $d/m < $d/pwbad
try pwasrec disk/crypt -r $d/img $d/m < $d/pw
try pwboth disk/crypt -r -P $d/img $d/m < $d/pw
# the password opens it to change its slots, and to be kept
{cat $d/pw; echo 'another phrase'} > $d/in
disk/crypt slot password -P $d/img word2 < $d/in >[2] /dev/null
echo 'another phrase' > $d/pw2
try pw2open disk/crypt -P -k word2 $d/img $d/m < $d/pw2
unmount $d/m
try pw2wrongslot disk/crypt -P -k word $d/img $d/m < $d/pw2
disk/crypt slot rm -P $d/img word2 < $d/pw
disk/crypt slot rm -r $d/img word < $d/r1
try pwgone disk/crypt -P $d/img $d/m < $d/pw
echo slotsafter `{disk/crypt ls $d/img | grep '^slot' | wc -l}
cp $d/img $d/img.copy

# a copy of the header lost: said, opened all the same, made again
zeros 1024 64 <> $d/img >[1=0]
disk/crypt ls $d/img >[2] $d/err > /dev/null
sed 's/^/onecopy /' $d/err
try onecopy-open disk/crypt -r $d/img $d/m < $d/r1
mid afterloss
unmount $d/m
disk/crypt ls $d/img >[2] $d/err > /dev/null
echo repaired `{cat $d/err | wc -l}

# a volume Python made from the description
try pyopen disk/crypt -r $d/pyimg $d/m2 < $d/pyrec
echo py `{read -o 12288 31 < $d/m2/data}
echo 'written by InferNode into a volume of Python' | dd -bs 4096 -oseek 5 -of $d/m2/data >[2] /dev/null
unmount $d/m2

# gefs on a volume
disk/crypt init $d/gimg > $d/grec >[2] /dev/null
sed 1q $d/grec > $d/g1
disk/crypt -r $d/gimg $d/m < $d/g1
disk/gefs -r `{cat /dev/user} $d/m/data
echo ream $status
disk/gefs -c $d/m/data
echo check0 $status
disk/gefs -M main:$d/g -M adm:$d/ga -M dump:$d/gd $d/m/data
echo a file in gefs on an encrypted volume > $d/g/hello
cp $d/plain $d/g/big
mkdir $d/g/dir
for(i in `{seq 1 200}) {echo file $i > $d/g/dir/unlikelyname$i}
echo snap main s1 > $d/ga/ctl
rm $d/g/dir/unlikelyname7
echo halt > $d/ga/ctl
unmount $d/g; unmount $d/ga; unmount $d/gd
unmount $d/m
# again, by the other key
sed 1d $d/grec | disk/crypt -r $d/gimg $d/m
disk/gefs -c $d/m/data
echo check1 $status
disk/gefs -M main:$d/g -M adm:$d/ga -M dump:$d/gd $d/m/data
cat $d/g/hello | sed 's/^/gefs /'
cmp $d/plain $d/g/big && echo gefs big same
echo gefs files `{ls $d/g/dir | wc -l} snap `{ls $d/gd/s1/dir | wc -l}
echo halt > $d/ga/ctl
unmount $d/g; unmount $d/ga; unmount $d/gd
unmount $d/m

# gefs opening the volume itself: the same file system, no server between
disk/gefs -K -c $d/gimg < $d/g1 >[2] /dev/null
echo direct check $status
disk/gefs -K -M main:$d/g -M adm:$d/ga $d/gimg < $d/g1
cat $d/g/hello | sed 's/^/direct /'
cmp $d/plain $d/g/big && echo direct big same
echo written with no server between > $d/g/direct
echo halt > $d/ga/ctl
unmount $d/g; unmount $d/ga
disk/gefs -K $d/gimg < $d/g1 >[2=1] | sed 's/^/direct stdin /'
echo wrong-wrong-wrong | disk/gefs -K -c $d/gimg >[2=1] | sed 1q | sed 's/^/direct badkey /'
disk/gefs -c $d/gimg >[2=1] | sed 1q | sed 's/^/direct nokey /'
disk/gefs -K -c $d/plain < $d/g1 >[2=1] | sed 1q | sed 's/^/direct notvol /'
disk/crypt keep -r $d/gimg < $d/g1
disk/gefs -c $d/gimg >[2] /dev/null
echo direct kept $status
disk/gefs -M main:$d/g -M adm:$d/ga $d/gimg
cat $d/g/direct | sed 's/^/direct /'
echo halt > $d/ga/ctl
unmount $d/g; unmount $d/ga
disk/crypt forget $d/gimg
# and through the server it is the same file system still
disk/crypt -r $d/gimg $d/m < $d/g1
disk/gefs -c $d/m/data >[2] /dev/null
echo layered after direct $status
unmount $d/m
echo done
