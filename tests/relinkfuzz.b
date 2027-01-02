implement Relinkfuzz;

#
# relinkfuzz: a module replaced (/dev/relink, libinterp/relink.c) again
# and again by versions of it, under programs that call it, wait in it,
# load it, drop it and are killed in it.  tools/relinkfuzz makes the
# versions (its gen.py says what they are) and runs this:
#
#	relinkfuzz [-s seed] [-t secs] [-p workers] [-l] [-v] [-x what] dir
#
# -v says what became of each request.
# -x leaves things out, to find which a failure needs: w calls that wait,
# k kills, f requests with functions left out, r what must be refused,
# l calls that end by setting a variable or passing a handle on,
# 1 all but one program that has it, and
# m the moving of calls into the new code (no functions listed at all),
# o modules the workers load for themselves, c the workers, and a the
# replacing itself (what is then wrong is not relink's).
#
# dir has v0, v1 ..., each a mod.dis, dep.dis, which they load, and plan.
# What must hold, whatever the timing:
#
#   - a call begun after a replacement is answered by the new version,
#     each function with that version's tag;
#   - a function that was under way ends as it began: the code it goes on
#     in, old or new, is the code it was in ("bad: f3 began as ...");
#   - what the module's variables held they hold after, and what a call
#     left to finish in the old version set is not lost: an init under
#     way is all done;
#   - and what such a call goes on to call, once it goes on, is of no
#     version before the one there was when it began;
#   - a handle of a module these load is called by the right list, whatever
#     the order of the new version's;
#   - none of the versions that may follow another is ever refused;
#   - a version that must be refused is, with the reason, as is a list
#     that is none, and then everything is as it was;
#   - at the end the system answers.
#
# With -l memory is expected to run out: calls and requests may fail for
# want of it, and nothing else may.
#
# Prints FAIL lines, a count, and "relinkfuzz: done".
#

include "sys.m";
	sys: Sys;
	FD: import sys;

include "draw.m";

include "sh.m";

include "relink.m";

include "relinkfuzz.m";

Relinkfuzz: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Ver: adt {
	kind:	string;	# v or r
	why:	string;
	ans:	list of string;
	level:	int;	# one with fewer fields in an adt is not after one with more
	fns:	int;	# those that are references to functions, a bit each
};

NOMEM: con "out of memory";

seed := 1;
secs := 20;
nworkers := 4;
lowmem := 0;
verbose := 0;
hist := array[1] of int;	# the versions there have been
nhist := 0;
nhook := 0;
ngrow := 0;	# what there was made longer, and
nagain := 0;	# again, as there were more
out := "";	# -x
dir, cur, dep: string;
vers: array of ref Ver;
nv := 0;	# those that may follow each other
reqs: array of array of string;
stop := 0;
fails := 0;
calls := 0;
kills := 0;
waits := 0;
nomem := 0;

rs: big;

rnd(n: int): int
{
	rs = rs * big 6364136223846793005 + big 1442695040888963407;
	return int ((rs >> 33) & big 16r7fffffff) % n;
}

fail(s: string)
{
	if(fails++ < 40)
		sys->print("FAIL: %s\n", s);
}

