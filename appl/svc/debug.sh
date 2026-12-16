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
#
# Whoever is served can run code here as the user this was started by:
# debugfs starts any module, in its own name space, and stops, reads and
# kills any Prog.  listen's keys say only that the signer certified the
# caller, which it does for every account of the realm.  So the caller
# must also be that user, or one named with -u; anyone else is refused
# before anything is exported, and said so on this service's standard
# error.  (Every certified user was served.)  -A serves anyone.
auth=()
owner=`{cat /dev/user}
allowed=($owner)
anyone=0
args=$*
while {and {! ~ $#args 0} {~ ${hd $args} -*}} {
	if {~ ${hd $args} -A} {
		auth=($auth -A)
		anyone=1
		args=${tl $args}
	} {and {~ ${hd $args} -k} {! ~ $#args 1}} {
		auth=($auth -k ${hd ${tl $args}})
		args=${tl ${tl $args}}
	} {and {~ ${hd $args} -u} {! ~ $#args 1}} {
		allowed=($allowed ${hd ${tl $args}})
		args=${tl ${tl $args}}
	} {
		echo 'usage: svc/debug [-A] [-k keyfile] [-u user]... [addr]' >[1=2]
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
if {~ $anyone 1} {
	listen $auth $addr {export /mnt/debug}
} {
	# $user is the name listen authenticated; compared whole, not as a pattern
	listen $auth $addr {
		load std
		ok=0
		for a in $allowed {
			if {~ $#user 1} {if {~ $a^'' $user} {if {~ $user^'' $a} {ok=1}}}
		}
		if {~ $ok 1} {
			export /mnt/debug
		} {
			echo 'svc/debug: refused' $user': not' $owner 'nor a user named with -u' >[1=2]
		}
	}
}
