#!/dis/sh.dis
# The Inferno side of tests/host/volumes_test.sh: /tmp is the test's
# directory, with empty files a.img and b.img and one, used, that holds
# something.
load std
auth/factotum -m /mnt/factotum
d=/tmp
home=$d/home
mkdir -p $home
v=/lib/sh/volumes
echo 'list0' `{sh -n $v | wc -l}
sh -n $v new $d/a.img $d/ma > $d/akeys
echo new $status keys `{wc -l < $d/akeys}
sh -n $v new $d/b.img $d/mb raw > $d/bkeys
sh -n $v | sed 's/^/list1 /'
sh -n $v new $d/a.img $d/mx >[2=1] | sed 's/^/again /'
sh -n $v new $d/used $d/mu >[2=1] | sed 1q | sed 's/^/used /'
sh -n $v new $d/c.img $d/ma >[2=1] | sed 's/^/samedir /'
sh -n $v add $d/c.img $d/mc >[2=1] | sed 's/^/notvol /'
sh -n $v new $d/c.img $d/mc ext4 >[2=1] | sed 's/^/badfs /'
sh -n $v open /nowhere >[2=1] | sed 's/^/unlisted /'
sh -n $v open | sed 's/^/unattended /'
echo wrong-wrong | sh -n $v open -r $d/a.img >[2=1] | sed 1q | sed 's/^/badkey /'
sed 1q $d/akeys | sh -n $v open -r $d/a.img | sed 's/^/byrecovery /'
sh -n $v | sed 's/^/list2 /'
echo kept on an encrypted volume > $d/ma/f
sh -n $v open | sed 's/^/already /'
sh -n $v lock $d/a.img | sed 's/^/lock /'
ftest -e $d/ma/f && echo STILL THERE
sh -n $v lock $d/a.img | sed 's/^/lock2 /'
sed 1q $d/akeys | disk/crypt keep -r $d/a.img
sed 1q $d/bkeys | disk/crypt keep -r $d/b.img
# as the login runs it
sh -n $v login >[2=1] | sed 's/^/boot: volumes: /'
cat $d/ma/f | sed 's/^/file /'
sh -n $v | sed 's/^/list3 /'
sh -n $v lock $d/a.img > /dev/null
sh -n $v lock $d/b.img | sed 's/^/rawkeptlock /'
disk/crypt forget $d/b.img
# the raw one: its data file, by the other recovery key
sed 1d $d/bkeys | sh -n $v open -r $d/b.img | sed 's/^/raw /'
ls -l $d/mb/data | sed 's/^/rawfile /'
sh -n $v lock $d/b.img | sed 's/^/rawlock /'
# by a password: a slot added by a recovery key, then open -p
{sed 1q $d/bkeys; echo 'the volume phrase'} | disk/crypt slot password -r $d/b.img word >[2] /dev/null
echo 'the volume phrase' | sh -n $v open -p $d/b.img | sed 's/^/rawpw /'
sh -n $v lock $d/b.img > /dev/null
echo 'the volume phrasf' | sh -n $v open -p $d/b.img >[2=1] | sed 1q | sed 's/^/rawpwbad /'
{sed 1q $d/akeys; echo 'the volume phrase'} | disk/crypt slot password -r $d/a.img word >[2] /dev/null
echo 'the volume phrase' | sh -n $v open -p $d/a.img | sed 's/^/gefspw /'
sh -n $v lock $d/a.img > /dev/null
sh -n $v rm $d/b.img
sh -n $v rm $d/b.img >[2=1] | sed 's/^/rmagain /'
sh -n $v | sed 's/^/list4 /'
sh -n $v add $d/b.img $d/mb raw
sh -n $v | sed 's/^/list5 /'
# a volume with a slot for a security key, not kept: the login waits
# for the key in the background and opens it when it is touched
mkdir $d/key
bind -c '#svolumeskey' $d/key
/dis/tests/fakekey.dis touch one $d/key
sh -n $v new $d/c.img $d/mc > $d/ckeys
sed 1q $d/ckeys | disk/crypt slot add -r $d/c.img yubi $d/key >[2] /dev/null
sh -n $v login >[2=1] | sed 's/^/login /'
sleep 4
sh -n $v | sed 's/^/list6 /'
sh -n $v lock $d/c.img > /dev/null
sh -n $v bogus >[2=1] | sed 1q | sed 's/^/usage /'
echo done
echo halt > /dev/sysctl
