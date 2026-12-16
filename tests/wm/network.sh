#!/dis/sh.dis
#
# wm/settings's Network panel, for tests/host/settings_network_test.sh
# (not a test: the runner runs every script in tests/inferno): Wi-Fi
# from files laid out as ether4330 serves them (ifstats, a clone whose
# conversation's data holds scan lines, an ipifc bound to it), and
# Bluetooth from bt9p over btmock(4), a classic device that pairs by
# confirmation and an LE mouse among its neighbours. The steps are
# /tmp/steps.sh, written by the host test, in the functions below:
# shot NAME (a screenshot, /tmp/NAME.img), click X Y, type TEXT,
# check NAME COMMAND (an R line of its output). nofakenet, nobt and
# stall, set, change what is served (below).
#
load std file2chan
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
fn shot { scap /tmp/$1.img >[2] /dev/null; echo R shot $1 }
fn type { echo -n $1 > /dev/keyboard }
fn check { n=$1; *=${tl $*}; c=$"*; echo R $n `{sh -c $c >[2=1]} }

# Wi-Fi, as ether4330 and IP would serve it
W=/tmp/fakenet
mkdir -p $W/ether1/0 $W/ipifc/0
{
	echo 'radio: present'
	echo 'channel: 5'
	echo 'rate: 72.0 Mbit/s'
	echo 'rssi: -30 dBm'
	echo 'essid: Home Net'
	echo 'crypt: wpa2'
	echo 'status: associated'
} > $W/ether1/ifstats
echo 'link: 1' > $W/ether1/stats
echo 'b827eb000042' > $W/ether1/addr
echo 0 > $W/ether1/clone
{
	echo '6620e31bd936 5 0 -31 wpa2 Home Net'
	echo '6620e31bd937 5 0 -45 wpa2 Home Net'
	echo 'a0b1c2d3e4f5 11 0 -72 wpa Neighbour''s "Net"'
	echo 'deadbeef0001 6 0 -55 open Cafe'
} > $W/ether1/0/data
{
	echo 'device /net/ether1 maxtu 1514'
	echo '	192.168.1.149 /120 192.168.1.0 1 1'
} > $W/ipifc/0/status
if {~ $#nofakenet 0} { bind -b $W /net }

# stall=1: the radio's ifstats and every file of /net/bt never answer
if {! ~ $#stall 0} {
	file2chan /chan/hang {rblock} {}
	mkdir -p /tmp/sb/bt
	for f in status ctl scan lescan pair paired {
		echo > /tmp/sb/bt/$f
		bind /chan/hang /tmp/sb/bt/$f
	}
	bind -b /tmp/sb /net
	bind /chan/hang $W/ether1/ifstats
	nobt=1
}

# Bluetooth: btmock's controller, bt9p on it, a factotum for its keys
auth/factotum
if {~ $#nobt 0} {
	btmock -a 'b8:27:eb:00:00:42' -n 'bb:bb:bb:bb:bb:02 0x000540 -50 sspdev ssp' -n 'ee:ee:ee:ee:ee:05 0x000000 -55 mockmouse le' -t 100 /chan/btmock &
	sleep 1
	bt9p -t /chan/btmock -m /net -k /tmp/btkeys
	echo up > /net/bt/ctl
}

wm/settings -c network &
sleep 5
echo R windows `{cat /chan/wmwindows}
run /tmp/steps.sh
echo R alive `{ps | grep ' Settings$' | wc -l}
echo R procs `{ps | grep Settings | wc -l}
echo R done
echo halt > '#c/sysctl'
