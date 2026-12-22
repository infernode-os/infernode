#
# gen.py -- random awk programs and their input for tools/awkfuzz.
#
# case(seed, kinds) gives a dict: kind, prog (the program's text), input
# (its standard input). The same seed gives the same case on any host:
# everything comes from one random.Random(seed).
#
# Kinds:
#
#	regex	extended regular expressions (POSIX ERE: brackets with
#		ranges and classes, anchors, groups, alternation, * + ?
#		and {n,m}, escapes) used every way awk uses them: match()
#		with RSTART and RLENGTH, ~ with the expression written and
#		as a string, sub, gsub with &, split, and as a pattern; on
#		lines of random text
#	printf	printf's conversions with random flags, widths (some by *)
#		and precisions, of numbers and strings at their edges; the
#		conversions between strings and numbers, print's OFMT and
#		CONVFMT, a string compared with a number
#	fields	records and fields: FS a blank, one character, a regular
#		expression or empty, RS a line, a paragraph (""), a
#		character or a regular expression, OFS; fields assigned,
#		past NF, NF assigned, $0 assigned
#	prog	small programs: functions that call each other recursively
#		(bounded) and assign globals and arrays as they go, the
#		expression operators, string builtins, arrays; the shapes in
#		which the Limbo compiler once lost an assignment
#
# A line the reducer may delete ends "#~"; the rest hold the program
# together.
#
# What is left out, so that InferNode's awk and onetrue-awk should print
# the same, and why:
#
#	newlines in what a regular expression sees.  InferNode's awk does as
#	Plan 9's: '.', [^...], ^ and $ see lines.  Regex inputs are single
#	lines, and with an RS of its own (a record that may hold several
#	lines) FS is never one that holds '.', a negated bracket or an
#	anchor.
#	the integer conversions (%d %i %o %x %X %u %c) of numbers at or past
#	2^63: onetrue-awk converts them to intmax_t, which C leaves
#	undefined (x86 gives the most negative); InferNode's awk clamps.
#	infinities and NaNs, which each libc prints its own way.
#	'#' with any conversion but o, x, X, e, E and f: C defines it only
#	for those and g, G, and onetrue-awk drops %#5c's padding; and
#	glibc, which onetrue-awk's printf is, prints %#G of 999999.5 as
#	"1.E+06", having chosen its style before rounding.
#	%c of a number that is no rune; a precision with %c, and the
#	flags + blank 0 with %s and %c, which C leaves undefined and which
#	make onetrue-awk pad a character of several bytes wrongly.
#	a variable printed after it has been converted to a string by
#	CONVFMT: onetrue-awk keeps that string and prints it, not OFMT's.
#	%c of a number under 1: C writes a NUL, which onetrue-awk writes
#	whatever the width and Plan 9's awk writes or drops.
#	printf with fewer arguments than conversions (onetrue-awk refuses
#	the program; that is no test of formatting).
#	/ and % by an expression (it could be zero); rand, srand, systime,
#	getline, system, close and output to files: nothing that depends on
#	the host or the clock.
#	a variable holding a string constant that looks like a number,
#	used as a number and then compared: onetrue-awk and Plan 9's awk
#	mark it a number from then on, POSIX and InferNode's awk do not.
#	a variable or a constant alone as a statement: "illegal
#	statement" to onetrue-awk and Plan 9's awk when it is run.
#	a character of several bytes repeated by {n,m} unless it is in
#	parentheses: onetrue-awk repeats its bytes, and é{3,4} matches
#	anything.
#	split by a regular expression of a line with characters of
#	several bytes, and FS a regular expression that could match part
#	of one: onetrue-awk's split and refldbld match bytes (FSRE has
#	none that could).
#	a string, then a negative constant: "a" "b" -1 is ("a" "b") - 1 to
#	onetrue-awk and "a" ("b" - 1) to Plan 9's awk and InferNode's.
#	in the small programs: a comparison or concatenation whose right
#	operand changes a variable its left reads (onetrue-awk reads the
#	left's variable after the right has run), and strings that look
#	like numbers (see pexpr).
#	an empty alternative ("(a|)") and two postfix operators in a row
#	("a*+"): POSIX leaves both undefined.
#

