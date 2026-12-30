#
# jsopc.b - the bytecode's opcodes, a frame's fixed registers, a code's
# flags, and an operation's length.  Included by js.b, and by jsjit.b,
# the compiled tier, which is a module of its own.
#

Rthis, Rfn, Rnewtarget, Renv, Rarg0: con iota;

Oundef,		# r
Onull,		# r
Otrue,		# r
Ofalse,		# r
Oempty,		# r		the uninitialised marker
Oint,		# r n
Oconst,		# r k
Omove,		# r r
Ochktdz,	# r a		ReferenceError if r is uninitialised
Ochkthis,	# r		ReferenceError if this is not yet bound (a derived constructor)
Ogetenv,	# r n n		r = slot n2 of the environment n1 out
Ogetenvc,	# r n n a	and check it is initialised
Osetenv,	# n n r
Osetenvc,	# n n r a	assign, checking it is initialised
Opushenv,	# n		a new environment for scope n, inside the current one
Opopenv,
Ocopyenv,	# 		replace the current environment with a copy (per-iteration bindings)
Ogetglobal,	# r a n		n: the inline cache
Otypeofglobal,	# r a
Osetglobal,	# a r
Oinitglobal,	# a r		initialise a global lexical binding
Odelglobal,	# r a
Oglobalinit,	# n		the script's global declarations (decls[n])
Ogetname,	# r a		a name found at run time (with, eval)
Otypeofname,	# r a
Osetname,	# a r
Oinitname,	# a r
Odelname,	# r a
Ocallname,	# r r a		callee and this for a call to a name found at run time
Ogetprop,	# r r a n
Osetprop,	# r a r n
Ogetelem,	# r r r
Osetelem,	# r r r
Odelprop,	# r r a
Odelelem,	# r r r
Oin,		# r r r		r1 = r2 in r3
Oadd, Osub, Omul, Odiv, Omod, Oexp, Oshl, Oshr, Oushr, Oband, Obor, Obxor,	# r r r
Oeq, One, Oseq, Osne, Olt, Ole, Ogt, Oge, Oinstof,				# r r r
Oneg, Opos, Otonumeric, Onot, Obnot, Otypeof, Oinc, Odec,			# r r
Ojmp,		# j
Ojt,		# r j
Ojf,		# r j
Ojnullish,	# r j
Ojnnullish,	# r j
Ojundef,	# r j
Ojnundef,	# r j
Ocall,		# r r r r n	dst, callee, this, first argument, count
Ocallspread,	# r r r r	dst, callee, this, array of arguments
Onew,		# r r r n	dst, callee, first argument, count
Onewspread,	# r r r
Osupercall,	# r r n
Osupercallspread,	# r r
Oeval,		# r r r n n	a call that is a direct eval if the callee is %eval%; n2: scope
Oret,		# r
Othrow,		# r
Othrowerr,	# n k		throw a new error of kind n with message k
Oclosure,	# r f
Onewobj,	# r
Onewarr,	# r
Oarrpush,	# r r
Oarrhole,	# r
Oarrspread,	# r r
Odefdata,	# r r r		CreateDataProperty(o, key, v)
Odefdataa,	# r a r
Odefacc,	# r r r n	n: 1 getter, 2 setter, +4 enumerable
Osetproto,	# r r		an object literal's __proto__: v
Ocopyprops,	# r r r		CopyDataProperties(o, src, the excluded keys' array or undefined)
Osetfnname,	# r r n		SetFunctionName(f, key, n: 0, 1 "get", 2 "set")
Osethome,	# r r
Otemplate,	# r n
Oregexp,	# r n
Ogetiter,	# r r n		r1 = the iterator, r1+1 = its next method; n: 1 async
Oiternext,	# r r r		value, done, the iterator (and next in r3+1)
Oiterclose,	# r
Oforin,		# r r
Oforinnext,	# r r j		key, the enumerator; jump when done
Oargs,		# r n		n: mapped
Orest,		# r n		an array of the arguments from n
Oreqobj,	# r		TypeError if null or undefined
Otokey,		# r r
Otostr,		# r r
Oconcat,	# r r r		strings
Oyield,		# r r
Oyieldraw,	# r r r		value, resume mode, yielded (for yield*)
Oawait,		# r r
Ogenstart,
Oclass,		# r r r f	constructor, prototype, superclass (or empty), constructor's template
Odefmethod,	# r r r n	object, key, function, n: 0 method, 1 getter, 2 setter (+4 enumerable)
Ogetsuper,	# r r		super[key]
Osetsuper,	# r r
Onewprivate,	# r a
Ogetpriv,	# r r r
Osetpriv,	# r r r
Odefpriv,	# r r r		a private field
Ohaspriv,	# r r r		#x in o
Oprivmethod,	# r r r n	n: 0 method, 1 getter, 2 setter
Oinitfields,
Odebugger,
Opushwith,	# r
Oimportmeta,	# r
Oimport,	# r r r		import(specifier, options)
Ospreadobj,	# r r		object spread
Oiterdone,	# r		mark an iterator done (no close)
Olineno,	# n		source position, for messages
Ohome,		# r		the active function's home object
Ofinish,	# r		end of a finally: rethrow or resume what the completion register says
Ologicnot,	# reserved
Oiterthrow,	# r r		call the iterator's throw
Oiterreturn,	# r r r		call the iterator's return
Oasynciter,	# r		wrap a sync iterator for for-await
Oitercall,	# r r		r1 = the iterator's next() (r2, its next in r2+1)
Oiterres,	# r r r r	value, done from an iterator result r3 (TypeError if not an object); r4 the iterator, marked exhausted when done
Oitreturn,	# r r		r1 = the iterator's return() result, or empty if it has none (or is exhausted)
Ojempty,	# r j
Ochkobj,	# r		TypeError if r is not an object
Oystep,		# r r r r r	yield*: res, done, the iterator, the mode, what was sent
Onewdisp,	# r		a new disposal stack (using)
Oaddres,	# r r n		add a resource to the stack; n: 1 await using
Odisnext,	# r r j		pop a resource into r1 (or jump when none are left)
Odiscall,	# r r		r1 = call the resource's dispose method
Oaccum,		# r r		r1 = r2 if r1 is empty, else a SuppressedError(r2, r1)
Omodinit,	#		a module's stop between instantiation and evaluation
Othisdyn,	# r		eval code's this: a %this binding around it, else the frame's
Ogenret,	# r		go on returning r from a generator (after an Hclose handler)
Onewlit,	# r n		a new object with literal n's keys (code.lits[n]) and their slots
Oslot,		# r n r		slot n of r1 = r3 (a literal being filled)
Onop: con iota;

