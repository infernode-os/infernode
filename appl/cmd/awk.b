implement Awk;

#
# awk - pattern-directed scanning and processing language
#
# Written for Inferno after Kernighan's awk (the one true awk, Plan 9's),
# whose behaviour is the reference; where that differs from The AWK
# Programming Language, the book decides.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "arg.m";
	arg: Arg;

include "string.m";
	str: String;

include "regex.m";
	regex: Regex;

include "math.m";
	math: Math;

include "rand.m";
	randmod: Rand;

include "sh.m";

Awk: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

# Token types
TNONE, TEOF, TNUMBER, TSTRING, TREGEX, TIDENT, TFUNC: con iota;
TLPAREN, TRPAREN, TLBRACE, TRBRACE, TLBRACKET, TRBRACKET: con 100 + iota;
TSEMICOLON, TCOMMA, TNEWLINE: con 110 + iota;
TPLUS, TMINUS, TSTAR, TSLASH, TPERCENT, TCARET: con 120 + iota;
TASSIGN, TADDASSIGN, TSUBASSIGN, TMULASSIGN, TDIVASSIGN, TMODASSIGN: con 130 + iota;
TEQ, TNE, TLT, TLE, TGT, TGE: con 140 + iota;
TAND, TOR, TNOT, TMATCH, TNOTMATCH: con 150 + iota;
TINCR, TDECR: con 160 + iota;
TDOLLAR, TIN, TPIPE, TAPPEND: con 170 + iota;
TCONCAT, TQMARK, TCOLON: con 180 + iota;
TPOWASSIGN: con 190;
# Keywords
TBEGIN, TEND, TIF, TELSE, TWHILE, TFOR, TDO: con 200 + iota;
TBREAK, TCONTINUE, TNEXT, TEXIT, TRETURN, TDELETE: con 210 + iota;
TPRINT, TPRINTF, TGETLINE, TFUNCTION, TNEXTFILE: con 220 + iota;

# Value flags.  A number has VNUM, a string VSTR.  A string from input
# (a field, a getline, a split, an assignment on the command line) that
# looks like a number has both, and compares as a number; one that does
# not has VSTR alone.  An uninitialised value has both: "" and 0.
VNUM: con 1;
VSTR: con 2;

Val: adt {
	num:	real;
	s:	string;
	flags:	int;
};

uninit: ref Val;

# Symbol table entry.  A parameter that names an array, or a variable
# not yet used as either, refers to its caller's symbol through alias.
Sym: adt {
	name:	string;
	val:	ref Val;
	arr:	ref Assoc;
	alias:	cyclic ref Sym;
};

# Associative array: a hash table
Assoc: adt {
	tab:	array of list of (string, ref Val);
	n:	int;

	new:	fn(): ref Assoc;
	get:	fn(a: self ref Assoc, key: string): ref Val;
	set:	fn(a: self ref Assoc, key: string, v: ref Val);
	del:	fn(a: self ref Assoc, key: string);
	keys:	fn(a: self ref Assoc): list of string;
};

# AST node
Node: adt {
	pick {
	Num	=> val: real;
	Str	=> val: string;
	Regex	=> re: Regex->Re; pat: string;
	Ident	=> name: string;
	Field	=> expr: cyclic ref Node;
	Unary	=> op: int; operand: cyclic ref Node; post: int;
	Binary	=> op: int; left, right: cyclic ref Node;
	Assign	=> op: int; dst, src: cyclic ref Node;
	In	=> key: cyclic ref Node; arr: string;
	Match	=> expr: cyclic ref Node; re: Regex->Re; pat: string; neg: int;
	Index	=> arr: string; idx: cyclic ref Node;
	Call	=> name: string; args: cyclic list of ref Node;
	Print	=> args: cyclic list of ref Node; dst: cyclic ref Node; append: int; format: int;
	If	=> cond, tbody, fbody: cyclic ref Node;
	While	=> cond, body: cyclic ref Node;
	DoWhile	=> body, cond: cyclic ref Node;
	For	=> init, cond, incr, body: cyclic ref Node;
	ForIn	=> var: string; arr: string; body: cyclic ref Node;
	Block	=> stmts: cyclic list of ref Node;
	Return	=> val: cyclic ref Node;
	Delete	=> arr: string; idx: cyclic ref Node;
	Break	=>
	Continue	=>
	Next	=>
	Nextfile	=>
	Exit	=> val: cyclic ref Node;
	Getline	=> var: cyclic ref Node; src: cyclic ref Node; kind: int;
	Cond	=> cond, texpr, fexpr: cyclic ref Node;
	Group	=> exprs: cyclic list of ref Node;	# (a, b): a subscript list or print's arguments
	}
};

# kinds of getline
GPLAIN, GFILE, GCMD: con iota;

# Pattern-action rule
Rule: adt {
	begin:	int;
	end:	int;
	pat:	ref Node;
	pat2:	ref Node;
	action:	ref Node;
	inrange:	int;
};

# User-defined function
Func: adt {
	name:	string;
	params:	list of string;
	body:	ref Node;
};

# Lexer state
Lex: adt {
	src:	string;
	pos:	int;
	tok:	int;
	numval:	real;
	strval:	string;
	prevnl:	int;	# was previous token a newline

	init:	fn(l: self ref Lex, s: string);
	next:	fn(l: self ref Lex): int;
	peek:	fn(l: self ref Lex): int;
	peektok:	fn(l: self ref Lex): int;
};

# An open stream: a file or a command, for reading or writing
Stream: adt {
	name:	string;
	b:	ref Iobuf;
	pid:	int;	# a command's, or 0
	std:	int;	# standard output or error: never closed
};

# Globals
stderr: ref Sys->FD;
safe := 0;
rules: list of ref Rule;
funcs: list of ref Func;
symtab: array of list of ref Sym;
frame: list of ref Sym;	# the parameters of the function running
fields: array of string;
nfields := 0;
record := "";	# $0: the input text, rebuilt only when a field or NF is assigned
outs: list of ref Stream;
ins: list of ref Stream;
bout, berr: ref Iobuf;
retval: ref Val;
exitcode := 0;
waitfd: ref Sys->FD;
waited: list of (int, string);	# statuses read for commands not yet closed

# Built-in variable names
fs_var := " ";
rs_var := "\n";
ofs_var := " ";
ors_var := "\n";
ofmt_var := "%.6g";
convfmt_var := "%.6g";
subsep_var := "\034";
nr_var := 0;
fnr_var := 0;
filename_var := "";
rstart_var := 0;
rlength_var := -1;
randseed := 0;

usage()
{
	sys->fprint(stderr, "usage: awk [-F fs] [-v var=val] [-f progfile] [-safe] ['prog'] [file ...]\n");
	raise "fail:usage";
}

fatal(s: string)
{
	if(bout != nil)
		bout.flush();
	sys->fprint(stderr, "awk: %s\n", s);
	if(nr_var > 0)
		sys->fprint(stderr, " input record %s:%d\n", filename_var, fnr_var);
	raise "fail:error";
}

# ========== Associative arrays ==========

hashstr(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h * 31 + s[i]) & 16r7FFFFFFF;
	return h;
}

Assoc.new(): ref Assoc
{
	return ref Assoc(array[16] of list of (string, ref Val), 0);
}

Assoc.get(a: self ref Assoc, key: string): ref Val
{
	for(l := a.tab[hashstr(key) % len a.tab]; l != nil; l = tl l) {
		(k, v) := hd l;
		if(k == key)
			return v;
	}
	return nil;
}

Assoc.set(a: self ref Assoc, key: string, v: ref Val)
{
	h := hashstr(key) % len a.tab;
	nl: list of (string, ref Val);
	for(l := a.tab[h]; l != nil; l = tl l) {
		(k, nil) := hd l;
		if(k == key) {
			# replace in place: rebuild this chain only
			for(o := a.tab[h]; o != nil; o = tl o) {
				(ok, ov) := hd o;
				if(ok == key)
					nl = (ok, v) :: nl;
				else
					nl = (ok, ov) :: nl;
			}
			a.tab[h] = nl;
			return;
		}
	}
	a.tab[h] = (key, v) :: a.tab[h];
	a.n++;
	if(a.n > 2 * len a.tab) {
		nt := array[4 * len a.tab] of list of (string, ref Val);
		for(i := 0; i < len a.tab; i++)
			for(l = a.tab[i]; l != nil; l = tl l) {
				(k, nil) := hd l;
				j := hashstr(k) % len nt;
				nt[j] = hd l :: nt[j];
			}
		a.tab = nt;
	}
}

Assoc.del(a: self ref Assoc, key: string)
{
	h := hashstr(key) % len a.tab;
	nl: list of (string, ref Val);
	found := 0;
	for(l := a.tab[h]; l != nil; l = tl l) {
		(k, nil) := hd l;
		if(k == key)
			found = 1;
		else
			nl = hd l :: nl;
	}
	if(found) {
		a.tab[h] = nl;
		a.n--;
	}
}

Assoc.keys(a: self ref Assoc): list of string
{
	kl: list of string;
	for(i := 0; i < len a.tab; i++)
		for(l := a.tab[i]; l != nil; l = tl l) {
			(k, nil) := hd l;
			kl = k :: kl;
		}
	return kl;
}

# ========== Value operations ==========

mknum(n: real): ref Val
{
	return ref Val(n, nil, VNUM);
}

mkstr(s: string): ref Val
{
	return ref Val(0.0, s, VSTR);
}

# a string from input: a number too if it looks like one
mkstrnum(s: string): ref Val
{
	(n, ok) := strtonum(s, 1);
	if(ok)
		return ref Val(n, s, VNUM|VSTR);
	return ref Val(0.0, s, VSTR);
}

isblank(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
}

# The number at the start of s (after blanks), as strtod reads it; and
# whether that is all of s but blanks (when whole is set; with nothing
# but blanks it is not a number).
strtonum(s: string, whole: int): (real, int)
{
	i := 0;
	while(i < len s && isblank(s[i]))
		i++;
	start := i;
	if(i < len s && (s[i] == '+' || s[i] == '-'))
		i++;
	nd := 0;
	while(i < len s && s[i] >= '0' && s[i] <= '9') {
		i++;
		nd++;
	}
	if(i < len s && s[i] == '.') {
		i++;
		while(i < len s && s[i] >= '0' && s[i] <= '9') {
			i++;
			nd++;
		}
	}
	if(nd == 0)
		return (0.0, 0);
	if(i < len s && (s[i] == 'e' || s[i] == 'E')) {
		j := i + 1;
		if(j < len s && (s[j] == '+' || s[j] == '-'))
			j++;
		if(j < len s && s[j] >= '0' && s[j] <= '9') {
			while(j < len s && s[j] >= '0' && s[j] <= '9')
				j++;
			i = j;
		}
	}
	n := real s[start:i];
	if(!whole)
		return (n, 1);
	for(j := i; j < len s; j++)
		if(!isblank(s[j]))
			return (n, 0);
	return (n, 1);
}

numval(v: ref Val): real
{
	if(v == nil)
		return 0.0;
	if(v.flags & VNUM)
		return v.num;
	(n, nil) := strtonum(v.s, 0);
	return n;
}

# a number as a string: integral values as integers, others by fmt
num2str(n: real, fmt: string): string
{
	if(n == math->floor(n) && math->fabs(n) < 9.2e18) {
		if(n == 0.0) {
			if(math->copysign(1.0, n) < 0.0)
				return "-0";
			return "0";
		}
		return string big n;
	}
	if(n != n)
		return "nan";
	if(n > 1e308)
		return "inf";
	if(n < -1e308)
		return "-inf";
	(flags, width, precision, conv, nil, nil) := parseformat(fmt, 0, nil);
	return fmtval(flags, width, precision, conv, "", big 0, n);
}

strval(v: ref Val): string
{
	if(v == nil)
		return "";
	if(v.flags & VSTR)
		return v.s;
	return num2str(v.num, convfmt_var);
}

