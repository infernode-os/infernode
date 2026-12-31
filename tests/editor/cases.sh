#!/dis/sh.dis
#
# wm/editor's faults as editor_fuzz.b found them, for
# tests/host/editor_fuzz_test.sh, each a line "C name text" with the
# document's lines joined by | and its blanks _; then editor_fuzz.b itself, with the
# options in /tmp/args.
#
load std expr

fn k { for i in $* { unicode -t $i > /dev/keyboard }; sleep 1 }
fn ty { echo -n $* > /dev/keyboard; sleep 1 }
fn ctl { echo -n $* > /edit/1/ctl }
fn got { echo C $1 `{ {cat /edit/1/body; echo} | tr '
 ' '|_'} }
fn case {
	ctl clean	# new is refused with changes not saved
	echo -n new > /edit/ctl
	echo -n $1 > /edit/1/body
}

sleep 1
echo hello > /tmp/start
echo other > /tmp/other
wm/editor /tmp/start &
sleep 4
w=`{cat /chan/wmwindows}
echo R start $w
x=${expr ${index 2 $w} ${index 4 $w} + 2 /}
y=${expr ${index 3 $w} ${index 5 $w} + 2 /}
echo m $x $y 1 > /dev/pointer
echo m $x $y 0 > /dev/pointer
sleep 1

# undone, a paste, an insert or a replacement leaves the text as it was
case hello; echo -n 'P
Q' > /chan/snarf; k 0016; got paste; k 001a; got paste.undo; k 0019; got paste.redo
case hello; ctl 'insert 1 2 xyz'; k 001a; got insert.undo
case hello; ctl 'replace hello	J'; k 001a; got replace.undo
# undo leaves nothing selected
case ''; ty abcdef; k 0001 001a 001a 001a 001a 0008; got undo.selected
# a delete past the end
case hello; ctl 'delete 90 1 95 4'; ctl 'delete 1 3 7 7'; got delete.past
# text keeps its own blanks, and a newline in it is a line's end
case hello; ctl 'insert 1 1   foo'; got insert.blanks
case 'a  b b'; ctl 'replace  b	'; got replace.blanks
case hello; ctl 'replaceall hello	a
b'; ctl 'goto 2'; k e011; ty Z; got replace.lines
# the cursor is still in a line made shorter
case hello; k e011; ctl 'replaceall hello	x'; k 0008; got shorter
# a command with echo's newline
case hello; echo name /tmp/named > /edit/1/ctl; echo save > /edit/1/ctl
echo C echoed `{cat /tmp/named}
# another file's undo is not this one's
case hello; ty zzzzzzzzzz; ctl clean; echo open /tmp/other > /edit/ctl; k 001a; got open.undo
# a file that cannot be opened leaves the document and its name
ctl clean
echo -n open /tmp/nosuch > /edit/ctl; echo C absent $status
echo -n open /tmp > /edit/ctl; echo C directory $status
echo C open.none `{cat /edit/index}
# keys go to a prompt though the text was clicked in
case 'one two'; ctl 'goto 1'; k 0006; ty t
echo m $x $y 1 > /dev/pointer; echo m $x $y 0 > /dev/pointer; sleep 1
ty 'wo
'; k 0008; got prompt
# a save that fails says so
scap /tmp/save0.img
ctl 'name /nosuch/dir/f'; ty X; k 0008 0013; scap /tmp/save1.img

/dis/tests/editor_fuzz.dis `{cat /tmp/args} ${index 2 $w} ${index 3 $w} ${index 4 $w} ${index 5 $w}
echo R done
echo halt > '#c/sysctl'
