#!/dis/sh.dis
#
# A table too large for the memory there is to set it again while the
# last is shown (tests/host/xenith_tablemem_test.sh gives the emulator a
# small heap): Live says so and stops, the table there was stays, the
# text keeps what is typed and Xenith goes on.  The proc that set the
# table again died holding the row, and Xenith froze, with every window's
# unsaved text.
#

load std expr

XENITH=/mnt/xenith

if {! ftest -f $XENITH/new/ctl} {
	raise 'skip:Xenith not mounted at /mnt/xenith'
}

failed=0

fn check {
	if {~ $2 $3} {
		echo 'PASS:' $1
	} {
		echo 'FAIL:' $1 'got' $2 'want' $3
		failed=1
	}
}

# the id of the window whose index line mentions the argument
fn winof {
	for l in ${split '
' "{cat $XENITH/index}} {
		if {~ $l *^$"*^*} {
			echo ${index 1 ${split ' 	' $l}}
		}
	}
}

# Look at the argument from the body of a scratch window, as B3 does
fn look {
	file := $1
	sid := `{cat $XENITH/new/ctl}
	sid = ${index 1 $sid}
	echo -n $file > $XENITH/$sid/body
	n := `{echo -n $file | wc -c}
	echo 'ML0 '^$n > $XENITH/$sid/event
	echo clean > $XENITH/$sid/ctl
	echo delete > $XENITH/$sid/ctl
}

# The value of an attribute in a window's doc/ctl: attr id name (in
# `{...}, a function has its arguments in $* only)
fn attr {
	a := $*
	wid := ${index 1 $a}
	name := ${index 2 $a}
	v=()
	for l in ${split '
' "{cat $XENITH/$wid/doc/ctl}} {
		f := ${split ' ' $l}
		if {~ ${index 1 $f} $name} {
			v=${tl $f}
		}
	}
	echo $v
}

# Wait for a window's document to be loaded: loaded id
fn loaded {
	a := $*
	wid := ${index 1 $a}
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
		s=`{attr $wid sheets}
		if {~ $#s 0} {sleep 1}
	}
}

# Execute a word in a window's tag, as B2 does (lower-case events are
# the tag's): tagexec id word
fn tagexec {
	a := $*
	wid := ${index 1 $a}
	word := ${index 2 $a}
	echo -n ' '^$word >> $XENITH/$wid/tag
	w=`{echo -n $word | wc -c}
	# the tag measured with the event file open: opening it takes the
	# file's menu (Undo, Put) from the tag, as Acme does for a program
	# reading the window's events
	{
		n=`{cat $XENITH/$wid/tag | wc -c}
		echo 'Mx'^${expr $n $w -}^' '^$n
	} > $XENITH/$wid/event
}

# the other window on a file: other file id
fn other {
	a := $*
	for o in `{winof ${index 1 $a}} {
		if {! ~ $o ${index 2 $a}} {echo $o}
	}
}

F=/tmp/xenith_tablemem.tsv
look $F
aid=()
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {~ $#aid 0} {
		aid=`{winof xenith_tablemem.tsv}
		if {~ $#aid 0} {sleep 1}
	}
}
# all of it, read in the background
size=`{ls -l $F}
size=${index 6 $size}
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 {
	n=`{cat $XENITH/$aid/body | wc -c}
	if {! ~ $n $size} {sleep 1}
}
check 'the file is read' $n $size
tagexec $aid Live
bid=()
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {~ $#bid 0} {
		bid=`{other xenith_tablemem.tsv $aid}
		if {~ $#bid 0} {sleep 1}
	}
}
if {~ $#bid 0} {raise 'fail:Live opened no table beside the text'}
loaded $bid
check 'the table is shown' `{attr $bid shown} 1
check 'live' `{attr $bid live} 1

# edited, and edited again as it would be set again
for i in 1 2 3 4 5 {
	echo 'edit '^$i >> $XENITH/$aid/body
	sleep 2
}
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {! ~ `{attr $bid live} 0} {sleep 1}
}
check 'memory ran out, and Live is off' `{attr $bid live} 0
check 'the table there was is shown' `{attr $bid shown} 1
for i in 1 2 3 4 5 {echo 'edit '^$i} > $F^.want
tail -5 $XENITH/$aid/body > $F^.got
if {cmp $F^.got $F^.want} {echo 'PASS: the text has the edits'} {echo 'FAIL: the text has the edits:'; cat $F^.got; failed=1}
rm -f $F^.got $F^.want
said=()
for eid in `{winof +Errors} {
	said=`{grep 'xenith_tablemem.tsv: .*memory' $XENITH/^$eid^/body}
}
if {~ $#said 0} {check 'it is said' no yes} {echo 'PASS: it is said:' $said}
nid=`{cat $XENITH/new/ctl}
echo here > $XENITH/^${index 1 $nid}^/body
check 'Xenith goes on' `{cat $XENITH/^${index 1 $nid}^/body} here

echo clean > $XENITH/$aid/ctl
if {~ $failed 0} {echo 'ALL PASS'} {raise 'fail:tests failed'}
