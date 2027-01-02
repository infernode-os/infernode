#!/bin/sh
# relink_grow_test.sh: a module replaced by one in which an adt has more
# fields, under a program that holds many of them (relink(1), docs/RELINK.md),
# under -c1 and -c0.
#
# tests/relink/grow.b in three versions.  What the program holds, in
# variables, a list, an array, a tuple, a channel, each other and calls that
# wait, is the same ones after as before, each with what it had and, in the
# new fields, what the new version's relinked put there: a number, a byte in
# what was padding, a string, a channel, another of them, a function.
#
#  a. 1 to 2, with a call that waits to receive into a field of one, and a
#     loop that goes on in the old version and calls the new.
#  b. 2 to 3, with those of both versions, and calls left in 1 and 2.
#  c. refused: a version that does not say what the new fields are (no
#     oldSession); with fields in another order; a call waiting that would
#     make one as they were, which is let go, and then it is put in.
#
#  d. an adt one module makes and another has refs to: the one that has them
#     is refused until the one that makes them is replaced, whichever comes
#     first, and then has the new fields of those there were.
#
# An argument of 1 or 0 runs one mode.
. "$(dirname "$0")/common.sh"
cd "$ROOT"
[ -x "$EMU" ] || { echo "relink_grow_test: SKIP (no emu)"; exit 77; }
LIMBO=$(ls "$ROOT"/*/*/bin/limbo 2>/dev/null | head -1)
[ -x "$LIMBO" ] || { echo "relink_grow_test: SKIP (no native limbo)"; exit 77; }
rc=0
ver() {	# directory, version
	mkdir -p "$D/$1"
	impl=; [ $2 -gt 1 ] && impl=', Relinked'
	sed -e "s/^#$2	/	/" -e "s/^#$2+/ /" -e "$([ $2 -gt 2 ] && echo 's/^#2+/ /')" -e "s/VERSION0/$((2-$2+1))/" -e "s/VERSION/$2/" -e "s/ IMPL;/$impl;/" tests/relink/grow.b > "$D/$1/grow.b"
	(cd "$D/$1" && { [ -z "$3" ] || { sed "$3" grow.b > g && mv g grow.b; }; } && "$LIMBO" -I"$ROOT/module" -gw -o grow.dis grow.b) || { echo "FAIL: version $1 does not compile"; rc=1; }
}
one() {
	c=$1
	T=/tmp/relinkgrow$c; D="$ROOT$T"
	rm -rf "$D"; mkdir -p "$D/cur"
	ver v1 1; ver v2 2; ver v3 3
	ver silent 2 's/^.*oldSession: array.*$//; s/len oldSession/0/; s/s := oldSession\[i\]/s: ref Session/'
	ver order 2 's/^	id:	int;$/	first: int; id: int;/; /^Other: adt/,/^}/s/first: int; //; s/ref Session(\([a-z5]\)/ref Session(0, \1/'
	cp "$D/v1/grow.dis" "$D/cur/grow.dis"
	for v in 1 2; do
		impl=; [ $v = 2 ] && impl=', Relinked'
		for f in gmake.m gmake.b guse.b; do
			sed -e "s/^#$v	/	/" -e "s/^#$v //" -e '/^#2/d' -e "s/ IMPL;/$impl;/" tests/relink/$f > "$D/v$v/$f"
		done
		for f in gmake guse; do
			(cd "$D/v$v" && "$LIMBO" -I"$ROOT/module" -gw -o $f.dis $f.b) || { echo "FAIL: $f $v does not compile"; rc=1; }
			[ $v = 2 ] || cp "$D/v1/$f.dis" "$D/cur/$f.dis"
		done
	done
	cat > "$D/drive.b" <<'M'
implement Drive;
include "sys.m";
	sys: Sys;
include "draw.m";
Grow: module
{
	init:	fn();
	add:	fn(name: string): int;
	show:	fn(): string;
	fill:	fn(i: int, c: chan of int): int;
	make:	fn(c: chan of int): int;
	loop:	fn(c: chan of int, r: chan of string);
};
Guse: module
{
	init:	fn(path: string): string;
	add:	fn(id: int);
	show:	fn(): string;
};
Drive: module { init: fn(nil: ref Draw->Context, args: list of string); };
T: string;
bad := 0;

copy(from, name: string)
{
	f := sys->open(T + "/" + from + "/" + name + ".dis", Sys->OREAD);
	t := sys->create(T + "/cur/" + name + ".dis", Sys->OWRITE, 8r644);
	b := array[65536] of byte;
	while((n := sys->read(f, b, len b)) > 0)
		sys->write(t, b, n);
}

put(new, old: string): string
{
	sys->sleep(1100);	# a file is another by its time, in seconds
	copy(new, "grow");
	return tell(sys->sprint("%s/cur/grow.dis %s/%s/grow.dis", T, T, old));
}

tell(l: string): string
{
	fd := sys->open("/tmp/q/run/relink", Sys->ORDWR);
	sys->fprint(fd, "%s", l);
	b := array[1024] of byte;
	n := sys->pread(fd, b, len b, big 0);
	if(n < 0)
		return sys->sprint("%r");
	return string b[:n];
}

is(what, s, want: string)
{
	if(len s >= len want && s[:len want] == want)
		sys->print("ok %s\n", what);
	else{
		bad++;
		sys->print("NOT %s: %s\n	and not %s\n", what, s, want);
	}
}

has(s, t: string): int
{
	for(i := 0; i+len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

says(what, s, want: string)
{
	if(has(s, want))
		sys->print("ok %s\n", what);
	else{
		bad++;
		sys->print("NOT %s: %s\n", what, s);
	}
}

fill(g: Grow, i: int, c, r: chan of int) { r <-= g->fill(i, c); }
make(g: Grow, c, r: chan of int) { r <-= g->make(c); }
busy(stop: chan of int, n: chan of int)
{
	l: list of array of int;
	for(k := 0;; k++) alt {
	<-stop =>
		n <-= k;
		return;
	* =>
		l = array[k%100+1] of int :: l;
		if(k%50 == 0){
			l = nil;
			sys->sleep(0);
		}
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	T = hd tl args;
	g := load Grow T + "/cur/grow.dis";
	g->init();
	c := chan of int;
	r := chan of int;
	mc := chan of int;
	mr := chan of int;
	lc := chan of int;
	lr := chan of string;
	stop := chan of int;
	spawn busy(stop, r);
	spawn g->loop(lc, lr);
	spawn fill(g, 1, c, r);
	is("before", g->show(), "2,s2,0,255 1,s1,0,255 0,s0,0,255 ");

	says("one that says nothing of the new fields is refused", put("silent", "v1"), "Session.flag is new, and nothing says what it is in those there are");
	says("one with the fields in another order is refused", put("order", "v1"), "Session.first is where id was: a new one goes at the end");
	spawn make(g, mc, mr);
	sys->sleep(100);
	says("one is refused while a call is to make one as they were", put("v2", "v1"), "a call it is in makes what is longer");
	is("and nothing is changed", g->show(), "2,s2,0,255 1,s1,0,255 0,s0,0,255 ");
	mc <-= 1;
	is("which makes it", string <-mr, "51");

	says("1 to 2", put("v2", "v1"), "replaced 1");
	is("what there was has what it had, and the new fields", g->show(), "2,s2,0,255,9,200,s2!,200 1,s1,0,255,9,100,s1!,100 0,s0,0,255,9,0,s0!,0 ");
	c <-= 42;
	is("what waited goes where it was to", string <-r, "44");
	g->add("s3");
	is("with a new one", g->show(), "3,s3,0,255,1,0,new,0 2,s2,0,255,9,201,s2!,201 1,s1,42,255,9,101,s1!,101 0,s0,0,255,9,1,s0!,1 ");
	lc <-= 1;
	is("a loop in the old calls the new", <-lr, "1: 3,s3,0,255,1,1,new,1 2,s2");

	spawn fill(g, 3, c, r);
	spawn g->loop(mc, lr);
	sys->sleep(100);
	says("2 to 3", put("v3", "v2"), "replaced 1");
	s := g->show();
	is("those of both have what they had", s, "3,s3,0,255,1,2,new,2,s");
	says("a function there is the program's", s, ",2003 2,s2,0,255,9,203,s2!,203,s");
	c <-= 43;
	is("what waited in 2 goes where it was to", string <-r, "46");
	lc <-= 1;
	says("the loop in 1 calls 3", <-lr, "3,s3,43,255,1,3,new,3,s");
	mc <-= 1;
	is("and one in 2", <-lr, "2: 3,s3,43,255,1,4,new,4,s");
	for(i := 0; i < 200; i++)
		g->add("x");
	says("and many more", g->show(), "3,s3,43,255,1,5,new,5,s");

	u := load Guse T + "/cur/guse.dis";
	if((e := u->init(T + "/cur/gmake.dis")) != nil)
		says("gmake", e, "loaded");
	for(i = 1; i < 4; i++)
		u->add(i);
	is("one has what another makes", u->show(), "3 2 1 ");
	sys->sleep(1100);
	copy("v2", "gmake");
	copy("v2", "guse");
	pu := T + "/cur/guse.dis " + T + "/v1/guse.dis";
	pm := T + "/cur/gmake.dis " + T + "/v1/gmake.dis";
	says("it is refused, if nothing says who makes them", tell(pu), "made by another module");
	tell("note");
	tell("note " + pu);
	tell("note " + pm);
	says("and before that one", tell(pu), "gmake.dis, which has to be replaced first");
	says("which is replaced", tell(pm), "replaced 1");
	u->add(4);
	is("with the old one going on", u->show(), "4 3 2 1 ");
	says("and then it is", tell(pu), "replaced 1");
	is("and has what is new in those there were", u->show(), "4,new,-4,new 3,was 3,30,was 3 2,was 2,20,was 2 1,was 1,10,was 1 ");
	stop <-= 1;
	<-r;
	sys->print("done %d\n", bad);
	fd := sys->open("/dev/sysctl", Sys->OWRITE);
	sys->fprint(fd, "halt");
}
M
	(cd "$D" && "$LIMBO" -I"$ROOT/module" -gw -o drive.dis drive.b) || rc=1
	echo "load std
mkdir -p /tmp/q; memfs /tmp/q; mkdir /tmp/q/run
relink /tmp/q/run/relink <>[0=3] &
sleep 1
$T/drive.dis $T" > "$D/m.sh"
	echo "sh $T/m.sh <>[3] /dev/relink" > "$D/n.sh"
	with_timeout 90 "$EMU" -c$c -r"$ROOT" /dis/sh.dis $T/n.sh < /dev/null > "$D/out" 2>&1
	sed -n -e "s/^ok /PASS: -c$c: /p" -e "s/^NOT /FAIL: -c$c: /p" "$D/out"
	if grep -q '^done 0$' "$D/out"; then rm -rf "$D"; else echo "FAIL: -c$c: not done"; tail -15 "$D/out"; rc=1; fi
}
case "$1" in
1|0)	one $1 ;;
*)	sh "$0" 1 & p=$!
	sh "$0" 0 || rc=1
	wait $p || rc=1 ;;
esac
[ $rc = 0 ] && echo "relink_grow_test: PASS" || echo "relink_grow_test: FAIL"
exit $rc
