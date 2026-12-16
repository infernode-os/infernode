# tests/host/debug_remote_auth_test.sh's editor half: a board's debugger
# served by svc/debug with keys, mounted with them, and refused without
# them or with another signer's. $addr is the board's, $keys the
# directory the host test made the keys in.
load std
ndb/cs
fn mark {
	grep -n 'MARK:'^$1^'([ 	]|$)' /tests/debug_target.b | sed 's/:.*//'
}

# the board's own signer's certificate: the debugger, encrypted
mount -k $keys/default $addr /n/client
r=/n/client
echo root: `{ls $r}
# the mount runs through an ssl conversation over the connection, as
# ns names it
d=`{ns | grep ' /n/client$' | sed 's/.*#D\/([0-9]+)\/data.*/\1/'}
echo lower: `{cat '#D/'^$d^'/lower' >[2=1]}
cp /dis/tests/debug_target.dis $r/up/t.dis
cp /tests/debug_target.sbl $r/up/t.sbl
{
	n=`{read}
	d=$r/debug/$n
	echo bpt add /tests/debug_target.b `{mark sum} > $d/ctl
	echo start /mnt/debug/up/t.dis > $d/ctl
	echo event: `{read < $d/event}
	echo cont > $d/ctl
	echo event: `{read < $d/event}
	echo kill > $d/ctl
} < $r/debug/clone
# first of the refusals, while listen still takes connections from this
# address: this one authenticates, and is refused by svc/debug itself
# another user the same signer certifies: refused. The signer certifies
# every account of the realm; the debugger is the owner's (whoever is
# served runs code as the owner)
mkdir -p /n/mal
if {mount -k $keys/mallory $addr /n/mal >[2] /dev/null} {
	echo mallory: `{ls /n/mal >[2=1]}
} {
	echo mallory: refused
}
# and served by a board started with -u mallory
if {! ~ $#addr2 0} {
	mkdir -p /n/mal2
	if {mount -k $keys/mallory $addr2 /n/mal2 >[2] /dev/null} {
		echo named: `{ls /n/mal2 >[2=1]}
	} {
		echo named: refused
	}
}

# refusals after (a refused exchange stays open until listen's deadline,
# and listen allows only a few from one address at once)
# no authentication: refused
mkdir -p /n/noauth /n/other
if {mount -A $addr /n/noauth >[2] /dev/null} {
	echo noauth: `{ls /n/noauth >[2=1]}
} {
	echo noauth: refused
}
# another signer's certificate: refused
if {mount -k $keys/other $addr /n/other >[2] /dev/null} {
	echo other: `{ls /n/other >[2=1]}
} {
	echo other: refused
}

# the right key asking for no encryption: refused (listen requires
# AES-256-GCM unless told otherwise)
mkdir -p /n/plain
if {mount -k $keys/default -C none $addr /n/plain >[2] /dev/null} {
	echo plain: `{ls /n/plain >[2=1]}
} {
	echo plain: refused
}

echo DONE
