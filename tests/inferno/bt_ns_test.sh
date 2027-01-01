#!/dis/sh.dis
#
# Namespace-contract test for bt9p(4): the /net/bt tree as
# docs/BLUETOOTH.md specifies it, served over btmock(4) so that it
# runs on any machine with no radio and no kernel. Asserts the files
# and their modes, the ctl verbs and their refusals, addr and status
# before and after up, a streaming scan, the event stream, and the
# exclusive hci file.
#
# Both servers are mounted under /tmp rather than /net: a test must
# not change the namespace it was started in more than it has to, and
# bt9p -m says where the tree goes.
#

load std

if {! ftest -f /dis/bt9p.dis} {
	raise 'skip:bt9p.dis not built'
}
if {! ftest -f /dis/btmock.dis} {
	raise 'skip:btmock.dis not built'
}

MNT=/tmp/btns
mkdir -p $MNT
mkdir -p $MNT/chan

HCD=/tmp/btns.hcd
KEYS=/tmp/btns-keys
rm -f $KEYS
# a keys file from before the one-key-per-peer rule: the same peer three
# times, the last line the current key. Loading keeps one and rewrites.
echo 'key proto=btlink addr=99:99:99:99:99:99 type=4 !key=00000000000000000000000000000001' > $KEYS
echo 'key proto=btlink addr=99:99:99:99:99:99 type=4 !key=00000000000000000000000000000002' >> $KEYS
echo 'key proto=btlink addr=98:98:98:98:98:98 type=4 !key=00000000000000000000000000000009' >> $KEYS
echo 'key proto=btlink addr=99:99:99:99:99:99 type=4 !key=00000000000000000000000000000003' >> $KEYS
btmock -a 'b8:27:eb:00:00:42' -n '94:bb:43:44:61:04 0x1c010c -61 hephaestus' -n 'aa:bb:cc:dd:ee:ff 0x000104 -80' -n 'aa:aa:aa:aa:aa:01 0x000540 -50 oldkbd pin=1234' -n 'bb:bb:bb:bb:bb:02 0x000540 -50 sspdev ssp' -n 'cc:cc:cc:cc:cc:03 0x000540 -50 sspdev2 ssp' -n 'dd:dd:dd:dd:dd:04 0x000540 -50 caller ssp' -n 'ee:ee:ee:ee:ee:05 0x000000 -55 mockmouse le' -n 'ee:ee:ee:ee:ee:06 0x000000 -60 modernmouse lereport' -t 100 -H $HCD $MNT/chan/btmock &
sleep 1
if {! ftest -f $MNT/chan/btmock} {
	raise 'fail:btmock did not serve its file'
}

# factotum, for the pairing keys: our own, at a mount point of our own
# and under a srv name of its own (#sfactotum is one name for the whole
# emulator).  Not one that seems to be running: a plain file left at
# /mnt/factotum/ctl looks like one, and the link key would go nowhere.
if {! ftest -f /dis/auth/factotum.dis} {
	raise 'skip:no factotum'
}
FACT=$MNT/factotum
mkdir -p $FACT
auth/factotum -s factotum.bt_ns -m $FACT
sleep 1
if {! ftest -f $FACT/ctl} {
	raise 'fail:factotum did not start'
}

# An audit sink, so that what bt9p records can be checked: a plain
# file where auditfs would be, holding the last record written at its
# start (the module opens and writes at offset 0; auditfs appends and
# seals), so a check is a prefix match.
AUDIT=$MNT/audit
mkdir -p $AUDIT
echo -n > $AUDIT/log
if {! ftest -d /mnt/audit} {
	mkdir -p /mnt/audit
}
bind $AUDIT /mnt/audit
bt9p -t $MNT/chan/btmock -m $MNT -f $FACT -k $KEYS
sleep 1
BT=$MNT/bt

# The tree.
for (f in addr status ctl scan lescan event hci pair) {
	if {! ftest -f $BT/$f} {
		raise 'fail:'^$f^' missing'
	}
}
if {! ftest -f $BT/clone} {
	raise 'fail:clone missing'
}

# Modes: ctl is write-only, addr and status read-only. The failing
# open must happen inside a command, not a sh redirection.
if {cat $BT/ctl > /dev/null >[2] /dev/null} {
	raise 'fail:ctl is readable (mode should be 220)'
}
if {cp /dev/null $BT/status >[2] /dev/null} {
	raise 'fail:status is writable (mode should be 444)'
}
if {cp /dev/null $BT/addr >[2] /dev/null} {
	raise 'fail:addr is writable (mode should be 444)'
}

