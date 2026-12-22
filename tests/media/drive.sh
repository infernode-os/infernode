#!/dis/sh.dis
#
# media(3) through its files, for tests/host/media_test.sh: $1 the
# test's directory.  A write refused ends its shell, so each has one.
#
load std
d=$1
bind '#Ω' /mnt
ls '#Ω' > $d/ls
sh -c 'cat /mnt/volume' > $d/start >[2] $d/err.start
sh -c 'cat /mnt/playing' > $d/playing0 >[2] /dev/null
fn vol {
	sh -c 'echo '^$"2^' '^$"3^' > /mnt/volume' >[2] $d/err.$1
	cat /mnt/volume > $d/$1 >[2] /dev/null
}
vol set media 20
vol up media +10
vol down media -5
vol top media +100
vol mute media mute
vol unmute media unmute
vol ring ring 10
vol zero media 0
vol over media 101
vol word media loud
vol bare media ''
vol none banana 5
vol signs media +-5
# two lines in one write, the second no good: neither is done
sh -c 'echo ''media 77
media 500'' > /mnt/volume' >[2] $d/err.two
cat /mnt/volume > $d/two >[2] /dev/null
for k in play pause next stop bogus {
	sh -c 'echo '^$k^' > /mnt/ctl' >[2] $d/err.$k
	cat /mnt/playing > $d/playing.$k >[2] /dev/null
}
echo R done
echo halt > /dev/sysctl
