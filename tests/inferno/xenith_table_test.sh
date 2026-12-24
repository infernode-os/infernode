#!/dis/sh.dis
#
# A table's text (appl/xenith/doc/tabdoc.b, docview.b) shown beside itself
# by Live and edited on the table, as a person does it:
#
#	Live in the text's window opens the table beside it;
#	a cell clicked is selected in the text by its place (the third
#	"open", not the first), inside its quotes;
#	typing on the table goes to the text and the table stays shown;
#	Tab goes to the next cell and Enter to the one below, divide
#	nothing, and keep up with keys typed before the table has;
#	Backspace empties a cell, and an empty cell can be typed in;
#	the file Put has those changes and no other.
#
# Prerequisites: Xenith running, at /mnt/xenith.
# tests/host/xenith_table_test.sh starts Xenith and runs this.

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

# button 1 clicked on the table, at x in its row'th row
fn click {
	a := $*
	x := ${expr ${index 1 $scr} ${index 1 $a} +}
	y := ${expr ${index 2 $scr} $rowh ${index 2 $a} 'x' + $rowh 2 / +}
	echo m $x $y 0 > /dev/pointer
	echo m $x $y 1 > /dev/pointer
	echo m $x $y 0 > /dev/pointer
	sleep 1
}

fn keys {
	echo -n $1 > /dev/keyboard
}

# The text is what is wanted, a file; the table is still shown
fn same {
	sleep 2
	cat $XENITH/$aid/body > /tmp/xenith_table.got
	if {cmp /tmp/xenith_table.got $2} {
		echo 'PASS:' $1
	} {
		echo 'FAIL:' $1^', the text is:'
		cat /tmp/xenith_table.got
		failed=1
	}
	check $1^': the table is still shown' `{attr $bid shown} 1
}

F=/tmp/xenith_table.tsv
W=/tmp/xenith_table.want
{
	echo 'name	state	note'
	echo 'ann	open	one'
	echo 'bob	open	'
	echo 'cat	open	"two words"'
	echo 'dan	shut	4'
} > $F
look $F
aid=()
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {~ $#aid 0} {
		aid=`{winof xenith_table.tsv}
		if {~ $#aid 0} {sleep 1}
	}
}
tagexec $aid Live
bid=()
for i in 1 2 3 4 5 6 7 8 9 10 {
	if {~ $#bid 0} {
		bid=`{other xenith_table.tsv $aid}
		if {~ $#bid 0} {sleep 1}
	}
}
if {~ $#bid 0} {raise 'fail:Live opened no table beside the text'}
loaded $bid
check 'a .tsv is a table' `{attr $bid kind} table
check 'live' `{attr $bid live} 1
scr=`{attr $bid screen}
col=`{attr $bid column}
rowh=${expr ${index 2 $col} 5 /}

# the third "open", and not another
click 70 3
keys closed
sed 's/^cat	open/cat	closed/' < $F > $W
same 'typed on a cell' $W

# at once to the right and on, quicker than the table is set again
keys '	three words	'
sed 's/two words/three words/' < $W > $W^2
same 'Tab, into the quotes; nothing past the last cell' $W^2

# down a column, over an empty cell, from a click
click 70 1
keys 'A
B
'
{
	echo 'name	state	note'
	echo 'ann	A	one'
	echo 'bob	B	'
	echo 'cat	closed	"three words"'
	echo 'dan	shut	4'
} > $W
same 'Enter goes down' $W

# a second cell clicked before the table has what was typed in the first
click 70 2
keys 'much longer than it was	'
keys 'filled'
sed 's/^bob.*/bob	much longer than it was	filled/' < $W > $W^2
same 'the empty cell beside one made wider' $W^2

click 20 4
unicode 8 > /dev/keyboard
sed 's/^dan//' < $W^2 > $W
same 'Backspace empties a cell' $W

echo put > $XENITH/$aid/ctl
sleep 1
if {cmp $F $W} {echo 'PASS: the file has the changes and no other'} {echo 'FAIL: the file Put:'; cat $F; failed=1}

rm -f $F $W $W^2 /tmp/xenith_table.got
if {~ $failed 0} {
	echo 'ALL PASS'
} {
	raise 'fail:xenith_table'
}