# Before up: status says so, addr is an error rather than a guess.
v=`{cat $BT/status | grep '^up '}
if {! ~ $"v 'up 0'} {
	raise 'fail:status before up: '^$"v
}
if {cat $BT/addr > /dev/null >[2] /dev/null} {
	raise 'fail:addr readable before up'
}

# ctl refusals answer with an error, never silence.
if {echo frobnicate > $BT/ctl >[2] /dev/null} {
	raise 'fail:unknown ctl verb was accepted'
}
if {echo firmware /n/dos/firmware/no-such.hcd > $BT/ctl >[2] /dev/null} {
	raise 'fail:firmware accepted a file that does not exist'
}
if {echo baud 115200 > $BT/ctl >[2] /dev/null} {
	raise 'fail:baud accepted on a transport with no ctl file'
}
if {echo scan 0 > $BT/ctl >[2] /dev/null} {
	raise 'fail:scan 0 accepted'
}
if {echo discoverable maybe > $BT/ctl >[2] /dev/null} {
	raise 'fail:discoverable maybe accepted'
}

# up: reset the controller and learn who it is.
echo up > $BT/ctl
v=`{grep '99:99:99:99:99:99' $KEYS | wc -l}
if {! ~ $"v 1} {
	raise 'fail:superseded keys were not dropped from the keys file: '^$"v^' lines'
}
v=`{grep '99:99:99:99:99:99' $KEYS}
if {! ~ $"v *0000003} {
	raise 'fail:the wrong key survived the rewrite: '^$"v
}
v=`{grep '98:98:98:98:98:98' $KEYS | wc -l}
if {! ~ $"v 1} {
	raise 'fail:an unrelated key was lost in the rewrite'
}
v=`{cat $BT/addr}
if {! ~ $"v 'b8:27:eb:00:00:42'} {
	raise 'fail:addr after up: '^$"v
}
v=`{cat $BT/status | grep '^up '}
if {! ~ $"v 'up 1'} {
	raise 'fail:status after up: '^$"v
}
v=`{cat $BT/status | grep '^hci '}
if {! ~ $"v 'hci 4.2 lmp 4.2 manufacturer 15 (Broadcom)'} {
	raise 'fail:version line: '^$"v
}
v=`{cat $BT/status | grep '^name '}
if {! ~ $"v 'name btmock'} {
	raise 'fail:name from the controller: '^$"v
}

# The settable things, and that status reflects them.
echo name infer node > $BT/ctl
echo class 0x1c0104 > $BT/ctl
echo discoverable on > $BT/ctl
v=`{cat $BT/status | grep '^name '}
if {! ~ $"v 'name infer node'} {
	raise 'fail:name after write: '^$"v
}
v=`{cat $BT/status | grep '^class '}
if {! ~ $"v 'class 0x1c0104'} {
	raise 'fail:class after write: '^$"v
}
v=`{cat $BT/status | grep '^discoverable '}
if {! ~ $"v 'discoverable 1'} {
	raise 'fail:discoverable after write: '^$"v
}

# pagescan: 640 24 interlaced until set; then what was set, kept
# across a reset and up (the radio forgets it); out of range refused
v=`{cat $BT/status | grep '^pagescan '}
if {! ~ $"v 'pagescan 640 24 interlaced'} {
	raise 'fail:pagescan before one was set: '^$"v
}
for(bad in '10 22' '2600 22' '100 200' '640 24 sideways' '640') {
	if {echo pagescan $bad > $BT/ctl >[2] /dev/null} {
		raise 'fail:pagescan '^$bad^' accepted'
	}
}
echo pagescan 1280 12 standard > $BT/ctl
echo reset > $BT/ctl
echo up > $BT/ctl
v=`{cat $BT/status | grep '^pagescan '}
if {! ~ $"v 'pagescan 1280 12 standard'} {
	raise 'fail:pagescan after a reset and up: '^$"v
}

# bdaddr: the vendor write, then what the controller reports is what
# addr says. A malformed address is refused before anything is sent.
if {echo bdaddr not-an-address > $BT/ctl >[2] /dev/null} {
	raise 'fail:bdaddr took a malformed address'
}
echo bdaddr b8:27:eb:ca:4c:8e > $BT/ctl
v=`{cat $BT/addr}
if {! ~ $"v 'b8:27:eb:ca:4c:8e'} {
	raise 'fail:addr after bdaddr: '^$"v
}
echo bdaddr b8:27:eb:00:00:42 > $BT/ctl	# back to the mock's own; it keeps what it is told

# A scan: one line per device, written once its name is known -- a
# Remote Name Request after the inquiry -- EOF after the last. Two
# devices were given to the mock, one with a name; the other's name
# request is a page timeout, and it goes out as "-".
echo scan 1 > $BT/ctl
scan=`{cat $BT/scan}
n=`{cat $BT/scan | wc -l}
if {! ~ $"n 6} {
	raise 'fail:scan returned '^$"n^' lines, wanted 6 (every device given to the mock)'
}
if {! ~ $"scan *94:bb:43:44:61:04*0x1c010c*-61*hephaestus*} {
	raise 'fail:scan is missing the first device or its name: '^$"scan
}
if {! ~ $"scan *aa:bb:cc:dd:ee:ff*0x000104*-80*-*} {
	raise 'fail:scan is missing the nameless second device: '^$"scan
}

# An LE scan: one line per device heard, address type, RSSI, the
# name from its advertising data; EOF when the scan time is up.  The
# mock advertises on its tick, so a second was not always time enough
# to hear all eight on a slow runner (interpreted, on CI's macOS).
echo scan 3 > $BT/ctl
le=`{cat $BT/lescan}
n=`{cat $BT/lescan | wc -l}
if {! ~ $"n 8} {
	raise 'fail:lescan returned '^$"n^' lines, wanted 8 (every device given to the mock advertises)'
}
if {! ~ $"le *94:bb:43:44:61:04*public*-61*hephaestus*} {
	raise 'fail:lescan is missing the first device: '^$"le
}
if {! ~ $"le *aa:bb:cc:dd:ee:ff*public*-80*-*} {
	raise 'fail:lescan is missing the second device: '^$"le
}
v=`{cat $BT/status | grep '^scans '}
if {! ~ $"v 'scans 4'} {
	raise 'fail:scans counted: '^$"v
}

# The event stream: a reader parked on it sees the inquiry's events go
# by. Its output goes beside the mount, not under it: a mount without
# MCREATE forbids creation, which is right for /net/bt.
EV=/tmp/btns-events
read 4000 < $BT/event > $EV &
sleep 1
cat $BT/scan > /dev/null
sleep 1
ev=`{cat $EV}
rm -f $EV
if {! ~ $"ev *'event 0x22'*} {
	raise 'fail:event stream did not show an Inquiry Result: '^$"ev
}

