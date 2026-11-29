#!/dis/sh.dis -n
load std
# This machine's debugger, debugfs(4), served to an editor on another
# (svc(8)).  /mnt/debug becomes a directory of three:
#	debug	debugfs's tree
#	up	where an editor puts a module it starts here
#	prog	this machine's Progs, prog(3), to attach to
# exported on addr, authenticated (listen(1)'s keys) unless -A.  The
# Progs are this emu's: it must have been started with -D (emu(1)).
auth=()
args=$*
if {~ $#args 0} {} {~ $1 -A} {
	auth=-A
	args=${tl $args}
}
addr='tcp!*!17020'
if {! ~ $#args 0} {addr=${hd $args}}
if {! ftest -d /mnt/debug} {mkdir -p /mnt/debug}
memfs /mnt/debug
mkdir /mnt/debug/debug /mnt/debug/up /mnt/debug/prog
debugfs -m /mnt/debug/debug
bind '#p' /mnt/debug/prog
listen $auth $addr {export /mnt/debug}