import random
import re

LIT = "abcxyz012 -_,"
SPECIAL = ".[]()*+?{}|^$\\"
INPUT = "aaabbbccxyz0129  -_.,+*?()[]{}|^$\\\t"
WIDE = ["é", "€", "ß", "中"]
CLASSES = ["alpha", "digit", "space", "upper", "lower", "alnum", "punct", "blank"]


class R:
	"""A regular expression: its text and whether it matches the empty string."""

	def __init__(self, text, nullable):
		self.text = text
		self.nullable = nullable


def bracket(rnd):
	items = []
	if rnd.random() < 0.1:
		items.append("]")
	for _ in range(rnd.randint(1, 3)):
		k = rnd.random()
		if k < 0.35:
			items.append(rnd.choice("abcxyz012 _,.*+?(){}|$"))
		elif k < 0.65:
			lo, hi = rnd.choice([("a", "c"), ("x", "z"), ("0", "9"), ("a", "z"), ("b", "y"), ("0", "1")])
			items.append(lo + "-" + hi)
		elif k < 0.85:
			items.append("[:" + rnd.choice(CLASSES) + ":]")
		else:
			items.append(rnd.choice(["\\]", "\\\\", "\\t", "\\.", "\\-"]))
	if rnd.random() < 0.1:
		items.append("-")
	neg = rnd.random() < 0.3
	return R("[" + ("^" if neg else "") + "".join(items) + "]", False)


def atom(rnd, depth):
	k = rnd.random()
	if k < 0.45:
		c = rnd.choice(LIT)
		return R(c, False)
	if k < 0.55:
		return R(".", False)
	if k < 0.72:
		return bracket(rnd)
	if k < 0.82:
		return R("\\" + rnd.choice(".+*?()[]{}|^$\\/"), False)
	if k < 0.85:
		return R(rnd.choice(["\\t", "é", "€"]), False)
	if depth > 0:
		r = alt(rnd, depth - 1)
		return R("(" + r.text + ")", r.nullable)
	return R(rnd.choice("abc"), False)


def piece(rnd, depth):
	a = atom(rnd, depth)
	k = rnd.random()
	if k < 0.55:
		return a
	if k < 0.7:
		return R(a.text + "*", True)
	if k < 0.82:
		return R(a.text + "+", a.nullable)
	if k < 0.9:
		return R(a.text + "?", True)
	n = rnd.randint(0, 3)
	form = rnd.randint(0, 2)
	if any(ord(c) > 127 for c in a.text) and not a.text.startswith(("(", "[")):
		# onetrue-awk repeats a character of several bytes by its
		# bytes: é{3,4} matches anything
		a = R("(" + a.text + ")", a.nullable)
	if form == 0:
		if n == 0:
			n = 1
		return R(a.text + "{%d}" % n, a.nullable)
	if form == 1:
		return R(a.text + "{%d,}" % n, n == 0 or a.nullable)
	m = n + rnd.randint(0, 2)
	return R(a.text + "{%d,%d}" % (n, m), n == 0 or a.nullable)


def concat(rnd, depth):
	ps = [piece(rnd, depth) for _ in range(rnd.randint(1, 3))]
	return R("".join(p.text for p in ps), all(p.nullable for p in ps))


def alt(rnd, depth):
	bs = [concat(rnd, depth) for _ in range(rnd.choice([1, 1, 1, 2, 3]))]
	return R("|".join(b.text for b in bs), any(b.nullable for b in bs))


def regex(rnd, anchors=True):
	r = alt(rnd, 2)
	if anchors:
		if rnd.random() < 0.15:
			r = R("^" + ("(" + r.text + ")" if "|" in r.text else r.text), r.nullable)
		if rnd.random() < 0.15:
			r = R(("(" + r.text + ")" if "|" in r.text and not r.text.startswith("^") else r.text) + "$", r.nullable)
	return r