has(s, t: string): int
{
	for(i := 0; i+len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

# want of memory, where that is to be expected
excused(e: string): int
{
	if(e == "busy: again")
		return 1;
	if(lowmem && (has(e, NOMEM) || has(e, "no memory") || has(e, "heap"))){
		nomem++;
		return 1;
	}
	# a program that ended with memory full may not have been collected yet,
	# and counts as one that has the module
	if(lowmem && has(e, "one program's, and several have it"))
		return 1;
	return 0;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	return readall(fd);
}

readall(fd: ref FD): string
{
	a := array[0] of byte;
	b := array[8192] of byte;
	while((n := sys->read(fd, b, len b)) > 0){
		c := array[len a+n] of byte;
		c[0:] = a;
		c[len a:] = b[0:n];
		a = c;
	}
	return string a;
}

install(v: int): int
{
	i := sys->open(sys->sprint("%s/v%d/mod.dis", dir, v), Sys->OREAD);
	o := sys->create(cur+".new", Sys->OWRITE, 8r666);
	b := array[8192] of byte;
	while((n := sys->read(i, b, len b)) > 0)
		if(sys->write(o, b, n) != n)
			return -1;
	o = nil;
	d := sys->nulldir;
	d.name = "mod.dis";
	sys->remove(cur);
	return sys->wstat(cur+".new", d);
}

# what relink -n says for v replaced by w: the request, or why not
request(v, w: int): string
{
	if(reqs[v][w] != nil)
		return reqs[v][w];
	in := array[2] of ref FD;
	o := array[2] of ref FD;
	sys->pipe(in);
	sys->pipe(o);
	sync := chan of int;
	spawn relinkn(in[0], o[0], sync);
	<-sync;
	o[0] = nil;
	# our end to read is kept until it is written: for want of memory
	# relinkn may have gone already, and a write on a closed pipe kills
	sys->fprint(in[1], "%s/v%d/mod.dis %s/v%d/mod.dis\n", dir, w, dir, v);
	in[0] = nil;
	in[1] = nil;
	r := readall(o[1]);
	for(i := 0; i < len r && r[i] != ' '; i++)
		;
	if(lowmem && has(r, "relink:") && excused(r))
		return nil;
	if(vers[w].kind == "r" && has(r, "relink:"))
		reqs[v][w] = r;
	else if(has(r, "relink:")){
		if(!excused(r))
			fail(sys->sprint("relink -n v%d v%d: %s", v, w, r));
		return nil;
	}else
		reqs[v][w] = cur + r[i:];
	return reqs[v][w];
}

relinkn(in, out: ref FD, sync: chan of int)
{
	sys->pctl(Sys->NEWFD|Sys->NEWPGRP, in.fd :: out.fd :: nil);
	sys->dup(in.fd, 0);
	sys->dup(out.fd, 1);
	sys->dup(out.fd, 2);
	a := in.fd;
	b := out.fd;
	in = nil;
	out = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	sync <-= a+b;
	{
		c := load Command "/dis/relink.dis";
		if(c == nil)
			raise sys->sprint("%r");
		c->init(nil, "relink" :: "-n" :: nil);
	} exception e {
	"fail:*" =>
		;
	"*" =>
		sys->fprint(sys->fildes(2), "relink: %s\n", e);
	}
}

lines(s: string): list of string
{
	(nil, l) := sys->tokenize(s, "\n");
	return l;
}

# fewer functions said to be the same: allowed, and what waits in them stays
nocode(r: string): string
{
	(nil, l) := sys->tokenize(r, "\n");
	n := "";
	for(; l != nil; l = tl l)
		if((hd l)[0] != 'c' || (hd l)[1] != ' ')
			n += hd l + "\n";
	return n;
}

fewer(r: string): string
{
	s := "";
	for(l := lines(r); l != nil; l = tl l)
		if((hd l)[0] != 'c' || rnd(3) != 0)
			s += hd l + "\n";
	return s;
}

# no request at all
broken(r: string): string
{
	case rnd(16) {
	0 =>	return r + "v 0 0 1073741825\n";
	1 =>	return r + "x 0 0 8\n";
	2 =>	return r + "c 1000000 0 5\n";
	3 =>	return r + "c 0 1000000 5\n";
	4 =>	return r + "v 8 8 800000\n";
	5 =>	return r + "v 1073741824 0 8\n";
	6 =>	return r + "v 0 8\n";
	7 =>	return "";
	8 =>	return r[0:len cur + 40];
	9 =>	return r + "v 3 3 9\n";
	10 =>	return r + "z 0 0 8\n";
	11 =>	return r + "y 0 1 0\n";
	12 =>	return r + "y 1 1000000 8\n";
	13 =>	return r + "h 0 0 0\n";
	14 =>	return r + "x 0 1 1000000\n";
	* =>	return r + "v -8 0 8\n";
	}
}

# it has variables for relinked to set
starts(r: string): int
{
	for(l := lines(r); l != nil; l = tl l)
		if(len hd l > 2 && ((hd l)[:2] == "n " || (hd l)[:2] == "h "))
			return 1;
	return 0;
}

# and what there is to be made longer
grows(r: string): int
{
	return has(r, "\nh ");
}

# how many have the old one's data: as relink(1) asks
ndata(r: string): int
{
	for(i := 0; i < len r && r[i] != '\n'; i++)
		;
	b := array of byte (r[:i] + " loaded\n");
	if(sys->write(ctl, b, len b) != len b)
		return 0;
	(n, l) := sys->tokenize(said(), " ;");
	if(n < 5)
		return 0;
	return int hd tl tl tl tl l;
}

ctl: ref FD;
nbusy := 0;

ncopy := 0;

# as relink(1)'s
aname(path: string, n: int): string
{
	s := path;
	for(; n > 0; n /= 2)
		if(n & 1)
			s = "/." + s;
		else
			s = "/" + s;
	return s;
}

# nil, or why not
ask(r: string): string
{
	e := "";
	# the module's new variables set, for each of the programs: as relink(1) does
	tries := 0;
	do{
		e = ask1(r);
	}while(e == "again" && ++tries < 1000);
	nagain += tries;
	if(e == "again")
		return "busy: again";	# those that make them never stopped
	return e;
}

ask1(r: string): string
{
	b := array of byte r;
	e := "";
	hooks: list of Relinked;
	if(starts(r)){
		nhook++;
		for(i := ndata(r)+2; i > 0; i--){	# and for any loaded since
			h := load Relinked aname(cur, ++ncopy);	# a module of its own
			if(h == nil)
				return sys->sprint("%r");
			if(hooks == nil && grows(r)){
				for(k := 0; r[k] != ' '; k++)
					;
				for(j := k; r[j] != '\n'; j++)
					;
				g := array of byte (aname(cur, ncopy) + r[k:j] + " longer" + r[j:]);
				while(sys->write(ctl, g, len g) != len g){
					e = sys->sprint("%r");
					if(e != "busy")
						return e;
					sys->sleep(rnd(3));
				}
				ngrow++;
			}
			h->relinked();
			hooks = h :: hooks;
		}
	}
	for(i := 0; i < 1000; i++){
		if(sys->write(ctl, b, len b) == len b)
			return nil;
		e = sys->sprint("%r");
		if(len e < 4 || e[:4] != "busy")
			return e;
		nbusy++;
		sys->sleep(rnd(3));
	}
	return e;
}

said(): string
{
	b := array[1024] of byte;
	n := sys->pread(ctl, b, len b, big 0);
	if(n <= 0)
		return "";
	return string b[0:n];
}

# each function's answer: version v's, or with v < 0 some version's
check(s: string, v: int, what: string)
{
	calls++;
	if(len s >= 3 && s[0:3] == "bad"){
		fail(what + ": " + s);
		return;
	}
	(nil, l) := sys->tokenize(s, " ");
	if(l == nil)
		fail(what + ": no answer");
	for(; l != nil; l = tl l){
		ok := 0;
		if(v >= 0)
			ok = in(hd l, vers[v].ans);
		else
			for(i := 0; i < len vers && !ok; i++)
				ok = in(hd l, vers[i].ans);
		if(!ok)
			fail(sys->sprint("%s: answered %s, which is not version %d's", what, hd l, v));
	}
}

in(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# there has been version v from here on, or may have been
now(v: int)
{
	if(nhist == len hist){
		h := array[2*nhist] of int;
		h[0:] = hist;
		hist = h;
	}
	hist[nhist++] = v;
}

# what a call answered that waited in function at, and began when there
# had been n versions: those after it are of one since
since(s: string, at, n: int)
{
	(nil, l) := sys->tokenize(s, " ");
	for(; l != nil; l = tl l){
		(k, nil) := sys->tokenize(hd l, "=");
		if(k < 2 || int (hd l)[1:] <= at)
			continue;
		ok := 0;
		for(i := n-1; i < nhist && !ok; i++)
			ok = in(hd l, vers[hist[i]].ans);
		if(!ok)
			fail(sys->sprint("waited in f%d, and then %s, of a version before", at, hd l));
	}
}

# one of its own; a replacement in the middle of its init loses nothing
fresh(): Relinkfz
{
	m := load Relinkfz cur;	# may be between the old file and the new
	if(m == nil)
		return nil;
	if((e := m->init(dep)) != nil){
		if(!excused(e))
			fail("init: " + e);
		return nil;
	}
	return m;
}

NF: con 12;

# calls it, and sometimes one of its own
worker(m: Relinkfz, r: int, done: chan of int)
{
	own: Relinkfz;
	junk: list of array of string;
	for(n := 0; !stop; n++){
		{
			if(n%50 == r && !has(out, "o"))
				own = fresh();
			if(n%50 == r+20)
				own = nil;
			f := m->work;
			check(m->work((n+r)%NF, 1, nil), -1, "worker");
			if(own != nil){
				own->step(n);
				check(own->work((n*7+r)%NF, 1, nil), -1, "worker's own");
			}
			check(f(n%NF, 1, nil), -1, "worker by reference");
			junk = array[10] of {* => string n} :: junk;
			if(n%100 == 0)
				junk = nil;
		} exception e {
		"*" =>
			junk = nil;
			own = nil;
			if(!excused(e))
				fail("worker: " + e);
		}
		if(n%8 == 0)
			sys->sleep(1);
	}
	done <-= 1;
}

# one call that waits in the function at, let go or killed after ms
waiter(m: Relinkfz, first: int, w: ref Rfwait, pidc: chan of int, dn: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	n := nhist;
	{
		a := m->work(first, 1, w);
		if(verbose)
			sys->print("waited in f%d: %s\n", w.at, a);
		check(a, -1, sys->sprint("waiter in f%d", w.at));
		since(a, w.at, n);
	} exception e {
	"*" =>
		if(!excused(e))
			fail("waiter: " + e);
	}
	m = nil;
	dn <-= 1;
}

letgo(w: ref Rfwait, wr: ref FD, pid, ms, kill: int, dn, all: chan of int)
{
	sys->sleep(ms);
	if(kill){
		fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
		if(fd != nil && sys->fprint(fd, "kill") >= 0)
			kills++;
	}
	b := array[1] of byte;
	sys->write(wr, b, 1);
	alt {
	w.c <-= 5 =>	;
	* =>	;
	}
	t := chan[1] of int;
	spawn timer(t, 20000);
	loop: for(;;) alt {
	<-w.o =>	;
	<-dn =>
		break loop;
	<-t =>
		if(!kill)
			fail(sys->sprint("a waiter in f%d never ended", w.at));
		break loop;
	}
	all <-= 1;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

startwait(m: Relinkfz, all: chan of int): int
{
	p := array[2] of ref FD;
	if(sys->pipe(p) < 0)
		return 0;
	at := rnd(NF);
	w := ref Rfwait(at, chan[1] of int, chan of int, p[0], rnd(30));
	dn := chan[1] of int;
	pidc := chan of int;
	first := at - rnd(4);
	if(first < 0)
		first = 0;
	spawn waiter(m, first, w, pidc, dn);
	pid := <-pidc;
	waits++;
	if(verbose)
		sys->print("wait in f%d from f%d\n", at, first);
	kill := rnd(5) == 0 && !has(out, "k");
	if(kill)
		dn = chan[2] of int;	# nobody else will say so
	spawn letgo(w, p[1], pid, rnd(120), kill, dn, all);
	if(kill)
		dn <-= 1;
	return 1;
}

#
# Calls that end by setting a variable, or by leaving a handle for the
# next call to use, let go a while after: before, during or after a
# replacement.  Nothing they do may be lost, or done by another list.
#
nlast := 0;

later(m: Relinkfz, k: int, c, d: chan of int)
{
	{
		if(k == 0)
			m->stash(c);
		else
			m->late(k, c);
	} exception e {
	"*" =>
		if(!excused(e))
			fail("a last call: " + e);
	}
	d <-= 1;
}

release(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

startlast(m: Relinkfz, d: chan of int): int
{
	n := 1 + rnd(3);
	c := chan[3] of int;
	sum := 0;
	for(i := 0; i < n; i++){
		k := rnd(100);
		if(i == 0 && rnd(2))
			k = 0;
		spawn later(m, k, c, d);
		spawn release(c, rnd(40));
		sum += k;
	}
	nlast += n;
	return sum;
}

state(m: Relinkfz): string
{
	return m->state();
}

#
# With -l, first of all and with nothing else running: a request made
# with the heap full but for a little, so that the kernel is refused at
# one point or another of it.  The module is then all the old or all the
# new, with what its variables held, and the kernel keeps nothing.
#
full(m: Relinkfz, v: int): int
{
	for(i := 0; i < nv; i++)
		for(j := 0; j < nv; j++)
			if(i != j && vers[i].level <= vers[j].level)
				request(i, j);
	was := m->state();
	pool := -1;
	taken := 0;
	for(k := 0; k < 400; k++){
		w := rnd(nv);
		if(w == v || vers[w].level < vers[v].level || (q := request(v, w)) == nil || has(q, "relink:"))
			continue;
		if(install(w) < 0)
			return v;
		b := array of byte q;
		leave := rnd(80)*256;
		n := squeezed(b, leave);
		if(n == len b){
			if((a := state(m)) != was)
				fail(sys->sprint("heap full, v%d to v%d taken: state was %s, is %s", v, w, was, a));
			v = w;
			now(v);
			taken++;
		}else{
			e := sys->sprint("%r");
			nomem++;
			install(v);
			if((a := state(m)) != was)
				fail(sys->sprint("heap full, v%d to v%d refused, %s: state was %s, is %s", v, w, e, was, a));
		}
		check(m->work(0, 1, nil), v, "with the heap full");
		if(k == 100)
			pool = mainpool();
	}
	sys->print("heap full: %d taken, %d refused\n", taken, nomem);
	if(pool >= 0 && (p := mainpool()) > pool+pool/8+100000)
		fail(sys->sprint("the kernel keeps what refused requests took: %d, then %d", pool, p));
	return v;
}

squeezed(b: array of byte, leave: int): int
{
	spare := array[leave+1] of byte;
	l: list of array of byte;
	for(n := 262144; n >= 32; n /= 4){
		{
			for(;;)
				l = array[n] of byte :: l;
		} exception {
		"*" =>
			;
		}
	}
	spare = nil;
	n = sys->write(ctl, b, len b);
	l = nil;
	return n;
}

# what is in use of the kernel's own memory
mainpool(): int
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	b := array[2048] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return -1;
	(nil, l) := sys->tokenize(string b[:n], "\n");
	for(; l != nil; l = tl l)
		if(has(hd l, "main"))
			return int hd l;
	return -1;
}

run()
{
	v := 0;
	now(v);
	if(install(v) < 0){
		fail(sys->sprint("install: %r"));
		return;
	}
	m := fresh();
	# a reference to a function, in what there was, is of one program's
	# variables, and is refused when several have it: there is one
	m2 := m;
	if(has(out, "1"))
		out += "o";
	else
		m2 = fresh();
	if(m == nil || m2 == nil){
		fail(sys->sprint("cannot load %s: %r", cur));
		return;
	}
	if(lowmem)
		v = full(m, v);
	done := chan of int;
	for(i := 0; i < nworkers; i++)
		spawn worker(m, i, done);
	all := chan[100] of int;
	nout := 0;
	k := 0;
	nrel := 0;
	nref := 0;
	t0 := sys->millisec();
	last := t0;
	d := chan of int;
	sum := 0;
	while(sys->millisec()-t0 < secs*1000 && fails < 40){
		if(sys->millisec()-last > 1000){
			last = sys->millisec();
			sys->print("hb %d %d\n", (last-t0)/1000, nrel);
		}
		{
			while(!has(out, "w") && nout < 12 && rnd(3) != 0)
				nout += startwait(m, all);
			for(got := 1; got && nout > 0;) alt {
			<-all =>	nout--;
			* =>	got = 0;
			}
			k++;
			if(rnd(2))
				m->step(k);
			if(rnd(2))
				m2->step(k*3);
			while(nlast > 0){
				<-d;
				nlast--;
			}
			if((l := m->lated()) != sum){
				fail(sys->sprint("v%d (after %d): calls set %d, and it is %d", v, nrel, sum, l));
				sum = l;
			}
			if((h := m->fetch()) != "6001" && h != "none")
				fail(sys->sprint("v%d (after %d): a handle passed on answers %s, not 6001", v, nrel, h));
			if(!has(out, "l") && rnd(2))
				sum += startlast(m, d);
			s := state(m);
			s2 := state(m2);
			nw := rnd(nv);
			if(nw == v || vers[nw].level < vers[v].level)
				continue;
			refuse := 0;
			what := "";
			r := "";
			c := rnd(8);
			if(has(out, "r") && c < 2 || has(out, "f") && (c == 2 || c == 3))
				c = 4;
			if(has(out, "a"))
				continue;
			case c {
			0 =>	# a version that cannot follow
				nw = nv + rnd(3);
				refuse = 1;
				r = request(v, nw);
				what = vers[nw].why;
			1 =>
				refuse = 1;
				r = request(v, nw);
				if(r != nil)
					r = broken(r);
			2 or 3 =>
				r = request(v, nw);
				if(r != nil)
					r = fewer(r);
			* =>
				r = request(v, nw);
			}
			if(r == nil)
				continue;	# for want of memory
			if(refuse && has(r, "relink:")){
				# refused by relink(1) itself, from the files
				if(!has(r, what) && !(vers[v].level > 0 && has(r, ": G.e")))
					fail(sys->sprint("v%d to v%d: %q, not said: %s", v, nw, what, r));
				nref++;
				continue;
			}
			if(r != nil && has(out, "m"))
				r = nocode(r);
			if(install(nw) < 0){
				fail(sys->sprint("install: %r"));
				return;
			}
			if(rnd(4) == 0)
				sys->sleep(rnd(10));
			if(!refuse)
				now(nw);
			e := ask(r);
			if(verbose)
				sys->print("%d: v%d to v%d: %s %s", k, v, nw, e, said());
			if(e == nil && !refuse){
				if(!has(said(), "replaced ") || has(said(), "replaced 0,"))
					fail(sys->sprint("v%d to v%d: %s", v, nw, said()));
				v = nw;
				nrel++;
			}else if(e == nil)
				fail(sys->sprint("v%d to v%d taken: %s", v, nw, said()));
			else{
				if(refuse){
					nref++;
					if(what != "" && !has(e, what) && !excused(e))
						fail(sys->sprint("v%d to v%d: %q, not said: %s", v, nw, what, e));
				}else if(!excused(e))
					fail(sys->sprint("v%d to v%d refused: %s", v, nw, e));
				if(!refuse)
					now(v);
				install(v);
			}
			if((a := state(m)) != s)
				fail(sys->sprint("v%d (after %d): state was%s\n\tis%s", v, nrel, s, a));
			if((b := state(m2)) != s2)
				fail(sys->sprint("v%d (after %d): the other's state was%s\n\tis%s", v, nrel, s2, b));
			check(m->work(rnd(NF), 1, nil), v, "next call");
			check(m2->work(rnd(NF), 1, nil), v, "the other's next call");
		} exception x {
		"*" =>
			if(!excused(x))
				fail("main: " + x);
		}
		sys->sleep(rnd(8));
	}
	stop = 1;
	t := chan[1] of int;
	spawn timer(t, 30000);
	for(n := nworkers+nout; n > 0; n--) alt {
	<-done =>	;
	<-all =>	;
	<-t =>
		fail(sys->sprint("%d did not end", n));
		n = 1;
	}
	sys->print("longer: %d, again %d\n", ngrow, nagain);
	sys->print("relinkfuzz: %d replaced, %d refused, %d with a start, %d busy, %d calls, %d waits, %d killed, %d for want of memory, %d failures\n",
		nrel, nref, nhook, nbusy, calls, waits, kills, nomem, fails);
	if(nrel == 0 && !has(out, "a"))
		fail("nothing was replaced");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	args = tl args;
	while(args != nil && len hd args == 2 && (hd args)[0] == '-'){
		o := (hd args)[1];
		args = tl args;
		if(o == 'l'){
			lowmem = 1;
			continue;
		}
		if(o == 'v'){
			verbose = 1;
			continue;
		}
		if(args == nil)
			break;
		if(o == 'x'){
			out = hd args;
			args = tl args;
			continue;
		}
		n := int hd args;
		args = tl args;
		case o {
		's' =>	seed = n;
		't' =>	secs = n;
		'p' =>	nworkers = n;
		}
	}
	if(len args != 1){
		sys->fprint(sys->fildes(2), "usage: relinkfuzz [-s seed] [-t secs] [-p workers] [-l] [-v] [-x what] dir\n");
		raise "fail:usage";
	}
	dir = hd args;
	cur = dir + "/cur/mod.dis";
	dep = dir + "/dep.dis";
	if(has(out, "c"))
		nworkers = 0;
	rs = big seed * big 7919 + big 1;
	i: int;
	for(l := lines(readfile(dir + "/plan")); l != nil; l = tl l){
		(nil, f) := sys->tokenize(hd l, " ");
		if(hd f == "g"){
			vers[int hd tl f].level = int hd tl tl f;
			vers[int hd tl f].fns = int hd tl tl tl f;
			continue;
		}
		x := ref Ver(hd f, nil, tl tl f, 0, 0);
		if(x.kind == "r"){
			x.why = hd x.ans;
			for(i = 0; i < len x.why; i++)
				if(x.why[i] == '_')
					x.why[i] = ' ';
			x.ans = tl x.ans;
		}
		if(x.kind == "v")
			nv++;
		a := array[len vers+1] of ref Ver;
		a[0:] = vers;
		a[len vers] = x;
		vers = a;
	}
	if(nv < 2){
		sys->print("relinkfuzz: no plan in %s\n", dir);
		raise "fail:plan";
	}
	for(i = 0; i < len vers; i++)
		if(vers[i].fns && !has(out, "1"))
			out += "1";
	reqs = array[len vers] of {* => array[len vers] of string};
	ctl = sys->open("/dev/relink", Sys->ORDWR);
	if(ctl == nil){
		sys->print("relinkfuzz: /dev/relink: %r\n");
		raise "fail:relink";
	}
	run();
	sys->print("relinkfuzz: done\n");
}
