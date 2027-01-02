implement Relinkdrive;

# relinkdrive dir: tests/host/relink_test.sh's half inside.  dir has
# v1 ... v7, each a version of tests/relink/mod.b.

include "sys.m"; sys: Sys; print: import sys;
include "draw.m";
include "sh.m";

Relinkdrive: module { init: fn(nil: ref Draw->Context, a: list of string); };

Relinkmod: module
{
	init:	fn();
	version:	fn(): string;
	count:	fn(): int;
	parse:	fn(s: string): int;
	slow:	fn(c: chan of int): string;
	call:	fn(n: int): string;
	late:	fn(c: chan of int);
	lates:	fn(): int;
};

dir: string;
cur: string;
m: Relinkmod;
tocmd, fromcmd: ref Sys->FD;

ck(ok: int, s: string)
{
	if(ok)
		print("PASS: %s\n", s);
	else
		print("FAIL: %s\n", s);
}

cp(a, b: string)
{
	i := sys->open(a, Sys->OREAD);
	o := sys->create(b, Sys->OWRITE, 8r666);
	buf := array[8192] of byte;
	while((n := sys->read(i, buf, len buf)) > 0)
		sys->write(o, buf, n);
}

# relink(1), as the boot has it: one, for as long as the system runs
startcmd(started: chan of int)
{
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	p0 := array[2] of ref Sys->FD;
	p1 := array[2] of ref Sys->FD;
	sys->pipe(p0);
	sys->pipe(p1);
	tocmd = p0[1];
	fromcmd = p1[0];
	spawn runcmd(p0[0], p1[1], started);
}

runcmd(in, out: ref Sys->FD, started: chan of int)
{
	sys->pctl(Sys->NEWFD, in.fd :: out.fd :: 2 :: nil);
	sys->dup(in.fd, 0);
	sys->dup(out.fd, 1);
	in = nil;
	out = nil;
	c := load Command "/dis/relink.dis";
	started <-= 1;
	c->init(nil, "relink" :: nil);
}

# the file replaced by version w's, and the programs with version v's told; what relink(1) said
relink(nil, w, claim: string): string
{
	cp(dir+"/v"+w+"/mod.dis", cur+".new");
	d := sys->nulldir;
	d.name = "mod.dis";
	sys->remove(cur);
	sys->wstat(cur+".new", d);
	return ask(sys->sprint("%s %s/v%s/mod.dis\n", cur, dir, claim));
}

ask(s: string): string
{
	sys->fprint(tocmd, "%s", s);
	buf := array[1024] of byte;
	n := sys->read(fromcmd, buf, len buf);
	if(n <= 0)
		return "relink has gone";
	return string buf[:n];
}