def regexlit(r):
	"""r as /.../: a slash is only ever \\/ in r already."""
	return "/" + r.text + "/"


def strlit(s):
	"""s as an awk string constant."""
	out = []
	for c in s:
		if c == "\\":
			out.append("\\\\")
		elif c == '"':
			out.append('\\"')
		elif c == "\t":
			out.append("\\t")
		elif c == "\n":
			out.append("\\n")
		else:
			out.append(c)
	return '"' + "".join(out) + '"'


def textline(rnd, n=None):
	if n is None:
		n = rnd.randint(0, 14)
	s = []
	for _ in range(n):
		if rnd.random() < 0.04:
			s.append(rnd.choice(WIDE))
		else:
			s.append(rnd.choice(INPUT))
	return "".join(s)


def gen_regex(rnd):
	lines = []
	pats = []
	rs = [regex(rnd) for _ in range(rnd.randint(1, 3))]
	lines.append("{")
	for i, r in enumerate(rs):
		t = "%d" % i
		lines.append("\tr = %s  #~" % strlit(r.text))
		lines.append('\tprint "m%s", match($0, %s), RSTART, RLENGTH  #~' % (t, regexlit(r)))
		lines.append('\tprint "t%s", ($0 ~ %s), ($0 ~ r), match($0, r)  #~' % (t, regexlit(r)))
		lines.append('\ts = $0; n = sub(%s, "<&>", s); print "s%s", n, s  #~' % (regexlit(r), t))
		lines.append('\ts = $0; n = gsub(%s, "<&\\\\&>", s); print "g%s", n, s  #~' % (regexlit(r), t))
		lines.append('\ts = $0; n = gsub(r, "[&]", s); print "G%s", n, s  #~' % t)
		if not r.nullable:
			# split by a regular expression that matches the empty
			# string has no one answer (onetrue-awk loops on it)
			# of the line without its characters of several bytes:
			# onetrue-awk's split by a regular expression matches
			# bytes, and /../ cuts a € in two
			lines.append('\tw = $0; gsub(/[%s]/, "?", w); n = split(w, A, %s); o = ""; for (i = 1; i <= n; i++) o = o "|" A[i]; print "p%s", n, o  #~' % ("".join(WIDE), regexlit(r), t))
		pats.append('%s { print "P%s", NR }  #~' % (regexlit(r), t))
	lines.append("}")
	lines.extend(pats)
	inp = []
	for _ in range(rnd.randint(1, 8)):
		inp.append(textline(rnd))
	return "\n".join(lines) + "\n", "\n".join(inp) + "\n"


NUMS = ["0", "1", "-1", "7", "42", "-42", "65", "255", "256", "1000000",
	"2147483647", "2147483648", "-2147483649", "4294967296", "4294967297",
	"1e15", "1e16", "1e17", "9007199254740993", "9.2e18", "-9.2e18",
	"0.5", "1.5", "2.5", "-0.5", "-2.5", "3.14159", "1e-5", "1e-300", "123.456",
	"0.1", "100", "1e6", "1e20", "-1e20", "1e300", "123456789", "0.000123456",
	"999999.5", "1e100"]
STRS = ["abc", "", "12abc", " 12 ", "0x1A", "1e3", "+5", ".5", "5.", "-", "+",
	"é", "€uro", "  -3.5e2x", "1e", "e5", "0012", "-0", "00.10", "1,5", "ab\tc"]


def small(v):
	"""v's magnitude is below 2^63: an integer conversion is defined in C."""
	try:
		return abs(float(v)) < 9.2e18
	except ValueError:
		return True


