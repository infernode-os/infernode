#!/dis/sh.dis
#
# alarmfs(4) through its files, for tests/host/alarmfs_test.sh: $1 the
# test's directory, $2 which part.  A write refused ends its shell, so
# each has one.
#
load std
(d part)=$*
mkdir -p /tmp/alm
fn put {sh -c 'echo '^$"2^' > /tmp/alm/ctl' >[2] $d/err.$1}

if {~ $part refuse} {
	alarmfs -S -m /tmp/alm -f $d/store
	ls /tmp/alm > $d/ls
	cat /tmp/alm/list > $d/empty
	n=0
	for w in 'add' 'add soon' 'add +' 'add +10' 'add +10x' 'add +5m5m' 'add +5s5m' 'add 25:00' 'add 9:5' 'add 2026-02-30T09:00' 'add 2020-01-01T09:00' 'add +9999d' 'add +99999999999s' 'cancel' 'cancel 7' 'cancel x' 'done now' 'sing' {
		sh -c 'echo '^$w^' > /tmp/alm/ctl' >[2] $d/one
		if {ftest -s $d/one} {echo refused: $w} {echo TAKEN: $w}
	} > $d/refused
	cat /tmp/alm/list > $d/still
	# a line of its own cannot be written into another's words
	echo 'add +1h tea' > /tmp/alm/ctl
	echo -n 'add +2h two
9 9 9 set false' > /tmp/alm/ctl
	echo 'add +1h30m' > /tmp/alm/ctl
	cat /tmp/alm/list > $d/order
	put c2 'cancel 1'
	cat /tmp/alm/list > $d/after
	echo cancel all > /tmp/alm/ctl
	cat /tmp/alm/list > $d/none
}
if {~ $part ring} {
	echo > $d/wake
	alarmfs -S -m /tmp/alm -f $d/store -w $d/wake
	# two readers, each told; the write after an alarm far off sooner than it
	cat /tmp/alm/event > $d/ev1 &
	cat /tmp/alm/event > $d/ev2 &
	sleep 1
	echo 'add +1h far' > /tmp/alm/ctl
	echo 'add +3s near one' > /tmp/alm/ctl
	date -n > $d/t0
	{echo +5s asked >[1=0]; cat} <> /tmp/alm/new > $d/new
	sleep 4
	cat /tmp/alm/list > $d/due
	cp $d/wake $d/wake.far
	echo done > /tmp/alm/ctl
	cat /tmp/alm/list > $d/done
	sleep 3
	cp $d/ev1 $d/ev1.end
	cp $d/ev2 $d/ev2.end
}
if {~ $part keep1} {
	alarmfs -S -m /tmp/alm -f $d/store
	echo 'add +2s while away' > /tmp/alm/ctl
	echo 'add +1h later' > /tmp/alm/ctl
}
if {~ $part keep2} {
	alarmfs -S -m /tmp/alm -f $d/store
	sleep 1
	cat /tmp/alm/event > $d/late &
	sleep 1
	cp $d/late $d/late.end
	echo add +2h next > /tmp/alm/ctl
	cat /tmp/alm/list > $d/kept
}
if {~ $part sound} {
	# alarmring, over plain files for the speech service
	mkdir -p $d/speech /mnt/media /mnt/alarm /mnt/speech
	echo > $d/speech/chime
	echo > $d/speech/say
	bind $d/speech /mnt/speech
	alarmfs -S -m /mnt/alarm -f $d/store
	bind '#Ω' /mnt/media
	sh /lib/sh/alarmring &
	sleep 1
	echo 'add +1s $home `{echo no} ; Tea; is ready' > /mnt/alarm/ctl
	sleep 3
	cp /mnt/media/volume $d/vol.loud
	cp $d/speech/chime $d/chime.end
	cp $d/speech/say $d/say.end
	echo done > /mnt/alarm/ctl
	echo > $d/speech/chime
	sleep 7
	cp $d/speech/chime $d/chime.after
	cp /mnt/media/volume $d/vol.after
}
if {~ $part tool} {
	# the alarm tool, by tools9p, in an agent's name space: local times
	# are this machine's, whose zone it can read and not change
	mkdir -p $d/locale /mnt/alarm
	echo 'NST -12600 NST -12600' > $d/locale/timezone
	bind -b $d/locale /locale
	alarmfs -m /mnt/alarm -f $d/store
	/dis/veltro/tools9p.dis -m /tool alarm read write list >[2] /dev/null &
	sleep 3
	echo 'set 09:00 Good morning.' > /tool/alarm/ctl
	cat /tool/alarm/ctl > $d/set
	cat /mnt/alarm/list > $d/list
	echo list > /tool/alarm/ctl
	cat /tool/alarm/ctl > $d/tlist
	echo /locale/timezone > /tool/read/ctl
	cat /tool/read/ctl > $d/tzone
	echo /locale/timezone UTC 0 UTC 0 > /tool/write/ctl
	cat /tool/write/ctl > $d/twrite
	echo /mnt/alarm > /tool/list/ctl
	cat /tool/list/ctl > $d/tls
	cat /locale/timezone > $d/zone
	echo 'set never' > /tool/alarm/ctl
	cat /tool/alarm/ctl > $d/bad
	echo 'cancel all' > /tool/alarm/ctl
	cat /tool/alarm/ctl > /dev/null
	cat /mnt/alarm/list > $d/none
}
echo R done
echo halt > /dev/sysctl