# hci is exclusive, and holding it lends the controller away.
sleep 3 <> $BT/hci &
sleep 1
if {cat $BT/hci > /dev/null >[2] /dev/null} {
	raise 'fail:hci opened twice'
}
if {echo reset > $BT/ctl >[2] /dev/null} {
	raise 'fail:ctl talked to the controller while hci was held'
}
sleep 3
# An address set by bdaddr (btboardaddr's) is written again after the
# patch, whose Launch_RAM puts back the chip's own, as a turn off and on
# in Settings does; the board kept the default every board shares.
echo bdaddr b8:27:eb:ca:4c:8e > $BT/ctl
echo reset > $BT/ctl
v=`{cat $BT/status | grep '^up '}
if {! ~ $"v 'up 0'} {
	raise 'fail:status after reset: '^$"v
}

# The patch upload: name the file, and the next up sends its records
# -- Download_Minidriver, each record, Launch_RAM -- then resets and
# asks again. Status says how many went.
echo firmware $HCD > $BT/ctl
v=`{cat $BT/status | grep '^firmware '}
if {! ~ $"v 'firmware '^$HCD^' (not uploaded yet)'} {
	raise 'fail:firmware named but status says: '^$"v
}
echo up > $BT/ctl
v=`{cat $BT/status | grep '^firmware '}
if {! ~ $"v 'firmware '^$HCD^' (uploaded 3 records)'} {
	raise 'fail:after up with firmware, status says: '^$"v
}
v=`{cat $BT/addr}
if {! ~ $"v 'b8:27:eb:ca:4c:8e'} {
	raise 'fail:addr after patched up: '^$"v
}
echo bdaddr b8:27:eb:00:00:42 > $BT/ctl
rm -f $HCD

# Conversations. clone yields a directory; connect to the mock's echo
# PSM waits for the L2CAP channel, then one SDU written is one SDU
# read back; hangup closes it; the last close frees the directory.
# The clone fd is held open for the block, as dial(2) holds it: a
# conversation lives while a file of it is open.
{
	id=`{read 10}
	if {! ftest -d $BT/$id} {
		raise 'fail:clone did not make a conversation directory'
	}
	for (f in ctl data status local remote listen) {
		if {! ftest -f $BT/$id/$f} {
			raise 'fail:conversation is missing '^$f
		}
	}
	v=`{cat $BT/$id/status}
	if {! ~ $"v Closed} {
		raise 'fail:new conversation status: '^$"v
	}
	echo 'connect 94:bb:43:44:61:04!0x1001' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Connected} {
		raise 'fail:status after connect: '^$"v
	}
	v=`{cat $BT/$id/remote}
	if {! ~ $"v '94:bb:43:44:61:04!4097'} {
		raise 'fail:remote: '^$"v
	}
	v=`{cat $BT/$id/local}
	if {! ~ $"v 'b8:27:eb:00:00:42!4097'} {
		raise 'fail:local: '^$"v
	}
	echo -n 'one sdu over l2cap' > $BT/$id/data
	v=`{read 100 < $BT/$id/data}
	if {! ~ $"v 'one sdu over l2cap'} {
		raise 'fail:echo round trip: '^$"v
	}
	echo -n second > $BT/$id/data
	v=`{read 100 < $BT/$id/data}
	if {! ~ $"v second} {
		raise 'fail:second round trip: '^$"v
	}
	echo hangup >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Closed} {
		raise 'fail:status after hangup: '^$"v
	}
	CONV=$id
} <> $BT/clone
sleep 1
if {ftest -d $BT/$CONV} {
	raise 'fail:conversation directory survived its last close'
}