def fmtspec(rnd):
	"""One conversion and how many arguments it takes."""
	conv = rnd.choice("ddiouxXcseEfgGsdgf")
	stars = []
	flags = "".join(rnd.sample("-+ #0", rnd.randint(0, 2)))
	if conv not in "oxXeEf":
		flags = flags.replace("#", "")
	if conv in "sc":
		flags = flags.replace("+", "").replace(" ", "").replace("0", "")
	nargs = 1
	width = ""
	k = rnd.random()
	if k < 0.4:
		width = str(rnd.choice([1, 2, 5, 8, 12, 20]))
	elif k < 0.5:
		width = "*"
		nargs += 1
		# a negative width is '-' and the width; onetrue-awk then
		# pads a character of several bytes by nothing
		stars.append(rnd.choice([0, 1, 3, 7, 12] + ([] if conv in "sc" else [-4])))
	prec = ""
	k = rnd.random()
	if conv == "c":
		k = 1
	if k < 0.35:
		prec = "." + str(rnd.choice([0, 1, 2, 3, 6, 10]))
	elif k < 0.42:
		prec = ".*"
		nargs += 1
		# never negative: onetrue-awk writes the number into the
		# format, and ".-4" is no precision
		stars.append(rnd.choice([0, 1, 3, 7, 12]))
	elif k < 0.45:
		prec = "."
	return "%" + flags + width + prec + conv, conv, stars


def value(rnd, conv):
	"""An argument for conversion conv, as awk source."""
	while True:
		if rnd.random() < 0.65:
			v = rnd.choice(NUMS)
			src = v if not v.startswith("-") else "(" + v + ")"
			if conv in "diouxXc" and not small(v):
				continue
			if conv == "c" and not 1 <= float(v) <= 0x10FFFF:
				continue
			return src
		s = rnd.choice(STRS)
		if conv in "diouxXc":
			try:
				if not small(s.strip()):
					continue
			except ValueError:
				pass
		return strlit(s)


def gen_printf(rnd):
	lines = ["BEGIN {"]
	if rnd.random() < 0.3:
		lines.append("\tOFMT = %s  #~" % strlit(rnd.choice(["%.2g", "%.10g", "%.3f", "%e", "%.0f", "%g"])))
	if rnd.random() < 0.3:
		lines.append("\tCONVFMT = %s  #~" % strlit(rnd.choice(["%.2g", "%.10g", "%.3f", "%e", "%.0f", "%g"])))
	for _ in range(rnd.randint(3, 10)):
		k = rnd.random()
		if k < 0.55:
			specs = []
			args = []
			for _ in range(rnd.randint(1, 3)):
				spec, conv, stars = fmtspec(rnd)
				specs.append(spec)
				args += [str(s) for s in stars]
				args.append(value(rnd, conv))
			text = "<" + "|".join(specs) + ">"
			if rnd.random() < 0.1:
				text += "%%"
			lines.append("\tprintf %s, %s  #~" % (strlit(text + "\n"), ", ".join(args)))
		elif k < 0.75:
			v = rnd.choice(NUMS)
			# print x before x "": onetrue-awk keeps the string a
			# conversion makes in the variable, and prints it after;
			# and x a sum, not the constant, which onetrue-awk shares
			# with the constant's other uses (and their strings)
			lines.append('\tx = %s + 0; print x; y = x ""; print y, x + 0, -x, x * 3, x / 4, int(x), length(x)  #~' % ("(" + v + ")" if v.startswith("-") else v))
		elif k < 0.9:
			s = strlit(rnd.choice(STRS))
			# the string as a constant each time, not in a variable:
			# onetrue-awk and Plan 9's awk make a variable whose
			# string looks like a number a number once it has been
			# used as one (getfval sets NUM), so x == x + 0 would
			# depend on the order of the operands
			lines.append('\tprint S + 0, -S, S * 1 "", (S == S + 0), (S < 10), (S > "10"), int(S)  #~'.replace("S", s))
		else:
			a = rnd.choice(NUMS + [strlit(x) for x in STRS])
			b = rnd.choice(NUMS + [strlit(x) for x in STRS])
			lines.append("\tprint (%s < %s), (%s == %s), (%s %s)  #~" % (a, b, a, b, a, b))
	lines.append("}")
	# numbers that come from the input are strnums: compared as numbers
	# when both look like numbers
	inp = []
	if rnd.random() < 0.6:
		lines.append('{ print ($1 < $2), ($1 == $2), ($1 > $2), $1 + 0, $2 + 0, ($1 == 10)  #~')
		lines.append("}")
		for _ in range(rnd.randint(1, 5)):
			a = rnd.choice(NUMS + [s for s in STRS if s and " " not in s and "\t" not in s])
			b = rnd.choice(NUMS + [s for s in STRS if s and " " not in s and "\t" not in s])
			inp.append(a + " " + b)
	return "\n".join(lines) + "\n", ("\n".join(inp) + "\n") if inp else ""


