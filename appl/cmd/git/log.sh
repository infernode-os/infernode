#!/dis/sh.dis
#
# git/log — display commit history via git/fs
#
# Usage: git/log [-n count] [dir]
#

load std
load expr

# a name a line: names may hold blanks
ifs='
'

fn findgit {
	d=$1
	lim=20
	while {! ftest -d $d/.git} {
		d=$d/..
		lim=${expr $lim 1 -}
		if {~ $lim 0} {
			echo 'not a git repository' >[1=2]
			raise 'fail:not a git repository'
		}
	}
	result=$d
}

fn ensure_fs {
	mtpt=$1/.git/fs
	if {! ftest -f $mtpt/ctl} {
		cmd/git/fs $1/.git >/dev/null
	}
	result=$mtpt
}

dir=.
limit=0
args=$*

# Parse arguments
while {! ~ $#args 0} {
	a=${hd $args}
	args=${tl $args}
	if {~ $a -n} {
		if {~ $#args 0} {
			echo 'git/log: -n requires argument' >[1=2]
			raise 'fail:usage'
		}
		limit=${hd $args}
		args=${tl $args}
	} {
		dir=$a
	}
}

findgit $dir
root=$result

ensure_fs $root
mtpt=$result

if {! ftest -d $mtpt/HEAD} {
	echo 'git/log: no commits yet' >[1=2]
	raise 'fail:no commits'
}
hash=`{cat $mtpt/HEAD/hash}
count=0

while {! ~ $#hash 0} {
	if {! ~ $limit 0} {
		if {~ $count $limit} {
			exit
		}
	}

	if {! ftest -d $mtpt/object/$hash} {
		exit
	}

	echo 'commit' $hash
	echo 'Author:' ${hd `{cat $mtpt/object/$hash/author}}
	echo ''
	cat $mtpt/object/$hash/msg | sed 's/^/    /'
	echo ''

	# Follow first parent
	if {ftest -f $mtpt/object/$hash/parent} {
		hash=`{sed 1q $mtpt/object/$hash/parent}
	} {
		hash=()
	}
	count=${expr $count 1 +}
}
