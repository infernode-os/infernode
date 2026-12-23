#!/dis/sh.dis
#
# git/diff — show file differences via git/fs
#
# Usage: git/diff [dir]
#
# Runs system diff for each modified tracked file.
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

fn treediff {
	# := for this call alone: it calls itself
	(fsdir prefix workdir) := $*
	for f in `{ls $fsdir} {
		base := `{basename $f}
		rpath := $prefix^$base
		if {ftest -d $f} {
			treediff $f $rpath^/ $workdir
		} {
			if {ftest -e $workdir/$rpath} {
				if {! cmp -s $f $workdir/$rpath} {
					echo '---' a/$rpath
					echo '+++' b/$rpath
					diff $f $workdir/$rpath
				}
			} {
				echo 'deleted:' $rpath
			}
		}
	}
}

dir=.
if {! ~ $#* 0} {
	dir=$1
}

findgit $dir
root=$result

ensure_fs $root
mtpt=$result

if {ftest -d $mtpt/HEAD/tree} {
	treediff $mtpt/HEAD/tree '' $root
}
~ 1 1