# a value as print writes it: numbers by OFMT
outstr(v: ref Val): string
{
	if(v == nil)
		return "";
	if(v.flags & VSTR)
		return v.s;
	return num2str(v.num, ofmt_var);
}

boolval(v: ref Val): int
{
	if(v == nil)
		return 0;
	if(v.flags & VNUM)
		return v.num != 0.0;
	return v.s != "";
}

# ========== Symbol table ==========

# the symbol a name refers to: a parameter of the running function or a
# global
lookup(name: string): ref Sym
{
	for(f := frame; f != nil; f = tl f)
		if((hd f).name == name)
			return hd f;
	h := hashstr(name) % len symtab;
	for(l := symtab[h]; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	s := ref Sym(name, uninit, nil, nil);
	symtab[h] = s :: symtab[h];
	return s;
}

isspecial(name: string): int
{
	case name {
	"FS" or "RS" or "OFS" or "ORS" or "OFMT" or "CONVFMT" or "NR" or "FNR" or "NF" or
	"FILENAME" or "RSTART" or "RLENGTH" or "SUBSEP" =>
		return 1;
	}
	return 0;
}

getvar(name: string): ref Val
{
	if(frame == nil || !isparam(name))
	case name {
	"FS" => return mkstr(fs_var);
	"RS" => return mkstr(rs_var);
	"OFS" => return mkstr(ofs_var);
	"ORS" => return mkstr(ors_var);
	"OFMT" => return mkstr(ofmt_var);
	"CONVFMT" => return mkstr(convfmt_var);
	"NR" => return mknum(real nr_var);
	"FNR" => return mknum(real fnr_var);
	"NF" => return mknum(real nfields);
	"FILENAME" => return mkstr(filename_var);
	"RSTART" => return mknum(real rstart_var);
	"RLENGTH" => return mknum(real rlength_var);
	"SUBSEP" => return mkstr(subsep_var);
	}
	s := lookup(name);
	if(s.arr != nil || (s.alias != nil && resolve(s).arr != nil))
		fatal(sys->sprint("can't read value of %s; it's an array name", name));
	return s.val;
}

isparam(name: string): int
{
	for(f := frame; f != nil; f = tl f)
		if((hd f).name == name)
			return 1;
	return 0;
}

setvar(name: string, v: ref Val)
{
	if(frame == nil || !isparam(name))
	case name {
	"FS" => fs_var = strval(v); return;
	"RS" => rs_var = strval(v); return;
	"OFS" => ofs_var = strval(v); return;
	"ORS" => ors_var = strval(v); return;
	"OFMT" => ofmt_var = strval(v); return;
	"CONVFMT" => convfmt_var = strval(v); return;
	"NR" => nr_var = int numval(v); return;
	"FNR" => fnr_var = int numval(v); return;
	"NF" =>
		nf := fieldnum(numval(v));
		if(nf < 0)
			nf = 0;
		growfields(nf);
		while(nfields < nf)
			fields[nfields++] = "";
		nfields = nf;
		rebuildrecord();
		return;
	"FILENAME" => filename_var = strval(v); return;
	"RSTART" => rstart_var = int numval(v); return;
	"RLENGTH" => rlength_var = int numval(v); return;
	"SUBSEP" => subsep_var = strval(v); return;
	}
	s := lookup(name);
	if(s.arr != nil || (s.alias != nil && resolve(s).arr != nil))
		fatal(sys->sprint("can't assign to %s; it's an array name", name));
	s.val = v;
}

resolve(s: ref Sym): ref Sym
{
	while(s.arr == nil && s.alias != nil)
		s = s.alias;
	return s;
}

getarray(name: string): ref Assoc
{
	s := resolve(lookup(name));
	if(s.arr == nil) {
		if(s.val != uninit && s.val != nil)
			fatal(sys->sprint("can't use scalar %s as an array", name));
		s.arr = Assoc.new();
		if(s.name == "ENVIRON" && s.alias == nil && !safe)
			readenv(s.arr);
	}
	return s.arr;
}

readenv(a: ref Assoc)
{
	fd := sys->open("/env", Sys->OREAD);
	if(fd == nil)
		return;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			vfd := sys->open("/env/"+d[i].name, Sys->OREAD);
			if(vfd == nil)
				continue;
			v := "";
			buf := array[Sys->ATOMICIO] of byte;
			while((m := sys->read(vfd, buf, len buf)) > 0)
				v += string buf[0:m];
			# a list's elements are separated by NULs
			for(j := 0; j < len v; j++)
				if(v[j] == 0)
					v[j] = ' ';
			if(len v > 0 && v[len v-1] == ' ')
				v = v[0:len v-1];
			a.set(d[i].name, mkstrnum(v));
		}
	}
}

# ========== Field handling ==========

growfields(n: int)
{
	if(n >= len fields) {
		newf := array[n + 16] of string;
		for(i := 0; i < len fields; i++)
			newf[i] = fields[i];
		for(i = len fields; i < len newf; i++)
			newf[i] = "";
		fields = newf;
	}
}

addfield(s: string)
{
	growfields(nfields + 1);
	fields[nfields++] = s;
}

splitrecord(rec: string)
{
	record = rec;
	nfields = 0;
	if(rec == "")
		return;
	if(fs_var == " ") {
		# blanks, tabs and newlines; none at either end
		(nil, fl) := sys->tokenize(rec, " \t\n");
		for(; fl != nil; fl = tl fl)
			addfield(hd fl);
	} else if(len fs_var == 1 && fs_var != "\\") {
		# a single character is itself; with RS="" so is a newline
		delim := fs_var[0];
		nl := rs_var == "";
		start := 0;
		for(i := 0; i <= len rec; i++) {
			if(i == len rec || rec[i] == delim || (nl && rec[i] == '\n')) {
				addfield(rec[start:i]);
				start = i + 1;
			}
		}
	} else {
		pat := fs_var;
		if(rs_var == "")
			pat = "(" + pat + ")|\n";
		re := compilere(pat);
		pos := 0;
		for(;;) {
			m := regex->executese(re, rec, (pos, len rec), pos == 0, 1);
			if(m == nil) {
				addfield(rec[pos:]);
				break;
			}
			(ms, me) := m[0];
			if(me == ms) {
				# an empty match separates nothing: look further on
				if(ms >= len rec) {
					addfield(rec[pos:]);
					break;
				}
				m = regex->executese(re, rec, (ms+1, len rec), 0, 1);
				if(m == nil) {
					addfield(rec[pos:]);
					break;
				}
				(ms, me) = m[0];
				if(me == ms) {
					addfield(rec[pos:]);
					break;
				}
			}
			addfield(rec[pos:ms]);
			pos = me;
		}
	}
}

rebuildrecord()
{
	rec := "";
	for(i := 0; i < nfields; i++) {
		if(i > 0)
			rec += ofs_var;
		rec += fields[i];
	}
	record = rec;
}

getfield(n: int): string
{
	if(n == 0)
		return record;
	if(n < 0)
		fatal(sys->sprint("trying to access out of range field %d", n));
	if(n > nfields)
		return "";
	return fields[n-1];
}

# a field's number: past Maxfield, or past an int, it is refused (as
# one-true-awk refuses it) before an array of that many is asked for
Maxfield: con 1000000;

fieldnum(r: real): int
{
	if(r > real Maxfield || r < -real Maxfield)
		fatal(sys->sprint("trying to access out of range field %g", r));
	return int r;
}

setfield(n: int, s: string)
{
	if(n == 0) {
		splitrecord(s);
		return;
	}
	if(n < 0)
		fatal(sys->sprint("trying to access out of range field %d", n));
	growfields(n);
	while(n > nfields)
		fields[nfields++] = "";
	fields[n-1] = s;
	rebuildrecord();
}

# compiled regular expressions, by their text
recache: array of list of (string, Regex->Re);

compilere(pat: string): Regex->Re
{
	if(recache == nil)
		recache = array[64] of list of (string, Regex->Re);
	h := hashstr(pat) % len recache;
	for(l := recache[h]; l != nil; l = tl l)
		if((hd l).t0 == pat)
			return (hd l).t1;
	(re, err) := regex->compile(pat, 0);
	if(re == nil)
		fatal(sys->sprint("bad regular expression %s: %s", pat, err));
	recache[h] = (pat, re) :: recache[h];
	return re;
}

# ========== Lexer ==========

