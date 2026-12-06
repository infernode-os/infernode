#!/dis/sh.dis
#
# bt9p(4) on an HCI device (#1330: hci(3)'s data, ctl and status), with
# btmock(4) standing in for the radio at <dir>/data, a status that says
# "transport", and a ctl that is a plain file, so what bt9p wrote to it
# can be read back:
#
#  - bt9p puts the device's line back to the ROM's 115200 before its
#    first command: the device keeps its rate across opens, and a bt9p
#    after one that went to 3 Mbaud found the controller, reset to
#    115200, talking at the other rate;
#  - "baud" reaches the device's ctl, beside its data file: the check
#    before the rate change looked only for the serial port's <data>ctl,
#    and refused every rate change on an HCI device.
#
load std

if {! ftest -f /dis/bt9p.dis} {
	raise 'skip:bt9p.dis not built'
}
if {! ftest -f /dis/btmock.dis} {
	raise 'skip:btmock.dis not built'
}

MNT=/tmp/bthcidev
H=$MNT/hci0
mkdir -p $H $MNT/factotum
echo transport mock > $H/status
echo -n > $H/ctl
KEYS=/tmp/bthcidev-keys
rm -f $KEYS
echo -n > $KEYS
auth/factotum -s factotum.bt_hcidev -m $MNT/factotum
# btmock elsewhere, its file bound in: it serves a ctl of its own at
# <path>ctl, which an HCI device does not have, and the old check found it
mkdir -p $MNT/mock
btmock -a 'b8:27:eb:00:00:43' $MNT/mock/radio &
sleep 1
echo -n > $H/data
bind $MNT/mock/radio $H/data
bt9p -t $H/data -m $MNT -k $KEYS -f $MNT/factotum
BT=$MNT/bt

v=`{cat $H/ctl}
if {! ~ $"v 'baud 115200'} {
	raise 'fail:bt9p did not set the device to 115200 before its first command: '^$"v
}
v=`{grep '^transport ' $BT/status}
if {! ~ $"v 'transport '^$H^'/data'} {
	raise 'fail:transport in status: '^$"v
}
echo up > $BT/ctl

# the rate change: the controller told (btmock takes the vendor
# command), then the host's side through the device's own ctl
echo -n > $H/ctl
echo baud 3000000 > $BT/ctl
v=`{cat $H/ctl}
if {! ~ $"v 'baud 3000000'} {
	raise 'fail:the device was not told the new rate: '^$"v
}

echo PASS