has(s, t: string): int
{
	for(i := 0; i+len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

stop := 0;
calls := 0;
got1 := 0;
got2 := 0;
got67 := 0;
wrong := 0;

worker(mm: Relinkmod, d: chan of int)
{
	while(!stop) {
		s := mm->version();
		if(s == "v1 inited 1 names 1 helper 8 str abc")
			got1++;
		else if(s == "v2 inited 1 names 1 helper 8 str abc")
			got2++;
		else if(s == "v6 inited 1 names 1 helper 8 str abc" || s == "v7 inited 1 names 1 helper 8 str abc")
			got67++;
		else {
			wrong++;
			print("got %s\n", s);
		}
		calls++;
	}
	d <-= 1;
}

la(mm: Relinkmod, c: chan of int, r: chan of string)
{
	mm->late(c);
	r <-= "late";
}

sl(mm: Relinkmod, c: chan of int, r: chan of string)
{
	r <-= mm->slow(c);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	dir = hd tl args;
	secs := 8;
	if(tl tl args != nil)
		secs = int hd tl tl args;
	cur = dir + "/cur/mod.dis";
	cp(dir+"/v1/mod.dis", cur);
	m = load Relinkmod cur;
	m->init();
	other := load Relinkmod cur;
	other->init();
	for(i := 0; i < 5; i++)
		m->count();
	ck(m->parse("a long hostile string") == 1, "the flaw is there in the old module");
	f := m->parse;
	c := chan of int;
	r := chan of string;
	spawn sl(m, c, r);
	spawn sl(other, c, r);
	d := chan of int;
	for(i = 0; i < 4; i++)
		spawn worker(other, d);
	started := chan of int;
	startcmd(started);
	<-started;

	# the list made for another old version than the one loaded
	e := relink("1", "2", "3");
	ck(has(e, "not replaced: what is loaded is of an older version"), "a list for another old version replaces nothing: " + e);
	ck(m->version() == "v1 inited 1 names 6 helper 8 str abc", "and the old module runs on");
	# relink(1) has answered, so it has the control file
	ck(sys->open("/dev/relink", Sys->OWRITE) == nil, sys->sprint("the control file opens to write once: %r"));
	ck(sys->open("/dev/relink", Sys->OREAD) != nil, "and to read still");
	# a variable of another type, and a new one that only init sets
	e = relink("1", "4", "1");
	ck(has(e, "not replaced") && has(e, "spare is of another type"), "a variable of another type refused: " + e);
	e = relink("1", "5", "1");
	ck(has(e, "not replaced") && has(e, "extra is a new variable"), "a new variable that only the start of the program sets refused: " + e);
	ck(m->version() == "v1 inited 1 names 6 helper 8 str abc", "the old module still");

	# a call in a changed function that has yet to set a variable: it
	# finishes in the old, and what it sets the new has
	lc := chan of int;
	spawn la(m, lc, r);
	sys->sleep(100);
	e = relink("1", "2", "1");
	ck(has(e, "replaced 1,") && !has(e, "left in the old 0;") && has(e, "of another version 0"), "replaced, beside calls that wait in the old: " + e);
	ck(m->lates() == 0, "one of those has yet to set a variable");
	lc <-= 1;
	<-r;
	ck(m->lates() == 2, "and when it does, in the old, the new has it");
	ck(m->version() == "v2 inited 1 names 6 helper 8 str abc", "the next call is the new code, its data kept: " + m->version());
	ck(m->count() == 6, "its count goes on");
	{
		m->parse("a long hostile string");
		ck(0, "the flaw gone");
	} exception x {
	"refused*" =>
		ck(1, "the flaw gone: " + x);
	}
	{
		f("a long hostile string");
		ck(0, "through a function reference");
	} exception {
	"refused*" =>
		ck(1, "and through a function reference held from before");
	}
	ck(m->parse("short") == 3, "what is good still works");
	c <-= 1;
	c <-= 1;
	ck(<-r == "v1 slow" && <-r == "v1 slow", "a call in progress in a changed function finishes in the old");
	spawn sl(m, c, r);
	c <-= 1;
	ck(<-r == "v2 slow", "the next in the new");

	# new variables that are as the file begins them, and that relinked sets
	e = relink("2", "6", "2");
	ck(has(e, "replaced 1,") && m->parse("short") == 3, "a new variable the file begins: " + e);
	relink("6", "2", "6");
	e = relink("2", "7", "2");
	ck(has(e, "replaced 1,") && m->parse("short") == 3 && other->parse("short") == 3, "and one that relinked sets, in each program that has the module: " + e);
	e = relink("7", "2", "7");
	ck(has(e, "replaced 1,") && m->version() == "v2 inited 1 names 7 helper 8 str abc", "and back: " + e);

	v := "2";
	k := 0;
	fails := 0;
	t0 := sys->millisec();
	while(sys->millisec()-t0 < secs*1000) {
		w := "1";
		if(v == "1")
			w = "2";
		z := relink(v, w, v);
		if(!has(z, "replaced 1,")) {
			fails++;
			print("%s", z);
		}
		v = w;
		k++;
		if(m->version() != "v"+v+" inited 1 names 7 helper 8 str abc") {
			wrong++;
			print("main: %s\n", m->version());
		}
		spawn sl(m, c, r);
		c <-= 1;
		<-r;
		m->call(20);
	}
	print("%d replacements one after another, %d refused\n", k, fails);
	ck(k > 0 && fails == 0, "replaced over and over, back and forth");
	ck(m->count() == 7, "still counting");
	stop = 1;
	for(i = 0; i < 4; i++)
		<-d;
	print("%d calls beside it: %d old, %d new, %d of the two others, %d wrong\n", calls, got1, got2, got67, wrong);
	ck(wrong == 0 && got1 > 0 && got2 > 0, "four processes calling it throughout, none wrong");
	tocmd = nil;
	print("done\n");
}