isdigit(c: int): int { return c >= '0' && c <= '9'; }
isalpha(c: int): int { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'; }
isalnum(c: int): int { return isdigit(c) || isalpha(c); }
isspace(c: int): int { return c == ' ' || c == '\t' || c == '\r'; }

Lex.init(l: self ref Lex, s: string)
{
	l.src = s;
	l.pos = 0;
	l.tok = TNONE;
	l.numval = 0.0;
	l.strval = "";
	l.prevnl = 1;
}

Lex.peek(l: self ref Lex): int
{
	if(l.pos >= len l.src)
		return -1;
	return l.src[l.pos];
}

Lex.next(l: self ref Lex): int
{
	# skip whitespace and comments
	for(;;) {
		if(l.pos >= len l.src) {
			l.tok = TEOF;
			return TEOF;
		}
		c := l.src[l.pos];
		if(c == ' ' || c == '\t' || c == '\r') {
			l.pos++;
			continue;
		}
		if(c == '#') {
			while(l.pos < len l.src && l.src[l.pos] != '\n')
				l.pos++;
			continue;
		}
		if(c == '\\' && l.pos+1 < len l.src && l.src[l.pos+1] == '\n') {
			l.pos += 2;	# line continuation
			continue;
		}
		break;
	}

	c := l.src[l.pos];

	# newline
	if(c == '\n') {
		l.pos++;
		l.tok = TNEWLINE;
		l.prevnl = 1;
		return TNEWLINE;
	}

	l.prevnl = 0;

	# number
	if(isdigit(c) || (c == '.' && l.pos+1 < len l.src && isdigit(l.src[l.pos+1]))) {
		start := l.pos;
		while(l.pos < len l.src && isdigit(l.src[l.pos]))
			l.pos++;
		if(l.pos < len l.src && l.src[l.pos] == '.') {
			l.pos++;
			while(l.pos < len l.src && isdigit(l.src[l.pos]))
				l.pos++;
		}
		if(l.pos < len l.src && (l.src[l.pos] == 'e' || l.src[l.pos] == 'E')) {
			l.pos++;
			if(l.pos < len l.src && (l.src[l.pos] == '+' || l.src[l.pos] == '-'))
				l.pos++;
			while(l.pos < len l.src && isdigit(l.src[l.pos]))
				l.pos++;
		}
		# hex
		if(l.pos == start+1 && l.src[start] == '0' && l.pos < len l.src && (l.src[l.pos] == 'x' || l.src[l.pos] == 'X')) {
			l.pos++;
			while(l.pos < len l.src && (isdigit(l.src[l.pos]) || (l.src[l.pos] >= 'a' && l.src[l.pos] <= 'f') || (l.src[l.pos] >= 'A' && l.src[l.pos] <= 'F')))
				l.pos++;
		}
		l.strval = l.src[start:l.pos];
		l.numval = real l.strval;
		l.tok = TNUMBER;
		return TNUMBER;
	}

	# string
	if(c == '"') {
		l.pos++;
		s := "";
		while(l.pos < len l.src && l.src[l.pos] != '"') {
			if(l.src[l.pos] == '\\' && l.pos+1 < len l.src) {
				l.pos++;
				case l.src[l.pos] {
				'n' => s[len s] = '\n';
				't' => s[len s] = '\t';
				'r' => s[len s] = '\r';
				'\\' => s += "\\";
				'"' => s += "\"";
				'/' => s += "/";
				'a' => s[len s] = '\a';
				'b' => s[len s] = '\b';
				'f' => s[len s] = '\f';
				'v' => s[len s] = '\v';
				'0' to '7' =>
					n := 0;
					for(k := 0; k < 3 && l.pos < len l.src && l.src[l.pos] >= '0' && l.src[l.pos] <= '7'; k++)
						n = 8*n + l.src[l.pos++] - '0';
					s[len s] = n;
					l.pos--;
				'\n' => ;	# continued on the next line
				* =>
					s[len s] = '\\';
					s[len s] = l.src[l.pos];
				}
				l.pos++;
			} else {
				s[len s] = l.src[l.pos];
				l.pos++;
			}
		}
		if(l.pos >= len l.src)
			fatal("non-terminated string \"" + s);
		l.pos++;	# skip closing quote
		l.strval = s;
		l.tok = TSTRING;
		return TSTRING;
	}

	# regex - only in pattern context
	if(c == '/' && canberegex(l)) {
		l.pos++;
		pat := "";
		while(l.pos < len l.src && l.src[l.pos] != '/') {
			if(l.src[l.pos] == '\\' && l.pos+1 < len l.src) {
				# regex(2) has no \t \n \r; awk decodes them (and \/) here
				case l.src[l.pos+1] {
				't' => pat[len pat] = '\t';
				'n' => pat[len pat] = '\n';
				'r' => pat[len pat] = '\r';
				'/' => pat[len pat] = '/';
				* =>
					pat[len pat] = l.src[l.pos];
					pat[len pat] = l.src[l.pos+1];
				}
				l.pos += 2;
			} else {
				pat[len pat] = l.src[l.pos];
				l.pos++;
			}
		}
		if(l.pos >= len l.src)
			fatal("non-terminated regular expression /" + pat);
		l.pos++;	# skip closing /
		l.strval = pat;
		l.tok = TREGEX;
		return TREGEX;
	}

	# identifier / keyword
	if(isalpha(c)) {
		start := l.pos;
		while(l.pos < len l.src && isalnum(l.src[l.pos]))
			l.pos++;
		l.strval = l.src[start:l.pos];
		case l.strval {
		"BEGIN" => l.tok = TBEGIN;
		"END" => l.tok = TEND;
		"if" => l.tok = TIF;
		"else" => l.tok = TELSE;
		"while" => l.tok = TWHILE;
		"for" => l.tok = TFOR;
		"do" => l.tok = TDO;
		"break" => l.tok = TBREAK;
		"continue" => l.tok = TCONTINUE;
		"next" => l.tok = TNEXT;
		"exit" => l.tok = TEXIT;
		"return" => l.tok = TRETURN;
		"delete" => l.tok = TDELETE;
		"print" => l.tok = TPRINT;
		"printf" => l.tok = TPRINTF;
		"getline" => l.tok = TGETLINE;
		"nextfile" => l.tok = TNEXTFILE;
		"function" => l.tok = TFUNCTION;
		"in" => l.tok = TIN;
		* => l.tok = TIDENT;
		}
		return l.tok;
	}

	# operators
	l.pos++;
	case c {
	'(' => l.tok = TLPAREN;
	')' => l.tok = TRPAREN;
	'{' => l.tok = TLBRACE;
	'}' => l.tok = TRBRACE;
	'[' => l.tok = TLBRACKET;
	']' => l.tok = TRBRACKET;
	';' => l.tok = TSEMICOLON;
	',' => l.tok = TCOMMA;
	'$' => l.tok = TDOLLAR;
	'?' => l.tok = TQMARK;
	':' => l.tok = TCOLON;
	'+' =>
		if(l.pos < len l.src && l.src[l.pos] == '+') { l.pos++; l.tok = TINCR; }
		else if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TADDASSIGN; }
		else l.tok = TPLUS;
	'-' =>
		if(l.pos < len l.src && l.src[l.pos] == '-') { l.pos++; l.tok = TDECR; }
		else if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TSUBASSIGN; }
		else l.tok = TMINUS;
	'*' =>
		if(l.pos+1 < len l.src && l.src[l.pos] == '*' && l.src[l.pos+1] == '=') { l.pos += 2; l.tok = TPOWASSIGN; }
		else if(l.pos < len l.src && l.src[l.pos] == '*') { l.pos++; l.tok = TCARET; }
		else if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TMULASSIGN; }
		else l.tok = TSTAR;
	'/' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TDIVASSIGN; }
		else l.tok = TSLASH;
	'%' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TMODASSIGN; }
		else l.tok = TPERCENT;
	'^' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TPOWASSIGN; }
		else l.tok = TCARET;
	'=' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TEQ; }
		else l.tok = TASSIGN;
	'!' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TNE; }
		else if(l.pos < len l.src && l.src[l.pos] == '~') { l.pos++; l.tok = TNOTMATCH; }
		else l.tok = TNOT;
	'<' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TLE; }
		else l.tok = TLT;
	'>' =>
		if(l.pos < len l.src && l.src[l.pos] == '=') { l.pos++; l.tok = TGE; }
		else if(l.pos < len l.src && l.src[l.pos] == '>') { l.pos++; l.tok = TAPPEND; }
		else l.tok = TGT;
	'~' => l.tok = TMATCH;
	'|' =>
		if(l.pos < len l.src && l.src[l.pos] == '|') { l.pos++; l.tok = TOR; }
		else l.tok = TPIPE;
	'&' =>
		if(l.pos < len l.src && l.src[l.pos] == '&') { l.pos++; l.tok = TAND; }
		else { l.tok = TNONE; fatal("unexpected &"); }
	* =>
		fatal(sys->sprint("unexpected character '%c'", c));
		l.tok = TNONE;
	}
	return l.tok;
}

Lex.peektok(l: self ref Lex): int
{
	(pos, tok, nv, sv, pnl) := (l.pos, l.tok, l.numval, l.strval, l.prevnl);
	t := l.next();
	(l.pos, l.tok, l.numval, l.strval, l.prevnl) = (pos, tok, nv, sv, pnl);
	return t;
}

canberegex(l: ref Lex): int
{
	# regex can appear after: ( , ; { } ~ !~ || && ! == != < <= > >= newline + - * / % ^
	# not after: ) ] number string ident ++ --
	case l.tok {
	TNONE or TNEWLINE or TLPAREN or TCOMMA or TSEMICOLON or
	TLBRACE or TRBRACE or TMATCH or TNOTMATCH or TOR or TAND or
	TNOT or TEQ or TNE or TLT or TLE or TGT or TGE or
	TPLUS or TMINUS or TSTAR or TSLASH or TPERCENT or TCARET or
	TASSIGN or TADDASSIGN or TSUBASSIGN or TMULASSIGN or TDIVASSIGN or
	TMODASSIGN or TPOWASSIGN or TPRINT or TPRINTF or TRETURN or TDO or
	TQMARK or TCOLON or TIN or TELSE or TAPPEND or TPIPE =>
		return 1;
	}
	return 0;
}

# ========== Parser ==========

lex: ref Lex;
inprint := 0;	# parsing print's arguments: > and | are redirections

expect(tok: int)
{
	if(lex.tok != tok)
		syntax();
	lex.next();
}

syntax()
{
	near := lex.strval;
	if(lex.tok == TNEWLINE || lex.tok == TEOF)
		near = "end of line";
	fatal(sys->sprint("syntax error near '%s'", near));
}

skipnl()
{
	while(lex.tok == TNEWLINE || lex.tok == TSEMICOLON)
		lex.next();
}

# newlines alone: after && || , { do else
optnl()
{
	while(lex.tok == TNEWLINE)
		lex.next();
}