FS1 = [None, " ", "\\t", ",", ":", "a", "|", ".", "x", "-", "\\\\"]
FSRE = ["[:,]", "[ ]", "x+", "[0-9]+", ", *", "ab", "[,:]+", "a|b", "b*c", "[[:space:]]+", "[[:digit:]]", "-+", "(xy)+", ".", "[^a-z]", "a.c"]
RSES = [None, "", ";", "x", "[;,]+", "a+b", "\\n\\n+", "[[:digit:]]"]


def fieldline(rnd):
	toks = []
	for _ in range(rnd.randint(0, 7)):
		toks.append(rnd.choice(["a", "b", "ab", "abc", "x", "xy", "12", "3", "c", "é", "", "foo", "aab"]))
		toks.append(rnd.choice([" ", " ", "  ", "\t", ",", ":", ", ", "|", ".", "-", "x", ";", "", "a"]))
	s = "".join(toks)
	if rnd.random() < 0.2:
		s = " " + s
	return s


def gen_fields(rnd):
	lines = ["BEGIN {"]
	rs = rnd.choice(RSES)
	para = rs == ""
	if rnd.random() < 0.55:
		fs = rnd.choice(FS1)
	elif rnd.random() < 0.85:
		fs = rnd.choice(FSRE)
		if rs is not None:
			# a record that may hold several lines: FS must not see lines
			while any(c in fs for c in ".^$") or "[^" in fs:
				fs = rnd.choice(FSRE)
	else:
		fs = ""
	if fs is not None:
		lines.append('\tFS = "%s"' % fs)
	if rs is not None:
		lines.append('\tRS = "%s"' % rs)
	if rnd.random() < 0.3:
		lines.append("\tOFS = %s  #~" % strlit(rnd.choice(["-", "::", "", "\t"])))
	lines.append("}")
	lines.append("{")
	lines.append('\to = NR " " NF ":"; for (i = 1; i <= NF; i++) o = o "[" $i "]"; print o  #~')
	acts = [
		'\t$%d = "X"; print; print NF  #~' % rnd.randint(1, 6),
		"\tNF = %d; print; print NF  #~" % rnd.randint(0, 5),
		'\t$(NF + %d) = "Y"; print; print NF  #~' % rnd.randint(1, 3),
		'\t$0 = "p  q r"; print $2, NF  #~',
		'\t$1 = $1; print  #~',
		'\tprint length($0), length  #~',
		'\tn = split($0, A); print n, A[1], A[n]  #~',
		'\tprint $NF, $(NF > 1 ? NF - 1 : 1)  #~',
	]
	for a in rnd.sample(acts, rnd.randint(0, 3)):
		lines.append(a)
	lines.append("}")
	lines.append('END { print "end", NR }  #~')
	inp = []
	n = rnd.randint(1, 7)
	for _ in range(n):
		if rnd.random() < 0.15:
			inp.append("")
		else:
			inp.append(fieldline(rnd))
	text = "\n".join(inp)
	if rnd.random() < 0.85:
		text += "\n"
	if rnd.random() < 0.1:
		text += "\n\n"
	return "\n".join(lines) + "\n", text


# prog: functions f0..f2 (each takes d, a number bounding its recursion:
# a function calls another only with d - 1 or d - 2, and returns at once
# when d <= 0; BEGIN calls with 0 to 3), globals g0..g2 (scalars) and
# arrays A0, A1.  An array's elements are only counted by for-in, never
# listed: their order is the implementation's.

