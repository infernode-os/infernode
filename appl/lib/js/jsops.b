#
# jsops.b - the bytecode's code object.  Included by js.b.  The opcodes
# are in jsopc.b, which the compiled tier (jsjit.b) includes too.
#
# Code is an array of ints: an opcode, then its operands.  Operands are
# registers (r: an offset from the frame's base), constants (k: an
# index into consts), atoms (a), function templates (f: into funcs),
# jump targets (j: an index into the code) and small integers (n).
#
# A frame's registers: 0 this, 1 the function called, 2 new.target,
# 3 the current environment, 4 on the arguments as passed (up to the
# number of formal parameters), then locals and temporaries.
#


# a function parsed lazily (Jsparse->Flazy): what compiling it needs
Lazy: adt {
	node:	ref Node.Func;	# its parameters and where its body is
	fs:	ref CScope;	# its scope, from the compile it was found in
	fnscope:	ref CScope;	# the nearest non-arrow function's scope (for an arrow)
	parent:	ref CFunc;	# the function it is in
	extra:	int;
	ismod:	int;
	tab:	ref Jsparse->Lazytab;	# its source's functions let go, to pass over (Jsparse->parsebody)
	img:	int;	# not 0: the function's number in the realm's image (jsimage.b), plus one; nothing else is set
	# (node nil and img 0: a function of a kept script, Code.pg says which)
};

# a function of a script whose code is kept for the session (jspagecode.b)
Pgscr: adt {
	src:	string;
	file:	string;
	shadow:	ref Code;	# this realm's own compile of the script, once it has needed one
	root:	ref Js->Fnslot;	# the script's own slot
	modid:	int;	# a module's code: its module here, else 0
};

Pgfn: adt {
	scr:	ref Pgscr;
	slot:	ref Js->Fnslot;	# where its code is kept, or will be
	path:	list of int;	# which function of which, from itself up to the script's
};

# an object literal whose keys are all known: its objects share a shape
# made the first time, and are filled slot by slot
Lit: adt {
	keys:	array of int;
	shape:	ref Shape;
};


# exception handlers
Hcatch, Hfinally, Hclose: con iota;	# Hclose: catches throws and a generator's return (reg+1 says which)

Handler: adt {
	start, end:	int;	# [start, end) of the code
	target:	int;
	reg:	int;		# where the exception goes
	kind:	int;
	envdepth:	int;	# unused: the code restores the environment itself
};

# an environment's layout
Scope: adt {
	nslots:	int;
	names:	array of int;	# atoms, by slot; nil if no lookups by name
	kinds:	array of int;	# by slot: Bvar, Blet, Bconst, ...
	tdz:	array of int;	# by slot: starts uninitialised
	evalvars:	int;	# eval may declare vars here (an object holds them)
	isfunc:	int;	# a function's top scope (where eval's vars go)
};

# a script's global declarations
Gdecl: adt {
	vars:	array of int;
	funcs:	array of (int, int);	# (name, template)
	lets:	array of int;
	consts:	array of int;
	annexb:	array of int;	# Annex B function names, as vars if they can be
};

Code: adt {
	name:	string;
	flen:	int;		# the function's length
	nparams:	int;	# formal parameters with registers
	nregs:	int;
	ops:	array of int;
	consts:	array of V;
	funcs:	array of ref Code;
	handlers:	array of Handler;
	scopes:	array of ref Scope;
	decls:	array of ref Gdecl;
	ics:	array of ref Shape;
	icslot:	array of int;
	icst:	array of int;	# the cached shape's id, -1 if it has none: compared with ostamp
	icproto:	array of int;	# the holder, for a property found on the prototype, or -1
	icgen:	array of int;	# the shape's gen when cached (an owned shape changes in place)
	icref:	array of ref V;	# a global lexical binding's cell, for a global name's cache
	# a setprop's cache of adding the property: the shape before, the shape
	# after, and the prototypes' shapes and gens then (made when first needed)
	ictfrom:	array of ref Shape;
	ictto:	array of ref Shape;
	icchain:	array of list of (ref Shape, int);
	# a getprop's cache of a property found on a prototype: the receiver's
	# shape, then the objects up to the holder (handle, shape, gen), the
	# holder last, and its slot
	icpfrom:	array of ref Shape;
	icpchain:	array of list of (int, ref Shape, int);
	icpslot:	array of int;
	tmpls:	array of (array of string, array of string);
	tmplcache:	array of int;	# the template objects, made once per site
	regexps:	array of (string, string);
	flags:	int;
	src:	string;	# the function's text, for toString, if not whole[spos:send]
	spos, send:	int;
	lits:	array of ref Lit;	# object literals' keys, and the shape made from them
	lazy:	ref Lazy;	# not yet compiled: how to, when first called
	pg:	ref Pgfn;	# of a script whose code is kept for the session
	pos:	array of int;	# source positions (for messages) as runs: pc, position, ...; or nil
	whole:	string;	# the source those positions are in
	file:	string;
	allreg:	int;	# Cextra: the register given every argument, as an array
	paramnames:	array of int;	# atoms, by formal parameter (simple ones), for mapped arguments
	modid:	int;	# a module's code: its module, else 0
	evalctx:	int;	# eval code: what its caller allowed (Jsparse->Enewtarget...)
	evalprivs:	list of string;	# and the private names around it
	refer:	string;	# what import() in it is of, if that is not file: code made of a string's, its maker's
	marked:	int;	# the collection that last marked it
	# the compiled tier (jsjit.b)
	jitn:	int;	# calls and loop iterations, toward compiling it
	jitstate:	int;	# 0 not compiled, 1 compiled, -1 not to be
	jit:	Jitcode;
	jitent:	array of byte;	# by pc: 1 where an operation is compiled
	calltarget:	array of int;	# by pc: the function a call there last called (a handle), for inlining
	jitsites:	ref Jitsites;	# the inline caches of the functions it has in line
};