rev[T](l: list of T): list of T
{
	r: list of T;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

parse(prog: string): (list of ref Rule, list of ref Func)
{
	lex = ref Lex;
	lex.init(prog);
	lex.next();

	rl: list of ref Rule;
	fl: list of ref Func;

	skipnl();
	while(lex.tok != TEOF) {
		if(lex.tok == TFUNCTION)
			fl = parsefunc() :: fl;
		else
			rl = parserule() :: rl;
		skipnl();
	}
	return (rev(rl), rev(fl));
}

parsefunc(): ref Func
{
	expect(TFUNCTION);
	if(lex.tok != TIDENT)
		fatal("expected function name");
	name := lex.strval;
	lex.next();

	expect(TLPAREN);
	params: list of string;
	optnl();
	while(lex.tok == TIDENT) {
		params = lex.strval :: params;
		lex.next();
		optnl();
		if(lex.tok != TCOMMA)
			break;
		lex.next();
		optnl();
	}
	expect(TRPAREN);
	optnl();
	body := parseblock();
	return ref Func(name, rev(params), body);
}

parserule(): ref Rule
{
	r := ref Rule(0, 0, nil, nil, nil, 0);

	if(lex.tok == TBEGIN) {
		r.begin = 1;
		lex.next();
		optnl();
		if(lex.tok != TLBRACE)
			fatal("expected { after BEGIN");
		r.action = parseblock();
	} else if(lex.tok == TEND) {
		r.end = 1;
		lex.next();
		optnl();
		if(lex.tok != TLBRACE)
			fatal("expected { after END");
		r.action = parseblock();
	} else if(lex.tok == TLBRACE) {
		r.action = parseblock();
	} else {
		r.pat = parseexpr();
		if(lex.tok == TCOMMA) {
			lex.next();
			optnl();
			r.pat2 = parseexpr();
		}
		if(lex.tok == TLBRACE)
			r.action = parseblock();
		# else: default action is print $0
	}
	return r;
}

parseblock(): ref Node
{
	expect(TLBRACE);
	skipnl();
	stmts: list of ref Node;
	while(lex.tok != TRBRACE) {
		if(lex.tok == TEOF)
			syntax();
		s := parsestmt();
		if(s != nil)
			stmts = s :: stmts;
		skipnl();
	}
	expect(TRBRACE);
	return ref Node.Block(rev(stmts));
}

# a simple statement ends at a newline, a semicolon or a closing brace
endsimple()
{
	case lex.tok {
	TNEWLINE or TSEMICOLON or TRBRACE or TEOF =>
		;
	* =>
		syntax();
	}
}

parsestmt(): ref Node
{
	skipnl();
	n: ref Node;
	case lex.tok {
	TLBRACE =>
		return parseblock();
	TIF =>
		return parseif();
	TWHILE =>
		return parsewhile();
	TFOR =>
		return parsefor();
	TDO =>
		return parsedo();
	TPRINT =>
		n = parseprint(0);
	TPRINTF =>
		n = parseprint(1);
	TDELETE =>
		n = parsedelete();
	TNEXT =>
		lex.next();
		n = ref Node.Next;
	TNEXTFILE =>
		lex.next();
		n = ref Node.Nextfile;
	TEXIT =>
		lex.next();
		val: ref Node;
		if(lex.tok != TNEWLINE && lex.tok != TSEMICOLON && lex.tok != TRBRACE && lex.tok != TEOF)
			val = parseexpr();
		n = ref Node.Exit(val);
	TRETURN =>
		lex.next();
		rval: ref Node;
		if(lex.tok != TNEWLINE && lex.tok != TSEMICOLON && lex.tok != TRBRACE && lex.tok != TEOF)
			rval = parseexpr();
		n = ref Node.Return(rval);
	TBREAK =>
		lex.next();
		n = ref Node.Break;
	TCONTINUE =>
		lex.next();
		n = ref Node.Continue;
	TSEMICOLON =>
		lex.next();
		return nil;
	* =>
		n = parseexpr();
	}
	endsimple();
	return n;
}

# the body of if, while, for: a statement, or nothing before ;
parsebody(): ref Node
{
	optnl();
	if(lex.tok == TSEMICOLON) {
		lex.next();
		return ref Node.Block(nil);
	}
	return parsestmt();
}

parseif(): ref Node
{
	expect(TIF);
	expect(TLPAREN);
	cond := parseexpr();
	expect(TRPAREN);
	tbody := parsebody();
	fbody: ref Node;
	# else may follow after newlines or one semicolon
	(pos, tok, nv, sv, pnl) := (lex.pos, lex.tok, lex.numval, lex.strval, lex.prevnl);
	skipnl();
	if(lex.tok == TELSE) {
		lex.next();
		fbody = parsebody();
	} else
		(lex.pos, lex.tok, lex.numval, lex.strval, lex.prevnl) = (pos, tok, nv, sv, pnl);
	return ref Node.If(cond, tbody, fbody);
}

parsewhile(): ref Node
{
	expect(TWHILE);
	expect(TLPAREN);
	cond := parseexpr();
	expect(TRPAREN);
	if(lex.tok == TSEMICOLON) {	# while (x);
		lex.next();
		return ref Node.While(cond, ref Node.Block(nil));
	}
	return ref Node.While(cond, parsebody());
}

parsefor(): ref Node
{
	expect(TFOR);
	expect(TLPAREN);

	# for (var in arr)
	if(lex.tok == TIDENT) {
		(pos, tok, nv, sv, pnl) := (lex.pos, lex.tok, lex.numval, lex.strval, lex.prevnl);
		varname := lex.strval;
		lex.next();
		if(lex.tok == TIN) {
			lex.next();
			if(lex.tok != TIDENT)
				fatal("expected array name in for-in");
			arrname := lex.strval;
			lex.next();
			if(lex.tok == TRPAREN) {
				lex.next();
				return ref Node.ForIn(varname, arrname, parsebody());
			}
		}
		(lex.pos, lex.tok, lex.numval, lex.strval, lex.prevnl) = (pos, tok, nv, sv, pnl);
	}

	initn: ref Node;
	if(lex.tok != TSEMICOLON)
		initn = parseexpr();
	expect(TSEMICOLON);
	optnl();
	condn: ref Node;
	if(lex.tok != TSEMICOLON)
		condn = parseexpr();
	expect(TSEMICOLON);
	optnl();
	incrn: ref Node;
	if(lex.tok != TRPAREN)
		incrn = parseexpr();
	expect(TRPAREN);
	return ref Node.For(initn, condn, incrn, parsebody());
}

parsedo(): ref Node
{
	expect(TDO);
	body := parsebody();
	skipnl();
	expect(TWHILE);
	expect(TLPAREN);
	cond := parseexpr();
	expect(TRPAREN);
	return ref Node.DoWhile(body, cond);
}

parseprint(format: int): ref Node
{
	lex.next();	# skip print/printf

	args: list of ref Node;
	dst: ref Node;
	append := 0;

	case lex.tok {
	TNEWLINE or TSEMICOLON or TRBRACE or TEOF or TPIPE or TGT or TAPPEND =>
		;
	* =>
		inprint++;
		args = parseexpr() :: nil;
		while(lex.tok == TCOMMA) {
			lex.next();
			optnl();
			args = parseexpr() :: args;
		}
		inprint--;
		args = rev(args);
		# print (a, b): the parenthesised list is the arguments
		if(tl args == nil)
			pick g := hd args {
			Group =>
				args = g.exprs;
			}
	}

	case lex.tok {
	TGT or TAPPEND or TPIPE =>
		case lex.tok {
		TAPPEND =>	append = 1;
		TPIPE =>	append = 2;
		}
		lex.next();
		inprint++;
		dst = parseconcat();
		inprint--;
	}
	if(format && args == nil)
		fatal("printf: no format");
	return ref Node.Print(args, dst, append, format);
}

parsedelete(): ref Node
{
	expect(TDELETE);
	if(lex.tok != TIDENT)
		fatal("expected array name after delete");
	name := lex.strval;
	lex.next();
	idx: ref Node;
	if(lex.tok == TLBRACKET)
		idx = parsesubscript();
	return ref Node.Delete(name, idx);
}

# [expr, expr ...]: one subscript, or a Group joined by SUBSEP
parsesubscript(): ref Node
{
	expect(TLBRACKET);
	save := inprint;
	inprint = 0;
	l := parseexpr() :: nil;
	while(lex.tok == TCOMMA) {
		lex.next();
		optnl();
		l = parseexpr() :: l;
	}
	inprint = save;
	expect(TRBRACKET);
	if(tl l == nil)
		return hd l;
	return ref Node.Group(rev(l));
}

# ========== Expressions, lowest precedence first ==========

parseexpr(): ref Node
{
	return parseassign();
}

islvalue(n: ref Node): int
{
	pick p := n {
	Ident =>
		return 1;
	Field =>
		return 1;
	Index =>
		return 1;
	}
	return 0;
}

parseassign(): ref Node
{
	left := parsecond();

	case lex.tok {
	TASSIGN or TADDASSIGN or TSUBASSIGN or
	TMULASSIGN or TDIVASSIGN or TMODASSIGN or TPOWASSIGN =>
		if(!islvalue(left))
			syntax();
		op := lex.tok;
		lex.next();
		optnl();
		right := parseassign();
		return ref Node.Assign(op, left, right);
	}
	return left;
}

parsecond(): ref Node
{
	e := parseor();
	if(lex.tok == TQMARK) {
		lex.next();
		optnl();
		texpr := parseassign();
		optnl();
		expect(TCOLON);
		optnl();
		fexpr := parseassign();
		return ref Node.Cond(e, texpr, fexpr);
	}
	return e;
}

parseor(): ref Node
{
	left := parseand();
	while(lex.tok == TOR) {
		lex.next();
		optnl();
		right := parseand();
		left = ref Node.Binary(TOR, left, right);
	}
	return left;
}

parseand(): ref Node
{
	left := parsein();
	while(lex.tok == TAND) {
		lex.next();
		optnl();
		right := parsein();
		left = ref Node.Binary(TAND, left, right);
	}
	return left;
}

parsein(): ref Node
{
	left := parsematch();
	while(lex.tok == TIN) {
		lex.next();
		if(lex.tok != TIDENT)
			fatal("expected array name after in");
		arr := lex.strval;
		lex.next();
		left = ref Node.In(left, arr);
	}
	return left;
}

parsematch(): ref Node
{
	left := parsecompare();
	while(lex.tok == TMATCH || lex.tok == TNOTMATCH) {
		neg := lex.tok == TNOTMATCH;
		lex.next();
		if(lex.tok == TREGEX) {
			pat := lex.strval;
			re := compilere(pat);
			lex.next();
			left = ref Node.Match(left, re, pat, neg);
		} else {
			right := parsecompare();
			binop := TMATCH;
			if(neg)
				binop = TNOTMATCH;
			left = ref Node.Binary(binop, left, right);
		}
	}
	return left;
}

parsecompare(): ref Node
{
	left := parsepipe();
	case lex.tok {
	TGT =>
		if(inprint)
			return left;
		lex.next();
		return ref Node.Binary(TGT, left, parsepipe());
	TLT or TLE or TGE or TEQ or TNE =>
		op := lex.tok;
		lex.next();
		return ref Node.Binary(op, left, parsepipe());
	}
	return left;
}

# cmd | getline [var]
parsepipe(): ref Node
{
	left := parseconcat();
	while(lex.tok == TPIPE && lex.peektok() == TGETLINE) {
		lex.next();
		lex.next();
		var := getlinevar();
		left = ref Node.Getline(var, left, GCMD);
	}
	return left;
}

parseconcat(): ref Node
{
	left := parseadd();
	while(canconcatenate()) {
		right := parseadd();
		left = ref Node.Binary(TCONCAT, left, right);
	}
	return left;
}

canconcatenate(): int
{
	case lex.tok {
	TNUMBER or TSTRING or TIDENT or TDOLLAR or TREGEX or
	TLPAREN or TNOT or TINCR or TDECR or TMINUS or TPLUS or TGETLINE =>
		return 1;
	TIN =>
		return 0;
	}
	return 0;
}

parseadd(): ref Node
{
	left := parsemul();
	while(lex.tok == TPLUS || lex.tok == TMINUS) {
		op := lex.tok;
		lex.next();
		right := parsemul();
		left = ref Node.Binary(op, left, right);
	}
	return left;
}

parsemul(): ref Node
{
	left := parseunary();
	while(lex.tok == TSTAR || lex.tok == TSLASH || lex.tok == TPERCENT) {
		op := lex.tok;
		lex.next();
		right := parseunary();
		left = ref Node.Binary(op, left, right);
	}
	return left;
}

# unary ! - + bind less tightly than ^: -2^2 is -4
parseunary(): ref Node
{
	case lex.tok {
	TNOT =>
		lex.next();
		return ref Node.Unary(TNOT, parseunary(), 0);
	TMINUS =>
		lex.next();
		return ref Node.Unary(TMINUS, parseunary(), 0);
	TPLUS =>
		lex.next();
		return ref Node.Unary(TPLUS, parseunary(), 0);
	}
	return parsepower();
}

parsepower(): ref Node
{
	left := parseincdec();
	if(lex.tok == TCARET) {
		lex.next();
		# right-associative, and 2^-1 is a half
		right: ref Node;
		case lex.tok {
		TMINUS or TPLUS or TNOT =>
			right = parseunary();
		* =>
			right = parsepower();
		}
		left = ref Node.Binary(TCARET, left, right);
	}
	return left;
}

parseincdec(): ref Node
{
	case lex.tok {
	TINCR or TDECR =>
		op := lex.tok;
		lex.next();
		operand := parseincdec();
		if(!islvalue(operand))
			syntax();
		return ref Node.Unary(op, operand, 0);
	}
	left := parseprimary();
	if((lex.tok == TINCR || lex.tok == TDECR) && islvalue(left)) {
		op := lex.tok;
		lex.next();
		left = ref Node.Unary(op, left, 1);	# post=1
	}
	return left;
}

parseprimary(): ref Node
{
	case lex.tok {
	TNUMBER =>
		n := lex.numval;
		lex.next();
		return ref Node.Num(n);
	TSTRING =>
		s := lex.strval;
		lex.next();
		return ref Node.Str(s);
	TREGEX =>
		pat := lex.strval;
		re := compilere(pat);
		lex.next();
		# standalone regex means: $0 ~ /regex/
		return ref Node.Match(ref Node.Field(ref Node.Num(0.0)), re, pat, 0);
	TDOLLAR =>
		lex.next();
		e: ref Node;
		case lex.tok {
		TINCR or TDECR or TMINUS or TPLUS or TNOT =>
			e = parseunary();
		* =>
			e = parseprimary();
		}
		return ref Node.Field(e);
	TLPAREN =>
		lex.next();
		save := inprint;
		inprint = 0;
		l := parseexpr() :: nil;
		while(lex.tok == TCOMMA) {
			lex.next();
			optnl();
			l = parseexpr() :: l;
		}
		inprint = save;
		expect(TRPAREN);
		if(tl l == nil)
			return hd l;
		# (a, b): a subscript before in, or print's arguments
		if(lex.tok != TIN && !(inprint && (lex.tok == TGT || lex.tok == TAPPEND || lex.tok == TPIPE ||
		   lex.tok == TNEWLINE || lex.tok == TSEMICOLON || lex.tok == TRBRACE || lex.tok == TEOF)))
			syntax();
		return ref Node.Group(rev(l));
	TIDENT =>
		name := lex.strval;
		lex.next();
		if(lex.tok == TLPAREN)
			return parsecall(name);
		if(name == "length")	# length with no parentheses: of $0
			return ref Node.Call(name, nil);
		if(lex.tok == TLBRACKET)
			return ref Node.Index(name, parsesubscript());
		return ref Node.Ident(name);
	TGETLINE =>
		lex.next();
		var := getlinevar();
		if(lex.tok == TLT) {
			lex.next();
			return ref Node.Getline(var, parseprimary(), GFILE);
		}
		return ref Node.Getline(var, nil, GPLAIN);
	}
	syntax();
	return nil;
}

# the variable getline reads into, if it names one
getlinevar(): ref Node
{
	case lex.tok {
	TIDENT =>
		name := lex.strval;
		if(lex.peektok() == TLPAREN)
			return nil;
		lex.next();
		if(lex.tok == TLBRACKET)
			return ref Node.Index(name, parsesubscript());
		return ref Node.Ident(name);
	TDOLLAR =>
		lex.next();
		return ref Node.Field(parseprimary());
	}
	return nil;
}

parsecall(name: string): ref Node
{
	expect(TLPAREN);
	save := inprint;
	inprint = 0;
	args: list of ref Node;
	optnl();
	if(lex.tok != TRPAREN) {
		args = parseexpr() :: nil;
		while(lex.tok == TCOMMA) {
			lex.next();
			optnl();
			args = parseexpr() :: args;
		}
	}
	optnl();
	inprint = save;
	expect(TRPAREN);
	return ref Node.Call(name, rev(args));
}

# ========== Interpreter ==========

# a subscript: a Group's parts joined by SUBSEP
subscript(n: ref Node): string
{
	pick g := n {
	Group =>
		s := "";
		for(l := g.exprs; l != nil; l = tl l) {
			if(l != g.exprs)
				s += subsep_var;
			s += strval(eval(hd l));
		}
		return s;
	}
	return strval(eval(n));
}

eval(n: ref Node): ref Val
{
	if(n == nil)
		return uninit;

	pick p := n {
	Num =>
		return mknum(p.val);
	Str =>
		return mkstr(p.val);
	Regex =>
		if(regex->execute(p.re, getfield(0)) != nil)
			return mknum(1.0);
		return mknum(0.0);
	Ident =>
		return getvar(p.name);
	Field =>
		return mkstrnum(getfield(fieldnum(numval(eval(p.expr)))));
	Unary =>
		return evalunary(p.op, p.operand, p.post);
	Binary =>
		return evalbinary(p.op, p.left, p.right);
	Assign =>
		return evalassign(p.op, p.dst, p.src);
	In =>
		key := subscript(p.key);
		if(getarray(p.arr).get(key) != nil)
			return mknum(1.0);
		return mknum(0.0);
	Match =>
		matched := regex->execute(p.re, strval(eval(p.expr))) != nil;
		if(p.neg)
			matched = !matched;
		if(matched)
			return mknum(1.0);
		return mknum(0.0);
	Index =>
		a := getarray(p.arr);
		key := subscript(p.idx);
		v := a.get(key);
		if(v == nil) {
			# a reference makes the element
			v = uninit;
			a.set(key, v);
		}
		return v;
	Call =>
		return evalcall(p.name, p.args);
	Print =>
		evalprint(p.args, p.dst, p.append, p.format);
		return uninit;
	If =>
		if(boolval(eval(p.cond)))
			exec(p.tbody);
		else if(p.fbody != nil)
			exec(p.fbody);
		return uninit;
	While =>
		# "break" is caught by the outer handler of each loop: a Limbo
		# break inside an exception handler leaves only the handler, so
		# catching it in the inner one would act like continue.
		{
			for(;;) {
				if(!boolval(eval(p.cond)))
					break;
				{
					exec(p.body);
				} exception e {
				"continue" =>
					continue;
				"*" =>
					raise e;
				}
			}
		} exception e2 {
		"break" =>
			;
		"*" =>
			raise e2;
		}
		return uninit;
	DoWhile =>
		{
			for(;;) {
				{
					exec(p.body);
				} exception e {
				"continue" =>
					;
				"*" =>
					raise e;
				}
				if(!boolval(eval(p.cond)))
					break;
			}
		} exception e2 {
		"break" =>
			;
		"*" =>
			raise e2;
		}
		return uninit;
	For =>
		if(p.init != nil)
			eval(p.init);
		{
			for(;;) {
				if(p.cond != nil && !boolval(eval(p.cond)))
					break;
				{
					exec(p.body);
				} exception e {
				"continue" =>
					;
				"*" =>
					raise e;
				}
				if(p.incr != nil)
					eval(p.incr);
			}
		} exception e2 {
		"break" =>
			;
		"*" =>
			raise e2;
		}
		return uninit;
	ForIn =>
		a := getarray(p.arr);
		kl := a.keys();
		{
			for(; kl != nil; kl = tl kl) {
				# an element deleted in the loop is not visited
				if(a.get(hd kl) == nil)
					continue;
				setvar(p.var, mkstrnum(hd kl));
				{
					exec(p.body);
				} exception e {
				"continue" =>
					continue;
				"*" =>
					raise e;
				}
			}
		} exception e2 {
		"break" =>
			;
		"*" =>
			raise e2;
		}
		return uninit;
	Block =>
		for(sl := p.stmts; sl != nil; sl = tl sl)
			eval(hd sl);
		return uninit;
	Return =>
		if(calldepth == 0)
			fatal("return not in a function");
		retval = uninit;
		if(p.val != nil)
			retval = eval(p.val);
		raise "return";
	Delete =>
		if(p.idx != nil)
			getarray(p.arr).del(subscript(p.idx));
		else {
			a := getarray(p.arr);
			a.tab = array[16] of list of (string, ref Val);
			a.n = 0;
		}
		return uninit;
	Break =>
		raise "break";	# handled by loop constructs
	Continue =>
		raise "continue";
	Next =>
		raise "next";
	Nextfile =>
		raise "nextfile";
	Exit =>
		if(p.val != nil)
			exitcode = int numval(eval(p.val));
		raise "exit";
	Getline =>
		return evalgetline(p.var, p.src, p.kind);
	Cond =>
		if(boolval(eval(p.cond)))
			return eval(p.texpr);
		return eval(p.fexpr);
	Group =>
		syntax();
	}
	return uninit;
}

exec(n: ref Node)
{
	eval(n);
}

evalunary(op: int, operand: ref Node, post: int): ref Val
{
	case op {
	TNOT =>
		if(boolval(eval(operand)))
			return mknum(0.0);
		return mknum(1.0);
	TMINUS =>
		return mknum(-numval(eval(operand)));
	TPLUS =>
		return mknum(numval(eval(operand)));
	TINCR or TDECR =>
		v := numval(eval(operand));
		newv: real;
		if(op == TINCR)
			newv = v + 1.0;
		else
			newv = v - 1.0;
		assignto(operand, mknum(newv));
		if(post)
			return mknum(v);
		return mknum(newv);
	}
	return uninit;
}

arith(op: int, l, r: real): real
{
	case op {
	TPLUS or TADDASSIGN =>
		return l + r;
	TMINUS or TSUBASSIGN =>
		return l - r;
	TSTAR or TMULASSIGN =>
		return l * r;
	TSLASH or TDIVASSIGN =>
		if(r == 0.0)
			fatal("division by zero");
		return l / r;
	TPERCENT or TMODASSIGN =>
		if(r == 0.0)
			fatal("division by zero in %");
		return math->fmod(l, r);
	TCARET or TPOWASSIGN =>
		return ipow(l, r);
	}
	return 0.0;
}

# x^y, exactly by multiplication for whole exponents as awk does
ipow(x, y: real): real
{
	if(y == math->floor(y) && math->fabs(y) < 1024.0) {
		n := int y;
		neg := n < 0;
		if(neg)
			n = -n;
		r := 1.0;
		for(; n > 0; n >>= 1) {
			if(n & 1)
				r *= x;
			x *= x;
		}
		if(neg)
			return 1.0 / r;
		return r;
	}
	return math->pow(x, y);
}

evalbinary(op: int, left, right: ref Node): ref Val
{
	case op {
	TPLUS or TMINUS or TSTAR or TSLASH or TPERCENT or TCARET =>
		l := numval(eval(left));
		return mknum(arith(op, l, numval(eval(right))));
	TCONCAT =>
		l := strval(eval(left));
		return mkstr(l + strval(eval(right)));
	TLT =>
		return truth(cmpvals(eval(left), eval(right)) < 0);
	TLE =>
		return truth(cmpvals(eval(left), eval(right)) <= 0);
	TGT =>
		return truth(cmpvals(eval(left), eval(right)) > 0);
	TGE =>
		return truth(cmpvals(eval(left), eval(right)) >= 0);
	TEQ =>
		return truth(cmpvals(eval(left), eval(right)) == 0);
	TNE =>
		return truth(cmpvals(eval(left), eval(right)) != 0);
	TOR =>
		return truth(boolval(eval(left)) || boolval(eval(right)));
	TAND =>
		return truth(boolval(eval(left)) && boolval(eval(right)));
	TMATCH or TNOTMATCH =>
		s := strval(eval(left));
		re := compilere(strval(eval(right)));
		m := regex->execute(re, s) != nil;
		return truth(m == (op == TMATCH));
	}
	return uninit;
}

truth(b: int): ref Val
{
	if(b)
		return mknum(1.0);
	return mknum(0.0);
}

# numbers compare as numbers, anything else as strings
cmpvals(lv, rv: ref Val): int
{
	if((lv.flags & VNUM) && (rv.flags & VNUM)) {
		if(lv.num < rv.num)
			return -1;
		if(lv.num > rv.num)
			return 1;
		return 0;
	}
	ls := strval(lv);
	rs := strval(rv);
	if(ls < rs)
		return -1;
	if(ls > rs)
		return 1;
	return 0;
}

evalassign(op: int, dst, src: ref Node): ref Val
{
	sv := eval(src);
	if(op == TASSIGN) {
		# a copy: the value, never the variable
		assignto(dst, sv);
		return sv;
	}
	nv := mknum(arith(op, numval(eval(dst)), numval(sv)));
	assignto(dst, nv);
	return nv;
}

assignto(dst: ref Node, v: ref Val)
{
	pick d := dst {
	Ident =>
		setvar(d.name, v);
	Field =>
		setfield(fieldnum(numval(eval(d.expr))), strval(v));
	Index =>
		a := getarray(d.arr);
		a.set(subscript(d.idx), v);
	* =>
		fatal("invalid assignment target");
	}
}

# ========== Functions ==========

findfunc(name: string): ref Func
{
	for(fl := funcs; fl != nil; fl = tl fl)
		if((hd fl).name == name)
			return hd fl;
	return nil;
}

calldepth := 0;

calluserfunc(f: ref Func, args: list of ref Node): ref Val
{
	# the arguments are evaluated in the caller's frame: an array, or
	# a variable not yet used as anything, is passed by reference
	nf: list of ref Sym;
	avals := args;
	for(params := f.params; params != nil; params = tl params) {
		s := ref Sym(hd params, uninit, nil, nil);
		if(avals != nil) {
			a := hd avals;
			avals = tl avals;
			byref := 0;
			pick id := a {
			Ident =>
				if(isparam(id.name) || !isspecial(id.name)) {
					cs := lookup(id.name);
					rs := resolve(cs);
					if(rs.arr != nil) {
						s.alias = rs;
						byref = 1;
					} else if(cs.val == uninit) {
						s.alias = cs;
						byref = 1;
					}
				}
			}
			if(!byref)
				s.val = eval(a);
		}
		nf = s :: nf;
	}
	if(avals != nil)
		fatal(sys->sprint("function %s called with %d args, takes only %d",
			f.name, len args, len f.params));

	if(++calldepth > 10000)
		fatal("function call nesting too deep");
	saved := frame;
	frame = nf;
	rv := uninit;
	{
		eval(f.body);
	} exception e {
	"return" =>
		rv = retval;
	"*" =>
		frame = saved;
		calldepth--;
		raise e;
	}
	frame = saved;
	calldepth--;
	return rv;
}

# ========== Built-in functions ==========

nargs(name: string, args: list of ref Node, min, max: int)
{
	n := len args;
	if(n < min || n > max)
		fatal(sys->sprint("%s takes %d to %d arguments, not %d", name, min, max, n));
}

# x truncated toward zero
trunc(x: real): real
{
	if(x < 0.0)
		return -math->floor(-x);
	return math->floor(x);
}

evalcall(name: string, args: list of ref Node): ref Val
{
	f := findfunc(name);
	if(f != nil)
		return calluserfunc(f, args);

	case name {
	"length" =>
		nargs(name, args, 0, 1);
		if(args == nil)
			return mknum(real len getfield(0));
		return mknum(real len strval(eval(hd args)));
	"substr" =>
		nargs(name, args, 2, 3);
		return builtin_substr(args);
	"index" =>
		nargs(name, args, 2, 2);
		return builtin_index(args);
	"split" =>
		nargs(name, args, 2, 3);
		return builtin_split(args);
	"sub" =>
		nargs(name, args, 2, 3);
		return builtin_sub(args, 0);
	"gsub" =>
		nargs(name, args, 2, 3);
		return builtin_sub(args, 1);
	"match" =>
		nargs(name, args, 2, 2);
		return builtin_match(args);
	"sprintf" =>
		if(args == nil)
			fatal("sprintf takes at least a format");
		fmt := strval(eval(hd args));
		return mkstr(dosprintf(fmt, tl args));
	"tolower" =>
		nargs(name, args, 1, 1);
		return mkstr(str->tolower(strval(eval(hd args))));
	"toupper" =>
		nargs(name, args, 1, 1);
		return mkstr(str->toupper(strval(eval(hd args))));
	"sin" =>
		nargs(name, args, 1, 1);
		return mknum(math->sin(numval(eval(hd args))));
	"cos" =>
		nargs(name, args, 1, 1);
		return mknum(math->cos(numval(eval(hd args))));
	"atan2" =>
		nargs(name, args, 2, 2);
		y := numval(eval(hd args));
		return mknum(math->atan2(y, numval(eval(hd tl args))));
	"exp" =>
		nargs(name, args, 1, 1);
		return mknum(math->exp(numval(eval(hd args))));
	"log" =>
		nargs(name, args, 1, 1);
		return mknum(math->log(numval(eval(hd args))));
	"sqrt" =>
		nargs(name, args, 1, 1);
		return mknum(math->sqrt(numval(eval(hd args))));
	"int" =>
		nargs(name, args, 1, 1);
		# a whole number: 0, not -0, for int(-0.4) (INFR-40)
		r := trunc(numval(eval(hd args)));
		if(r == 0.0)
			r = 0.0;
		return mknum(r);
	"rand" =>
		nargs(name, args, 0, 0);
		return mknum(real randmod->rand(16r7FFFFFFF) / real 16r7FFFFFFF);
	"srand" =>
		nargs(name, args, 0, 1);
		oldseed := randseed;
		if(args != nil)
			randseed = int numval(eval(hd args));
		else
			randseed = sys->millisec();
		randmod->init(randseed);
		return mknum(real oldseed);
	"system" =>
		nargs(name, args, 1, 1);
		if(safe)
			fatal("system not allowed in safe mode");
		cmd := strval(eval(hd args));
		flushall();
		# sh with no command would read commands from the terminal
		(nw, nil) := sys->tokenize(cmd, " \t\n");
		if(nw == 0)
			return mknum(0.0);
		pid := runcmd(cmd, nil, nil);
		if(waitfor(pid) != nil)
			return mknum(1.0);
		return mknum(0.0);
	"close" =>
		nargs(name, args, 1, 1);
		return mknum(real closestream(strval(eval(hd args))));
	"fflush" =>
		nargs(name, args, 0, 1);
		if(args == nil)
			bout.flush();
		else {
			fname := strval(eval(hd args));
			for(o := outs; o != nil; o = tl o)
				if((hd o).name == fname)
					(hd o).b.flush();
		}
		return mknum(0.0);
	* =>
		fatal(sys->sprint("calling undefined function %s", name));
	}
	return uninit;
}

builtin_substr(args: list of ref Node): ref Val
{
	s := strval(eval(hd args));
	args = tl args;
	# the start and length are truncated, as Kernighan's awk does;
	# the part of the string they cover is what is given
	m := trunc(numval(eval(hd args)));
	args = tl args;
	end := real len s + 1.0;
	if(args != nil) {
		n := trunc(numval(eval(hd args)));
		if(m + n < end)
			end = m + n;
	}
	if(m < 1.0)
		m = 1.0;
	if(end <= m)
		return mkstr("");
	return mkstr(s[int m - 1:int end - 1]);
}

builtin_index(args: list of ref Node): ref Val
{
	s := strval(eval(hd args));
	t := strval(eval(hd tl args));
	if(len t == 0)
		return mknum(0.0);
	for(i := 0; i <= len s - len t; i++)
		if(s[i:i+len t] == t)
			return mknum(real(i + 1));
	return mknum(0.0);
}

# A function argument as a regular expression: a literal /re/ is parsed
# as $0 ~ /re/, which is not what split, sub, gsub and match want.
extractregex(n: ref Node): Regex->Re
{
	pick p := n {
	Match =>
		pick f := p.expr {
		Field =>
			pick z := f.expr {
			Num =>
				if(z.val == 0.0 && !p.neg)
					return p.re;
			}
		}
	Regex =>
		return p.re;
	}
	return compilere(strval(eval(n)));
}

# the array an argument names
arrayarg(who: string, n: ref Node): ref Assoc
{
	pick an := n {
	Ident =>
		return getarray(an.name);
	}
	fatal(who + ": the argument must be an array name");
	return nil;
}

builtin_split(args: list of ref Node): ref Val
{
	s := strval(eval(hd args));
	a := arrayarg("split", hd tl args);
	args = tl tl args;

	sep := fs_var;
	re: Regex->Re;
	if(args != nil) {
		pick p := hd args {
		Match =>
			re = extractregex(hd args);
		Regex =>
			re = extractregex(hd args);
		* =>
			sep = strval(eval(hd args));
		}
	}

	# empty the array
	a.tab = array[16] of list of (string, ref Val);
	a.n = 0;

	count := 0;
	if(re == nil && sep == " ") {
		(nil, fl) := sys->tokenize(s, " \t\n");
		for(; fl != nil; fl = tl fl)
			a.set(string ++count, mkstrnum(hd fl));
	} else if(re == nil && sep == "") {
		# each character an element
		for(i := 0; i < len s; i++)
			a.set(string ++count, mkstrnum(s[i:i+1]));
	} else if(s == "") {
		;
	} else if(re == nil && len sep == 1 && sep != "\\") {
		start := 0;
		for(i := 0; i <= len s; i++)
			if(i == len s || s[i] == sep[0]) {
				a.set(string ++count, mkstrnum(s[start:i]));
				start = i + 1;
			}
	} else {
		if(re == nil)
			re = compilere(sep);
		pos := 0;
		for(;;) {
			m := regex->executese(re, s, (pos, len s), pos == 0, 1);
			if(m != nil && m[0].t0 == m[0].t1)
				m = nil;	# an empty match separates nothing
			if(m == nil) {
				a.set(string ++count, mkstrnum(s[pos:]));
				break;
			}
			(ms, me) := m[0];
			a.set(string ++count, mkstrnum(s[pos:ms]));
			pos = me;
		}
	}
	return mknum(real count);
}

builtin_sub(args: list of ref Node, global: int): ref Val
{
	re := extractregex(hd args);
	repl := strval(eval(hd tl args));

	target: ref Node;
	if(tl tl args != nil)
		target = hd tl tl args;
	else
		target = ref Node.Field(ref Node.Num(0.0));
	if(!islvalue(target))
		fatal("sub and gsub change a variable, a field or an element");

	s := strval(eval(target));
	nsubs := 0;
	result := "";
	pos := 0;
	lastend := -1;	# where the last non-empty match ended
	while(pos <= len s) {
		m := regex->executese(re, s, (pos, len s), pos == 0, 1);
		if(m == nil)
			break;
		(ms, me) := m[0];
		if(ms == me && ms == lastend) {
			# no empty match just after a match
			if(ms >= len s)
				break;
			result[len result] = s[ms];
			pos = ms + 1;
			continue;
		}
		result += s[pos:ms];
		# & is the matched text, \& a literal &, \\ a backslash
		for(i := 0; i < len repl; i++) {
			if(repl[i] == '\\' && i+1 < len repl && (repl[i+1] == '&' || repl[i+1] == '\\')) {
				i++;
				result[len result] = repl[i];
			} else if(repl[i] == '&')
				result += s[ms:me];
			else
				result[len result] = repl[i];
		}
		nsubs++;
		if(ms == me) {
			if(ms < len s)
				result[len result] = s[ms];
			pos = ms + 1;
		} else {
			pos = me;
			lastend = me;
		}
		if(!global)
			break;
	}
	if(pos < len s)
		result += s[pos:];

	if(nsubs > 0)
		assignto(target, mkstr(result));
	return mknum(real nsubs);
}

builtin_match(args: list of ref Node): ref Val
{
	s := strval(eval(hd args));
	re := extractregex(hd tl args);
	m := regex->execute(re, s);
	if(m == nil) {
		rstart_var = 0;
		rlength_var = -1;
		return mknum(0.0);
	}
	(ms, me) := m[0];
	rstart_var = ms + 1;
	rlength_var = me - ms;
	return mknum(real rstart_var);
}

#
# printf/sprintf formatting
#
# Limbo's sys->sprint requires its first arg to be a compile-time
# constant string for type-checking variadic args. awk's printf/sprintf
# is the opposite — the format string is user-supplied at runtime and
# decomposed per-conversion. So instead of forwarding the runtime
# fmtspec into sys->sprint, we parse it once into typed flags/width/
# precision/conv locals and format each value using constant-format
# sys->sprint calls plus manual post-processing for awk-style padding,
# sign handling, and uppercase conversions.
#
# See INFR-23 for the original report and design notes.
#

FLG_MINUS: con 1<<0;	# '-'
FLG_PLUS:  con 1<<1;	# '+'
FLG_SPACE: con 1<<2;	# ' '
FLG_HASH:  con 1<<3;	# '#'
FLG_ZERO:  con 1<<4;	# '0'

# Repeat a 7-bit ASCII char `count` times. Caller passes ' ' or '0' only.
strrep(ch: int, count: int): string
{
	if(count <= 0)
		return "";
	s := "";
	for(i := 0; i < count; i++)
		s[len s] = ch;
	return s;
}

# Parse a format spec starting at fmt[start] (assumed to begin with '%')
# into flags, width, precision, conv. Consumes `*` width/precision args
# from the supplied list. Returns the remaining args, the typed values,
# and the index after the conv char.
# conv == 0 means parsing reached the end of fmt without a conv letter.
parseformat(fmt: string, start: int, args: list of ref Node)
	: (int, int, int, int, int, list of ref Node)
{
	i := start;
	flags := 0;
	width := 0;
	precision := -1;

	if(i >= len fmt || fmt[i] != '%')
		return (flags, width, precision, 0, i, args);
	i++;

	# Flags. POSIX allows repeats and arbitrary order; loop until a
	# non-flag char.
	isflag := 1;
	while(i < len fmt && isflag) {
		case fmt[i] {
		'-' => flags |= FLG_MINUS; i++;
		'+' => flags |= FLG_PLUS;  i++;
		' ' => flags |= FLG_SPACE; i++;
		'#' => flags |= FLG_HASH;  i++;
		'0' => flags |= FLG_ZERO;  i++;
		*   => isflag = 0;
		}
	}

	# Width
	if(i < len fmt && fmt[i] == '*') {
		i++;
		if(args != nil) {
			width = int numval(eval(hd args));
			args = tl args;
		}
		if(width < 0) {
			flags |= FLG_MINUS;
			width = -width;
		}
	} else {
		while(i < len fmt && isdigit(fmt[i])) {
			width = width * 10 + (fmt[i] - '0');
			i++;
		}
	}

	# Precision
	if(i < len fmt && fmt[i] == '.') {
		i++;
		precision = 0;
		if(i < len fmt && fmt[i] == '*') {
			i++;
			if(args != nil) {
				precision = int numval(eval(hd args));
				args = tl args;
			}
			if(precision < 0)
				precision = -1;
		} else {
			while(i < len fmt && isdigit(fmt[i])) {
				precision = precision * 10 + (fmt[i] - '0');
				i++;
			}
		}
	}

	conv := 0;
	if(i < len fmt) {
		conv = fmt[i];
		i++;
	}
	return (flags, width, precision, conv, i, args);
}

# Apply parsed flags/width/precision to a value of the appropriate
# type for `conv`. sval is used for %s; ival for %d/i/o/x/X; fval for
# %f/e/E/g/G. Returns "" for unrecognised conv.
fmtval(flags, width, precision, conv: int, sval: string, ival: big, fval: real): string
{
	s := "";

	case conv {
	'd' or 'i' =>
		s = sys->sprint("%bd", ival);
		negative := 0;
		if(len s > 0 && s[0] == '-') {
			negative = 1;
			s = s[1:];
		}
		# Precision = minimum number of digits (zero-extends).
		# Per POSIX, precision 0 with value 0 yields no digits.
		if(precision >= 0) {
			if(precision == 0 && ival == big 0)
				s = "";
			else if(len s < precision)
				s = strrep('0', precision - len s) + s;
		}
		# Sign prefix
		if(negative)
			s = "-" + s;
		else if(flags & FLG_PLUS)
			s = "+" + s;
		else if(flags & FLG_SPACE)
			s = " " + s;
	'o' =>
		s = sys->sprint("%bo", ival);
		if(precision >= 0 && len s < precision)
			s = strrep('0', precision - len s) + s;
		if((flags & FLG_HASH) && (len s == 0 || s[0] != '0'))
			s = "0" + s;
	'x' =>
		s = sys->sprint("%bx", ival);
		if(precision >= 0 && len s < precision)
			s = strrep('0', precision - len s) + s;
		if((flags & FLG_HASH) && ival != big 0)
			s = "0x" + s;
	'X' =>
		s = str->toupper(sys->sprint("%bx", ival));
		if(precision >= 0 && len s < precision)
			s = strrep('0', precision - len s) + s;
		if((flags & FLG_HASH) && ival != big 0)
			s = "0X" + s;
	'f' =>
		if(precision >= 0)
			s = sys->sprint("%.*f", precision, fval);
		else
			s = sys->sprint("%f", fval);
		if(len s > 0 && s[0] != '-') {
			if(flags & FLG_PLUS)
				s = "+" + s;
			else if(flags & FLG_SPACE)
				s = " " + s;
		}
	'e' =>
		if(precision >= 0)
			s = sys->sprint("%.*e", precision, fval);
		else
			s = sys->sprint("%e", fval);
		if(len s > 0 && s[0] != '-') {
			if(flags & FLG_PLUS)
				s = "+" + s;
			else if(flags & FLG_SPACE)
				s = " " + s;
		}
	'E' =>
		if(precision >= 0)
			s = sys->sprint("%.*e", precision, fval);
		else
			s = sys->sprint("%e", fval);
		s = str->toupper(s);
		if(len s > 0 && s[0] != '-') {
			if(flags & FLG_PLUS)
				s = "+" + s;
			else if(flags & FLG_SPACE)
				s = " " + s;
		}
	'g' =>
		if(precision >= 0)
			s = sys->sprint("%.*g", precision, fval);
		else
			s = sys->sprint("%g", fval);
		if(len s > 0 && s[0] != '-') {
			if(flags & FLG_PLUS)
				s = "+" + s;
			else if(flags & FLG_SPACE)
				s = " " + s;
		}
	'G' =>
		if(precision >= 0)
			s = sys->sprint("%.*g", precision, fval);
		else
			s = sys->sprint("%g", fval);
		s = str->toupper(s);
		if(len s > 0 && s[0] != '-') {
			if(flags & FLG_PLUS)
				s = "+" + s;
			else if(flags & FLG_SPACE)
				s = " " + s;
		}
	's' or 'c' =>
		s = sval;
		# Precision truncates the string.
		if(precision >= 0 && precision < len s)
			s = s[0:precision];
	* =>
		return "";
	}

	# Width: pad to at least `width` characters.
	if(width > len s) {
		pad := width - len s;
		# Zero-pad applies only to numerics, only without '-', and is
		# suppressed for integer conversions when an explicit
		# precision is given (per POSIX).
		usezero := (flags & FLG_ZERO) != 0
			&& (flags & FLG_MINUS) == 0
			&& conv != 's' && conv != 'c'
			&& !(precision >= 0 &&
				(conv == 'd' || conv == 'i' || conv == 'o'
				 || conv == 'x' || conv == 'X'));
		if(flags & FLG_MINUS) {
			s = s + strrep(' ', pad);
		} else if(usezero) {
			# Keep the sign / 0x / 0X prefix at the front.
			pfx := 0;
			if(len s > 0 && (s[0] == '-' || s[0] == '+' || s[0] == ' '))
				pfx = 1;
			else if(len s >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X'))
				pfx = 2;
			s = s[0:pfx] + strrep('0', pad) + s[pfx:];
		} else {
			s = strrep(' ', pad) + s;
		}
	}

	return s;
}

# a real as a printf integer: truncated, and held to a big's range
tobig(x: real): big
{
	if(x != x)
		return big 0;
	if(x >= 9.2e18)
		return big 16r7FFFFFFFFFFFFFFF;
	if(x <= -9.2e18)
		return -big 16r7FFFFFFFFFFFFFFF;
	return big trunc(x);
}

dosprintf(fmt: string, args: list of ref Node): string
{
	result := "";
	i := 0;
	while(i < len fmt) {
		if(fmt[i] != '%') {
			result[len result] = fmt[i++];
			continue;
		}
		if(i+1 < len fmt && fmt[i+1] == '%') {
			result += "%";
			i += 2;
			continue;
		}
		fmtstart := i;
		(flags, width, precision, conv, ni, nargs) := parseformat(fmt, i, args);
		i = ni;
		args = nargs;
		case conv {
		'd' or 'i' or 'o' or 'x' or 'X' or 'u' or 'f' or 'e' or 'E' or 'g' or 'G' or 's' or 'c' =>
			;
		* =>
			# not a conversion: as it stands
			result += fmt[fmtstart:i];
			continue;
		}
		if(args == nil)
			fatal("not enough args in printf(" + fmt + ")");
		v := eval(hd args);
		args = tl args;

		case conv {
		'd' or 'i' or 'u' =>
			result += fmtval(flags, width, precision, 'd', "", tobig(numval(v)), 0.0);
		'o' or 'x' or 'X' =>
			result += fmtval(flags, width, precision, conv, "", tobig(numval(v)), 0.0);
		'f' or 'e' or 'E' or 'g' or 'G' =>
			result += fmtval(flags, width, precision, conv, "", big 0, numval(v));
		's' =>
			result += fmtval(flags, width, precision, conv, strval(v), big 0, 0.0);
		'c' =>
			# a number is the character of that code; a string, its first
			c := "";
			if(v.flags & VNUM) {
				n := int numval(v);
				if(n != 0)
					c[0] = n;
			} else if(len strval(v) > 0)
				c = strval(v)[0:1];
			result += fmtval(flags, width, -1, 'c', c, big 0, 0.0);
		}
	}
	return result;
}

# ========== Print and I/O ==========

evalprint(args: list of ref Node, dst: ref Node, append: int, format: int)
{
	out := "";
	if(format)
		out = dosprintf(strval(eval(hd args)), tl args);
	else {
		if(args == nil)
			out = getfield(0);
		for(al := args; al != nil; al = tl al) {
			if(al != args)
				out += ofs_var;
			out += outstr(eval(hd al));
		}
		out += ors_var;
	}

	if(dst == nil) {
		bout.puts(out);
		return;
	}
	b := outstream(strval(eval(dst)), append);
	b.puts(out);
	if(b == berr)
		berr.flush();
}

# the stream print writes to for a name: a file made empty (kind 0) or
# appended to (1), or a command's input (2)
outstream(name: string, kind: int): ref Iobuf
{
	for(ol := outs; ol != nil; ol = tl ol)
		if((hd ol).name == name)
			return (hd ol).b;
	case name {
	"-" or "/dev/stdout" =>
		return bout;
	"/dev/stderr" =>
		return berr;
	"" =>
		fatal("null file name in print or getline");
	}
	pid := 0;
	fd: ref Sys->FD;
	if(kind == 2) {
		if(safe)
			fatal("pipe output not allowed in safe mode");
		p := array[2] of ref Sys->FD;
		if(sys->pipe(p) < 0)
			fatal(sys->sprint("can't make a pipe: %r"));
		flushall();
		pid = runcmd(name, p[0], nil);
		p[0] = nil;
		fd = p[1];
	} else {
		if(safe)
			fatal("file output not allowed in safe mode");
		if(kind == 1) {
			fd = sys->open(name, Sys->OWRITE);
			if(fd != nil)
				sys->seek(fd, big 0, Sys->SEEKEND);
		}
		if(fd == nil)
			fd = sys->create(name, Sys->OWRITE, 8r666);
		if(fd == nil)
			fatal(sys->sprint("can't redirect to %s: %r", name));
	}
	b := bufio->fopen(fd, Bufio->OWRITE);
	outs = ref Stream(name, b, pid, 0) :: outs;
	return b;
}

stdinb: ref Iobuf;

stdin(): ref Iobuf
{
	if(stdinb == nil)
		stdinb = bufio->fopen(sys->fildes(0), Bufio->OREAD);
	return stdinb;
}

# the stream getline reads from a file or (cmd set) a command's output
instream(name: string, cmd: int): ref Iobuf
{
	for(il := ins; il != nil; il = tl il)
		if((hd il).name == name)
			return (hd il).b;
	if(safe) {
		if(cmd)
			fatal("pipe input not allowed in safe mode");
		fatal("getline from a file not allowed in safe mode");
	}
	if(name == "")
		fatal("null file name in print or getline");
	b: ref Iobuf;
	pid := 0;
	if(cmd) {
		p := array[2] of ref Sys->FD;
		if(sys->pipe(p) < 0)
			fatal(sys->sprint("can't make a pipe: %r"));
		flushall();
		pid = runcmd(name, nil, p[1]);
		p[1] = nil;
		b = bufio->fopen(p[0], Bufio->OREAD);
	} else if(name == "-" || name == "/dev/stdin")
		b = stdin();
	else
		b = bufio->open(name, Bufio->OREAD);
	if(b == nil)
		return nil;
	ins = ref Stream(name, b, pid, 0) :: ins;
	return b;
}

# close a stream by name: 0, or 1 for a command that failed; -1 if none
closestream(name: string): int
{
	r := -1;
	nl: list of ref Stream;
	for(ol := outs; ol != nil; ol = tl ol) {
		s := hd ol;
		if(s.name != name) {
			nl = s :: nl;
			continue;
		}
		s.b.close();
		s.b = nil;
		r = 0;
		if(s.pid != 0 && waitfor(s.pid) != nil)
			r = 1;
	}
	outs = nl;
	nl = nil;
	for(ol = ins; ol != nil; ol = tl ol) {
		s := hd ol;
		if(s.name != name) {
			nl = s :: nl;
			continue;
		}
		if(s.b != stdinb)
			s.b.close();
		s.b = nil;
		r = 0;
		if(s.pid != 0 && waitfor(s.pid) != nil)
			r = 1;
	}
	ins = nl;
	return r;
}

flushall()
{
	bout.flush();
	berr.flush();
	for(ol := outs; ol != nil; ol = tl ol)
		(hd ol).b.flush();
}

# at the end: everything written out, commands written to waited for
closeall()
{
	bout.flush();
	berr.flush();
	for(; outs != nil; outs = tl outs) {
		s := hd outs;
		s.b.close();
		s.b = nil;
		if(s.pid != 0)
			waitfor(s.pid);
	}
	ins = nil;
}

# ========== Commands ==========

# run cmd with sh(1), its standard input and output given or awk's own
runcmd(cmd: string, in, out: ref Sys->FD): int
{
	if(waitfd == nil) {
		waitfd = sys->open("#p/"+string sys->pctl(0, nil)+"/wait", Sys->OREAD);
		if(waitfd == nil)
			fatal(sys->sprint("can't open wait file: %r"));
	}
	pidc := chan of int;
	spawn cmdproc(cmd, in, out, pidc);
	return <-pidc;
}

cmdproc(cmd: string, in, out: ref Sys->FD, pidc: chan of int)
{
	sys->pctl(Sys->FORKFD, nil);
	if(in != nil)
		sys->dup(in.fd, 0);
	if(out != nil)
		sys->dup(out.fd, 1);
	(in, out) = (nil, nil);
	# only the three: a pipe's other end held here would never close
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	pidc <-= sys->pctl(0, nil);
	sh := load Command "/dis/sh.dis";
	if(sh == nil) {
		sys->fprint(sys->fildes(2), "awk: can't load /dis/sh.dis: %r\n");
		raise "fail:no sh";
	}
	sh->init(nil, "sh" :: "-c" :: cmd :: nil);
}

# the exit status of a command: nil if it succeeded
waitfor(pid: int): string
{
	nw: list of (int, string);
	found := 0;
	st := "";
	for(w := waited; w != nil; w = tl w)
		if(!found && (hd w).t0 == pid)
			(found, st) = (1, (hd w).t1);
		else
			nw = hd w :: nw;
	waited = nw;
	buf := array[Sys->WAITLEN] of byte;
	while(!found) {
		n := sys->read(waitfd, buf, len buf);
		if(n <= 0)
			return "no wait";
		r := string buf[0:n];
		# pid "module":status
		i := 0;
		for(; i < len r && r[i] != ':'; i++)
			if(r[i] == '"')
				for(i++; i < len r && r[i] != '"'; i++)
					;
		s := "";
		if(i < len r)
			s = r[i+1:];
		if(int r == pid)
			(found, st) = (1, s);
		else
			waited = (int r, s) :: waited;
	}
	if(st == "")
		return nil;
	return st;
}

# ========== Input ==========

# the next record from b, as RS divides it
readrecord(b: ref Iobuf): (string, int)
{
	if(rs_var == "\n") {
		l := b.gets('\n');
		if(l == nil)
			return (nil, 0);
		if(l[len l - 1] == '\n')
			l = l[0:len l - 1];
		return (l, 1);
	}
	if(rs_var == "") {
		# paragraphs: one or more empty lines between records
		c: int;
		while((c = b.getc()) == '\n')
			;
		if(c == Bufio->EOF)
			return (nil, 0);
		b.ungetc();
		rec := "";
		while((l := b.gets('\n')) != nil) {
			if(l == "\n")
				break;
			if(l[len l - 1] == '\n')
				l = l[0:len l - 1];
			if(rec != "")
				rec += "\n";
			rec += l;
		}
		return (rec, 1);
	}
	l := b.gets(rs_var[0]);
	if(l == nil)
		return (nil, 0);
	if(l[len l - 1] == rs_var[0])
		l = l[0:len l - 1];
	return (l, 1);
}

curin: ref Iobuf;
argi := 1;
usedfile := 0;

globalsym(name: string): ref Sym
{
	saved := frame;
	frame = nil;
	s := lookup(name);
	frame = saved;
	return s;
}

# the next record of the input: the files of ARGV in turn, or standard input
nextrecord(): (string, int)
{
	for(;;) {
		if(curin == nil && !nextfile())
			return (nil, 0);
		(rec, ok) := readrecord(curin);
		if(ok)
			return (rec, 1);
		curin = nil;
	}
}

nextfile(): int
{
	argc := int numval(globalsym("ARGC").val);
	argv := globalsym("ARGV").arr;
	while(argv != nil && argi < argc) {
		v := argv.get(string argi++);
		if(v == nil || strval(v) == "")
			continue;
		a := strval(v);
		if(isassign(a)) {
			doassign(a);
			continue;
		}
		usedfile = 1;
		if(a == "-" || a == "/dev/stdin")
			curin = stdin();
		else
			curin = bufio->open(a, Bufio->OREAD);
		if(curin == nil)
			fatal(sys->sprint("can't open file %s: %r", a));
		filename_var = a;
		fnr_var = 0;
		return 1;
	}
	if(usedfile)
		return 0;
	usedfile = 1;
	curin = stdin();
	fnr_var = 0;
	return 1;
}

# var=value, as an operand or after -v
isassign(a: string): int
{
	if(a == "" || !isalpha(a[0]))
		return 0;
	for(i := 1; i < len a; i++) {
		if(a[i] == '=')
			return 1;
		if(!isalnum(a[i]))
			return 0;
	}
	return 0;
}

doassign(a: string)
{
	(name, v) := str->splitl(a, "=");
	setvar(name, mkstrnum(unescape(v[1:])));
}

# the escapes of a string constant, for values from the command line
unescape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] != '\\' || i+1 == len s) {
			r[len r] = s[i];
			continue;
		}
		i++;
		case s[i] {
		'n' => r[len r] = '\n';
		't' => r[len r] = '\t';
		'r' => r[len r] = '\r';
		'f' => r[len r] = '\f';
		'v' => r[len r] = '\v';
		'b' => r[len r] = '\b';
		'a' => r[len r] = '\a';
		'\\' => r[len r] = '\\';
		'"' => r[len r] = '"';
		'/' => r[len r] = '/';
		'0' to '7' =>
			n := 0;
			for(k := 0; k < 3 && i < len s && s[i] >= '0' && s[i] <= '7'; k++)
				n = 8*n + s[i++] - '0';
			i--;
			r[len r] = n;
		* =>
			r[len r] = '\\';
			r[len r] = s[i];
		}
	}
	return r;
}

