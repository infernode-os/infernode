implement Copy;

#
# A tree of blocks, from one venti to another: Plan 9's venti/copy (venti(1)),
# for scores that are SHA-384.  A block is written after all it points to.
#
# Not here: -r, which puts other scores in place of blocks that cannot be
# read.  The score is what a release is signed by.
#
# Plan 9 from User Space, src/cmd/venti/copy.c:
# Copyright © 2000-2009 Lucent Technologies.  All Rights Reserved.
# Portions Copyright © 2001-2008 Russ Cox
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "venti.m";
	venti: Venti;
	Root, Entry, Score, Session, Scoresize, Entrysize: import venti;
	Roottype, Dirtype, Pointertype0, Pointertype6, Datatype, Maxlumpsize: import venti;

Copy: module {
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Maxdir:	con 64*1024*1024;	# a directory's entries, in memory

fast, ignoreerrors, verbose: int;
nskip, nwrite, nlost: int;
src, dst: ref Session;
nowhere: Score;		# all zeros: no block
visited: array of list of (int, Score);		# -m

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	dial = load Dial Dial->PATH;
	str = load String String->PATH;
	arg := load Arg Arg->PATH;
	venti = load Venti Venti->PATH;
	if(venti == nil)
		fail(sprint("loading venti: %r"));
	venti->init();

	arg->init(args);
	arg->setusage(arg->progname()+" [-fimv] [-t type] srchost dsthost score");
	etype := -1;
	while((c := arg->opt()) != 0)
		case c {
		'f' =>	fast = 1;
		'i' =>	ignoreerrors = 1;
		'm' =>	visited = array[4096] of list of (int, Score);
		't' =>	etype = int arg->earg();
		'v' =>	verbose = 1;
		* =>	arg->usage();
		}
	args = arg->argv();
	if(len args != 3)
		arg->usage();

	(nil, hex) := str->splitstrr(hd tl tl args, ":");
	(ok, score) := Score.parse(hex);
	if(ok != 0)
		fail("bad score: "+hd tl tl args);
	nowhere = Score(array[Scoresize] of {* => byte 0});

	src = connect(hd args);
	dst = connect(hd tl args);
	if(etype == -1){
		for(etype = Roottype; etype <= Datatype; etype++)
			if(src.read(score, etype, Maxlumpsize) != nil)
				break;
		if(etype > Datatype)
			fail("could not find block "+score.text()+" of any type");
	}
	walk(score, etype, Datatype);
	if(dst.sync() < 0)
		fail(sprint("could not sync dst server: %r"));
	if(verbose)
		sys->print("%d skipped, %d written\n", nskip, nwrite);
	if(nlost)
		fail(sprint("%d blocks could not be read", nlost));
}

connect(addr: string): ref Session
{
	addr = dial->netmkaddr(addr, "net", "venti");
	c := dial->dial(addr, nil);
	if(c == nil)
		fail(sprint("dialing %s: %r", addr));
	s := Session.new(c.dfd);
	if(s == nil)
		fail(sprint("handshake with %s: %r", addr));
	return s;
}

# the block, and all under it; base is the type of what its pointers lead to in the end
walk(score: Score, etype, base: int)
{
	if(nothing(score) || done(score, etype))
		return;
	d := get(score, etype);
	if(d == nil)
		return;
	case etype {
	Roottype =>
		r := Root.unpack(d);
		if(r == nil)
			fail(sprint("root %s: %r", score.text()));
		if(r.prev != nil)
			walk(*r.prev, Roottype, Datatype);
		walk(r.score, Dirtype, Datatype);
	Dirtype =>
		entries(d, nil, len d);
	Pointertype0 to Pointertype6 =>
		t := etype-1;
		if(etype == Pointertype0)
			t = base;
		for(i := 0; i+Scoresize <= len d; i += Scoresize)
			walk(Score(d[i:i+Scoresize]), t, base);
	}
	put(score, etype, d);
}

# A directory.  vacput(1) fills its blocks: an entry may begin in one and end in
# the next, which Plan 9's does not, so they are had together, and a block is
# written after all that the entries with any of it in them lead to.
Leaf: adt {
	score:	Score;
	d:	array of byte;		# nil: not to be written
};

