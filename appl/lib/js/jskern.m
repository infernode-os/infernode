# jskern.m - the interpreter's kernel ($Jskern, libinterp/jskern.c): the
# operations of jsvm.b's loop that touch only values, registers and inline
# caches, run in C on the engine's own arrays.  It is a fixed part of the
# emulator: it makes no code, and reads and writes only inside the arrays
# it is given, each index checked.  Included after jsjit.m (V, Shape).

Kst: adt {
	vs:	array of V;	# the engine's value stack
	base:	int;		# the running frame's registers start here
	ops:	array of int;	# its code
	consts:	array of V;	# its code's constants
	ics:	array of ref Shape;	# the code's inline caches: the shape seen,
	icslot:	array of int;	# the slot it had the property in,
	icgen:	array of int;	# and the shape's gen then
	oshape:	array of ref Shape;	# by object: its shape
	oslots:	array of array of V;	# by object: its properties' values
	okind:	array of int;	# by object: its kind
	onelem:	array of int;	# the elements in use
	oelems:	array of array of V;	# its elements
	oproto:	array of int;	# its prototype (an environment's: the one around it)
	nops:	int;		# operations run (statistics)
	last:	int;		# operations the last call of run ran
};

Jskern: module
{
	PATH:	con "$Jskern";

	# the number of opcodes this kernel was built for (Onop)
	abi:	fn(): int;
	# run from pc until an operation left to the interpreter, or budget
	# operations have run and a backward jump is next; that pc
	run:	fn(st: ref Kst, pc, budget: int): int;
};