evalgetline(var: ref Node, src: ref Node, kind: int): ref Val
{
	b: ref Iobuf;
	case kind {
	GPLAIN =>
		(rec, ok) := nextrecord();
		if(!ok)
			return mknum(0.0);
		nr_var++;
		fnr_var++;
		if(var == nil)
			splitrecord(rec);
		else
			assignto(var, mkstrnum(rec));
		return mknum(1.0);
	GFILE =>
		b = instream(strval(eval(src)), 0);
	GCMD =>
		b = instream(strval(eval(src)), 1);
	}
	if(b == nil)
		return mknum(-1.0);
	(rec, ok) := readrecord(b);
	if(!ok)
		return mknum(0.0);
	if(kind == GCMD)
		nr_var++;
	if(var == nil)
		splitrecord(rec);
	else
		assignto(var, mkstrnum(rec));
	return mknum(1.0);
}

# ========== Main execution engine ==========

# a rule's action, with what may not leave it reported
action(n: ref Node)
{
	{
		exec(n);
	} exception e {
	"break" or "continue" =>
		fatal(e + " not in a loop");
	"return" =>
		fatal("return not in a function");
	"*" =>
		raise e;
	}
}

run()
{
	fields = array[64] of string;
	for(i := 0; i < len fields; i++)
		fields[i] = "";
	nfields = 0;

	exited := 0;
	{
		for(rl := rules; rl != nil; rl = tl rl)
			if((hd rl).begin)
				action((hd rl).action);
	} exception e {
	"exit" =>
		exited = 1;
	"next" or "nextfile" =>
		fatal(e + " in BEGIN");
	}

	# with only BEGIN rules, no input is read
	main := 0;
	for(rl := rules; rl != nil; rl = tl rl)
		if(!(hd rl).begin)
			main = 1;

	if(!exited && main) {
		{
			for(;;) {
				(rec, ok) := nextrecord();
				if(!ok)
					break;
				nr_var++;
				fnr_var++;
				splitrecord(rec);
				{
					record1();
				} exception {
				"next" =>
					;
				"nextfile" =>
					curin = nil;
				}
			}
		} exception {
		"exit" =>
			;
		}
	}

	{
		for(rl = rules; rl != nil; rl = tl rl)
			if((hd rl).end)
				action((hd rl).action);
	} exception e {
	"exit" =>
		;
	"next" or "nextfile" =>
		fatal(e + " in END");
	}
}