walkdir(e: ref Entry)
{
	t := Dirtype;
	if(e.depth > 0)
		t = Pointertype0+e.depth-1;
	if(nothing(e.score) || done(e.score, t))
		return;
	if(e.size > big Maxdir)
		fail(sprint("directory %s: %bd bytes", e.score.text(), e.size));
	(above, below) := leaves(e.score, t, nil, nil);
	n := len below;
	l := array[n] of ref Leaf;
	for(; below != nil; below = tl below)
		l[--n] = hd below;
	a := array[int e.size] of {* => byte 0};
	for(i := 0; i < len l && i*e.dsize < len a; i++){
		d := l[i].d;
		if(len d > e.dsize || i*e.dsize+len d > len a)
			fail(sprint("directory %s: block %d is too long", e.score.text(), i));
		a[i*e.dsize:] = d;		# zeros at the end of one are not kept
		if(d != nil && fast && has(l[i].score, Dirtype))
			l[i].d = nil;
	}
	entries(a, l, e.dsize);
	for(i = 0; i < len l; i++)
		if(l[i].d != nil)
			put(l[i].score, Dirtype, l[i].d);
	for(; above != nil; above = tl above)	# the last is the one above all
		put((hd above).t1, (hd above).t0, (hd above).t2);
}

# the pointer blocks, each after those it points to when read from the front, and the
# directory's own, last first
leaves(score: Score, etype: int, above: list of (int, Score, array of byte), below: list of ref Leaf): (list of (int, Score, array of byte), list of ref Leaf)
{
	if(nothing(score)){
		if(etype != Dirtype)
			fail("a directory with a hole in it");
		return (above, ref Leaf(score, nil) :: below);
	}
	d := get(score, etype);
	if(d == nil)
		return (above, ref Leaf(score, nil) :: below);
	if(etype == Dirtype)
		return (above, ref Leaf(score, d) :: below);
	above = (etype, score, d) :: above;
	t := etype-1;
	if(etype == Pointertype0)
		t = Dirtype;
	for(i := 0; i+Scoresize <= len d; i += Scoresize)
		(above, below) = leaves(Score(d[i:i+Scoresize]), t, above, below);
	return (above, below);
}

# what the entries in a lead to, but for those wholly in blocks there already
entries(a: array of byte, l: array of ref Leaf, dsize: int)
{
	for(i := 0; i < len a; i += Entrysize){
		first := i/dsize;
		last := (i+Entrysize-1)/dsize;
		for(b := first; b <= last && b < len l; b++)
			if(l[b].d != nil)
				break;
		if(l != nil && (b > last || b >= len l))
			continue;
		ed := array[Entrysize] of {* => byte 0};
		n := len a - i;
		if(n > Entrysize)
			n = Entrysize;
		ed[0:] = a[i:i+n];
		e := Entry.unpack(ed);
		if(e == nil)
			fail(sprint("entry %d: %r", i/Entrysize));
		if((e.flags & venti->Entryactive) == 0)
			continue;
		if(e.flags & venti->Entrydir)
			walkdir(e);
		else if(e.depth > 0)
			walk(e.score, Pointertype0+e.depth-1, Datatype);
		else
			walk(e.score, Datatype, Datatype);
	}
}

nothing(score: Score): int
{
	return score.eq(Score.zero()) || score.eq(nowhere);
}

# is there nothing to do for it, and what is under it?
done(score: Score, etype: int): int
{
	if(been(score, etype) || fast && has(score, etype)){
		nskip++;
		return 1;
	}
	return 0;
}

has(score: Score, etype: int): int
{
	return dst.read(score, etype, Maxlumpsize) != nil;
}

get(score: Score, etype: int): array of byte
{
	d := src.read(score, etype, Maxlumpsize);
	if(d == nil){
		why := sprint("reading block %s (type %d): %r", score.text(), etype);
		if(!ignoreerrors)
			fail(why);
		warn(why);
		nlost++;
	}
	return d;
}

put(score: Score, etype: int, d: array of byte)
{
	(ok, nscore) := dst.write(etype, d);
	if(ok < 0)
		fail(sprint("writing block %s (type %d): %r", score.text(), etype));
	if(!nscore.eq(score))
		fail("wrote "+score.text()+", got "+nscore.text());
	if(verbose)
		sys->fprint(sys->fildes(2), "%d %s\n", etype, score.text());
	nwrite++;
}

# -m: has it been copied already?  It is from now on: what fails ends the copy
been(score: Score, etype: int): int
{
	if(visited == nil)
		return 0;
	h := (int score.a[0]<<8 | int score.a[1]) % len visited;
	for(l := visited[h]; l != nil; l = tl l){
		(t, s) := hd l;
		if(t == etype && s.eq(score))
			return 1;
	}
	visited[h] = (etype, score) :: visited[h];
	return 0;
}

warn(s: string)
{
	sys->fprint(sys->fildes(2), "copy: %s\n", s);
}

fail(s: string)
{
	warn(s);
	raise "fail:"+s;
}
