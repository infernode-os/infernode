#!/dis/sh.dis
#
# Xenith's addresses, regular expressions and sam command language,
# end to end through /mnt/xenith:
#
#	addresses written to a window's addr file, the text they select
#	read back through xdata (regx.b, the address code in ecmd.b);
#	sam commands written to its edit file, the body read back
#	(edit.b, ecmd.b, elog.b, regx.b).
#
# Prerequisites:
#   - Xenith must be running
#   - /mnt/xenith must be mounted
#
# tests/host/xenith_edit_test.sh starts Xenith and runs this, and
# tests/host/acme_edit_test.sh Acme, whose windows have no xdata file:
# the addresses are Xenith's alone.
#
# Expected strings are compared with ~, so they hold none of * ? [.

load std

XENITH=/mnt/xenith
if {ftest -f /mnt/acme/new/ctl} {XENITH=/mnt/acme}

if {! ftest -f $XENITH/new/ctl} {
	raise 'skip:Xenith not mounted at /mnt/xenith'
}

failed=0

id=`{cat $XENITH/new/ctl}
id=${index 1 $id}
if {~ $#id 0} {
	raise 'skip:cannot create a window'
}
W=$XENITH/$id

TEXT='alpha
beta
gamma delta
12 apples and 345 pears
end
'

fn setbody {
	echo -n , > $W/addr
	echo -n $1 > $W/data
}

fn check {
	# check name got want
	if {~ $2 $3} {
		echo 'PASS:' $1
	} {
		echo 'FAIL:' $1
		echo '	got:' $2
		echo '	want:' $3
		failed=1
	}
}

# addr: the text an address selects in TEXT
fn addr {
	# addr name address want
	if {ftest -f $W/xdata} {addr1 $*}
}
fn addr1 {
	setbody $TEXT
	echo -n $2 > $W/addr
	x="{cat $W/xdata}
	check 'address '^$1 $x $3
}

# edit: the body after a sam command on TEXT
fn edit {
	# edit name command want
	setbody $TEXT
	echo $2 > $W/edit
	b="{cat $W/body}
	check 'edit '^$1 $b $3
}

# Addresses
addr 'line' '2' 'beta
'
addr 'characters' '#6,#10' 'beta'
addr 'line range' '2,3' 'beta
gamma delta
'
addr 'regexp' '/gam+a/' 'gamma'
addr 'class and repetition' '/[0-9]+/' '12'
addr 'regexp spanning a space' '/[0-9]+ pears/' '345 pears'
addr 'alternation' '/apples|pears/' 'apples'
addr 'group' '/(ap|pe)[a-z]+/' 'apples'
addr 'start of line' '/^end/' 'end'
addr 'end of line' '/[a-z]+$/' 'alpha'
addr 'regexp range' '/beta/,/delta/' 'beta
gamma delta'
addr 'line after a match' '/beta/+1' 'gamma delta
'
addr 'backwards from the end' '$-/[0-9]+/' '345'
addr 'whole file' ',' $TEXT

# Commands
edit 'substitute the first' ',s/a/A/' 'Alpha
beta
gamma delta
12 apples and 345 pears
end
'
edit 'substitute all' ',s/a/A/g' 'AlphA
betA
gAmmA deltA
12 Apples And 345 peArs
end
'
edit 'substitute a group' ',s/(ap+)les/<\1>/' 'alpha
beta
gamma delta
12 <app> and 345 pears
end
'
edit 'substitute the match' ',s/[0-9]+/&&/g' 'alpha
beta
gamma delta
1212 apples and 345345 pears
end
'
edit 'x and c' ',x/[0-9]+/c/N/' 'alpha
beta
gamma delta
N apples and N pears
end
'
edit 'x lines and i' ',x/.*\n/i/> /' '> alpha
> beta
> gamma delta
> 12 apples and 345 pears
> end
'
edit 'g in x' ',x/.*\n/g/a/d' 'end
'
edit 'v in x' ',x/.*\n/v/a/d' 'alpha
beta
gamma delta
12 apples and 345 pears
'
edit 'delete lines' '1,2d' 'gamma delta
12 apples and 345 pears
end
'
edit 'delete a match' '/beta/d' 'alpha

gamma delta
12 apples and 345 pears
end
'
edit 'append at the end' '$a/tail\n/' 'alpha
beta
gamma delta
12 apples and 345 pears
end
tail
'
edit 'insert at the start' '0i/head\n/' 'head
alpha
beta
gamma delta
12 apples and 345 pears
end
'
edit 'copy a line' '1t$' 'alpha
beta
gamma delta
12 apples and 345 pears
end
alpha
'
edit 'move a line' '1m$' 'beta
gamma delta
12 apples and 345 pears
end
alpha
'
# ^ is the start of a line, not of the word x selected: only alpha
# and beta change
edit 'a block of commands' ',x/[a-z]+/{
g/^a/c/A/
g/^b/c/B/
}' 'A
B
gamma delta
12 apples and 345 pears
end
'

# text on lines of its own, to one with a dot: that line went in too, as
# a NUL and a newline
edit 'append lines' '1a
one
.x
.' 'alpha
one
.x
beta
gamma delta
12 apples and 345 pears
end
'
edit 'change to lines' '2,$c
two
.' 'alpha
two
'
edit 'insert no lines' '1i
.' $TEXT

# a number past an int was taken for a small one: this deleted line 1
edit 'line 2^32+1' '4294967297d' $TEXT
edit 'character 2^32' '#4294967296,#5d' $TEXT
setbody $TEXT
echo -n '#0' > $W/addr
echo -n 4294967297 > $W/addr >[2] /dev/null
if {ftest -f $W/xdata} {
	x="{cat $W/xdata}
	check 'address line 2^32+1' $x ''
}

# y selects what lies between the matches
setbody 'a1b22c'
echo ',y/[0-9]+/c/-/' > $W/edit
b="{cat $W/body}
check 'edit y' $b '-1-22-'

# a character quoted in a class, and characters past U+FFFF, whose
# numbers were the operators' own (U+10005 was *, U+20077 the end)
fn text {
	# text name text command want
	setbody $2
	echo $3 > $W/edit
	b="{cat $W/body}
	check 'edit '^$1 $b $4
}
text 'quoted ] in a class' 'a]b-c' ',s/[\]]/X/g' 'aXb-c'
text 'quoted - in a class' 'a]b-c' ',s/[\-]/X/g' 'a]bXc'
text 'quoted ends of a range' 'a]b-c' ',s/[\a-\b]/X/g' 'X]X-c'
text 'quoted newline in a class' 'a
b' ',s/[\n]/X/g' 'aXb'
text 'U+1F680' 'a🚀b' ',s/🚀/X/' 'aXb'
text 'U+10000' 'a𐀀b' ',s/𐀀/X/' 'aXb'
text 'U+10001' 'a𐀁b' ',s/𐀁/X/' 'aXb'
text 'U+10005 is no star' 'aaa𐀅b' ',s/a𐀅/X/' 'aaXb'
text 'U+20000 is no dot' 'a𠀀b' ',s/𠀀/X/g' 'aXb'
text 'U+20077 repeated' 'a𠁷𠁷b' ',s/𠁷+/X/' 'aXb'
text 'a class past U+FFFF' 'a🚀b🚁c' ',s/[🚀-🚁]/X/g' 'aXbXc'
text 'a negated class past U+FFFF' '🚀b🚀' ',s/[^🚀]/X/g' '🚀X🚀'
text 'past U+FFFF, backwards' 'a🚀b' '$-/🚀/d' 'ab'

# a match that needs too many threads, and brackets too deep, are said in
# the Errors window: each was an internal error (and Acme exited)
text 'too many threads' 'aab' ',s/((a*)*b*)*$/X/' 'aab'
text 'brackets too deep' 'aab' ',s/((((((((((((((((((((((((a))))))))))))))))))))))))/X/' 'aab'
fn said {
	# said name words: an Errors window has the words
	s=no
	for i in `{sed 's/^ *//; s/ .*//' $XENITH/index} {
		if {ftest -f $XENITH/$i/body} {
			if {grep $2 $XENITH/$i/body > /dev/null} {s=yes}
		}
	}
	check $1 $s yes
}
sleep 1
said 'too many threads is said' '^regexp list overflow'
said 'too deep is said' '^regexp: expression too deep'