# Refusals say why: a PSM the peer does not serve, a device that is
# not there.
{
	id=`{read 10}
	if {echo 'connect 94:bb:43:44:61:04!0x1005' >[1=0] >[2] /dev/null} {
		raise 'fail:connect to an unserved PSM succeeded'
	}
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Hangup connection refused: PSM not supported'} {
		raise 'fail:status after refusal: '^$"v
	}
} <> $BT/clone
{
	if {echo 'connect 00:11:22:33:44:55!0x1001' >[1=0] >[2] /dev/null} {
		raise 'fail:connect to an absent device succeeded'
	}
} <> $BT/clone
{
	if {echo 'connect nonsense' >[1=0] >[2] /dev/null} {
		raise 'fail:a malformed connect was accepted'
	}
} <> $BT/clone

# announce and listen: the mock's peer calls in on the PSM, the listen
# open returns with the accepted conversation's number, data flows
# both ways, and the peer records what it got.
{
	id=`{read 10}
	echo 'announce 0x1003' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Listen} {
		raise 'fail:status after announce: '^$"v
	}
	echo 'call 94:bb:43:44:61:04 0x1003 ping from peer' > $MNT/chan/btmockctl
	{
		nid=`{read 10}
		v=`{cat $BT/$nid/status}
		if {! ~ $"v Connected} {
			raise 'fail:accepted conversation status: '^$"v
		}
		v=`{cat $BT/$nid/remote}
		if {! ~ $"v '94:bb:43:44:61:04!4099'} {
			raise 'fail:accepted remote: '^$"v
		}
		v=`{read 100 < $BT/$nid/data}
		if {! ~ $"v 'ping from peer'} {
			raise 'fail:what the peer sent: '^$"v
		}
		echo -n 'pong from host' > $BT/$nid/data
		sleep 1
		v=`{cat $MNT/chan/btmockctl}
		if {! ~ $"v *'recv 94:bb:43:44:61:04 0x1003 pong from host'*} {
			raise 'fail:the peer did not record our reply: '^$"v
		}
	} < $BT/$id/listen
	if {echo 'announce 0x1003' >[1=0] >[2] /dev/null} {
		raise 'fail:announce on a Listen conversation was accepted'
	}
	# Two calls before any listen reads; the second peer hangs up
	# first. The listen must get the live one, and the dead one must
	# be gone -- not queued, not held: #632 left 569 of them on the
	# board after a connect/disconnect storm.
	before=`{cat $BT/status | grep conversations}
	echo 'call 94:bb:43:44:61:04 0x1003 first' > $MNT/chan/btmockctl
	echo 'call aa:bb:cc:dd:ee:ff 0x1003 second' > $MNT/chan/btmockctl
	sleep 1
	echo 'drop aa:bb:cc:dd:ee:ff' > $MNT/chan/btmockctl
	sleep 1
	{
		nid=`{read 10}
		v=`{cat $BT/$nid/remote}
		if {! ~ $"v '94:bb:43:44:61:04!4099'} {
			raise 'fail:the listen was handed the wrong call: '^$"v
		}
		v=`{read 100 < $BT/$nid/data}
		if {! ~ $"v first} {
			raise 'fail:the live call did not deliver: '^$"v
		}
	} < $BT/$id/listen
	sleep 1
	after=`{cat $BT/status | grep conversations}
	if {! ~ $"after $"before} {
		raise 'fail:a call the peer hung up before a listen took it was not freed: '^$"before^' -> '^$"after
	}
	# A call queued before the listen opens, and the open read-write,
	# as dial(2)'s listen() makes it. That open used to be refused
	# ("permission denied": the file was mode 444), and listen(1) exited
	# on it -- which under load, where calls outrun the listener, left
	# the PSM with no listener and refusing every call after.
	echo 'call 94:bb:43:44:61:04 0x1003 queued' > $MNT/chan/btmockctl
	sleep 1
	got=no
	{
		nid=`{read 10}
		v=`{read 100 < $BT/$nid/data}
		if {! ~ $"v queued} {
			raise 'fail:the queued call, taken by a read-write listen, did not deliver: '^$"v
		}
		got=yes
	} <> $BT/$id/listen
	if {! ~ $got yes} {
		raise 'fail:a read-write listen open was refused while a call was queued'
	}
} <> $BT/clone

# A listener killed while its listen waits -- kill(1) on a process
# blocked in open(listen), which is how every listen(1) ends -- must
# take its announce with it. The pending open counted against the
# listener and a flushed open never counted off, so the PSM stayed
# "already announced" and the conversation lived on: four per battery
# run on the board (#632). Here: a subshell announces and blocks in the
# listen open; it is killed; the count is back and the PSM is free.
before=`{cat $BT/status | grep conversations}
{ id=`{read 20}; echo 'announce 0x1005' >[1=0]; read 10 < $BT/$id/listen } <> $BT/clone &
lpid=$apid
sleep 1
kill $lpid
sleep 1
after=`{cat $BT/status | grep conversations}
if {! ~ $"after $"before} {
	raise 'fail:a killed listener left its announce behind: '^$"before^' -> '^$"after
}
{
	if {! echo 'announce 0x1005' >[1=0]} {
		raise 'fail:the PSM a killed listener held was not released'
	}
} <> $BT/clone

# Pairing, the WiFi way: factotum is the only source of keys.
#
# A legacy device wants a PIN. With none in factotum the connection
# fails and says so; with "key proto=btpin addr=... !pin=..." written
# to factotum's ctl -- as a card file would be loaded -- it pairs, and
# the link key the controller made appears in factotum (elided) and
# in the keys file (whole). The next connection uses the key.
{
	if {echo 'connect aa:aa:aa:aa:aa:01!0x1001' >[1=0] >[2] /dev/null} {
		raise 'fail:paired with no PIN anywhere'
	}
} <> $BT/clone
echo 'key proto=btpin addr=aa:aa:aa:aa:aa:01 !pin=1234' > $FACT/ctl
{
	echo 'connect aa:aa:aa:aa:aa:01!0x1001' >[1=0]
	echo hangup >[1=0]
} <> $BT/clone
sleep 1
v=`{cat $FACT/ctl | grep 'proto=btlink addr=aa:aa:aa:aa:aa:01'}
if {~ $#v 0} {
	raise 'fail:the link key did not reach factotum'
}
v=`{cat $KEYS | grep 'proto=btlink addr=aa:aa:aa:aa:aa:01 type=0 !key='}
if {~ $#v 0} {
	raise 'fail:the link key did not reach the keys file'
}
{
	echo 'connect aa:aa:aa:aa:aa:01!0x1001' >[1=0]
	echo hangup >[1=0]
} <> $BT/clone
sleep 1

# Secure Simple Pairing with iocap none, the default: Just Works, and
# the key is kept.
{
	echo 'connect bb:bb:bb:bb:bb:02!0x1001' >[1=0]
	echo hangup >[1=0]
} <> $BT/clone
sleep 1
v=`{cat $KEYS | grep 'proto=btlink addr=bb:bb:bb:bb:bb:02 type=4'}
if {~ $#v 0} {
	raise 'fail:the SSP link key did not reach the keys file'
}