# Code flags
Cstrict, Carrow, Cgen, Casync, Cmethod, Cctor, Cderived, Cargs, Cmapped, Cextra,
Cclassfields, Cscript, Ceval, Cmodule, Cstatic, Cgetter, Csetter, Cnoctor, Cindirect, Cframed: con 1 << iota;

# ---- instruction lengths (for scans of code) ----

oplen(op: int): int
{
	case op {
	Opopenv or Ocopyenv or Ogenstart or Odebugger or Onop or Oinitfields =>
		return 1;
	Oundef or Onull or Otrue or Ofalse or Oempty or Ochkthis or Opushenv or Oglobalinit or
	Ojmp or Oret or Othrow or Onewobj or Onewarr or Oarrhole or Oiterclose or Oreqobj or
	Opushwith or Oimportmeta or Oiterdone or Olineno or Ohome or Ofinish or Oasynciter or Ochkobj =>
		return 2;
	Oint or Oconst or Omove or Ochktdz or Otypeofglobal or Osetglobal or Oinitglobal or
	Odelglobal or Ogetname or Otypeofname or Osetname or Oinitname or Odelname or
	Ojt or Ojf or Ojnullish or Ojnnullish or Ojundef or Ojnundef or Othrowerr or Oclosure or
	Oarrpush or Oarrspread or Osetproto or Osethome or Otemplate or Oregexp or Oforin or
	Oargs or Orest or Otokey or Otostr or Oyield or Oawait or Ospreadobj or Onewprivate or
	Oneg or Opos or Otonumeric or Onot or Obnot or Otypeof or Oinc or Odec or
	Oitercall or Oitreturn or Ojempty =>
		return 3;
	Ogetenv or Osetenv or Ogetglobal or Ocallname or Ogetelem or Osetelem or Odelprop or
	Odelelem or Oin or Odefdata or Odefdataa or Ocopyprops or Osetfnname or Ogetiter or
	Oiternext or Oforinnext or Oconcat or Oyieldraw or Ogetpriv or Osetpriv or Odefpriv or
	Ohaspriv or Oimport or Onewspread or
	Oadd or Osub or Omul or Odiv or Omod or Oexp or Oshl or Oshr or Oushr or Oband or Obor or Obxor or
	Oeq or One or Oseq or Osne or Olt or Ole or Ogt or Oge or Oinstof =>
		return 4;
	Ogetenvc or Osetenvc or Ogetprop or Osetprop or Ocallspread or Onew or Odefacc or
	Oclass or Odefmethod or Oprivmethod or Ogetsuper or Osetsuper or Osupercallspread or Oiterres =>
		return 5;
	Ocall or Oeval or Osupercall or Oystep =>
		return 6;
	Onewdisp or Othisdyn or Ogenret =>
		return 2;
	Onewlit =>
		return 3;
	Oslot =>
		return 4;
	Omodinit =>
		return 1;
	Odiscall or Oaccum =>
		return 3;
	Oaddres or Odisnext =>
		return 4;
	}
	return 1;
}