# A bad regular expression changes nothing
edit 'bad regexp' ',s/(/x/' $TEXT

# u undoes the last edit
setbody $TEXT
echo ',s/alpha/ALPHA/' > $W/edit
echo 'u' > $W/edit
b="{cat $W/body}
check 'edit u undoes' $b $TEXT

# each write to edit is its own undo step
setbody $TEXT
echo ',s/alpha/ALPHA/' > $W/edit
echo ',s/beta/BETA/' > $W/edit
echo 'u' > $W/edit
b="{cat $W/body}
check 'edit u undoes only the last edit' $b 'ALPHA
beta
gamma delta
12 apples and 345 pears
end
'

# a change on every line of a large file: the list of matches was copied for
# each, and Xenith stood still for over a minute at 60000 (this took 35 s)
{for i in 0 1 2 3 4 5 6 7 8 9 {echo 'the quick'}} > /tmp/xeditlarge
for i in 1 2 3 {
	f=/tmp/xeditlarge
	cat $f $f $f $f $f $f $f $f $f $f $f $f $f $f $f $f > $f.n
	mv $f.n $f
}
echo -n , > $W/addr
cat /tmp/xeditlarge > $W/data
rm -f /tmp/xeditlarge
echo ',s/q/Q/g' > $W/edit &
apid=$apid
done=no
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 {
	if {~ $done no} {
		sleep 1
		if {! ftest -d /prog/$apid} {done=yes}
	}
}
check 'edit every line of a large file' $done yes
n=`{grep 'the Quick' $W/body | wc -l}
check 'each changed' $"n 40960

# a pipe command while the window's rdsel is open, as the command before
# in an x can still have it: the command had no input, and its text went
setbody $TEXT
{echo ',x/.*\n/ |cat' > $W/edit; sleep 1} < $W/rdsel
b="{cat $W/body}
check 'edit pipe with rdsel open' $b $TEXT

echo clean > $W/ctl
echo delete > $W/ctl

if {~ $failed 1} {
	raise 'fail:tests failed'
}
echo 'ALL PASS'