EFFECT = re.compile(r'f\d\(|\+\+|--|[-+*/]=|(?<![=!<>])=(?!=)')


def noalias(rnd, l, op, r):
	"""(l, op, r), l a constant if r changes anything: onetrue-awk's
	comparisons and concatenation read the left operand's variable
	after the right operand has run."""
	if EFFECT.search(r):
		l = str(rnd.choice([0, 1, 3, 10, 0.5]))
	return l, op, r


# Strings in these programs never look like numbers: onetrue-awk and
# Plan 9's awk make a variable holding such a string a number once it is
# used as one (getfval sets NUM), after which "0" is false.
def pexpr(rnd, depth, locs):
	if depth <= 0 or rnd.random() < 0.3:
		k = rnd.random()
		if k < 0.3:
			# a negative constant in parentheses: in "a" "b" -1
			# onetrue-awk subtracts and Plan 9's awk (and InferNode's)
			# concatenates "b" - 1
			return str(rnd.choice([0, 1, 2, 3, 5, 7, 10, "(-1)", 0.5, 2.5, 100]))
		if k < 0.5:
			return strlit(rnd.choice(["a", "bc", "", "x y", "3z", "-z"]))
		if k < 0.8:
			return rnd.choice(locs + ["g0", "g1", "g2"])
		if k < 0.9:
			return "A%d[%s]" % (rnd.randint(0, 1), rnd.choice(['"k"', "1", "2", rnd.choice(locs or ["g1"])]))
		return rnd.choice(["NR", "length(g0)", "(1 in A0)", '("k" in A1)'])
	d = depth - 1
	k = rnd.random()
	if k < 0.25:
		op = rnd.choice(["+", "-", "*", "+", ' "_" '])
		return "(%s%s%s)" % noalias(rnd, pexpr(rnd, d, locs), op if op[0] == " " else " " + op + " ", pexpr(rnd, d, locs))
	if k < 0.35:
		return "(%s %s %s)" % noalias(rnd, pexpr(rnd, d, locs), rnd.choice(["<", "<=", "==", "!=", ">", ">="]), pexpr(rnd, d, locs))
	if k < 0.42:
		return "(%s %s %s)" % (pexpr(rnd, d, locs), rnd.choice(["&&", "||"]), pexpr(rnd, d, locs))
	if k < 0.48:
		return "(%s ? %s : %s)" % (pexpr(rnd, d, locs), pexpr(rnd, d, locs), pexpr(rnd, d, locs))
	if k < 0.55:
		return "(%s)" % rnd.choice(["-", "!", "+"]) + pexpr(rnd, d, locs)
	if k < 0.6:
		return "(%s ^ %d)" % (pexpr(rnd, d, locs), rnd.randint(0, 3))
	if k < 0.72 and ("d" in locs or not locs):
		# calls only with d less than the caller's, or from BEGIN:
		# a base case (locs a and b) calls nothing, so every chain of
		# calls ends
		f = rnd.randint(0, 2)
		return "f%d(%s, %s, %s)" % (f, rnd.choice(["d - 1", "d - 2"]) if "d" in locs else str(rnd.randint(0, 3)),
			pexpr(rnd, d, locs), pexpr(rnd, d, locs))
	if k < 0.8:
		k2 = rnd.randint(0, 6)
		e = pexpr(rnd, d, locs)
		return ["length(%s)" % e, '(substr(%s, 2) "z")' % e, '(substr(%s, 0, 2) "z")' % e, "index(%s, \"b\")" % e,
			'(toupper(%s) "z")' % e, "int(%s)" % e, 'sprintf("%%d:%%s", %s, %s)' % (e, e)][k2]
	if k < 0.87:
		v = rnd.choice([l for l in locs if l != "d"] + ["g0", "g1", "g2"])
		return "(%s %s %s)" % (v, rnd.choice(["=", "+=", "-=", "*="]), pexpr(rnd, d, locs))
	if k < 0.93:
		v = rnd.choice(["g0", "g1", "g2", "A0[1]", 'A1["k"]'])
		return rnd.choice(["(%s++)", "(++%s)", "(%s--)"]) % v
	return "(A%d[%s] = %s)" % (rnd.randint(0, 1), rnd.choice(['"k"', "1", "2"]), pexpr(rnd, d, locs))