# paired: both bonds, as factotum holds them
v=`{grep '^aa:aa:aa:aa:aa:01 classic$' $BT/paired}
if {~ $#v 0} {
	raise 'fail:paired did not list the PIN-paired peer: '^"{cat $BT/paired}
}
v=`{grep '^bb:bb:bb:bb:bb:02 classic$' $BT/paired}
if {~ $#v 0} {
	raise 'fail:paired did not list the SSP-paired peer: '^"{cat $BT/paired}
}

# forget: out of factotum and out of the file.
echo forget aa:aa:aa:aa:aa:01 > $BT/ctl
v=`{grep 'aa:aa:aa:aa:aa:01' $BT/paired}
if {! ~ $#v 0} {
	raise 'fail:paired still listed a forgotten peer'
}
v=`{grep '^bb:bb:bb:bb:bb:02 classic$' $BT/paired}
if {~ $#v 0} {
	raise 'fail:forget took another peer out of paired'
}
v=`{cat $FACT/ctl | grep 'proto=btlink addr=aa:aa:aa:aa:aa:01'}
if {! ~ $#v 0} {
	raise 'fail:forget left the key in factotum'
}
v=`{cat $KEYS | grep 'aa:aa:aa:aa:aa:01'}
if {! ~ $#v 0} {
	raise 'fail:forget left the key in the keys file'
}
v=`{cat /mnt/audit/log}
if {! ~ $"v 'bt9p forget peer=aa:aa:aa:aa:aa:01'*} {
	raise 'fail:forgetting a peer was not audited: '^$"v
}
v=`{cat $KEYS | grep 'bb:bb:bb:bb:bb:02'}
if {~ $#v 0} {
	raise 'fail:forget took the wrong key with it'
}

# pin: a legacy device's PIN given through ctl goes to factotum and
# the keys file, one for the device, never echoed; a PIN that is no PIN
# is refused; pin with no PIN takes it away again, from both.
echo pin cc:cc:cc:cc:cc:09 4711 > $BT/ctl
echo pin cc:cc:cc:cc:cc:09 8642 > $BT/ctl
v=`{cat $FACT/ctl | grep 'proto=btpin addr=cc:cc:cc:cc:cc:09'}
if {! ~ $#v 3} {
	raise 'fail:pin did not leave one PIN in factotum: '^$"v
}
if {~ $"v *8642* *4711*} {
	raise 'fail:factotum showed a PIN: '^$"v
}
v=`{grep 'cc:cc:cc:cc:cc:09' $KEYS}
if {! ~ $"v 'key proto=btpin addr=cc:cc:cc:cc:cc:09 !pin=8642'} {
	raise 'fail:the keys file did not hold the newer PIN alone: '^$"v
}
for (bad in 'pin cc:cc:cc:cc:cc:09 12345678901234567' 'pin nonsense 1234' 'pin cc:cc:cc:cc:cc:09 a b') {
	if {echo $bad > $BT/ctl >[2] /dev/null} {
		raise 'fail:a bad pin command was taken: '^$bad
	}
}
echo pin cc:cc:cc:cc:cc:09 > $BT/ctl
v=`{cat $FACT/ctl | grep 'cc:cc:cc:cc:cc:09'}
if {! ~ $#v 0} {
	raise 'fail:pin with no PIN left it in factotum'
}
v=`{grep 'cc:cc:cc:cc:cc:09' $KEYS}
if {! ~ $#v 0} {
	raise 'fail:pin with no PIN left it in the keys file'
}

