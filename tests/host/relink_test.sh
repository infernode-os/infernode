#!/bin/sh
# relink_test.sh: a module replaced under the programs that have it loaded
# (relink(1), relink(3), libinterp/relink.c), under -c1 and -c0.
#
#  1. tests/relinkdrive.b on versions of tests/relink/mod.b: the next call
#     is the new code with the module's data kept, a call in progress
#     finishes in the old and what it sets the new has, a function reference
#     held from before calls the new; the control file opens to write once;
#     a list made for another old version replaces nothing; a variable of
#     another type is refused, and a new one that only the start of the
#     program sets, but not one the file begins or relinked sets; replaced
#     back and forth for some seconds with four processes calling it
#     throughout.
#  2. tests/host/relink/stream.py: vid9p streams video to a 9P client that
#     checks every frame; styx(2) with a flaw put back (a Twrite's count of
#     ff ff ff ff ends the server's reader) is attacked, replaced by the
#     tree's while the stream runs, and attacked again on a server that
#     was waiting for its next message since before: nothing breaks, no
#     server was restarted, and the stream never stopped.
#
#  3. styxservers(2) with another list of what it calls of sys, under a
#     server that is waiting for its next message.
#  4. the updater's own way of it (patch in /lib/sh/distwatch): a module whose
#     new version calls what only the new version of another has, and is asked
#     for first, is refused, and put in once the other is; and one that cannot
#     be is named, with a restart asked for.
#  5. a module with no variables, its version with one, and back, each with a
#     call waiting in the old.
#  6. a program begun after the new file was there and before it was put in the
#     others: two of one version, each with a module of its own, and the next
#     version calls by reference a function neither has.
#  7. relinked keeps a reference to a function of the module's own: it is the
#     program's, with the program's variables, in that version and the next.
#
# An argument of 1 or 0 runs one mode.
. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "relink_test: SKIP (no emu)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "relink_test: SKIP (no python3)"; exit 77; }
LIMBO=$(ls "$ROOT"/*/*/bin/limbo 2>/dev/null | head -1)
[ -x "$LIMBO" ] || { echo "relink_test: SKIP (no native limbo)"; exit 77; }
rc=0
one() {
	c=$1
	T=/tmp/relink$c; D="$ROOT$T"
	rm -rf "$D"; mkdir -p "$D/cur" "$D/old" "$D/new"
	ver() {	# name, extra, spare's type, check, spare's value, how extra is set, what it implements besides
		mkdir -p "$D/v$1"
		sed "s/VERSION/v$1/g; s/^EXTRA\$/$2/; s/^SPARE\$/spare: $3;/; s/^	SPARESET\$/	spare = $5;/; s/^	EXTRASET\$/	$6/; s/^implement Relinkmod;/implement Relinkmod$7;/; s/^	CHECK\$/	$4/" tests/relink/mod.b > "$D/v$1/mod.b"
		(cd "$D/v$1" && "$LIMBO" -I"$ROOT/module" -o mod.dis mod.b) || { echo "FAIL: -c$c: version $1 does not compile"; rc=1; }
	}
	chk='if(len s > 8) raise "refused: " + why;'
	why='why: con "too long";'
	ver 1 '' int '' 0
	ver 2 "$why" int "$chk" 0
	ver 3 "$why" int "$chk # 3" 0
	ver 4 "$why" string "$chk" '"x"'
	is7='if(extra != 7) raise "extra is not set"; '
	ver 5 "extra: int; $why" int "$is7$chk" 0 'extra = 7;'
	ver 6 "extra := 7; $why" int "$is7$chk" 0
	ver 7 "include \"relink.m\"; extra: int; relinked() { extra = 7; } $why" int "$is7$chk" 0 'relinked();' ', Relinked'
	out=$(with_timeout 120 "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "/dis/tests/relinkdrive.dis $T 8; echo halt > /dev/sysctl" 2>&1)
	echo "$out" | grep -E '^(PASS|FAIL)' | sed "s/: /: -c$c: /"
	echo "$out" | grep -q '^FAIL' && rc=1
	echo "$out" | grep -q '^done$' || { echo "FAIL: -c$c: the driver did not finish"; echo "$out" | tail -20; rc=1; }
	echo "$out" | grep -E 'replacements|calls beside' | sed "s/^/-c$c: /"

	cp appl/lib/styx.b "$D/new/styx.b"
	sed 's/if(count < 0 || count > len f-O)/if(count > len f-O)/' appl/lib/styx.b > "$D/old/styx.b"
	cmp -s "$D/old/styx.b" "$D/new/styx.b" && { echo "FAIL: -c$c: styx.b has no such check to take out"; rc=1; }
	for v in old new; do (cd "$D/$v" && "$LIMBO" -I"$ROOT/module" -o styx.dis styx.b) || rc=1; done
	with_timeout 100 python3 tests/host/relink/stream.py "$ROOT" $c $T $(freeport) || rc=1

	# an instruction more in the first function moves every one after it: none
	# of those is another for it (a constant index was read as a place in the
	# code, and servers waiting in unchanged functions kept the old module);
	# an index that is another is a change
	mkdir -p "$D/m1" "$D/m2" "$D/m3"
	awk '/^init\(\)/{f=1} {print} f && /^{/{print "\tif(sys != nil)\n\t\t;"; f=0}' appl/lib/styx.b > "$D/m1/styx.b"
	idx() { printf 'implement M;\nM: module { a: fn(): int; ix: fn(b: array of byte): int; };\nx: int;\na(): int\n{\n%s\treturn x;\n}\nix(b: array of byte): int\n{\n\treturn int b[%s];\n}\n' "$1" "$2"; }
	idx '' 2 > "$D/m2/m.b"
	idx '	if(x == 0)
		x = 1;
' 3 > "$D/m3/m.b"
	cp dis/lib/styx.dis "$D/was.dis"
	(cd "$D/m1" && "$LIMBO" -I"$ROOT/module" -o styx.dis styx.b) && (cd "$D/m2" && "$LIMBO" -o m.dis m.b) && (cd "$D/m3" && "$LIMBO" -o m.dis m.b) || rc=1
	cat > "$D/m.sh" <<M
load std
mkdir -p /tmp/run /tmp/q; memfs /tmp/q
echo $T/m3/m.dis $T/m2/m.dis | relink -n
bind $T/m1/styx.dis /dis/lib/styx.dis
relink /tmp/run/relink <>[0=3] &
sleep 1; echo /dis/lib/styx.dis $T/was.dis > /tmp/run/relink; cat /tmp/run/relink
echo halt > /dev/sysctl
M
	printf 'load std\nsh %s/m.sh <>[3] /dev/relink\n' $T > "$D/n.sh"
	with_timeout 60 "$EMU" -c$c -r"$ROOT" /dis/sh.dis $T/n.sh < /dev/null > "$D/m.out" 2>&1
	grep -q 'styx.dis: replaced 1, .*left in the old 0;' "$D/m.out" && echo "PASS: -c$c: code only moved is the same code: a server waiting in it goes on in the new" ||
		{ echo "FAIL: -c$c: a server waiting in code that was only moved"; tail -5 "$D/m.out"; rc=1; }
	if grep -q '^v ' "$D/m.out" && ! grep -q '^c ' "$D/m.out"; then echo "PASS: -c$c: another constant index is another function"
	else echo "FAIL: -c$c: another constant index taken for the same"; tail -8 "$D/m.out"; rc=1; fi

	# a module given another by its caller (styxservers has its styx so) calls
	# it by the whole of its type: a server of it waiting for a message goes on
	# in a version whose own list of what it calls of sys is another
	mkdir -p "$D/m4"
	sed 's/^	styx = styxmod;$/	styx = styxmod;\n	sys->chdir("");/' appl/lib/styxservers.b > "$D/m4/styxservers.b"
	cmp -s appl/lib/styxservers.b "$D/m4/styxservers.b" && { echo "FAIL: -c$c: styxservers.b has no such line to add to"; rc=1; }
	(cd "$D/m4" && "$LIMBO" -I"$ROOT/module" -o styxservers.dis styxservers.b) || rc=1
	cp dis/lib/styxservers.dis "$D/was.dis"
	cat > "$D/m.sh" <<M
load std
mkdir -p /tmp/run /tmp/q; memfs /tmp/q; mkdir /tmp/q/c
mount {countfs} /tmp/q/c
echo add 41 > /tmp/q/c/ctl
bind $T/m4/styxservers.dis /dis/lib/styxservers.dis
relink /tmp/q/relink <>[0=3] &
sleep 1; echo /dis/lib/styxservers.dis $T/was.dis > /tmp/q/relink; cat /tmp/q/relink
echo add 1 > /tmp/q/c/ctl; echo value is "{cat /tmp/q/c/value}
echo halt > /dev/sysctl
M
	with_timeout 60 "$EMU" -c$c -r"$ROOT" /dis/sh.dis $T/n.sh < /dev/null > "$D/m.out" 2>&1
	grep -q 'styxservers.dis: replaced 1, ' "$D/m.out" && grep -q '^value is 42' "$D/m.out" && echo "PASS: -c$c: styxservers, given its styx by its caller, replaced under a server that goes on serving" ||
		{ echo "FAIL: -c$c: styxservers under a server"; tail -12 "$D/m.out"; rc=1; }

	mkdir -p "$D/q"
	ps() { printf 'implement S;\nS: module { val: fn(): int; };\nh: ref fn(): int;\none(): int { return %s; }\n%s\nval(): int { h = %s; return h(); }\n' "$1" "$2" "$3"; }
	ps 1 '' one > "$D/q/s1.b"; ps 2 '' one > "$D/q/s2.b"; ps 2 'three(): int { return 3; }' 'one; h(); h = three' > "$D/q/s3.b"
	cat > "$D/q/h.b" <<M
implement H;
include "sys.m"; sys: Sys;
include "draw.m";
H: module { init: fn(nil: ref Draw->Context, nil: list of string); };
S: module { val: fn(): int; };
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	a := load S "$T/q/s.dis";
	sys->print("first %d\n", a->val());
	sys->create("$T/q/began", Sys->OWRITE, 8r666);
	while(sys->stat("$T/q/there").t0 < 0)
		sys->sleep(50);
	b := load S "$T/q/s.dis";
	sys->print("second %d\n", b->val());
	sys->create("$T/q/both", Sys->OWRITE, 8r666);
	while(sys->stat("$T/q/done").t0 < 0)
		sys->sleep(50);
	sys->print("then %d %d\n", a->val(), b->val());
}
M
	for f in s1 s2 s3 h; do (cd "$D/q" && "$LIMBO" -I"$ROOT/module" -gw -o $f.dis $f.b) || rc=1; done
	cp "$D/q/s1.dis" "$D/q/s.dis"
	cat > "$D/m.sh" <<M
load std
$T/q/h.dis &
while {! ftest -e $T/q/began} {sleep 1}
sleep 2	# a file of another second: the VM tells a changed one by its time
cp $T/q/s2.dis $T/q/s.dis; echo > $T/q/there
while {! ftest -e $T/q/both} {sleep 1}
{	echo $T/q/s.dis $T/q/s1.dis
	while {! ftest -e $T/q/put} {sleep 1}
	echo $T/q/s.dis $T/q/s2.dis} | relink | {
	read; echo; cp $T/q/s3.dis $T/q/s.dis; echo > $T/q/put; cat}
echo > $T/q/done
sleep 1
echo halt > /dev/sysctl
M
	with_timeout 60 "$EMU" -c$c -r"$ROOT" /dis/sh.dis $T/m.sh < /dev/null > "$D/m.out" 2>&1
	grep -q '^second 2' "$D/m.out" && grep -q '^then 3 3' "$D/m.out" && echo "PASS: -c$c: two modules of one version, and the next calls by reference what neither has" ||
		{ echo "FAIL: -c$c: two modules of one version"; tail -20 "$D/m.out"; rc=1; }
	mkdir -p "$D/r"
	printf 'implement V;\nV: module { init: fn(); val: fn(): int; };\nn: int;\ninit() { n = 10; }\nval(): int { return n; }\n' > "$D/r/v1.b"
	pv() { printf 'implement V, Relinked;\ninclude "relink.m";\nV: module { init: fn(); val: fn(): int; };\nn: int;\nh: ref fn(): int;\nstart() { h = bump; }\ninit() { n = 10; start(); }\nrelinked() { start(); }\nbump(): int { for(i := 0; i < 1; i++) n += %s; return n; }\nval(): int { return h(); }\n' $1; }
	pv 1 > "$D/r/v2.b"; pv 100 > "$D/r/v3.b"
	cat > "$D/r/h.b" <<M
implement H;
include "sys.m"; sys: Sys;
include "draw.m";
H: module { init: fn(nil: ref Draw->Context, nil: list of string); };
V: module { init: fn(); val: fn(): int; };
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	v := load V "$T/r/v.dis";
	v->init();
	sys->print("first %d\n", v->val());
	sys->create("$T/r/began", Sys->OWRITE, 8r666);
	for(i := 2; i < 4; i++){
		while(sys->stat("$T/r/is" + string i).t0 < 0)
			sys->sleep(50);
		sys->print("then %d", v->val());
		sys->print(" %d\n", v->val());
		sys->create("$T/r/had" + string i, Sys->OWRITE, 8r666);
	}
}
M
	for f in v1 v2 v3 h; do (cd "$D/r" && "$LIMBO" -I"$ROOT/module" -gw -o $f.dis $f.b) || rc=1; done
	cp "$D/r/v1.dis" "$D/r/v.dis"
	cat > "$D/m.sh" <<M
