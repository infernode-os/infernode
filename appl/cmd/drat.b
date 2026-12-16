implement Drat;

#
# drat cnf proof - check a DRAT proof that DIMACS clauses cannot all be
# true: sat(1).  It shares no code with sat(2): its parser, its
# propagation and its checks are its own, so that a fault in the solver
# is not repeated here.
#
# The proof is checked forward.  Each clause it adds must be RUP: its
# literals all made false, unit propagation over the clauses so far
# reaches a conflict; or, failing that, RAT on its first literal p:
# for every clause holding -p, the added clause with the rest of that
# clause is RUP.  A line beginning d deletes a clause, unless unit
# propagation at the top level rests on it (as drat-trim, those are
# ignored and counted).  The proof is verified when it adds the empty
# clause, which is RUP once the top level has a conflict, or ends with
# that conflict and the empty clause not written (as drat-trim takes it).
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Drat: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

# A literal inside is 2v+1 for variable v's denial, 2v for v (v from 1).
cls: array of array of int;
dead: array of byte;
ncls := 0;
watches: array of array of int;
nwatch: array of int;
val: array of int;	# by variable: 1, 0, -1 unset
reason: array of int;	# by variable: the clause that set it at the top level, -1
trail: array of int;
ntrail := 0;
qhead := 0;
nvars := 0;
conflict := 0;		# the top level has a conflict
keys: list of (string, int);	# for deletions: a clause's literals, sorted, and its index
ignored := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		fatal(sys->sprint("cannot load bufio: %r"));
	if(len args != 3){
		sys->fprint(sys->fildes(2), "usage: drat cnf proof\n");
		raise "fail:usage";
	}
	cnf := hd tl args;
	prf := hd tl tl args;
	cb := bufio->open(cnf, Bufio->OREAD);
	if(cb == nil)
		fatal(sys->sprint("cannot open %s: %r", cnf));
	(nv, nc, toks) := readcnf(cb, cnf);
	setup(nv, nc);
	for(; toks != nil; toks = tl toks)
		addclause(hd toks);
	pb := bufio->open(prf, Bufio->OREAD);
	if(pb == nil)
		fatal(sys->sprint("cannot open %s: %r", prf));
	out := bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	n := 0;
	cur: list of int;
	del := 0;
	start := 0;
	for(;;){
		line := pb.gets('\n');
		if(line == nil)
			break;
		n++;
		(nil, ws) := sys->tokenize(line, " \t\r\n");
		for(; ws != nil; ws = tl ws){
			w := hd ws;
			if(w[0] == 'c' && cur == nil && !del)
				break;		# a comment
			if(cur == nil && !del && start == 0)
				start = n;
			if(w == "d" && cur == nil && !del){
				del = 1;
				continue;
			}
			if(!isnum(w))
				notverified(out, sys->sprint("%s:%d: %s is not a literal (a binary proof? drat reads the text form)", prf, n, w));
			d := int w;
			if(d != 0){
				v := d;
				if(v < 0)
					v = -v;
				if(v > nvars)
					grow(v);
				cur = lit(d) :: cur;
				continue;
			}
			c := norm(cur);
			if(del)
				delete(c);
			else{
				if(!rup(c) && !rat(c))
					notverified(out, sys->sprint("%s:%d: the clause %s is neither RUP nor RAT", prf, start, text(c)));
				if(len c == 0){
					if(ignored)
						out.puts(sys->sprint("c %d deletions of clauses the top level rests on ignored\n", ignored));
					out.puts("s VERIFIED\n");
					out.flush();
					return;
				}
				addclause(c);
			}
			cur = nil;
			del = 0;
			start = 0;
		}
	}
	if(cur != nil || del)
		notverified(out, sys->sprint("%s:%d: the last clause is not ended by 0", prf, n));
	# no empty clause, but the clauses and the proof's make a conflict by
	# unit propagation: the empty clause is RUP, and drat-trim takes it so
	if(conflict){
		if(ignored)
			out.puts(sys->sprint("c %d deletions of clauses the top level rests on ignored\n", ignored));
		out.puts("c the empty clause not written, and RUP\n");
		out.puts("s VERIFIED\n");
		out.flush();
		return;
	}
	notverified(out, sys->sprint("%s: the proof does not reach the empty clause: unit propagation after its last step finds no conflict", prf));
}

notverified(out: ref Iobuf, why: string)
{
	out.puts("s NOT VERIFIED\n");
	out.flush();
	fatal(why);
}

lit(d: int): int
{
	if(d < 0)
		return 2*(-d) + 1;
	return 2*d;
}

