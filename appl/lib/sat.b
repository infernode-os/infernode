implement Sat;

#
# sat(2): whether clauses can all be true.  A CDCL search (Marques-Silva
# and Sakallah's GRASP, as in MiniSat): unit propagation by two watched
# literals, a clause learnt at each conflict (the first unique
# implication point), back to the level it asserts at.  Decisions are
# made in the variables' order, each true before false, with no
# restarts, so that the assignment found is the one a plain search
# would find; past Budget conflicts that is given up for speed
# (activity and restarts), on searches no plain one would finish.
#
# Inside, a literal is 2v for variable v (from 0), 2v+1 for its denial;
# outside, DIMACS's: v+1 and -(v+1).
#

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "sat.m";

Budget: con 10000;

init()
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
}

Solver.new(nvars: int): ref Solver
{
	if(sys == nil)
		init();
	if(nvars < 0)
		nvars = 0;
	n := nvars + 1;
	s := ref Solver;
	s.asg = array[n] of { * => -1 };
	s.vlevel = array[n] of { * => 0 };
	s.reason = array[n] of { * => -1 };
	s.phase = array[n] of { * => 1 };
	s.activity = array[n] of { * => 0.0 };
	s.seen = array[n] of { * => 0 };
	s.trail = array[n] of int;
	s.lim = array[n+1] of { * => 0 };
	s.watches = array[2*n] of array of int;
	s.nwatch = array[2*n] of { * => 0 };
	s.clauses = array[4*n+16] of array of int;
	s.nclauses = 0;
	s.nv = nvars;
	s.ntrail = s.qhead = s.dlevel = s.vnext = 0;
	s.unsat = s.heur = 0;
	s.actinc = 1.0;
	return s;
}

Solver.nvars(s: self ref Solver): int
{
	return s.nv;
}

Solver.newvar(s: self ref Solver): int
{
	grow(s, 1);
	return ++s.nv;
}

Solver.proof(s: self ref Solver, b: ref Iobuf)
{
	s.pf = b;
}

Solver.value(s: self ref Solver, v: int): int
{
	if(v < 1 || v > s.nv)
		return -1;
	return s.asg[v-1];
}

Solver.reset(s: self ref Solver)
{
	backtrack(s, 0);
}

Solver.add(s: self ref Solver, lits: list of int): int
{
	backtrack(s, 0);
	l: list of int;
	for(; lits != nil; lits = tl lits){
		d := hd lits;
		if(d == 0)
			continue;
		v := d;
		if(v < 0)
			v = -v;
		if(v > s.nv)
			grow(s, v - s.nv);
		while(s.nv < v)
			s.nv++;
		l = inlit(d) :: l;
	}
	addclause(s, rev(l), 0);
	return !s.unsat;
}

Solver.solve(s: self ref Solver, assume: array of int): int
{
	if(s.unsat)
		return 0;
	backtrack(s, 0);
	a: array of int;
	if(assume != nil){
		a = array[len assume] of int;
		for(i := 0; i < len assume; i++)
			a[i] = inlit(assume[i]);
	}
	return search(s, a);
}

inlit(d: int): int
{
	if(d < 0)
		return 2*(-d-1) + 1;
	return 2*(d-1);
}

outlit(l: int): int
{
	if(l & 1)
		return -((l>>1)+1);
	return (l>>1)+1;
}

