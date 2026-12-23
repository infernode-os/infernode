#!/dis/sh.dis
#
# git/status — show working tree status via git/fs
#
# Usage: git/status [dir]
#
# Compares files served by git/fs HEAD/tree/ with working directory.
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

# Walk git/fs tree, compare each blob with working copy
fn treestatus {
	# := for this call alone: it calls itself
	(fsdir prefix workdir) := $*
	for f in `{ls $fsdir} {
		base := `{basename $f}
		rpath := $prefix^$base
		if {ftest -d $f} {
			treestatus $f $rpath^/ $workdir
		} {
			if {! ftest -e $workdir/$rpath} {
				echo ' D' $rpath
			} {
				if {! cmp -s $f $workdir/$rpath} {
					echo ' M' $rpath
				}
			}
		}
	}
}

# Walk working dir, check for untracked files
fn finduntracked {
	(wdir prefix treedir) := $*
	for f in `{ls $wdir} {
		base := `{basename $f}
		if {! ~ $base .git} {
			rpath := $prefix^$base
			if {ftest -d $wdir/$base} {
				finduntracked $wdir/$base $rpath^/ $treedir
			} {
				if {! ftest -e $treedir/$rpath} {
					echo '??' $rpath
				}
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

# before the first commit there is no HEAD, and every file is untracked
if {ftest -d $mtpt/HEAD/tree} {
	treestatus $mtpt/HEAD/tree '' $root
}
finduntracked $root '' $mtpt/HEAD/tree
~ 1 1