# the rules for one record
record1()
{
	for(rl := rules; rl != nil; rl = tl rl) {
		r := hd rl;
		if(r.begin || r.end)
			continue;

		matched := 0;
		if(r.pat == nil)
			matched = 1;
		else if(r.pat2 != nil) {
			if(r.inrange) {
				matched = 1;
				if(boolval(eval(r.pat2)))
					r.inrange = 0;
			} else if(boolval(eval(r.pat))) {
				matched = 1;
				if(!boolval(eval(r.pat2)))
					r.inrange = 1;
			}
		} else
			matched = boolval(eval(r.pat));

		if(matched) {
			if(r.action != nil)
				action(r.action);
			else
				bout.puts(record + ors_var);
		}
	}
}

# ========== Main entry point ==========

readprog(file: string): string
{
	fd: ref Sys->FD;
	if(file == "-")
		fd = sys->fildes(0);
	else
		fd = sys->open(file, Sys->OREAD);
	if(fd == nil)
		fatal(sys->sprint("can't open %s: %r", file));
	buf := array[Sys->ATOMICIO] of byte;
	t := "";
	while((n := sys->read(fd, buf, len buf)) > 0)
		t += string buf[0:n];
	if(n < 0)
		fatal(sys->sprint("error reading %s: %r", file));
	return t;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	regex = load Regex Regex->PATH;
	math = load Math Math->PATH;
	randmod = load Rand Rand->PATH;
	arg = load Arg Arg->PATH;

	if(bufio == nil || str == nil || regex == nil || math == nil || randmod == nil || arg == nil) {
		sys->fprint(stderr, "awk: cannot load required modules: %r\n");
		raise "fail:load";
	}

	randmod->init(0);
	uninit = ref Val(0.0, "", VNUM|VSTR);
	symtab = array[256] of list of ref Sym;
	bout = bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	berr = bufio->fopen(stderr, Bufio->OWRITE);

	# -safe is a word, not a letter
	nargs: list of string;
	for(al := args; al != nil; al = tl al) {
		if(hd al == "-safe")
			safe = 1;
		else
			nargs = hd al :: nargs;
	}
	args = rev(nargs);

	progtext := "";
	nprog := 0;
	vlist: list of string;
	arg->init(args);
	while((c := arg->opt()) != 0)
		case c {
		'F' =>
			fs_var = unescape(arg->earg());
			if(fs_var == "t")
				fs_var = "\t";
		'v' =>
			s := arg->earg();
			if(!isassign(s))
				fatal("-v takes var=value: " + s);
			vlist = s :: vlist;
		'f' =>
			progtext += readprog(arg->earg()) + "\n";
			nprog++;
		* =>
			usage();
		}
	args = arg->argv();
	arg = nil;
	if(nprog == 0) {
		if(args == nil)
			usage();
		progtext = hd args;
		args = tl args;
	}

	# ARGV and ARGC: the operands, which BEGIN may change
	av := getarray("ARGV");
	av.set("0", mkstr("awk"));
	n := 1;
	for(; args != nil; args = tl args)
		av.set(string n++, mkstrnum(hd args));
	setvar("ARGC", mknum(real n));

	{
		(rules, funcs) = parse(progtext);
		for(vlist = rev(vlist); vlist != nil; vlist = tl vlist)
			doassign(hd vlist);
		run();
	} exception e {
	"*" =>
		{
			closeall();
		} exception {
		"*" =>
			;
		}
		raise e;
	}
	closeall();
	if(exitcode != 0)
		raise sys->sprint("fail:exit %d", exitcode);
}