text(c: array of int): string
{
	s := "";
	for(i := 0; i < len c; i++){
		v := c[i] >> 1;
		if(c[i] & 1)
			v = -v;
		s += string v + " ";
	}
	return s + "0";
}

# A clause's literals, each once, in the order given (the first is the
# pivot of a RAT check).
norm(l: list of int): array of int
{
	r: list of int;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	a := array[len r] of int;
	n := 0;
	for(; r != nil; r = tl r){
		dup := 0;
		for(i := 0; i < n; i++)
			if(a[i] == hd r)
				dup = 1;
		if(!dup)
			a[n++] = hd r;
	}
	return a[0:n];
}

key(c: array of int): string
{
	s := array[len c] of int;
	s[0:] = c;
	for(i := 1; i < len s; i++)
		for(j := i; j > 0 && s[j] < s[j-1]; j--)
			(s[j], s[j-1]) = (s[j-1], s[j]);
	k := "";
	for(i = 0; i < len s; i++)
		k += string s[i] + ",";
	return k;
}

setup(nv, nc: int)
{
	nvars = 0;
	val = array[0] of int;
	grow(nv);
	cls = array[nc + 16] of array of int;
	dead = array[nc + 16] of { * => byte 0 };
}

grow(nv: int)
{
	if(nv < nvars)
		return;
	m := 2*nv + 2;
	nval := array[m] of { * => -1 };
	nval[0:] = val;
	val = nval;
	nr := array[m] of { * => -1 };
	if(reason != nil)
		nr[0:] = reason;
	reason = nr;
	nt := array[m] of int;
	if(trail != nil)
		nt[0:] = trail[0:ntrail];
	trail = nt;
	nw := array[2*m] of array of int;
	if(watches != nil)
		nw[0:] = watches;
	watches = nw;
	nn := array[2*m] of { * => 0 };
	if(nwatch != nil)
		nn[0:] = nwatch;
	nwatch = nn;
	nvars = nv;
}

litval(l: int): int
{
	v := val[l>>1];
	if(v < 0)
		return -1;
	return v ^ (l & 1);
}

assign(l, why: int)
{
	val[l>>1] = (l & 1) ^ 1;
	reason[l>>1] = why;
	trail[ntrail++] = l;
}

watch(l, ci: int)
{
	w := watches[l];
	n := nwatch[l];
	if(w == nil || n == len w){
		nw := array[2*n+4] of int;
		if(n > 0)
			nw[0:] = w[0:n];
		watches[l] = w = nw;
	}
	w[n] = ci;
	nwatch[l] = n+1;
}

# A clause added at the top level: kept, watched, and what it forces
# propagated.
addclause(c: array of int)
{
	if(ncls == len cls){
		n := array[2*len cls] of array of int;
		n[0:] = cls;
		cls = n;
		d := array[2*len dead] of { * => byte 0 };
		d[0:] = dead;
		dead = d;
	}
	ci := ncls++;
	cls[ci] = c;
	keys = (key(c), ci) :: keys;
	if(conflict)
		return;
	# a tautology never forces anything
	for(i := 0; i < len c; i++)
		for(j := i+1; j < len c; j++)
			if(c[i] == (c[j]^1))
				return;
	# the literals not false first
	k := 0;
	for(i = 0; i < len c; i++)
		if(litval(c[i]) != 0){
			(c[k], c[i]) = (c[i], c[k]);
			k++;
		}
	if(len c == 0 || k == 0){
		conflict = 1;
		return;
	}
	if(len c >= 2){
		watch(c[0], ci);
		watch(c[1], ci);
	}
	if((k == 1 || len c == 1) && litval(c[0]) < 0){
		assign(c[0], ci);
		if(propagate() >= 0)
			conflict = 1;
	}
}

# Unit propagation; a clause made false, or -1.
propagate(): int
{
	while(qhead < ntrail){
		fl := trail[qhead++] ^ 1;
		ws := watches[fl];
		n := nwatch[fl];
		j := 0;
		for(i := 0; i < n; i++){
			ci := ws[i];
			if(dead[ci] != byte 0)
				continue;	# dropped from the list
			c := cls[ci];
			if(c[0] == fl){
				c[0] = c[1];
				c[1] = fl;
			}
			if(litval(c[0]) == 1){
				ws[j++] = ci;
				continue;
			}
			moved := 0;
			for(k := 2; k < len c; k++)
				if(litval(c[k]) != 0){
					c[1] = c[k];
					c[k] = fl;
					watch(c[1], ci);
					moved = 1;
					break;
				}
			if(moved)
				continue;
			ws[j++] = ci;
			if(litval(c[0]) == 0){
				for(i++; i < n; i++)
					ws[j++] = ws[i];
				nwatch[fl] = j;
				return ci;
			}
			assign(c[0], ci);
		}
		nwatch[fl] = j;
	}
	return -1;
}