load std
$T/r/h.dis &
while {! ftest -e $T/r/began} {sleep 1}
cp $T/r/v2.dis $T/r/v.dis
{	echo $T/r/v.dis $T/r/v1.dis
	while {! ftest -e $T/r/had2} {sleep 1}
	cp $T/r/v3.dis $T/r/v.dis
	echo $T/r/v.dis $T/r/v2.dis} | relink | {
	read; echo; echo > $T/r/is2; cat; echo > $T/r/is3}
while {! ftest -e $T/r/had3} {sleep 1}
echo halt > /dev/sysctl
M
	with_timeout 60 "$EMU" -c$c -r"$ROOT" /dis/sh.dis $T/m.sh < /dev/null > "$D/m.out" 2>&1
	grep -q '^then 11 12' "$D/m.out" && grep -q '^then 112 212' "$D/m.out" && [ "$(grep -c ': replaced 1,' "$D/m.out")" = 2 ] && echo "PASS: -c$c: a reference relinked keeps has the program's variables" ||
		{ echo "FAIL: -c$c: a reference relinked keeps"; tail -20 "$D/m.out"; rc=1; }
	mkdir -p "$D/p1" "$D/p2" "$D/p"
	two='two: fn(): int;'
	pb() { printf 'implement B;\nB: module { one: fn(): int; %s };\none(): int { return 1; }\n%s\n' "$1" "$2"; }
	pa() { printf 'implement A;\nB: module { one: fn(): int; %s };\nA: module { init: fn(); val: fn(): int; };\nb: B;\ninit() { b = load B "%s/p/b.dis"; }\nval(): int { return b->%s(); }\n' "$1" $T $2; }
	pc() { printf 'implement C;\nC: module { init: fn(); val: fn(): int; };\nx: %s;\ninit() { x = %s; }\nval(): int { return 5; }\n' "$1" "$2"; }
	printf 'implement D;\nD: module { w: fn(c: chan of int): int; f: fn(): int; };\nw(c: chan of int): int { <-c; return f(); }\nf(): int { i := 0; while(i < 1000) i++; return i; }\n' > "$D/p1/d.b"	# (too long to be put in its caller)
	printf 'implement D;\nD: module { w: fn(c: chan of int): int; f: fn(): int; };\nk: int;\nw(c: chan of int): int { k++; <-c; return 100*f()+k; }\nf(): int { for(i := 0; i < 1; i++) k++; return k; }\n' > "$D/p2/d.b"
	pb '' '' > "$D/p1/b.b"; pb "$two" 'two(): int { return 2; }' > "$D/p2/b.b"
	pa '' one > "$D/p1/a.b"; pa "$two" two > "$D/p2/a.b"
	pc int 1 > "$D/p1/c.b"; pc string '"1"' > "$D/p2/c.b"
	cat > "$D/p/h.b" <<M
