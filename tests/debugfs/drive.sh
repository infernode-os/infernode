# tests/host/debugfs_test.sh's Inferno half: debugfs(4) driven through
# its files, printing what the host test checks. Run in an emu started
# with -D -c0. Lines of tests/debug_target.b are found by their MARKs.
load std
fn mark {
	grep -n 'MARK:'^$1^'([ 	]|$)' /tests/debug_target.b | sed 's/:.*//'
}
fn ev {
	e=`{read < $d/event}
	echo event: $e
}
debugfs

# a breakpoint before its module loads, stepping, the stack and variables
{
	n=`{read}
	d=/mnt/debug/$n
	echo bpt add /tests/debug_target.b `{mark sum} > $d/ctl
	echo ctl: `{cat $d/ctl}
	echo start /dis/tests/debug_target.dis > $d/ctl
	echo ctl: `{cat $d/ctl}
	ev
	pid=${index 2 $e}
	echo cont > $d/ctl
	ev
	echo procs: `{cat $d/procs}
	{echo $pid >[1=0]; cat} <> $d/stack
	{echo $pid 0 >[1=0]; cat} <> $d/vars
	{echo $pid 1 0 >[1=0]; cat} <> $d/vars
	# init's local p, found by name, and its fields
	i=`{ {echo $pid 1 0 >[1=0]; cat} <> $d/vars | grep '	p	' | sed 's/	.*//'}
	{echo $pid 1 0 $i >[1=0]; cat} <> $d/vars
	echo next $pid > $d/ctl
	ev
	echo procs: `{cat $d/procs}
	echo bpt del /tests/debug_target.b `{mark sum} > $d/ctl
	echo cont > $d/ctl
	ev
} < /mnt/debug/clone

# a spawned Prog: debugged with its parent, stopping at a breakpoint
{
	n=`{read}
	d=/mnt/debug/$n
	echo bpt add /tests/debug_target.b `{mark worker} > $d/ctl
	echo start /dis/tests/debug_target.dis spawn > $d/ctl
	ev
	echo cont > $d/ctl
	ev
	ev
	echo spawnprocs: `{cat $d/procs}
	echo bpt clear > $d/ctl
	echo cont > $d/ctl
	ev
	ev
} < /mnt/debug/clone

# a session gone: what it started is gone
{
	n=`{read}
	d=/mnt/debug/$n
	echo start /dis/tests/debug_target.dis > $d/ctl
	ev
	gonepid=${index 2 $e}
	echo started $gonepid
} < /mnt/debug/clone
sleep 1
if {ftest -e /prog/$gonepid/status} {echo gone: no} {echo gone: yes}

# commands that are wrong
{
	n=`{read}
	d=/mnt/debug/$n
	{echo bogus > $d/ctl} >[2=1]
	{echo step 99999 > $d/ctl} >[2=1]
	{echo start /dis/nonexistent.dis > $d/ctl} >[2=1]
} < /mnt/debug/clone

# a secret: the root lists nothing, the name walks
debugfs -m /mnt/dbg2 -s s3cr3t
echo rootlist: `{ls /mnt/dbg2}
echo secretclone: `{cat /mnt/dbg2/s3cr3t/clone}
{ls /mnt/dbg2/guess} >[2=1]
echo DONE
