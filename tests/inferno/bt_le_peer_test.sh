#!/dis/sh.dis
#
# bt9p(4) with LE peripherals that behave as real ones do, on
# btmock(4): found on a Zero 2 W with a Microsoft mouse, which
#
#  - asks the central an ATT request as soon as it is connected (Read
#    By Type for Central Address Resolution) and hangs the link up
#    when it is not answered: ATT's 30 s transaction limit. bt9p
#    answered no request, so the mouse dropped every link 30 s in;
#  - sleeps until it is moved, and wakes when it likes: a dial's
#    15 s for reaching the peer ran on through the setup after the
#    link was up, so a mouse that woke 13 s in was hung up in the
#    middle of its GATT discovery ("connection timed out").
#
# Here the asking mouse hangs up after 3 s (30 ticks of 100 ms)
# unanswered, the late one wakes 14.8 s after each LE Create
# Connection, and one sleeps past any dial.
#
load std

if {! ftest -f /dis/bt9p.dis} {
	raise 'skip:bt9p.dis not built'
}
if {! ftest -f /dis/btmock.dis} {
	raise 'skip:btmock.dis not built'
}

MNT=/tmp/btle
mkdir -p $MNT/chan $MNT/factotum
KEYS=/tmp/btle-keys
rm -f $KEYS
echo -n > $KEYS
auth/factotum -s factotum.bt_le -m $MNT/factotum
btmock -a 'b8:27:eb:00:00:42' -n 'ee:ee:ee:ee:ee:07 0x000000 -55 askmouse le' -n 'ee:ee:ee:ee:ee:08 0x000000 -55 latemouse le' -n 'ee:ee:ee:ee:ee:09 0x000000 -55 deepmouse le' -A 'ee:ee:ee:ee:ee:07' -T 30 -W 'ee:ee:ee:ee:ee:08 148' -W 'ee:ee:ee:ee:ee:09 400' -t 100 $MNT/chan/btmock &
sleep 1
bt9p -t $MNT/chan/btmock -m $MNT -k $KEYS -f $MNT/factotum
BT=$MNT/bt
echo up > $BT/ctl
echo pairable on > $BT/ctl

# the asking mouse: answered, so it stays
{
	id=`{read 10}
	echo 'connect ee:ee:ee:ee:ee:07!hid' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Connected boot-mouse'} {
		raise 'fail:the asking mouse did not connect: '^$"v
	}
	sleep 5
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Connected boot-mouse'} {
		raise 'fail:the asking mouse hung up, its request unanswered: '^$"v
	}
	v=`{grep '^links ' $BT/status}
	if {! ~ $"v 'links 1'} {
		raise 'fail:the asking mouse''s link went: '^$"v
	}
	v=`{grep '^answered ' $MNT/chan/btmockctl}
	if {! ~ $"v 'answered 1'} {
		raise 'fail:its request was not answered once: '^$"v
	}
	echo 'notify ee:ee:ee:ee:ee:07 01 05 fb' > $MNT/chan/btmockctl
	v=`{read 100 < $BT/$id/data | xd -1x}
	if {! ~ $"v *'01 05 fb'*} {
		raise 'fail:a report after its request did not arrive: '^$"v
	}
	echo hangup >[1=0]
} <> $BT/clone
sleep 1

# the late mouse: it wakes 14.8 s into the dial, and the setup after
# its link is up is not cut short by the time it took to wake
{
	id=`{read 10}
	t0=`{cat /dev/time}
	echo 'connect ee:ee:ee:ee:ee:08!hid' >[1=0]
	t1=`{cat /dev/time}
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Connected boot-mouse'} {
		raise 'fail:the mouse that woke late was not connected: '^$"v
	}
	v=`{grep 'proto=btltk' $MNT/factotum/ctl | grep 'addr=ee:ee:ee:ee:ee:08'}
	if {~ $#v 0} {
		raise 'fail:the mouse that woke late was not paired: no LTK in factotum'
	}
	echo 'notify ee:ee:ee:ee:ee:08 01 02 03' > $MNT/chan/btmockctl
	v=`{read 100 < $BT/$id/data | xd -1x}
	if {! ~ $"v *'01 02 03'*} {
		raise 'fail:a report from the mouse that woke late: '^$"v
	}
	echo hangup >[1=0]
} <> $BT/clone
sleep 1

# the deep sleeper: the dial ends when its time is up, the controller
# is told to stop, and no link is left
{
	id=`{read 10}
	if {echo 'connect ee:ee:ee:ee:ee:09!hid' >[1=0] >[2] /dev/null} {
		raise 'fail:a device that never woke was connected'
	}
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Hangup connection timed out'} {
		raise 'fail:status of a dial nobody answered: '^$"v
	}
} <> $BT/clone
sleep 1
v=`{grep '^links ' $BT/status}
if {! ~ $"v 'links 0'} {
	raise 'fail:a link was left after the dial gave up: '^$"v
}

echo PASS