# The keys file has a limit, and a pairing does not take it past it:
# a file too large is not read at the next start, and every key in it
# is lost then. Filled to the limit with other peers' keys, a new
# pairing's key reaches factotum and is not added to the file; with a
# peer forgotten there is room again.
cp $KEYS /tmp/btns-keys.save
echo -n > $KEYS
hex=(0 1 2 3 4 5 6 7 8 9 a b c d e f)
for (a in $hex) {
	for (b in $hex) {
		echo 'key proto=btlink addr=dd:dd:dd:dd:'^$a^$b^':00 type=4 !key=000000000000000000000000000000'^$a^$b >> $KEYS
	}
}
before=`{wc -l < $KEYS}
if {! ~ $before 256} {
	raise 'fail:the keys file was not filled to its limit: '^$before^' lines'
}
{
	echo 'connect aa:aa:aa:aa:aa:01!0x1001' >[1=0]
	echo hangup >[1=0]
} <> $BT/clone
sleep 1
v=`{cat $FACT/ctl | grep 'proto=btlink addr=aa:aa:aa:aa:aa:01'}
if {~ $#v 0} {
	raise 'fail:with the keys file full, the new link key did not reach factotum'
}
after=`{wc -l < $KEYS}
if {! ~ $after $before} {
	raise 'fail:a pairing added to a keys file at its limit: '^$before^' lines became '^$after
}
v=`{cat $KEYS | grep 'aa:aa:aa:aa:aa:01'}
if {! ~ $#v 0} {
	raise 'fail:a key was written to a keys file at its limit'
}
echo forget aa:aa:aa:aa:aa:01 > $BT/ctl
grep -v 'dd:dd:dd:dd:00:00' $KEYS > /tmp/btns-keys.less
cp /tmp/btns-keys.less $KEYS
{
	echo 'connect aa:aa:aa:aa:aa:01!0x1001' >[1=0]
	echo hangup >[1=0]
} <> $BT/clone
sleep 1
v=`{cat $KEYS | grep 'proto=btlink addr=aa:aa:aa:aa:aa:01'}
if {~ $#v 0} {
	raise 'fail:with a peer forgotten there was still no room in the keys file'
}
echo forget aa:aa:aa:aa:aa:01 > $BT/ctl
cp /tmp/btns-keys.save $KEYS

# iocap yesno: a numeric comparison is a line on pair, answered by a
# write. Nobody reading it is a no.
echo iocap yesno > $BT/ctl
{
	if {echo 'connect cc:cc:cc:cc:cc:03!0x1001' >[1=0] >[2] /dev/null} {
		raise 'fail:paired with a confirmation nobody could give'
	}
} <> $BT/clone
PAIR=/tmp/btns-pair
read 200 < $BT/pair > $PAIR &
sleep 1
{
	echo 'connect cc:cc:cc:cc:cc:03!0x1001' >[1=0]
	echo hangup >[1=0]
	echo confirmed-connected > /tmp/btns-confirmed
} <> $BT/clone &
sleep 2
v=`{cat $PAIR}
if {! ~ $"v 'confirm cc:cc:cc:cc:cc:03 123456'} {
	raise 'fail:the pair file did not show the confirmation: '^$"v
}
echo yes cc:cc:cc:cc:cc:03 > $BT/pair
sleep 2
v=`{cat /tmp/btns-confirmed}
if {! ~ $"v confirmed-connected} {
	raise 'fail:the connection did not complete after yes'
}
rm -f $PAIR /tmp/btns-confirmed

# pairable off, the default: a peer that calls and wants to pair is
# refused; pairable on lets it in.
echo iocap none > $BT/ctl
read 200 < $BT/pair > $PAIR &
{
	id=`{read 10}
	echo 'announce 0x1003' >[1=0]
	echo 'call dd:dd:dd:dd:dd:04 0x1003 knock' > $MNT/chan/btmockctl
	sleep 2
	v=`{cat $PAIR}
	if {! ~ $"v 'failed dd:dd:dd:dd:dd:04 pairing not allowed'} {
		raise 'fail:an uninvited pairing was not refused: '^$"v
	}
	echo pairable on > $BT/ctl
	echo 'call dd:dd:dd:dd:dd:04 0x1003 knock2' > $MNT/chan/btmockctl
	{
		nid=`{read 10}
		v=`{read 100 < $BT/$nid/data}
		if {! ~ $"v knock2} {
			raise 'fail:the call after pairing did not carry its text: '^$"v
		}
	} < $BT/$id/listen
} <> $BT/clone
echo pairable off > $BT/ctl
rm -f $PAIR $KEYS

# Serial ports: RFCOMM on the link's one multiplexer. The mock echoes
# on channel 1 and its SDP record says so, so "rfcomm1" and "spp" reach
# the same port; data is a byte stream, so one write may come back in
# one read; the multiplexer and its channel go when the last port does.
{
	id=`{read 10}
	echo 'connect 94:bb:43:44:61:04!rfcomm1' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Connected} {
		raise 'fail:status after rfcomm connect: '^$"v
	}
	v=`{cat $BT/$id/remote}
	if {! ~ $"v '94:bb:43:44:61:04!rfcomm1'} {
		raise 'fail:rfcomm remote: '^$"v
	}
	echo -n 'bytes over a serial port' > $BT/$id/data
	v=`{read 100 < $BT/$id/data}
	if {! ~ $"v 'bytes over a serial port'} {
		raise 'fail:rfcomm echo round trip: '^$"v
	}
	echo hangup >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Closed} {
		raise 'fail:status after rfcomm hangup: '^$"v
	}
} <> $BT/clone
sleep 1
v=`{cat $BT/status | grep '^links '}
if {! ~ $"v 'links 0'} {
	raise 'fail:the link outlived its serial port: '^$"v
}

v=`{cat /mnt/audit/log}
if {! ~ $"v 'bt9p connect peer=94:bb:43:44:61:04 port=rfcomm1 outgoing'*} {
	raise 'fail:the serial connect was not audited: '^$"v
}

