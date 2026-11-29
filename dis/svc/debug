#!/dis/sh.dis -n
load std
# This machine's debugger, debugfs(4), served to an editor on another
# (svc(8)).  /mnt/debug becomes a directory of three:
#	debug	debugfs's tree
#	up	where an editor puts a module it starts here
#	prog	this machine's Progs, prog(3), to attach to
# exported on addr, authenticated with listen(1)'s keys (the default, or
# -k keyfile), or unauthenticated with -A.  The Progs are this machine's:
# an emu started with -D (emu(1)), or the native kernel booted with
# progdebug (prog(3)).
auth=()
args=$*
while {and {! ~ $#args 0} {~ ${hd $args} -*}} {
	if {~ ${hd $args} -A} {
		auth=($auth -A)
		args=${tl $args}
	} {and {~ ${hd $args} -k} {! ~ $#args 1}} {
		auth=($auth -k ${hd ${tl $args}})
		args=${tl ${tl $args}}
	} {
		echo 'usage: svc/debug [-A] [-k keyfile] [addr]' >[1=2]
		raise usage
	}
}
addr='tcp!*!17020'
if {! ~ $#args 0} {addr=${hd $args}}
if {! ftest -d /mnt/debug} {mkdir -p /mnt/debug}
memfs /mnt/debug
mkdir /mnt/debug/debug /mnt/debug/up /mnt/debug/prog
debugfs -m /mnt/debug/debug
bind '#p' /mnt/debug/prog
listen $auth $addr {export /mnt/debug}
