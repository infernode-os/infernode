# jsjit.m - what the engine, the compiled tier (jsjit.b, a module of its
# own: Jsjit) and the code it makes share: a value, the state a compiled
# function runs on, the module each compiled function is, and what the
# engine gives the tier of a function to compile.  appl/lib/js/jsjitt.b
# is a module of Jitcode's type that limbo compiles, read for the
# signature a generated one needs.

Tundef, Tnull, Tbool, Tnum, Tstr, Tsym, Tobj, Tbig, Tempty, Tacc, Timport: con iota;

V: adt {
	t:	int;
	x:	int;		# Tbool: 0 or 1; Tstr: string handle; Tsym: atom; Tobj: object handle; Tacc: getter or -1
	n:	real;		# Tnum; Tacc: the setter's handle, or -1
};

# an object's shape: its keys, in order, and where each is
Shape: adt {
	keys:	array of int;
	attrs:	array of int;
	n:	int;
	index:	array of int;	# key to slot, when n is large: slot+1 where keyhash says or after, 0 empty
	trans:	list of (int, int, ref Shape);	# (key, attributes, shape)
	owned:	int;
	gen:	int;	# an owned shape's changes: an inline cache of one holds its gen too
	ntrans:	int;	# transitions in trans
	transtab:	array of list of (int, int, ref Shape);	# trans by key, when there are many
	id:	int;	# a shape that never changes has a number of its own; an owned one 0
};

Jitst: adt {
	vs:	array of V;	# the engine's value stack
	base:	int;		# the running frame's registers start here
	consts:	array of V;	# its code's constants
	oshape:	array of ref Shape;	# by object: its shape
	oslots:	array of array of V;	# by object: its properties' values
	ics:	array of ref Shape;	# the code's inline caches: the shape seen,
	icslot:	array of int;	# the slot it had the property in,
	icgen:	array of int;	# and the shape's gen then
	okind:	array of int;	# by object: its kind
	onelem:	array of int;	# the elements in use
	oelems:	array of array of V;	# its elements
	oproto:	array of int;	# its prototype (an environment's: the one around it)
	inl:	array of V;	# the registers of a function inlined at a call
	# by call compiled with its function in line (Jitsites)
	sics:	array of array of ref Shape;
	sicslot:	array of array of int;
	sicgen:	array of array of int;
};

# the inline caches of the functions a compiled code has in line, by site
Jitsites: adt {
	ics:	array of array of ref Shape;
	icslot:	array of array of int;
	icgen:	array of array of int;
};

# run the code from pc, an operation compiled; return the pc of the first
# one it leaves to the interpreter
Jitcode: module
{
	run:	fn(st: ref Jitst, pc: int): int;
};

# an object's kind (Jitst.okind)
Kord, Karray, Kfunc, Knative, Kbound, Kerror, Kprim, Kdate, Kregexp,
Kmap, Kset, Kweakmap, Kweakset, Kpromise, Kproxy, Kargs, Kenv, Kgen,
Kiter, Kforin, Kabuf, Ktyped, Kdview, Kweakref, Kfinreg, Kmodns: con iota;

Immmax: con 1 << 29;	# a number put in an instruction is within this
Inlmax: con 1024;	# the registers an inlined function may have
Inlops: con 256;	# and its code's length (an exit's pc is a byte)

# A function as the tier is given it: its operations and constants, and
# for each call the interpreter has seen reach one plain function, that
# function.  Nothing else of the engine is the tier's to read.
Jitfn: adt {
	name:	string;
	ops:	array of int;
	consts:	array of V;
	nregs:	int;
	nparams:	int;
	flags:	int;	# the code's (Cstrict...)
	hasics:	int;	# it has inline caches
	calls:	array of ref Jitinl;	# by pc, or nil
};

Jitinl: adt {
	h:	int;	# the function's handle
	env:	int;	# its environment's, or -1
	code:	ref Jitfn;
};

# The compiled tier.  The engine loads it only when its embedder asks
# for compiled code (Js->jit with a count); an engine that runs a
# page's scripts never does, and has no such code in it.
Jsjit: module
{
	PATH:	con "/dis/lib/js/jsjit.dis";

	# nil, or why nothing can be compiled here
	init:	fn(): string;
	# f compiled: its module, where it is compiled (by pc: 1), and the
	# pcs of the calls with their function in line, by site; a nil
	# module if nothing was made
	compile:	fn(f: ref Jitfn): (Jitcode, array of byte, array of int);
	# functions compiled, and made but refused by the verifier
	stats:	fn(): (int, int);
};
