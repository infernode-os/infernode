# sat(2): a SAT solver, conflict-driven clause learning, with a DRAT proof.
Sat: module
{
	PATH:	con "/dis/lib/sat.dis";

	Solver: adt {
		unsat:	int;	# the clauses cannot all be true

		# the search's state: sat.b's own
		clauses:	array of array of int;
		nclauses:	int;
		watches:	array of array of int;
		nwatch:	array of int;
		asg, vlevel, reason, phase, seen, trail, lim: array of int;
		activity:	array of real;
		actinc:	real;
		ntrail, qhead, dlevel, nv, heur, vnext: int;
		pf:	ref Bufio->Iobuf;

		new:	fn(nvars: int): ref Solver;
		newvar:	fn(s: self ref Solver): int;
		nvars:	fn(s: self ref Solver): int;
		add:	fn(s: self ref Solver, lits: list of int): int;
		solve:	fn(s: self ref Solver, assume: array of int): int;
		value:	fn(s: self ref Solver, v: int): int;
		reset:	fn(s: self ref Solver);
		proof:	fn(s: self ref Solver, b: ref Bufio->Iobuf);
	};

	init:	fn();
	readcnf:	fn(b: ref Bufio->Iobuf): (int, list of list of int, string);
};