# The controller's ACL buffers come back whole when a peer hangs up
# with our data still queued for it. The mock, as a controller does,
# drops a packet for a handle it no longer has and reports nothing for
# it: bt9p pumped a dead link's queued packets out after the
# Disconnection Complete and lost a credit for each: the code before
# ended this with credits 0. Idle, the count is the mock's 8.
v=`{cat $BT/status | grep '^acl '}
if {! ~ $"v 'acl mtu 1021 credits 8'} {
	raise 'fail:credits before the hang-up test: '^$"v
}
for (i in 1 2 3) {
	{
		id=`{read 10}
		echo 'connect 94:bb:43:44:61:04!rfcomm1' >[1=0]
		cat /dis/bt9p.dis > $BT/$id/data >[2] /dev/null &
		sleep 0
		echo 'drop 94:bb:43:44:61:04' > $MNT/chan/btmockctl
		sleep 1
	} <> $BT/clone
}
sleep 2
v=`{cat $BT/status | grep '^acl '}
if {! ~ $"v 'acl mtu 1021 credits 8'} {
	raise 'fail:ACL credits lost to a peer that hung up with data queued: '^$"v
}

# A serial port closed the moment its last write returns delivers all
# of it: cat of a file, then hangup. A write was answered at once and
# queued without bound, and hangup sent DISC with the file still queued
# (the Zero 2 W sent 7091 bytes of 512 KB, 1 Jan 2027); the mock's sink
# on channel 2 says how much reached it before the DISC.
size=`{wc -b < /dis/sh.dis}
{
	id=`{read 10}
	echo 'connect 94:bb:43:44:61:04!rfcomm2' >[1=0]
	cat /dis/sh.dis > $BT/$id/data
	echo hangup >[1=0]
} <> $BT/clone
sleep 3
v=`{cat $MNT/chan/btmockctl | grep '^sunk'}
if {! ~ $"v 'sunk 94:bb:43:44:61:04 rfcomm2 '^$size} {
	raise 'fail:a serial port closed after its last write did not deliver it all ('^$size^' bytes): '^$"v
}

# "spp": the channel comes from the peer's SDP record
{
	id=`{read 10}
	echo 'connect 94:bb:43:44:61:04!spp' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Connected} {
		raise 'fail:status after spp connect: '^$"v
	}
	v=`{cat $BT/$id/remote}
	if {! ~ $"v '94:bb:43:44:61:04!rfcomm1'} {
		raise 'fail:spp resolved to the wrong channel: '^$"v
	}
	echo -n 'found by sdp' > $BT/$id/data
	v=`{read 100 < $BT/$id/data}
	if {! ~ $"v 'found by sdp'} {
		raise 'fail:spp echo round trip: '^$"v
	}
	echo hangup >[1=0]
} <> $BT/clone

# a channel the peer does not serve is refused by DM, and says so
{
	id=`{read 10}
	if {echo 'connect 94:bb:43:44:61:04!rfcomm7' >[1=0] >[2] /dev/null} {
		raise 'fail:connect to an unserved RFCOMM channel succeeded'
	}
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Hangup refused'} {
		raise 'fail:status after rfcomm refusal: '^$"v
	}
	if {echo 'connect 94:bb:43:44:61:04!rfcomm31' >[1=0] >[2] /dev/null} {
		raise 'fail:an RFCOMM channel out of range was accepted'
	}
} <> $BT/clone

# announce spp: the first free channel, with a Serial Port record for
# peers to find; the mock's peer calls it and gets its bytes back
sleep 1
v=`{cat $BT/status | grep '^links '}
if {! ~ $"v 'links 0'} {
	raise 'fail:a link outlived the refused serial port: '^$"v
}
{
	id=`{read 10}
	if {echo 'announce 11:22:33:44:55:66!spp' >[1=0] >[2] /dev/null} {
		raise 'fail:announce on an address that is not ours was accepted'
	}
	echo 'announce *!spp' >[1=0]	# what announce(2) writes for bt!*!spp
	v=`{cat $BT/$id/status}
	if {! ~ $"v Listen} {
		raise 'fail:status after announce spp: '^$"v
	}
	v=`{cat $BT/$id/local}
	if {! ~ $"v 'b8:27:eb:00:00:42!rfcomm1'} {
		raise 'fail:announce spp did not take channel 1: '^$"v
	}
	echo 'call 94:bb:43:44:61:04 rfcomm1 serial from peer' > $MNT/chan/btmockctl
	{
		nid=`{read 10}
		v=`{cat $BT/$nid/status}
		if {! ~ $"v Connected} {
			raise 'fail:accepted serial conversation status: '^$"v
		}
		v=`{cat $BT/$nid/remote}
		if {! ~ $"v '94:bb:43:44:61:04!rfcomm1'} {
			raise 'fail:accepted serial remote: '^$"v
		}
		v=`{read 100 < $BT/$nid/data}
		if {! ~ $"v 'serial from peer'} {
			raise 'fail:what the serial peer sent: '^$"v
		}
		echo -n 'serial pong' > $BT/$nid/data
		sleep 1
		v=`{cat $MNT/chan/btmockctl}
		if {! ~ $"v *'recv 94:bb:43:44:61:04 rfcomm1 serial pong'*} {
			raise 'fail:the serial peer did not record our reply: '^$"v
		}
	} < $BT/$id/listen
} <> $BT/clone
sleep 1
v=`{cat $BT/status | grep '^links '}
if {! ~ $"v 'links 0'} {
	raise 'fail:a link outlived the serial call: '^$"v
}

# pair <addr>: a classic peer paired for its own sake -- the link made,
# secured (pairing on the way: this device demands SSP), the key kept,
# the link let go.
echo pairable on > $BT/ctl
echo pair cc:cc:cc:cc:cc:03 > $BT/ctl
v=`{cat $FACT/ctl | grep 'proto=btlink addr=cc:cc:cc:cc:cc:03'}
if {~ $#v 0} {
	raise 'fail:pair did not leave a key in factotum: '^`{cat $FACT/ctl}
}
sleep 1
v=`{cat $BT/status | grep '^links '}
if {! ~ $"v 'links 0'} {
	raise 'fail:the link made for pairing was not let go: '^$"v
}
if {echo pair 00:11:22:33:44:55 > $BT/ctl >[2] /dev/null} {
	raise 'fail:pairing with a device that is not there succeeded'
}

# a pair whose writer is killed while it waits (Settings kills its
# writer once the pair file says "paired", before the link is
# encrypted): the flush is its answer, and nothing after it.  bt9p
# answered the write as well, when the pairing finished, under a tag
# the mount had used again, and every call on the mount after it
# failed ("mount rpc error").
for (i in 1 2 3 4 5) {
	sleep 1		# the last one's pairing done
	echo forget cc:cc:cc:cc:cc:03 > $BT/ctl
	{echo pair cc:cc:cc:cc:cc:03 > $BT/ctl} &
	pid=$apid
	# killed in its write, not before it: on a busy machine it had not
	# written yet, and there was no pairing to go on
	st=`{cat /prog/$pid/status >[2] /dev/null}
	while {and {! ~ $#st 0} {! ~ $"st *' release '*Echo*}} {
		sleep 0
		st=`{cat /prog/$pid/status >[2] /dev/null}
	}
	# (it may have paired and gone)
	rescue '*' {} {echo kill > /prog/$pid/ctl} >[2] /dev/null
	for (j in 1 2 3 4 5 6 7 8 9 10) {
		v=`{cat $BT/status >[2=1] | grep '^links '}
		if {~ $#v 0} {
			raise 'fail:after a killed pair, /net/bt/status: '^"{cat $BT/status >[2=1]}
		}
		sleep 0
	}
}
sleep 1
v=`{cat $FACT/ctl | grep 'proto=btlink addr=cc:cc:cc:cc:cc:03'}
if {~ $#v 0} {
	raise 'fail:a killed pair did not go on to pair: '^`{cat $FACT/ctl}
}
echo pairable off > $BT/ctl