rev(l: list of int): list of int
{
	r: list of int;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# The proof: a clause learnt, or the empty one.
logclause(s: ref Solver, lits: list of int)
{
	if(s.pf == nil)
		return;
	t := "";
	for(; lits != nil; lits = tl lits)
		t += string outlit(hd lits) + " ";
	s.pf.puts(t + "0\n");
}

litval(s: ref Solver, l: int): int
{
	v := s.asg[l>>1];
	if(v < 0)
		return -1;
	return v ^ (l & 1);
}

# A clause of the problem (learnt 0), at level 0; or a learnt one,
# whose first literal is to be set by it.  The index, -1 if none kept.
addclause(s: ref Solver, lits: list of int, learnt: int): int
{
	if(s.unsat)
		return -1;
	c: array of int;
	if(learnt){
		c = array[len lits] of int;
		for(i := 0; lits != nil; lits = tl lits)
			c[i++] = hd lits;
	}else{
		# the literals not yet false, and none twice; a clause with
		# both a literal and its denial always holds
		keep: list of int;
		for(; lits != nil; lits = tl lits){
			x := hd lits;
			if(litval(s, x) == 1 || inints(x^1, keep))
				return -1;
			if(litval(s, x) == 0 || inints(x, keep))
				continue;
			keep = x :: keep;
		}
		if(keep == nil){
			s.unsat = 1;
			logclause(s, nil);
			return -1;
		}
		if(tl keep == nil){
			enqueue(s, hd keep, -1);
			if(propagate(s) >= 0){
				s.unsat = 1;
				logclause(s, nil);
			}
			return -1;
		}
		c = array[len keep] of int;
		for(i := 0; keep != nil; keep = tl keep)
			c[i++] = hd keep;
	}
	if(s.nclauses == len s.clauses){
		nc := array[2*len s.clauses] of array of int;
		nc[0:] = s.clauses;
		s.clauses = nc;
	}
	ci := s.nclauses++;
	s.clauses[ci] = c;
	if(len c >= 2){
		watch(s, c[0], ci);
		watch(s, c[1], ci);
	}
	return ci;
}

inints(x: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

watch(s: ref Solver, lit, ci: int)
{
	w := s.watches[lit];
	n := s.nwatch[lit];
	if(w == nil || n == len w){
		nw := array[2*n+4] of int;
		if(n > 0)
			nw[0:] = w[0:n];
		s.watches[lit] = w = nw;
	}
	w[n] = ci;
	s.nwatch[lit] = n+1;
}

enqueue(s: ref Solver, lit, why: int)
{
	v := lit >> 1;
	s.asg[v] = (lit & 1) ^ 1;
	s.vlevel[v] = s.dlevel;
	s.reason[v] = why;
	s.trail[s.ntrail++] = lit;
}

# Set what the clauses force; the index of a clause made false, or -1.
propagate(s: ref Solver): int
{
	while(s.qhead < s.ntrail){
		fl := s.trail[s.qhead++] ^ 1;	# the literal now false
		ws := s.watches[fl];
		n := s.nwatch[fl];
		j := 0;
		for(i := 0; i < n; i++){
			ci := ws[i];
			c := s.clauses[ci];
			if(c[0] == fl){
				c[0] = c[1];
				c[1] = fl;
			}
			if(litval(s, c[0]) == 1){
				ws[j++] = ci;
				continue;
			}
			moved := 0;
			for(k := 2; k < len c; k++)
				if(litval(s, c[k]) != 0){
					c[1] = c[k];
					c[k] = fl;
					watch(s, c[1], ci);
					moved = 1;
					break;
				}
			if(moved)
				continue;
			ws[j++] = ci;
			if(litval(s, c[0]) == 0){
				for(i++; i < n; i++)
					ws[j++] = ws[i];
				s.nwatch[fl] = j;
				s.qhead = s.ntrail;
				return ci;
			}
			enqueue(s, c[0], ci);
		}
		s.nwatch[fl] = j;
	}
	return -1;
}

# The clause a conflict teaches (its first literal to be set) and the
# level to go back to: the first unique implication point.
analyze(s: ref Solver, confl: int): (list of int, int)
{
	learnt: list of int;
	pathc := 0;
	p := -1;
	idx := s.ntrail - 1;
	bt := 0;
	for(;;){
		c := s.clauses[confl];
		for(i := 0; i < len c; i++){
			q := c[i];
			v := q >> 1;
			if(p >= 0 && v == p >> 1)
				continue;
			if(s.seen[v] || s.vlevel[v] == 0)
				continue;
			s.seen[v] = 1;
			bump(s, v);
			if(s.vlevel[v] == s.dlevel)
				pathc++;
			else{
				learnt = q :: learnt;
				if(s.vlevel[v] > bt)
					bt = s.vlevel[v];
			}
		}
		while(!s.seen[s.trail[idx] >> 1])
			idx--;
		p = s.trail[idx--];
		s.seen[p >> 1] = 0;
		pathc--;
		if(pathc <= 0)
			break;
		confl = s.reason[p >> 1];
	}
	for(l := learnt; l != nil; l = tl l)
		s.seen[hd l >> 1] = 0;
	# the literal at the level gone back to second, to be watched
	second: list of int;
	rest: list of int;
	for(l = learnt; l != nil; l = tl l)
		if(second == nil && s.vlevel[hd l >> 1] == bt)
			second = hd l :: nil;
		else
			rest = hd l :: rest;
	if(second != nil)
		rest = hd second :: rest;
	return ((p ^ 1) :: rest, bt);
}

bump(s: ref Solver, v: int)
{
	s.activity[v] += s.actinc;
	if(s.activity[v] > 1e100){
		for(i := 0; i < s.nv; i++)
			s.activity[i] *= 1e-100;
		s.actinc *= 1e-100;
	}
}

backtrack(s: ref Solver, level: int)
{
	if(s.dlevel <= level)
		return;
	for(i := s.ntrail - 1; i >= s.lim[level+1]; i--){
		v := s.trail[i] >> 1;
		s.phase[v] = s.asg[v];
		s.asg[v] = -1;
		s.reason[v] = -1;
		if(v < s.vnext)
			s.vnext = v;
	}
	s.ntrail = s.qhead = s.lim[level+1];
	s.dlevel = level;
}

# The next variable to decide: in order, or once that has been given
# up, the most active.
choose(s: ref Solver): int
{
	if(!s.heur){
		for(v := s.vnext; v < s.nv; v++)
			if(s.asg[v] < 0){
				s.vnext = v;
				return v;
			}
		s.vnext = s.nv;
		return -1;
	}
	best := -1;
	for(v := 0; v < s.nv; v++)
		if(s.asg[v] < 0 && (best < 0 || s.activity[v] > s.activity[best]))
			best = v;
	return best;
}

# The search, the assumptions decided first, one to a level.
search(s: ref Solver, assume: array of int): int
{
	conflicts := 0;
	restart := 100;
	for(;;){
		confl := propagate(s);
		if(confl >= 0){
			conflicts++;
			if(s.dlevel == 0){
				s.unsat = 1;
				logclause(s, nil);
				return 0;
			}
			(learnt, bt) := analyze(s, confl);
			logclause(s, learnt);
			backtrack(s, bt);
			if(tl learnt == nil)
				enqueue(s, hd learnt, -1);
			else
				enqueue(s, hd learnt, addclause(s, learnt, 1));
			s.actinc *= 1.05;
			if(!s.heur && conflicts > Budget)
				s.heur = 1;
			if(s.heur && conflicts >= restart){
				backtrack(s, 0);
				restart += restart/2 + 100;
			}
			continue;
		}
		lit: int;
		if(s.dlevel < len assume){
			lit = assume[s.dlevel];
			case litval(s, lit) {
			0 =>
				return 0;
			1 =>
				s.dlevel++;
				s.lim[s.dlevel] = s.ntrail;
				continue;
			}
		}else{
			v := choose(s);
			if(v < 0)
				return 1;
			lit = 2*v;
			if(s.heur && s.phase[v] == 0)
				lit++;
		}
		s.dlevel++;
		s.lim[s.dlevel] = s.ntrail;
		enqueue(s, lit, -1);
	}
}

# Room for k more variables.
grow(s: ref Solver, k: int)
{
	n := s.nv + k + 1;
	if(n <= len s.asg)
		return;
	m := 2*n;
	s.asg = growi(s.asg, m, -1);
	s.vlevel = growi(s.vlevel, m, 0);
	s.reason = growi(s.reason, m, -1);
	s.phase = growi(s.phase, m, 1);
	s.seen = growi(s.seen, m, 0);
	s.trail = growi(s.trail, m, 0);
	s.lim = growi(s.lim, m+1, 0);
	s.nwatch = growi(s.nwatch, 2*m, 0);
	na := array[m] of { * => 0.0 };
	na[0:] = s.activity;
	s.activity = na;
	nw := array[2*m] of array of int;
	nw[0:] = s.watches;
	s.watches = nw;
}

growi(a: array of int, m, z: int): array of int
{
	na := array[m] of { * => z };
	na[0:] = a;
	return na;
}

#
# DIMACS CNF
#

readcnf(b: ref Iobuf): (int, list of list of int, string)
{
	if(sys == nil)
		init();
	nv := -1;
	nc := 0;
	cls: list of list of int;
	cur: list of int;
	n := 0;
	got := 0;
	for(;;){
		line := b.gets('\n');
		if(line == nil)
			break;
		n++;
		(nil, ws) := sys->tokenize(line, " \t\r\n");
		if(ws == nil)
			continue;
		w := hd ws;
		if(w[0] == 'c')
			continue;
		if(w == "%")
			break;
		if(w == "p"){
			if(nv >= 0)
				return (0, nil, sys->sprint("line %d: a second header", n));
			if(len ws != 4 || hd tl ws != "cnf" || !isnum(hd tl tl ws, 0) || !isnum(hd tl tl tl ws, 0))
				return (0, nil, sys->sprint("line %d: the header is p cnf vars clauses", n));
			nv = int hd tl tl ws;
			nc = int hd tl tl tl ws;
			continue;
		}
		if(nv < 0)
			return (0, nil, sys->sprint("line %d: a clause before the header", n));
		for(; ws != nil; ws = tl ws){
			w = hd ws;
			if(!isnum(w, 1))
				return (0, nil, sys->sprint("line %d: %s is not a literal", n, w));
			d := int w;
			if(d == 0){
				cls = rev(cur) :: cls;
				cur = nil;
				got++;
				continue;
			}
			v := d;
			if(v < 0)
				v = -v;
			if(v > nv)
				return (0, nil, sys->sprint("line %d: variable %d past the header's %d", n, v, nv));
			cur = d :: cur;
		}
	}
	if(nv < 0)
		return (0, nil, "no header: p cnf vars clauses");
	if(cur != nil)
		return (0, nil, sys->sprint("line %d: the last clause is not ended by 0", n));
	if(got != nc)
		return (0, nil, sys->sprint("%d clauses, and the header says %d", got, nc));
	r: list of list of int;
	for(; cls != nil; cls = tl cls)
		r = hd cls :: r;
	return (nv, r, nil);
}

isnum(s: string, neg: int): int
{
	if(s == "")
		return 0;
	i := 0;
	if(neg && s[0] == '-'){
		i = 1;
		if(len s == 1)
			return 0;
	}
	if(len s - i > 9)
		return 0;	# past what an int holds, and past any solver's reach
	for(; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}