def pstmt(rnd, depth, locs, infn):
	k = rnd.random()
	e = pexpr(rnd, 2, locs)
	if k < 0.3:
		return "%s = %s" % (rnd.choice(["g0", "g1", "g2"] + (["a", "b"] if infn else [])), e)
	if k < 0.45:
		return 'A%d[%s] = %s' % (rnd.randint(0, 1), rnd.choice(['"k"', "1", "2", "g0"]), e)
	if k < 0.6 and infn:
		return "if (d > 0) %s = f%d(d - 1, %s, %s)" % (rnd.choice(["g0", "g1", "a", "b"]), rnd.randint(0, 2),
			pexpr(rnd, 1, locs), pexpr(rnd, 1, locs))
	if k < 0.7:
		return "if (%s) %s = %s; else %s = %s" % (pexpr(rnd, 1, locs), rnd.choice(["g0", "g1"]), pexpr(rnd, 1, locs),
			rnd.choice(["g1", "g2"]), pexpr(rnd, 1, locs))
	if k < 0.78:
		return 'for (k in A%d) n%d++' % (rnd.randint(0, 1), rnd.randint(0, 1))
	if k < 0.85:
		return 'delete A%d[%s]' % (rnd.randint(0, 1), rnd.choice(['"k"', "1", "2"]))
	e = pexpr(rnd, 2, locs)
	# a variable or a constant alone, in parentheses or not, is "illegal
	# statement" to onetrue-awk and Plan 9's awk when it runs
	if re.fullmatch(r'\(*([\w.]+|"[^"]*")\)*', e):
		return "g2 = %s" % e
	return e


def gen_prog(rnd):
	lines = []
	for f in range(3):
		locs = ["d", "a", "b"]
		lines.append("function f%d(d, a, b,    t) {" % f)
		lines.append("\tif (d <= 0) return %s" % pexpr(rnd, 1, ["a", "b"]))
		for _ in range(rnd.randint(1, 4)):
			lines.append("\t" + pstmt(rnd, 2, locs, True) + "  #~")
		lines.append("\treturn %s" % pexpr(rnd, 2, locs))
		lines.append("}")
	lines.append("BEGIN {")
	lines.append('\tg0 = "s"; g1 = 3; g2 = ""; A0[1] = "one"; A1["k"] = 2  #~')
	for _ in range(rnd.randint(3, 9)):
		if rnd.random() < 0.6:
			lines.append('\tprint "r", %s  #~' % pexpr(rnd, 3, []))
		else:
			lines.append("\t" + pstmt(rnd, 2, [], False) + "  #~")
		if rnd.random() < 0.3:
			lines.append('\tprint "v", g0, g1, g2, length(A0), length(A1)  #~')
	lines.append('\tprint "e", g0, g1, g2, n0 + 0, n1 + 0, length(A0), length(A1)  #~')
	lines.append("}")
	return "\n".join(lines) + "\n", ""


KINDS = {"regex": gen_regex, "printf": gen_printf, "fields": gen_fields, "prog": gen_prog}


def case(seed, kinds=("regex", "printf", "fields", "prog")):
	rnd = random.Random(seed)
	kind = kinds[seed % len(kinds)]
	prog, inp = KINDS[kind](rnd)
	return {"kind": kind, "prog": prog, "input": inp}


if __name__ == "__main__":
	import sys
	c = case(int(sys.argv[1]), tuple(sys.argv[2].split(",")) if len(sys.argv) > 2 else ("regex", "printf", "fields", "prog"))
	sys.stdout.write("# kind %s\n%s# input:\n%s" % (c["kind"], c["prog"], c["input"]))