# LE: a mouse. lescan hears it; connect <addr>!hid pairs (Just Works,
# the LTK into factotum and the keys file), finds the HID service,
# subscribes to the boot report, and a report the device notifies is
# one read. A second connect encrypts with the stored LTK and pairs
# no more. connect <addr>!gatt is the raw ATT channel.
echo pairable on > $BT/ctl
v=`{cat $BT/lescan | grep 'ee:ee:ee:ee:ee:05'}
if {! ~ $"v 'ee:ee:ee:ee:ee:05 random -55 mockmouse'} {
	raise 'fail:lescan did not hear the mouse as random: '^$"v
}
{
	id=`{read 10}
	echo 'connect ee:ee:ee:ee:ee:05!hid' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Connected boot-mouse'} {
		raise 'fail:status after hid connect: '^$"v
	}
	v=`{cat $BT/$id/remote}
	if {! ~ $"v 'ee:ee:ee:ee:ee:05!hid'} {
		raise 'fail:hid remote: '^$"v
	}
	v=`{cat $FACT/ctl | grep 'proto=btltk' | grep 'addr=ee:ee:ee:ee:ee:05'}
	if {~ $#v 0} {
		raise 'fail:the LTK did not reach factotum: '^`{cat $FACT/ctl}
	}
	v=`{cat $KEYS | grep 'proto=btltk addr=ee:ee:ee:ee:ee:05 type=1 ediv=4660 rand=030405060708090a'}
	if {~ $#v 0} {
		raise 'fail:the LTK did not reach the keys file with its EDIV and Rand: '^`{cat $KEYS}
	}
	v=`{grep '^ee:ee:ee:ee:ee:05 le$' $BT/paired}
	if {~ $#v 0} {
		raise 'fail:paired did not list the LE peer: '^"{cat $BT/paired}
	}
	echo 'notify ee:ee:ee:ee:ee:05 01 05 fb' > $MNT/chan/btmockctl
	v=`{read 100 < $BT/$id/data | xd -1x}
	if {! ~ $"v *'01 05 fb'*} {
		raise 'fail:the boot report did not arrive as one read: '^$"v
	}
	if {echo -n x > $BT/$id/data >[2] /dev/null} {
		raise 'fail:writing to a hid conversation was accepted'
	}
	echo hangup >[1=0]
} <> $BT/clone
sleep 1
v=`{cat $BT/status | grep '^links '}
if {! ~ $"v 'links 0'} {
	raise 'fail:the LE link outlived its conversation: '^$"v
}
{
	id=`{read 10}
	echo 'connect ee:ee:ee:ee:ee:05!gatt' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v Connected} {
		raise 'fail:status after gatt connect on the stored LTK: '^$"v
	}
	v=`{cat $BT/$id/remote}
	if {! ~ $"v 'ee:ee:ee:ee:ee:05!gatt'} {
		raise 'fail:gatt remote: '^$"v
	}
} <> $BT/clone
# a mouse with no boot report: its Report Map is read and parsed, the
# report id learnt from the Report Reference, and each report handed on
# in the boot layout -- status says "mouse", and the reader is none the
# wiser. id 26: button 1, X -3, Y 5, wheel -1 (hid_test's vector)
{
	id=`{read 10}
	echo 'connect ee:ee:ee:ee:ee:06!hid' >[1=0]
	v=`{cat $BT/$id/status}
	if {! ~ $"v 'Connected mouse'} {
		raise 'fail:status after a report-protocol hid connect: '^$"v
	}
	echo 'notify ee:ee:ee:ee:ee:06 01 fd 5f 00 ff' > $MNT/chan/btmockctl
	v=`{read 100 < $BT/$id/data | xd -1x}
	if {! ~ $"v *'01 fd 05 ff'*} {
		raise 'fail:the report was not handed on in the boot layout: '^$"v
	}
	echo hangup >[1=0]
} <> $BT/clone
echo pairable off > $BT/ctl

# dial(2), unchanged: the kernel's dial against this tree. The dial
# command runs its argument with the connection on fds 0 and 1.
v=`{dial -A $MNT/bt^'!94:bb:43:44:61:04!4097' sh -c 'echo -n via-dial; read 100 >[1=2]' >[2=1]}
if {! ~ $"v via-dial} {
	raise 'fail:dial(2) round trip: '^$"v
}
sleep 1
v=`{cat $BT/status | grep '^links '}
if {! ~ $"v 'links 0'} {
	raise 'fail:a link outlived every conversation on it: '^$"v
}
v=`{cat $BT/status | grep '^conversations '}
if {! ~ $"v 'conversations 0'} {
	raise 'fail:conversations outlived their files: '^$"v
}

echo PASS