undo(t: int)
{
	for(i := ntrail - 1; i >= t; i--){
		v := trail[i] >> 1;
		val[v] = -1;
		reason[v] = -1;
	}
	ntrail = qhead = t;
}

# Whether the clause's literals all false lead by unit propagation to a
# conflict.
rup(c: array of int): int
{
	if(conflict)
		return 1;
	t := ntrail;
	r := 0;
	for(i := 0; i < len c && !r; i++)
		case litval(c[i]) {
		1 =>
			r = 1;	# true at the top level: its denial is a conflict
		-1 =>
			assign(c[i]^1, -1);
		}
	if(!r)
		r = propagate() >= 0;
	undo(t);
	return r;
}

# RAT on the clause's first literal p: for every live clause holding -p,
# the clause with the rest of that one is RUP.
rat(c: array of int): int
{
	if(len c == 0)
		return 0;
	p := c[0];
	for(ci := 0; ci < ncls; ci++){
		if(dead[ci] != byte 0)
			continue;
		d := cls[ci];
		has := 0;
		for(i := 0; i < len d; i++)
			if(d[i] == (p^1))
				has = 1;
		if(!has)
			continue;
		r := array[len c + len d] of int;
		r[0:] = c;
		n := len c;
		for(i = 0; i < len d; i++)
			if(d[i] != (p^1))
				r[n++] = d[i];
		if(!rup(r[0:n]))
			return 0;
	}
	return 1;
}

delete(c: array of int)
{
	k := key(c);
	for(l := keys; l != nil; l = tl l){
		(kk, ci) := hd l;
		if(kk != k || dead[ci] != byte 0)
			continue;
		# what the top level rests on stays
		for(i := 0; i < ntrail; i++)
			if(reason[trail[i]>>1] == ci){
				ignored++;
				return;
			}
		dead[ci] = byte 1;
		return;
	}
	# deleting what is not there changes nothing
}

readcnf(b: ref Iobuf, name: string): (int, int, list of array of int)
{
	nv := -1;
	nc := 0;
	r: list of array of int;
	cur: list of int;
	n := 0;
	got := 0;
	for(;;){
		line := b.gets('\n');
		if(line == nil)
			break;
		n++;
		(nil, ws) := sys->tokenize(line, " \t\r\n");
		if(ws == nil || (hd ws)[0] == 'c')
			continue;
		if(hd ws == "%")
			break;
		if(hd ws == "p"){
			if(nv >= 0 || len ws != 4 || hd tl ws != "cnf" || !isnum(hd tl tl ws) || !isnum(hd tl tl tl ws))
				fatal(sys->sprint("%s:%d: the header is p cnf vars clauses, once", name, n));
			nv = int hd tl tl ws;
			nc = int hd tl tl tl ws;
			if(nv < 0 || nc < 0)
				fatal(sys->sprint("%s:%d: a negative count", name, n));
			continue;
		}
		if(nv < 0)
			fatal(sys->sprint("%s:%d: a clause before the header", name, n));
		for(; ws != nil; ws = tl ws){
			if(!isnum(hd ws))
				fatal(sys->sprint("%s:%d: %s is not a literal", name, n, hd ws));
			d := int hd ws;
			if(d == 0){
				r = norm(cur) :: r;
				cur = nil;
				got++;
				continue;
			}
			v := d;
			if(v < 0)
				v = -v;
			if(v > nv)
				fatal(sys->sprint("%s:%d: variable %d past the header's %d", name, n, v, nv));
			cur = lit(d) :: cur;
		}
	}
	if(nv < 0)
		fatal(name + ": no header");
	if(cur != nil)
		fatal(sys->sprint("%s: the last clause is not ended by 0", name));
	if(got != nc)
		fatal(sys->sprint("%s: %d clauses, and the header says %d", name, got, nc));
	l: list of array of int;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return (nv, nc, l);
}

isnum(s: string): int
{
	if(s == "")
		return 0;
	i := 0;
	if(s[0] == '-'){
		i = 1;
		if(len s == 1)
			return 0;
	}
	if(len s - i > 9)
		return 0;
	for(; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

fatal(s: string)
{
	sys->fprint(sys->fildes(2), "drat: %s\n", s);
	raise "fail:" + s;
}
