# tests/host/debug_remote_test.sh's editor half: a board's debugger,
# served by svc/debug in another emu, used from here through its export,
# printing what the host test checks. $addr is the board's.
load std
fn mark {
	grep -n 'MARK:'^$1^'([ 	]|$)' /tests/debug_target.b | sed 's/:.*//'
}
mount -A $addr /n/client
r=/n/client
echo root: `{ls $r}

# a module put in up/ and started on the board
cp /dis/tests/debug_target.dis $r/up/t.dis
cp /tests/debug_target.sbl $r/up/t.sbl
{
	n=`{read}
	d=$r/debug/$n
	echo bpt add /tests/debug_target.b `{mark sum} > $d/ctl
	echo start /mnt/debug/up/t.dis > $d/ctl
	echo event: `{read < $d/event}
	echo cont > $d/ctl
	e=`{read < $d/event}
	echo event: $e
	pid=${index 2 $e}
	echo ctl: `{cat $d/ctl}
	echo stack: `{{echo $pid >[1=0]; cat} <> $d/stack | sed 1q}
	echo kill > $d/ctl
} < $r/debug/clone

# a Prog already running on the board, blocked in a system call
sleeper=`{cat $looppid.sleep}
if {! ftest -f $r/prog/$sleeper/status} {sleeper=()}
echo sleeper: $sleeper
{
	n=`{read}
	d=$r/debug/$n
	echo attach $sleeper > $d/ctl
	echo blocked: `{cat $d/procs}
	echo kill > $d/ctl
} < $r/debug/clone
sleep 1
echo letgo: `{cat $r/prog/$sleeper/status >[2=1]}

# one that wakes each second
loop=`{cat $looppid}
{
	n=`{read}
	d=$r/debug/$n
	echo attach $loop > $d/ctl
	echo attached: `{read < $d/event}
	echo procs: `{cat $d/procs}
	echo loopstack: `{{echo $loop >[1=0]; cat} <> $d/stack | sed 1q}
	echo kill > $d/ctl
} < $r/debug/clone
sleep 2
echo looplet: `{cat $r/prog/$loop/status >[2=1]}
echo DONE