implement H;
include "sys.m"; sys: Sys;
include "draw.m";
H: module { init: fn(nil: ref Draw->Context, nil: list of string); };
A: module { init: fn(); val: fn(): int; };
D: module { w: fn(c: chan of int): int; f: fn(): int; };
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	a := load A "$T/p/a.dis";
	c := load A "$T/p/c.dis";
	a->init();
	c->init();
	d := load D "$T/p/d.dis";
	sys->print("holds %d %d\n", a->val(), c->val());
	o := chan of int;
	r := chan of int;
	spawn w(d, o, r);
	for(i := 0; i < 300 && a->val() != 2; i++)
		sys->sleep(100);
	sys->sleep(1000);
	sys->print("has %d %d\n", a->val(), c->val());
	o <-= 1;
	sys->print("no data to one: %d,", <-r);	# the old's, of the new f: 1
	spawn w(d, o, r);
	o <-= 1;
	sys->print(" %d\n", <-r);		# k is 2, and f makes it 3
	spawn w(d, o, r);			# 4 in it
	sys->sleep(100);
	sys->create("$T/p/back", Sys->OWRITE, 8r666);
	while(d->f() != 1000)
		sys->sleep(100);
	o <-= 1;
	sys->print("and back: %d, %d\n", <-r, d->f());
}
w(d: D, o, r: chan of int) { r <-= d->w(o); }
M
	for v in p1 p2; do for f in a b c d; do (cd "$D/$v" && "$LIMBO" -gw -o $f.dis $f.b) || rc=1; done; done
	(cd "$D/p" && "$LIMBO" -I"$ROOT/module" -gw -o h.dis h.b) || rc=1
	cp "$D"/p1/*.dis "$D/p"
	# the script's own text, in its own /tmp
	{ echo "T=$T"; echo 'load std
mkdir -p /tmp/run /tmp/q; memfs /tmp/q; mkdir /tmp/q/run
relink /tmp/q/run/relink <>[0=3] &
$T/p/h.dis &
sleep 1
for f in a b c d {cp $T/p2/$f.dis $T/p/$f.dis; echo $T/p/$f.dis $T/p1/$f.dis} > /tmp/q/patch
fn say {echo say $*}
name=9'
	sed -n '/^fn patch {/,/^}/p' lib/sh/distwatch
	echo 'pctl forkns; bind -bc /tmp/q /tmp; cd /tmp
patch
sleep 1
echo left `{cat left}
while {! ftest -e $T/p/back} {sleep 1}
cp $T/p1/d.dis $T/p/d.dis; echo $T/p/d.dis $T/p2/d.dis > /tmp/run/relink; cat /tmp/run/relink
sleep 1
echo halt > /dev/sysctl'; } > "$D/m.sh"
	with_timeout 60 "$EMU" -c$c -r"$ROOT" /dis/sh.dis $T/n.sh < /dev/null > "$D/m.out" 2>&1
	grep -q '^holds 1 5' "$D/m.out" && grep -q '^has 2 5' "$D/m.out" && [ "$(grep -c 'p/[ab].dis: replaced 1' "$D/m.out")" = 2 ] && echo "PASS: -c$c: a module that needs the new version of another is put in after it" ||
		{ echo "FAIL: -c$c: a module that needs the new version of another"; tail -20 "$D/m.out"; rc=1; }
	grep -q '^no data to one: 1, 303$' "$D/m.out" && grep -q '^and back: 1000[0-9][0-9]*, 1000$' "$D/m.out" && echo "PASS: -c$c: a module with no variables gets one, and loses it, with a call waiting in it" ||
		{ echo "FAIL: -c$c: a module with no variables"; tail -20 "$D/m.out"; rc=1; }
	grep -q "restart InferNode to have all of it: .*p/c.dis\$" "$D/m.out" && grep -q '^left .*p/c.dis x is of another type' "$D/m.out" && echo "PASS: -c$c: and one that cannot be is named, and a restart asked for" ||
		{ echo "FAIL: -c$c: one that cannot be put in is not said to need a restart"; tail -20 "$D/m.out"; rc=1; }
	rm -rf "$D"
}
case "$1" in
1|0)	one $1 ;;
*)	sh "$0" 1 > "$ROOT/tmp/relink_test.1" 2>&1 &
	sh "$0" 0 > "$ROOT/tmp/relink_test.0" 2>&1; r0=$?
	wait $!; r1=$?
	cat "$ROOT/tmp/relink_test.1" "$ROOT/tmp/relink_test.0"; rm -f "$ROOT/tmp/relink_test.1" "$ROOT/tmp/relink_test.0"
	[ $r0 = 0 ] && [ $r1 = 0 ] || rc=1 ;;
esac
[ $rc = 0 ] && echo "relink_test: PASS" || echo "relink_test: FAIL"
exit $rc
