implement Awk;

#
# awk - pattern-directed scanning and processing language
#
# Held to onetrue-awk, the awk of Aho, Weinberger and Kernighan
# (tests/host/awk_conformance_test.sh): its parse, its conversions
# between numbers and strings, its order of `for (k in a)', its printf.
#
# The program is parsed by recursive descent into a tree whose names are
# resolved once: a global is a slot in gvars, a function's parameter a
# slot in its frame.  A value (Val) is a number, a string, or both; a
# string read from input (a field, $0, getline's variable, split's
# elements, ARGV, ENVIRON, -v) is also a number if it looks like one.
# Arrays are hash tables laid out as onetrue-awk lays out its own.
# Regular expressions are POSIX EREs, compiled to an NFA and run as a
# DFA built as it is needed.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "math.m";
	math: Math;

include "sh.m";

include "env.m";

include "daytime.m";

Awk: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

stderr: ref Sys->FD;

# ===================================================================
# Values
# ===================================================================

NUM:	con 1;		# n is the value
STR:	con 2;		# s is the value
MAYBE:	con 4;		# with STR: a string from input, numeric if it looks it

Val: adt {
	f:	int;
	n:	real;
	s:	string;
};

UNINIT: con NUM|STR;

# variable kinds
UNTYPED, SCALAR, ARRAY: con iota;

Var: adt {
	v:	Val;
	kind:	int;
	arr:	ref Arr;
};

Elem: adt {
	key:	string;
	v:	Val;
	next:	cyclic ref Elem;
};

# A table as onetrue-awk's (tran.c): 50 chains to start, four times as
# many when it holds more than twice its size, a new element at the head
# of its chain; so `for (k in a)' gives keys in the same order.
Arr: adt {
	tab:	array of ref Elem;
	n:	int;

	new:	fn(): ref Arr;
	find:	fn(a: self ref Arr, key: string): ref Elem;
	get:	fn(a: self ref Arr, key: string): ref Elem;
	del:	fn(a: self ref Arr, key: string);
	clear:	fn(a: self ref Arr);
	keys:	fn(a: self ref Arr): list of string;
};

NHASH: con 50;

mknum(x: real): Val
{
	return Val(NUM, x + 0.0, nil);
}

mkstr(s: string): Val
{
	return Val(STR, 0.0, s);
}

mkinput(s: string): Val
{
	return Val(STR|MAYBE, 0.0, s);
}

uninit(): Val
{
	return Val(UNINIT, 0.0, "");
}

# ===================================================================
# Strings and numbers
# ===================================================================

isspace(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
}

isdigit(c: int): int
{
	return c >= '0' && c <= '9';
}

lower(c: int): int
{
	if(c >= 'A' && c <= 'Z')
		return c + 'a' - 'A';
	return c;
}

# The extent of the number strtod would read at s[i:], or i if none.
numend(s: string, i: int): int
{
	n := len s;
	j := i;
	if(j < n && (s[j] == '+' || s[j] == '-'))
		j++;
	d := 0;
	while(j < n && isdigit(s[j])) {
		j++;
		d++;
	}
	if(j < n && s[j] == '.') {
		j++;
		while(j < n && isdigit(s[j])) {
			j++;
			d++;
		}
	}
	if(d == 0)
		return i;
	if(j < n && (s[j] == 'e' || s[j] == 'E')) {
		k := j + 1;
		if(k < n && (s[k] == '+' || s[k] == '-'))
			k++;
		if(k < n && isdigit(s[k])) {
			while(k < n && isdigit(s[k]))
				k++;
			j = k;
		}
	}
	return j;
}

# onetrue-awk's is_valid_number: (valid, value, nothing after it)
validnum(s: string): (int, real, int)
{
	n := len s;
	i := 0;
	while(i < n && isspace(s[i]))
		i++;
	if(i+1 < n && s[i] == '0' && lower(s[i+1]) == 'x')
		return (0, 0.0, 0);
	end: int;
	v: real;
	if(i < n && (s[i] == '+' || s[i] == '-')) {
		if(i+3 < n && (i+4 == n || isspace(s[i+4]))) {
			w := str_lower(s[i+1:i+4]);
			if(w == "inf" || w == "nan") {
				if(w == "inf")
					v = Math->Infinity;
				else
					v = Math->NaN;
				if(s[i] == '-')
					v = -v;
				end = i + 4;
				while(end < n && isspace(s[end]))
					end++;
				return (1, v, end == n);
			}
		}
		if(i+1 >= n || (!isdigit(s[i+1]) && s[i+1] != '.'))
			return (0, 0.0, 0);
	} else if(i >= n || (!isdigit(s[i]) && s[i] != '.'))
		return (0, 0.0, 0);
	end = numend(s, i);
	if(end == i)
		return (0, 0.0, 0);
	v = real s[i:end];
	if(math->isnan(v) || v == Math->Infinity || v == -Math->Infinity)
		return (0, 0.0, 0);	# ERANGE
	while(end < n && isspace(s[end]))
		end++;
	return (1, v, end == n);
}

str_lower(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		r[i] = lower(s[i]);
	return r;
}

strtonum(s: string): real
{
	if(s == nil)
		return 0.0;
	# fast path: a plain integer
	n := len s;
	if(n > 0 && n < 10) {
		v := 0;
		i := 0;
		for(; i < n; i++) {
			c := s[i];
			if(c < '0' || c > '9')
				break;
			v = v*10 + c - '0';
		}
		if(i == n)
			return real v;
	}
	(ok, v, nil) := validnum(s);
	if(ok)
		return v;
	return 0.0;
}

looksnum(s: string): int
{
	(ok, nil, whole) := validnum(s);
	return ok && whole;
}

numeric(v: Val): int
{
	if(v.f & NUM)
		return 1;
	if(v.f & MAYBE)
		return looksnum(v.s);
	return 0;
}

tonum(v: Val): real
{
	if(v.f & NUM)
		return v.n;
	return strtonum(v.s);
}

convfmt := "%.6g";
ofmt := "%.6g";

tostr(v: Val): string
{
	if(v.f & STR)
		return v.s;
	return numtostr(v.n, convfmt);
}

# for print: numbers by OFMT
tostrout(v: Val): string
{
	if(v.f & STR)
		return v.s;
	return numtostr(v.n, ofmt);
}

truth(v: Val): int
{
	if(v.f & NUM)
		return v.n != 0.0;
	if((v.f & MAYBE) && looksnum(v.s))
		return strtonum(v.s) != 0.0;
	return v.s != "";
}

isinf(x: real): int
{
	return x == Math->Infinity || x == -Math->Infinity;
}

infnan(x: real): string
{
	if(math->isnan(x)) {
		if(math->copysign(1.0, x) < 0.0)
			return "-nan";
		return "+nan";
	}
	if(x == Math->Infinity)
		return "+inf";
	if(x == -Math->Infinity)
		return "-inf";
	return nil;
}

numtostr(x: real, fmt: string): string
{
	if(math->isnan(x) || isinf(x))
		return infnan(x);
	if(x == math->floor(x)) {
		if(x < 1e18 && x > -1e18)
			return sys->sprint("%bd", big x);
		return format("%.30g", Val(NUM, x, nil) :: nil);
	}
	return format(fmt, Val(NUM, x, nil) :: nil);
}

# ===================================================================
# Arrays
# ===================================================================

hash(s: string, size: int): int
{
	h := big 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < 16r80)
			h = (big c + big 31*h) & big 16rFFFFFFFF;
		else {
			b := array[Sys->UTFmax] of byte;
			nb := sys->char2byte(c, b, 0);
			for(j := 0; j < nb; j++) {
				x := int b[j];
				if(x >= 128)
					x -= 256;	# onetrue-awk hashes signed chars
				h = (big x + big 31*h) & big 16rFFFFFFFF;
			}
		}
	}
	return int (h % big size);
}

Arr.new(): ref Arr
{
	return ref Arr(array[NHASH] of ref Elem, 0);
}

Arr.find(a: self ref Arr, key: string): ref Elem
{
	for(e := a.tab[hash(key, len a.tab)]; e != nil; e = e.next)
		if(e.key == key)
			return e;
	return nil;
}

Arr.get(a: self ref Arr, key: string): ref Elem
{
	e := a.find(key);
	if(e != nil)
		return e;
	a.n++;
	if(a.n > 2 * len a.tab) {
		ntab := array[4 * len a.tab] of ref Elem;
		for(i := 0; i < len a.tab; i++) {
			nx: ref Elem;
			for(p := a.tab[i]; p != nil; p = nx) {
				nx = p.next;
				h := hash(p.key, len ntab);
				p.next = ntab[h];
				ntab[h] = p;
			}
		}
		a.tab = ntab;
	}
	h := hash(key, len a.tab);
	e = ref Elem(key, uninit(), a.tab[h]);
	a.tab[h] = e;
	return e;
}

Arr.del(a: self ref Arr, key: string)
{
	h := hash(key, len a.tab);
	prev: ref Elem;
	for(e := a.tab[h]; e != nil; e = e.next) {
		if(e.key == key) {
			if(prev == nil)
				a.tab[h] = e.next;
			else
				prev.next = e.next;
			a.n--;
			return;
		}
		prev = e;
	}
}

Arr.clear(a: self ref Arr)
{
	a.tab = array[NHASH] of ref Elem;
	a.n = 0;
}

Arr.keys(a: self ref Arr): list of string
{
	r: list of string;
	for(i := len a.tab - 1; i >= 0; i--) {
		l: list of string;
		for(e := a.tab[i]; e != nil; e = e.next)
			l = e.key :: l;
		for(; l != nil; l = tl l)
			r = hd l :: r;
	}
	return r;
}

# string -> int map, for names and caches
Smap: adt {
	tab:	array of list of (string, int);
	n:	int;

	new:	fn(): ref Smap;
	find:	fn(m: self ref Smap, s: string): int;
	add:	fn(m: self ref Smap, s: string, v: int);
};

Smap.new(): ref Smap
{
	return ref Smap(array[64] of list of (string, int), 0);
}

shash(s: string, n: int): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h * 31 + s[i]) & 16r7FFFFFF;
	return h % n;
}

Smap.find(m: self ref Smap, s: string): int
{
	for(l := m.tab[shash(s, len m.tab)]; l != nil; l = tl l) {
		(k, v) := hd l;
		if(k == s)
			return v;
	}
	return -1;
}

Smap.add(m: self ref Smap, s: string, v: int)
{
	if(m.n > 2 * len m.tab) {
		nt := array[4 * len m.tab] of list of (string, int);
		for(i := 0; i < len m.tab; i++)
			for(l := m.tab[i]; l != nil; l = tl l) {
				(k, nil) := hd l;
				h := shash(k, len nt);
				nt[h] = hd l :: nt[h];
			}
		m.tab = nt;
	}
	h := shash(s, len m.tab);
	m.tab[h] = (s, v) :: m.tab[h];
	m.n++;
}

# ===================================================================
# printf
# ===================================================================

FMINUS, FPLUS, FSPACE, FHASH, FZERO: con 1 << iota;

# The Dis heap is every program's: a format or a field number that would
# fill it is refused, as onetrue-awk's would be by malloc on Unix.
MAXWIDTH: con 1 << 22;
MAXFIELD: con 1 << 20;

notenough(fmt: string)
{
	fatal(sys->sprint("not enough args in printf(%s)", fmt));
}

format(fmt: string, args: list of Val): string
{
	out := "";
	n := len fmt;
	i := 0;
	while(i < n) {
		c := fmt[i];
		if(c != '%') {
			j := i;
			while(j < n && fmt[j] != '%')
				j++;
			out += fmt[i:j];
			i = j;
			continue;
		}
		if(i+1 < n && fmt[i+1] == '%') {
			out[len out] = '%';
			i += 2;
			continue;
		}
		start := i;
		i++;
		flags := 0;
	Flags:
		for(; i < n; i++) {
			case fmt[i] {
			'-' => flags |= FMINUS;
			'+' => flags |= FPLUS;
			' ' => flags |= FSPACE;
			'#' => flags |= FHASH;
			'0' => flags |= FZERO;
			* => break Flags;
			}
		}
		width := -1;
		if(i < n && fmt[i] == '*') {
			if(args == nil)
				notenough(fmt);
			width = toint(tonum(hd args));
			args = tl args;
			if(width < 0) {
				flags |= FMINUS;
				width = -width;
			}
			i++;
		} else if(i < n && isdigit(fmt[i])) {
			width = 0;
			while(i < n && isdigit(fmt[i]))
				width = width*10 + fmt[i++] - '0';
		}
		prec := -1;
		if(i < n && fmt[i] == '.') {
			i++;
			prec = 0;
			if(i < n && fmt[i] == '*') {
				if(args == nil)
					notenough(fmt);
				prec = toint(tonum(hd args));
				args = tl args;
				if(prec < 0)
					prec = -1;
				i++;
			} else
				while(i < n && isdigit(fmt[i]))
					prec = prec*10 + fmt[i++] - '0';
		}
		while(i < n && (fmt[i] == 'h' || fmt[i] == 'l' || fmt[i] == 'L' || fmt[i] == 'q' ||
				fmt[i] == 'j' || fmt[i] == 'z' || fmt[i] == 't'))
			i++;
		if(i >= n) {
			out += fmt[start:];
			break;
		}
		conv := fmt[i++];
		if(conv == '%') {
			# as onetrue-awk: a % with flags or a width is a %
			out[len out] = '%';
			continue;
		}
		if(width > MAXWIDTH || prec > MAXWIDTH)
			fatal(sys->sprint("format item %s is too wide", fmt[start:i]));
		case conv {
		'd' or 'i' or 'o' or 'x' or 'X' or 'u' or 'c' or 's' or
		'e' or 'E' or 'f' or 'F' or 'g' or 'G' or 'a' or 'A' =>
			;
		* =>
			if(args == nil)
				notenough(fmt);
			out += fmt[start:i] + tostr(hd args);
			args = tl args;
			continue;
		}
		if(args == nil)
			notenough(fmt);
		v := hd args;
		args = tl args;
		out += fmtone(flags, width, prec, conv, v);
	}
	return out;
}

# x truncated to an int, held within one's range (int of a real
# beyond it is not defined)
toint(x: real): int
{
	if(math->isnan(x))
		return 0;
	if(x >= 2147483647.0)
		return 2147483647;
	if(x <= -2147483647.0)
		return -2147483647;
	return int trunc(x);
}

trunc(x: real): real
{
	if(x < 0.0)
		return math->ceil(x);
	return math->floor(x);
}

TWO63: con 9223372036854775808.0;
MINBIG: con big 16r8000000000000000;

# (intmax_t) x as the x86-64 compilers make it
tobig(x: real): big
{
	if(math->isnan(x) || x >= TWO63 || x < -TWO63)
		return MINBIG;
	return big trunc(x);
}

# (uintmax_t) x as the x86-64 compilers make it
toubig(x: real): big
{
	if(x >= TWO63 && x < 2.0*TWO63)
		return big trunc(x - TWO63) | MINBIG;
	return tobig(x);
}

# b as an unsigned 64-bit number in base
ustr(b: big, base: int): string
{
	if(b >= big 0) {
		case base {
		8 => return sys->sprint("%bo", b);
		16 => return sys->sprint("%bx", b);
		}
		return sys->sprint("%bd", b);
	}
	hi := (b >> 32) & big 16rFFFFFFFF;
	lo := b & big 16rFFFFFFFF;
	s := "";
	bb := big base;
	while(hi != big 0 || lo != big 0) {
		r := hi % bb;
		hi = hi / bb;
		t := (r << 32) | lo;
		lo = t / bb;
		d := int (t % bb);
		s = "0123456789abcdef"[d:d+1] + s;
	}
	if(s == "")
		s = "0";
	return s;
}

pad(s: string, width, flags: int): string
{
	if(width > len s) {
		p := "";
		for(k := len s; k < width; k++)
			p[len p] = ' ';
		if(flags & FMINUS)
			return s + p;
		return p + s;
	}
	return s;
}

# sign and digits, padded
padnum(sign, digits: string, width, flags: int, zerook: int): string
{
	if((flags & FZERO) && !(flags & FMINUS) && zerook) {
		while(len sign + len digits < width)
			digits = "0" + digits;
		return sign + digits;
	}
	return pad(sign + digits, width, flags);
}

fmtone(flags, width, prec, conv: int, v: Val): string
{
	case conv {
	's' =>
		s := tostr(v);
		if(prec >= 0 && prec < len s)
			s = s[0:prec];
		return pad(s, width, flags);
	'c' =>
		s: string;
		if(numeric(v)) {
			s = "";
			s[0] = int tobig(tonum(v));	# C's conversion truncates
		} else {
			s = tostr(v);
			if(len s > 1)
				s = s[0:1];
		}
		if(s == "" || s[0] == 0) {
			# C's printf writes a NUL, which onetrue-awk's buffer ends at
			if(flags & FMINUS)
				return "";
			return pad("", width-1, flags);
		}
		return pad(s, width, flags);
	'd' or 'i' =>
		b := tobig(tonum(v));
		sign := "";
		digits: string;
		if(b < big 0) {
			sign = "-";
			if(b == MINBIG)
				digits = "9223372036854775808";
			else
				digits = sys->sprint("%bd", -b);
		} else {
			if(flags & FPLUS)
				sign = "+";
			else if(flags & FSPACE)
				sign = " ";
			digits = sys->sprint("%bd", b);
		}
		if(prec >= 0) {
			if(prec == 0 && b == big 0)
				digits = "";
			while(len digits < prec)
				digits = "0" + digits;
		}
		return padnum(sign, digits, width, flags, prec < 0);
	'o' or 'x' or 'X' or 'u' =>
		b := toubig(tonum(v));
		base := 10;
		case conv {
		'o' => base = 8;
		'x' or 'X' => base = 16;
		}
		digits := ustr(b, base);
		if(conv == 'X')
			digits = str_upper(digits);
		if(prec >= 0) {
			if(prec == 0 && b == big 0)
				digits = "";
			while(len digits < prec)
				digits = "0" + digits;
		}
		prefix := "";
		if(flags & FHASH) {
			if(conv == 'o' && (len digits == 0 || digits[0] != '0'))
				digits = "0" + digits;
			else if(conv == 'x' && b != big 0)
				prefix = "0x";
			else if(conv == 'X' && b != big 0)
				prefix = "0X";
		}
		return padnum(prefix, digits, width, flags, prec < 0);
	* =>
		return fmtreal(flags, width, prec, conv, tonum(v));
	}
}

str_upper(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'a' && c <= 'z')
			c += 'A' - 'a';
		r[i] = c;
	}
	return r;
}

# Limbo's print gives 17 significant digits and zeros after; C's gives
# the exact value.  Past 17, take them from the exact decimal expansion.
EXACT: con 17;

# x (finite, > 0) exactly as 0.D * 10^E: (D, E), D with no leading zero
exactdec(x: real): (array of byte, int)
{
	b := math->realbits64(x);
	e2 := int ((b >> 52) & big 16r7FF);
	m := b & big 16rFFFFFFFFFFFFF;
	if(e2 == 0)
		e2 = 1;
	else
		m |= big 1 << 52;
	e2 -= 1075;			# x = m * 2^e2
	# little-endian decimal digits of m
	d := array[800] of {* => byte 0};
	n := 0;
	for(; m != big 0; m /= big 10)
		d[n++] = byte int (m % big 10);
	scale := 0;			# x = d * 10^scale
	if(e2 > 0) {
		for(i := 0; i < e2; i++) {
			c := 0;
			for(j := 0; j < n; j++) {
				v := 2*int d[j] + c;
				d[j] = byte (v % 10);
				c = v / 10;
			}
			if(c)
				d[n++] = byte c;
		}
	} else if(e2 < 0) {
		# m / 2^k = m * 5^k / 10^k
		for(i := 0; i < -e2; i++) {
			c := 0;
			for(j := 0; j < n; j++) {
				v := 5*int d[j] + c;
				d[j] = byte (v % 10);
				c = v / 10;
			}
			while(c) {
				d[n++] = byte (c % 10);
				c /= 10;
			}
		}
		scale = e2;
	}
	while(n > 0 && d[n-1] == byte 0)
		n--;
	r := array[n] of byte;
	for(i := 0; i < n; i++)
		r[i] = byte '0' + d[n-1-i];
	return (r, n + scale);
}

# D rounded to n digits, half to even on the exact value: (digits, carried)
rounddec(d: array of byte, n: int): (string, int)
{
	s := "";
	for(i := 0; i < n; i++) {
		if(i < len d)
			s[i] = int d[i];
		else
			s[i] = '0';
	}
	up := 0;
	if(n < len d) {
		c := int d[n];
		if(c > '5')
			up = 1;
		else if(c == '5') {
			for(j := n+1; j < len d; j++)
				if(d[j] != byte '0')
					break;
			if(j < len d)
				up = 1;
			else if(n > 0 && (s[n-1] - '0') & 1)
				up = 1;
			else if(n == 0)
				up = 0;
		}
	}
	if(!up)
		return (s, 0);
	for(i = n-1; i >= 0; i--) {
		if(s[i] != '9') {
			s[i]++;
			return (s, 0);
		}
		s[i] = '0';
	}
	return ("1" + s, 1);
}

# %.*e of x >= 0 exactly: (mantissa, exponent)
exacte(x: real, p: int): (string, int)
{
	if(x == 0.0) {
		s := "0";
		if(p > 0) {
			s += ".";
			for(i := 0; i < p; i++)
				s += "0";
		}
		return (s, 0);
	}
	(d, e) := exactdec(x);
	(r, carry) := rounddec(d, p+1);
	if(carry) {
		e++;
		r = r[0:p+1];
	}
	s := r[0:1];
	if(p > 0)
		s += "." + r[1:];
	return (s, e-1);
}

# %.*f of x >= 0 exactly
exactf(x: real, p: int): string
{
	frac := "";
	for(i := 0; i < p; i++)
		frac += "0";
	if(x == 0.0) {
		if(p > 0)
			return "0." + frac;
		return "0";
	}
	(d, e) := exactdec(x);
	keep := e + p;
	if(keep < 0)
		return exactf(0.0, p);
	r: string;
	carry: int;
	if(keep == 0) {
		# below the last place kept: 1 there or nothing
		pre := array[len d + 1] of byte;
		pre[0] = byte '0';
		pre[1:] = d;
		(r, carry) = rounddec(pre, 1);
		e++;
	} else
		(r, carry) = rounddec(d, keep);
	if(carry)
		e++;
	ip := "0";
	if(e > 0)
		ip = r[0:e];
	else
		r = frac[0:-e] + r;
	f := r[len r - p:];
	if(p > 0)
		return ip + "." + f;
	return ip;
}

# x's digits as %e with p places: (mantissa, exponent)
edigits(x: real, p: int): (string, int)
{
	if(p + 1 > EXACT)
		return exacte(x, p);
	s := sys->sprint("%.*e", p, x);
	for(k := len s - 1; k >= 0; k--)
		if(s[k] == 'e' || s[k] == 'E')
			break;
	if(k < 0)
		return (s, 0);
	return (s[0:k], int s[k+1:]);
}

expstr(e: int): string
{
	s := "+";
	if(e < 0) {
		s = "-";
		e = -e;
	}
	if(e < 10)
		s += "0";
	return s + string e;
}

stripzeros(s: string): string
{
	for(k := 0; k < len s; k++)
		if(s[k] == '.')
			break;
	if(k == len s)
		return s;
	j := len s;
	while(j > k+1 && s[j-1] == '0')
		j--;
	if(j == k+1)
		j = k;
	return s[0:j];
}

# %.*f of x >= 0
fdigits(x: real, p: int): string
{
	n := 0;
	if(x >= 1.0)
		n = int (real math->ilogb(x) * 0.30103) + 2;
	if(n + p > EXACT)
		return exactf(x, p);
	return sys->sprint("%.*f", p, x);
}

fmtreal(flags, width, prec, conv: int, x: real): string
{
	neg := 0;
	if(x < 0.0 || (x == 0.0 && math->copysign(1.0, x) < 0.0)) {
		neg = 1;
		x = -x;
	}
	sign := "";
	if(neg)
		sign = "-";
	else if(flags & FPLUS)
		sign = "+";
	else if(flags & FSPACE)
		sign = " ";
	upper := conv == 'E' || conv == 'G' || conv == 'F' || conv == 'A';
	if(math->isnan(x) || isinf(x)) {
		s := "inf";
		if(math->isnan(x))
			s = "nan";
		if(upper)
			s = str_upper(s);
		return padnum(sign, s, width, flags, 0);
	}
	if(prec < 0)
		prec = 6;
	e := 'e';
	if(upper)
		e = 'E';
	digits: string;
	case conv {
	'f' or 'F' =>
		digits = fdigits(x, prec);
		if(prec == 0 && (flags & FHASH))
			digits += ".";
	'e' or 'E' or 'a' or 'A' =>
		(m, ex) := edigits(x, prec);
		if(prec == 0 && (flags & FHASH))
			m += ".";
		digits = m;
		digits[len digits] = e;
		digits += expstr(ex);
	'g' or 'G' =>
		p := prec;
		if(p == 0)
			p = 1;
		(nil, ex) := edigits(x, p-1);
		if(ex < p && ex >= -4) {
			digits = fdigits(x, p-1-ex);
			if(!(flags & FHASH))
				digits = stripzeros(digits);
			else if(p-1-ex == 0)
				digits += ".";
		} else {
			(m, nil) := edigits(x, p-1);
			if(!(flags & FHASH))
				m = stripzeros(m);
			else if(p == 1)
				m += ".";
			digits = m;
			if(upper)
				digits[len digits] = 'E';
			else
				digits[len digits] = 'e';
			digits += expstr(ex);
		}
	}
	return padnum(sign, digits, width, flags, 1);
}

# ===================================================================
# Regular expressions: POSIX EREs as onetrue-awk reads them
# ===================================================================

CSet: adt {
	neg:	int;
	bits:	array of int;		# 0-127
	ranges:	list of (int, int);	# beyond
};

csnew(): ref CSet
{
	return ref CSet(0, array[4] of {* => 0}, nil);
}

csadd(cs: ref CSet, a, b: int)
{
	for(c := a; c <= b && c < 128; c++)
		cs.bits[c>>5] |= 1 << (c & 31);
	if(b >= 128) {
		if(a < 128)
			a = 128;
		cs.ranges = (a, b) :: cs.ranges;
	}
}

csmember(cs: ref CSet, c: int): int
{
	if(c == '\n' && cs.neg && LINES)
		return 0;
	if(c < 128 && c >= 0)
		return ((cs.bits[c>>5] >> (c & 31)) & 1) ^ cs.neg;
	for(l := cs.ranges; l != nil; l = tl l) {
		(a, b) := hd l;
		if(c >= a && c <= b)
			return !cs.neg;
	}
	return cs.neg;
}

# As Plan 9's regexp(6), and Inferno's regex(2), sed and grep: a regular
# expression sees lines.  . and [^...] do not match a newline, ^ matches
# after one and $ before one.
LINES: con 1;

# at s[i], may a $ match?
dolok(s: string, i: int): int
{
	return i >= len s || (LINES && s[i] == '\n');
}

# parse tree
RCHAR, RANY, RSET, RHAT, RDOL, REMPTY, RCAT, RALT, RSTAR, RPLUS, RQUEST, RREP: con iota;

Rnode: adt {
	op:	int;
	c:	int;
	cs:	ref CSet;
	l, r:	cyclic ref Rnode;
	min, max:	int;
};

# NFA
NCHAR, NANY, NSET, NSPLIT, NEPS, NHAT, NDOL, NMATCH: con iota;

DState: adt {
	nodes:	array of int;
	acc:	int;		# a match ends here
	accend:	int;		# a match ends here if this is the end
	next:	array of ref DState;	# by character below 128
	other:	list of (int, ref DState);
};

Rex: adt {
	pat:	string;
	op:	array of int;
	arg:	array of int;
	out1:	array of int;
	out2:	array of int;
	sets:	array of ref CSet;
	nn:	int;
	nsets:	int;
	start:	int;
	states:	ref Smap;
	stab:	array of ref DState;
	nstates:	int;
	ahat:	ref DState;	# anchored, at the string's start
	anohat:	ref DState;	# anchored, elsewhere
	u0:	ref DState;	# unanchored, at the start
	mark:	array of int;
	mark2:	array of int;
	epoch:	int;
	# while parsing
	p:	string;
	pos:	int;
};

reerr(r: ref Rex, msg: string)
{
	fatal(sys->sprint("syntax error in regular expression %s at %s: %s", r.pat, r.p[r.pos:], msg));
}

reparse(r: ref Rex): ref Rnode
{
	n := realt(r);
	if(r.pos < len r.p)
		reerr(r, "unmatched )");
	return n;
}

realt(r: ref Rex): ref Rnode
{
	l := recat(r);
	while(r.pos < len r.p && r.p[r.pos] == '|') {
		r.pos++;
		l = ref Rnode(RALT, 0, nil, l, recat(r), 0, 0);
	}
	return l;
}

recat(r: ref Rex): ref Rnode
{
	l: ref Rnode;
	while(r.pos < len r.p) {
		c := r.p[r.pos];
		if(c == '|' || c == ')')
			break;
		a := rerep(r);
		if(l == nil)
			l = a;
		else
			l = ref Rnode(RCAT, 0, nil, l, a, 0, 0);
	}
	if(l == nil)
		l = ref Rnode(REMPTY, 0, nil, nil, nil, 0, 0);
	return l;
}

# {n}, {n,}, {n,m} at r.pos: (ok, min, max, end); max -1 for no bound
interval(r: ref Rex): (int, int, int, int)
{
	p := r.p;
	i := r.pos + 1;
	if(i >= len p || !isdigit(p[i]))
		return (0, 0, 0, 0);
	min := 0;
	while(i < len p && isdigit(p[i]))
		min = min*10 + p[i++] - '0';
	max := min;
	if(i < len p && p[i] == ',') {
		i++;
		max = -1;
		if(i < len p && isdigit(p[i])) {
			max = 0;
			while(i < len p && isdigit(p[i]))
				max = max*10 + p[i++] - '0';
		}
	}
	if(i >= len p || p[i] != '}')
		return (0, 0, 0, 0);
	if(min > 255 || max > 255 || (max >= 0 && max < min))
		reerr(r, "bad repetition");
	return (1, min, max, i+1);
}

rerep(r: ref Rex): ref Rnode
{
	a := reatom(r);
	for(;;) {
		if(r.pos >= len r.p)
			break;
		case r.p[r.pos] {
		'*' =>
			r.pos++;
			a = ref Rnode(RSTAR, 0, nil, a, nil, 0, 0);
		'+' =>
			r.pos++;
			a = ref Rnode(RPLUS, 0, nil, a, nil, 0, 0);
		'?' =>
			r.pos++;
			a = ref Rnode(RQUEST, 0, nil, a, nil, 0, 0);
		'{' =>
			(ok, min, max, end) := interval(r);
			if(!ok)
				return a;
			r.pos = end;
			a = ref Rnode(RREP, 0, nil, a, nil, min, max);
		* =>
			return a;
		}
	}
	return a;
}

# a character after a backslash, as onetrue-awk's quoted()
reesc(r: ref Rex): int
{
	p := r.p;
	if(r.pos >= len p)
		return '\\';
	c := p[r.pos++];
	case c {
	't' => return '\t';
	'n' => return '\n';
	'f' => return '\f';
	'r' => return '\r';
	'b' => return '\b';
	'v' => return '\v';
	'a' => return '\a';
	'x' =>
		return hexdigits(r, 2);
	'u' =>
		return hexdigits(r, 8);
	'0' to '7' =>
		v := c - '0';
		for(k := 0; k < 2 && r.pos < len p && p[r.pos] >= '0' && p[r.pos] <= '7'; k++)
			v = v*8 + p[r.pos++] - '0';
		return v;
	}
	return c;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	c = lower(c);
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return -1;
}

hexdigits(r: ref Rex, max: int): int
{
	v := 0;
	for(k := 0; k < max && r.pos < len r.p && hexval(r.p[r.pos]) >= 0; k++)
		v = v*16 + hexval(r.p[r.pos++]);
	return v;
}

reatom(r: ref Rex): ref Rnode
{
	p := r.p;
	c := p[r.pos++];
	case c {
	'(' =>
		if(r.pos < len p && p[r.pos] == ')') {
			r.pos++;
			return ref Rnode(REMPTY, 0, nil, nil, nil, 0, 0);
		}
		n := realt(r);
		if(r.pos >= len p || p[r.pos] != ')')
			reerr(r, "missing )");
		r.pos++;
		return n;
	'.' =>
		return ref Rnode(RANY, 0, nil, nil, nil, 0, 0);
	'^' =>
		return ref Rnode(RHAT, 0, nil, nil, nil, 0, 0);
	'$' =>
		return ref Rnode(RDOL, 0, nil, nil, nil, 0, 0);
	'[' =>
		return ref Rnode(RSET, 0, recclass(r), nil, nil, 0, 0);
	'\\' =>
		return ref Rnode(RCHAR, reesc(r), nil, nil, nil, 0, 0);
	}
	return ref Rnode(RCHAR, c, nil, nil, nil, 0, 0);
}

classes := array[] of {
	"alnum", "alpha", "blank", "cntrl", "digit", "graph",
	"lower", "print", "punct", "space", "upper", "xdigit",
};

inclass(name: string, c: int): int
{
	case name {
	"alnum" => return isdigit(c) || isalpha(c);
	"alpha" => return isalpha(c);
	"blank" => return c == ' ' || c == '\t';
	"cntrl" => return c < 32 || c == 127;
	"digit" => return isdigit(c);
	"graph" => return c > 32 && c < 127;
	"lower" => return c >= 'a' && c <= 'z';
	"print" => return c >= 32 && c < 127;
	"punct" => return c > 32 && c < 127 && !isdigit(c) && !isalpha(c);
	"space" => return isspace(c);
	"upper" => return c >= 'A' && c <= 'Z';
	"xdigit" => return hexval(c) >= 0;
	}
	return 0;
}

isalpha(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

recclass(r: ref Rex): ref CSet
{
	p := r.p;
	cs := csnew();
	if(r.pos < len p && p[r.pos] == '^') {
		cs.neg = 1;
		r.pos++;
	}
	first := 1;
	for(;;) {
		if(r.pos >= len p)
			reerr(r, "missing ]");
		c := p[r.pos];
		if(c == ']' && !first) {
			r.pos++;
			break;
		}
		first = 0;
		if(c == '[' && r.pos+1 < len p && p[r.pos+1] == ':') {
			for(k := 0; k < len classes; k++) {
				nm := "[:" + classes[k] + ":]";
				if(r.pos + len nm <= len p && p[r.pos:r.pos+len nm] == nm)
					break;
			}
			if(k < len classes) {
				for(ch := 0; ch < 128; ch++)
					if(inclass(classes[k], ch))
						csadd(cs, ch, ch);
				r.pos += len classes[k] + 4;
				continue;
			}
		}
		r.pos++;
		if(c == '\\')
			c = reesc(r);
		hi := c;
		if(r.pos+1 < len p && p[r.pos] == '-' && p[r.pos+1] != ']') {
			r.pos++;
			hi = p[r.pos++];
			if(hi == '\\')
				hi = reesc(r);
			if(hi < c)
				continue;	# an empty range
		}
		csadd(cs, c, hi);
	}
	return cs;
}

nfanew(r: ref Rex, op, arg, o1, o2: int): int
{
	if(r.nn >= len r.op) {
		n := 2 * len r.op;
		r.op = grow(r.op, n);
		r.arg = grow(r.arg, n);
		r.out1 = grow(r.out1, n);
		r.out2 = grow(r.out2, n);
	}
	k := r.nn++;
	r.op[k] = op;
	r.arg[k] = arg;
	r.out1[k] = o1;
	r.out2[k] = o2;
	return k;
}

grow(a: array of int, n: int): array of int
{
	b := array[n] of int;
	b[0:] = a;
	return b;
}

patch(r: ref Rex, outs: list of int, dst: int)
{
	for(; outs != nil; outs = tl outs) {
		o := hd outs;
		if(o & 1)
			r.out2[o>>1] = dst;
		else
			r.out1[o>>1] = dst;
	}
}

append(a, b: list of int): list of int
{
	for(; a != nil; a = tl a)
		b = hd a :: b;
	return b;
}

frag(r: ref Rex, n: ref Rnode): (int, list of int)
{
	case n.op {
	RCHAR =>
		s := nfanew(r, NCHAR, n.c, -1, -1);
		return (s, s<<1 :: nil);
	RANY =>
		s := nfanew(r, NANY, 0, -1, -1);
		return (s, s<<1 :: nil);
	RSET =>
		if(r.nsets >= len r.sets) {
			ns := array[2 * len r.sets + 1] of ref CSet;
			ns[0:] = r.sets;
			r.sets = ns;
		}
		r.sets[r.nsets] = n.cs;
		s := nfanew(r, NSET, r.nsets++, -1, -1);
		return (s, s<<1 :: nil);
	RHAT =>
		s := nfanew(r, NHAT, 0, -1, -1);
		return (s, s<<1 :: nil);
	RDOL =>
		s := nfanew(r, NDOL, 0, -1, -1);
		return (s, s<<1 :: nil);
	REMPTY =>
		s := nfanew(r, NEPS, 0, -1, -1);
		return (s, s<<1 :: nil);
	RCAT =>
		(s1, o1) := frag(r, n.l);
		(s2, o2) := frag(r, n.r);
		patch(r, o1, s2);
		return (s1, o2);
	RALT =>
		(s1, o1) := frag(r, n.l);
		(s2, o2) := frag(r, n.r);
		s := nfanew(r, NSPLIT, 0, s1, s2);
		return (s, append(o1, o2));
	RSTAR =>
		(s1, o1) := frag(r, n.l);
		s := nfanew(r, NSPLIT, 0, s1, -1);
		patch(r, o1, s);
		return (s, (s<<1)|1 :: nil);
	RPLUS =>
		(s1, o1) := frag(r, n.l);
		s := nfanew(r, NSPLIT, 0, s1, -1);
		patch(r, o1, s);
		return (s1, (s<<1)|1 :: nil);
	RQUEST =>
		(s1, o1) := frag(r, n.l);
		s := nfanew(r, NSPLIT, 0, s1, -1);
		return (s, (s<<1)|1 :: o1);
	RREP =>
		e := ref Rnode(REMPTY, 0, nil, nil, nil, 0, 0);
		seq := e;
		for(k := 0; k < n.min; k++)
			seq = ref Rnode(RCAT, 0, nil, seq, n.l, 0, 0);
		if(n.max < 0)
			seq = ref Rnode(RCAT, 0, nil, seq, ref Rnode(RSTAR, 0, nil, n.l, nil, 0, 0), 0, 0);
		else if(n.max > n.min) {
			t: ref Rnode;
			for(k = n.min; k < n.max; k++) {
				if(t == nil)
					t = ref Rnode(RQUEST, 0, nil, n.l, nil, 0, 0);
				else
					t = ref Rnode(RQUEST, 0, nil, ref Rnode(RCAT, 0, nil, n.l, t, 0, 0), nil, 0, 0);
			}
			seq = ref Rnode(RCAT, 0, nil, seq, t, 0, 0);
		}
		return frag(r, seq);
	}
	return (-1, nil);
}

recompile(pat: string): ref Rex
{
	r := ref Rex;
	r.pat = pat;
	r.p = pat;
	r.pos = 0;
	r.op = array[16] of int;
	r.arg = array[16] of int;
	r.out1 = array[16] of int;
	r.out2 = array[16] of int;
	r.sets = array[4] of ref CSet;
	tree := reparse(r);
	(s, outs) := frag(r, tree);
	m := nfanew(r, NMATCH, 0, -1, -1);
	patch(r, outs, m);
	r.start = s;
	r.p = nil;
	r.mark = array[r.nn] of {* => 0};
	r.mark2 = array[r.nn] of {* => 0};
	reset(r);
	return r;
}

MAXSTATES: con 2000;

reset(r: ref Rex)
{
	r.states = Smap.new();
	r.stab = array[64] of ref DState;
	r.nstates = 0;
	r.ahat = closure(r, r.start :: nil, 1, 'a');
	r.anohat = closure(r, r.start :: nil, 0, 'a');
	r.u0 = closure(r, r.start :: nil, 1, 'u');
}

# the state reached from seeds by moves that consume nothing
closure(r: ref Rex, seeds: list of int, hatok, fam: int): ref DState
{
	r.epoch++;
	if(r.epoch == 16r7FFFFFFF) {
		for(k := 0; k < r.nn; k++)
			r.mark[k] = r.mark2[k] = 0;
		r.epoch = 1;
	}
	ep := r.epoch;
	nodes: list of int;
	nnodes := 0;
	acc := 0;
	accend := 0;
	stack := seeds;
	dols: list of int;
	while(stack != nil) {
		s := hd stack;
		stack = tl stack;
		if(s < 0 || r.mark[s] == ep)
			continue;
		r.mark[s] = ep;
		case r.op[s] {
		NSPLIT =>
			stack = r.out1[s] :: r.out2[s] :: stack;
		NEPS =>
			stack = r.out1[s] :: stack;
		NHAT =>
			if(hatok)
				stack = r.out1[s] :: stack;
		NDOL =>
			dols = r.out1[s] :: dols;
		NMATCH =>
			acc = 1;
		* =>
			nodes = s :: nodes;
			nnodes++;
		}
	}
	# past a $, only the end: follow what consumes nothing to a match
	while(dols != nil) {
		s := hd dols;
		dols = tl dols;
		if(s < 0 || r.mark2[s] == ep)
			continue;
		r.mark2[s] = ep;
		case r.op[s] {
		NSPLIT =>
			dols = r.out1[s] :: r.out2[s] :: dols;
		NEPS or NDOL =>
			dols = r.out1[s] :: dols;
		NHAT =>
			if(hatok)
				dols = r.out1[s] :: dols;
		NMATCH =>
			accend = 1;
		}
	}
	if(acc)
		accend = 1;
	a := array[nnodes] of int;
	for(k := 0; nodes != nil; nodes = tl nodes)
		a[k++] = hd nodes;
	sortints(a);
	key := "";
	key[0] = fam;
	key[1] = '0' + acc + 2*accend;
	for(k = 0; k < len a; k++) {
		key += string a[k];
		key[len key] = ',';
	}
	i := r.states.find(key);
	if(i >= 0)
		return r.stab[i];
	st := ref DState(a, acc, accend, nil, nil);
	if(r.nstates >= len r.stab) {
		ns := array[2 * len r.stab] of ref DState;
		ns[0:] = r.stab;
		r.stab = ns;
	}
	r.stab[r.nstates] = st;
	r.states.add(key, r.nstates++);
	return st;
}

sortints(a: array of int)
{
	for(i := 1; i < len a; i++) {
		x := a[i];
		j := i - 1;
		while(j >= 0 && a[j] > x) {
			a[j+1] = a[j];
			j--;
		}
		a[j+1] = x;
	}
}

step(r: ref Rex, st: ref DState, c, fam: int): ref DState
{
	if(c < 128 && c >= 0) {
		if(st.next != nil && (t := st.next[c]) != nil)
			return t;
	} else
		for(l := st.other; l != nil; l = tl l) {
			(k, t) := hd l;
			if(k == c)
				return t;
		}
	if(r.nstates > MAXSTATES) {
		reset(r);
		# st belongs to the old cache; its successor is still right
	}
	seeds: list of int;
	if(fam == 'u')
		seeds = r.start :: nil;
	for(k := 0; k < len st.nodes; k++) {
		s := st.nodes[k];
		ok := 0;
		case r.op[s] {
		NCHAR => ok = r.arg[s] == c;
		NANY => ok = c != '\n' || !LINES;
		NSET => ok = csmember(r.sets[r.arg[s]], c);
		}
		if(ok)
			seeds = r.out1[s] :: seeds;
	}
	t := closure(r, seeds, LINES && c == '\n', fam);
	if(c < 128 && c >= 0) {
		if(st.next == nil)
			st.next = array[128] of ref DState;
		st.next[c] = t;
	} else
		st.other = (c, t) :: st.other;
	return t;
}

dead(st: ref DState): int
{
	return len st.nodes == 0 && !st.accend;
}

# does s hold a match?
rematch(r: ref Rex, s: string): int
{
	st := r.u0;
	if(st.acc)
		return 1;
	n := len s;
	for(i := 0; i < n; i++) {
		if(st.accend && dolok(s, i))
			return 1;
		st = step(r, st, s[i], 'u');
		if(st.acc)
			return 1;
	}
	return st.accend;
}

# the leftmost-longest match beginning at or after from
research(r: ref Rex, s: string, from: int): (int, int)
{
	n := len s;
	if(from == 0 && !rematch(r, s))
		return (-1, -1);
	for(i := from; i <= n; i++) {
		st := r.anohat;
		if(i == 0 || (LINES && s[i-1] == '\n'))
			st = r.ahat;
		last := -1;
		if(st.acc || (st.accend && dolok(s, i)))
			last = i;
		for(j := i; j < n && !dead(st); j++) {
			st = step(r, st, s[j], 'a');
			if(st.acc || (st.accend && dolok(s, j+1)))
				last = j+1;
		}
		if(last >= 0)
			return (i, last);
	}
	return (-1, -1);
}

recache: ref Smap;
recached: array of ref Rex;
nrecached := 0;

getrex(pat: string): ref Rex
{
	if(recache == nil || nrecached >= 500) {
		recache = Smap.new();
		recached = array[500] of ref Rex;
		nrecached = 0;
	}
	i := recache.find(pat);
	if(i >= 0)
		return recached[i];
	r := recompile(pat);
	recached[nrecached] = r;
	recache.add(pat, nrecached++);
	return r;
}

# ===================================================================
# Lexer
# ===================================================================

TEOF, TNL, TSEMI, TLBRACE, TRBRACE, TLPAREN, TRPAREN, TLBRACKET, TRBRACKET,
TCOMMA, TNUMBER, TSTRING, TERE, TNAME, TFUNCNAME, TBUILTIN,
TPLUS, TMINUS, TSTAR, TDIV, TMOD, TPOW,
TASSIGN, TADDASSIGN, TSUBASSIGN, TMULASSIGN, TDIVASSIGN, TMODASSIGN, TPOWASSIGN,
TEQ, TNE, TLT, TLE, TGT, TGE, TAPPEND,
TAND, TOR, TNOT, TMATCH, TNOMATCH, TINCR, TDECR,
TDOLLAR, TQUEST, TCOLON, TPIPE,
TBEGIN, TEND, TFUNCTION, TIF, TELSE, TWHILE, TFOR, TDO, TBREAK, TCONTINUE,
TNEXT, TNEXTFILE, TEXIT, TRETURN, TDELETE, TGETLINE, TPRINT, TPRINTF, TIN: con iota;

# builtins
BLENGTH, BSUBSTR, BINDEX, BSPLIT, BSUB, BGSUB, BMATCH, BSPRINTF,
BSIN, BCOS, BATAN2, BEXP, BLOG, BSQRT, BINT, BRAND, BSRAND,
BTOLOWER, BTOUPPER, BSYSTEM, BCLOSE, BFFLUSH, BUTF: con iota;

builtins := array[] of {
	"length", "substr", "index", "split", "sub", "gsub", "match", "sprintf",
	"sin", "cos", "atan2", "exp", "log", "sqrt", "int", "rand", "srand",
	"tolower", "toupper", "system", "close", "fflush",
	"utf",	# Plan 9's: the character whose code is its argument
};

Lex: adt {
	src:	string;
	pos:	int;
	line:	int;
	tok:	int;
	start:	int;
	s:	string;
	n:	real;
	bi:	int;
};

lx: Lex;

lexerr(msg: string)
{
	near := "";
	if(lx.start < len lx.src) {
		e := lx.start + 20;
		if(e > len lx.src)
			e = len lx.src;
		near = lx.src[lx.start:e];
		for(k := 0; k < len near; k++)
			if(near[k] == '\n') {
				near = near[0:k];
				break;
			}
	}
	fatal(sys->sprint("%s at source line %d near '%s'", msg, lx.line, near));
}

isword(c: int): int
{
	return isalpha(c) || isdigit(c) || c == '_';
}

next()
{
	src := lx.src;
	n := len src;
	for(;;) {
		if(lx.pos >= n) {
			lx.start = n;
			lx.tok = TEOF;
			return;
		}
		c := src[lx.pos];
		if(c == ' ' || c == '\t' || c == '\r') {
			lx.pos++;
			continue;
		}
		if(c == '\\' && lx.pos+1 < n && src[lx.pos+1] == '\n') {
			lx.pos += 2;
			lx.line++;
			continue;
		}
		if(c == '\\' && lx.pos+2 < n && src[lx.pos+1] == '\r' && src[lx.pos+2] == '\n') {
			lx.pos += 3;
			lx.line++;
			continue;
		}
		if(c == '#') {
			while(lx.pos < n && src[lx.pos] != '\n')
				lx.pos++;
			continue;
		}
		break;
	}
	lx.start = lx.pos;
	c := src[lx.pos++];
	if(c == '\n') {
		lx.line++;
		lx.tok = TNL;
		return;
	}
	if(isdigit(c) || (c == '.' && lx.pos < n && isdigit(src[lx.pos]))) {
		e := numend(src, lx.start);
		lx.pos = e;
		lx.s = src[lx.start:e];
		lx.n = real lx.s;
		lx.tok = TNUMBER;
		return;
	}
	if(isalpha(c) || c == '_') {
		while(lx.pos < n && isword(src[lx.pos]))
			lx.pos++;
		w := src[lx.start:lx.pos];
		lx.s = w;
		case w {
		"BEGIN" => lx.tok = TBEGIN;
		"END" => lx.tok = TEND;
		"function" or "func" => lx.tok = TFUNCTION;
		"if" => lx.tok = TIF;
		"else" => lx.tok = TELSE;
		"while" => lx.tok = TWHILE;
		"for" => lx.tok = TFOR;
		"do" => lx.tok = TDO;
		"break" => lx.tok = TBREAK;
		"continue" => lx.tok = TCONTINUE;
		"next" => lx.tok = TNEXT;
		"nextfile" => lx.tok = TNEXTFILE;
		"exit" => lx.tok = TEXIT;
		"return" => lx.tok = TRETURN;
		"delete" => lx.tok = TDELETE;
		"getline" => lx.tok = TGETLINE;
		"print" => lx.tok = TPRINT;
		"printf" => lx.tok = TPRINTF;
		"in" => lx.tok = TIN;
		* =>
			for(k := 0; k < len builtins; k++)
				if(builtins[k] == w) {
					lx.tok = TBUILTIN;
					lx.bi = k;
					return;
				}
			if(lx.pos < n && src[lx.pos] == '(')
				lx.tok = TFUNCNAME;
			else
				lx.tok = TNAME;
		}
		return;
	}
	if(c == '"') {
		lx.s = lexstring();
		lx.tok = TSTRING;
		return;
	}
	nc := -1;
	if(lx.pos < n)
		nc = src[lx.pos];
	t := -1;
	case c {
	'{' => t = TLBRACE;
	'}' => t = TRBRACE;
	'(' => t = TLPAREN;
	')' => t = TRPAREN;
	'[' => t = TLBRACKET;
	']' => t = TRBRACKET;
	';' => t = TSEMI;
	',' => t = TCOMMA;
	'$' => t = TDOLLAR;
	'?' => t = TQUEST;
	':' => t = TCOLON;
	'~' => t = TMATCH;
	'+' =>
		t = TPLUS;
		if(nc == '+') t = TINCR;
		else if(nc == '=') t = TADDASSIGN;
	'-' =>
		t = TMINUS;
		if(nc == '-') t = TDECR;
		else if(nc == '=') t = TSUBASSIGN;
	'*' =>
		t = TSTAR;
		if(nc == '*') {
			lx.pos++;
			t = TPOW;
			if(lx.pos < n && src[lx.pos] == '=') {
				lx.pos++;
				t = TPOWASSIGN;
			}
			lx.tok = t;
			return;
		} else if(nc == '=') t = TMULASSIGN;
	'/' =>
		t = TDIV;
		if(nc == '=') t = TDIVASSIGN;
	'%' =>
		t = TMOD;
		if(nc == '=') t = TMODASSIGN;
	'^' =>
		t = TPOW;
		if(nc == '=') t = TPOWASSIGN;
	'=' =>
		t = TASSIGN;
		if(nc == '=') t = TEQ;
	'!' =>
		t = TNOT;
		if(nc == '=') t = TNE;
		else if(nc == '~') t = TNOMATCH;
	'<' =>
		t = TLT;
		if(nc == '=') t = TLE;
	'>' =>
		t = TGT;
		if(nc == '=') t = TGE;
		else if(nc == '>') t = TAPPEND;
	'|' =>
		t = TPIPE;
		if(nc == '|') t = TOR;
	'&' =>
		if(nc == '&') t = TAND;
	}
	if(t < 0)
		lexerr(sys->sprint("unexpected character '%c'", c));
	# the two-character tokens
	case t {
	TINCR or TDECR or TADDASSIGN or TSUBASSIGN or TMULASSIGN or TDIVASSIGN or
	TMODASSIGN or TPOWASSIGN or TEQ or TNE or TNOMATCH or TLE or TGE or
	TAPPEND or TOR or TAND =>
		if(!(c == '^' && t == TPOWASSIGN && nc != '='))
			lx.pos++;
	}
	lx.tok = t;
}

lexstring(): string
{
	src := lx.src;
	n := len src;
	s := "";
	for(;;) {
		if(lx.pos >= n || src[lx.pos] == '\n')
			lexerr("non-terminated string");
		c := src[lx.pos++];
		if(c == '"')
			break;
		if(c != '\\') {
			s[len s] = c;
			continue;
		}
		if(lx.pos >= n)
			lexerr("non-terminated string");
		c = src[lx.pos++];
		case c {
		'\n' =>
			lx.line++;
		'"' => s[len s] = '"';
		'n' => s[len s] = '\n';
		't' => s[len s] = '\t';
		'f' => s[len s] = '\f';
		'r' => s[len s] = '\r';
		'b' => s[len s] = '\b';
		'v' => s[len s] = '\v';
		'a' => s[len s] = '\a';
		'\\' => s[len s] = '\\';
		'0' to '7' =>
			v := c - '0';
			for(k := 0; k < 2 && lx.pos < n && src[lx.pos] >= '0' && src[lx.pos] <= '7'; k++)
				v = v*8 + src[lx.pos++] - '0';
			s[len s] = v;
		'x' =>
			if(lx.pos >= n || hexval(src[lx.pos]) < 0) {
				s[len s] = '\\';
				s[len s] = 'x';
				continue;
			}
			v := 0;
			for(k := 0; k < 2 && lx.pos < n && hexval(src[lx.pos]) >= 0; k++)
				v = v*16 + hexval(src[lx.pos++]);
			s[len s] = v;
		'u' =>
			v := 0;
			for(k := 0; k < 8 && lx.pos < n && hexval(src[lx.pos]) >= 0; k++)
				v = v*16 + hexval(src[lx.pos++]);
			s[len s] = v;
		* =>
			s[len s] = c;
		}
	}
	return s;
}

# the current token, a / or /=, is a regular expression
lexregex(): string
{
	src := lx.src;
	n := len src;
	lx.pos = lx.start + 1;
	s := "";
	for(;;) {
		if(lx.pos >= n)
			lexerr("non-terminated regular expression");
		c := src[lx.pos++];
		if(c == '\n')
			lexerr("newline in regular expression");
		if(c == '/')
			break;
		if(c == '\\' && lx.pos < n) {
			s[len s] = c;
			c = src[lx.pos++];
		}
		s[len s] = c;
	}
	lx.tok = TERE;
	return s;
}

# ===================================================================
# Parse tree
# ===================================================================

# binary operators
OADD, OSUB, OMUL, ODIV, OMOD, OPOW, OCAT, OLT, OLE, OGT, OGE, OEQ, ONE: con iota;
# unary
ONEG, OPLUS, ONOT: con iota;
# getline sources
GMAIN, GFILE, GCMD: con iota;
# redirections
RNONE, RFILE, RAPPEND, RPIPE: con iota;

Node: adt {
	pick {
	Num =>
		v:	real;
	Str =>
		s:	string;
	Ere =>
		re:	ref Rex;
	Gvar =>
		slot:	int;
		name:	string;
	Lvar =>
		slot:	int;
		name:	string;
	Field =>
		e:	cyclic ref Node;
	Index =>
		arr:	cyclic ref Node;
		subs:	cyclic list of ref Node;
	Unop =>
		op:	int;
		e:	cyclic ref Node;
	Binop =>
		op:	int;
		l, r:	cyclic ref Node;
	And or Or =>
		l, r:	cyclic ref Node;
	Cond =>
		c, t, f:	cyclic ref Node;
	Match =>
		neg:	int;
		l, r:	cyclic ref Node;
	In =>
		subs:	cyclic list of ref Node;
		arr:	cyclic ref Node;
	Assign =>
		op:	int;	# -1 for =
		lv, e:	cyclic ref Node;
	Incdec =>
		inc, post:	int;
		lv:	cyclic ref Node;
	Call =>
		name:	string;
		fnum:	int;
		args:	cyclic list of ref Node;
	Builtin =>
		id:	int;
		args:	cyclic list of ref Node;
	Getline =>
		kind:	int;
		lv:	cyclic ref Node;
		src:	cyclic ref Node;
	Group =>
		es:	cyclic list of ref Node;
	# statements
	Print =>
		printf:	int;
		args:	cyclic list of ref Node;
		redir:	int;
		dest:	cyclic ref Node;
	If =>
		c, t, f:	cyclic ref Node;
	While =>
		c, body:	cyclic ref Node;
	Do =>
		body, c:	cyclic ref Node;
	For =>
		init, c, step, body:	cyclic ref Node;
	Forin =>
		v, arr, body:	cyclic ref Node;
	Block =>
		stmts:	cyclic list of ref Node;
	Expr =>
		e:	cyclic ref Node;
	Next or Nextfile or Break or Continue =>
	Exit or Return =>
		e:	cyclic ref Node;
	Delete =>
		arr:	cyclic ref Node;
		subs:	cyclic list of ref Node;
	}
};

Rule: adt {
	pat, pat2:	ref Node;
	action:	ref Node;	# nil: print $0
	inrange:	int;
};

Func: adt {
	name:	string;
	nparams:	int;
	body:	ref Node;
	defined:	int;
};

begins: list of ref Rule;
mains: list of ref Rule;
ends: list of ref Rule;
funcs := array[8] of ref Func;
nfuncs := 0;
funcmap: ref Smap;

# globals
gvars := array[64] of ref Var;
ngvars := 0;
gmap: ref Smap;

# the built-in variables' slots
VNR, VFNR, VNF, VFS, VOFS, VORS, VRS, VFILENAME, VSUBSEP, VRSTART, VRLENGTH,
VCONVFMT, VOFMT, VENVIRON, VARGC, VARGV, NSPECIAL: con iota;

specials := array[] of {
	"NR", "FNR", "NF", "FS", "OFS", "ORS", "RS", "FILENAME", "SUBSEP", "RSTART",
	"RLENGTH", "CONVFMT", "OFMT", "ENVIRON", "ARGC", "ARGV",
};

# parsing a function: its parameters
params: ref Smap;
nogt := 0;	# in print's expression list, > is a redirection
noin := 0;

gslot(name: string): int
{
	i := gmap.find(name);
	if(i >= 0)
		return i;
	if(ngvars >= len gvars) {
		ng := array[2 * len gvars] of ref Var;
		ng[0:] = gvars;
		gvars = ng;
	}
	gvars[ngvars] = ref Var(uninit(), UNTYPED, nil);
	gmap.add(name, ngvars);
	return ngvars++;
}

varnode(name: string): ref Node
{
	if(params != nil) {
		i := params.find(name);
		if(i >= 0)
			return ref Node.Lvar(i, name);
	}
	if(funcmap.find(name) >= 0)
		lexerr(sys->sprint("%s is a function, not a variable", name));
	return ref Node.Gvar(gslot(name), name);
}

funcslot(name: string): int
{
	i := funcmap.find(name);
	if(i >= 0)
		return i;
	if(nfuncs >= len funcs) {
		nfa := array[2 * len funcs] of ref Func;
		nfa[0:] = funcs;
		funcs = nfa;
	}
	funcs[nfuncs] = ref Func(name, 0, nil, 0);
	funcmap.add(name, nfuncs);
	return nfuncs++;
}

expect(t: int, what: string)
{
	if(lx.tok != t)
		lexerr("syntax error: expected " + what);
	next();
}

optnl()
{
	while(lx.tok == TNL)
		next();
}

optterms()
{
	while(lx.tok == TNL || lx.tok == TSEMI)
		next();
}

parse(prog: string)
{
	lx = Lex(prog, 0, 1, TNL, 0, nil, 0.0, 0);
	next();
	optterms();
	while(lx.tok != TEOF) {
		item();
		optterms();
	}
	for(i := 0; i < nfuncs; i++)
		if(!funcs[i].defined)
			fatal(sys->sprint("calling undefined function %s", funcs[i].name));
}

item()
{
	case lx.tok {
	TFUNCTION =>
		next();
		if(lx.tok != TNAME && lx.tok != TFUNCNAME)
			lexerr("syntax error: function name");
		name := lx.s;
		if(gmap.find(name) >= 0)
			lexerr(sys->sprint("%s is a variable, not a function", name));
		f := funcs[funcslot(name)];
		if(f.defined)
			lexerr(sys->sprint("function %s redefined", name));
		next();
		expect(TLPAREN, "(");
		params = Smap.new();
		np := 0;
		optnl();
		while(lx.tok != TRPAREN) {
			if(lx.tok != TNAME)
				lexerr("syntax error: parameter name");
			if(params.find(lx.s) >= 0)
				lexerr("duplicate parameter " + lx.s);
			params.add(lx.s, np++);
			next();
			optnl();
			if(lx.tok == TCOMMA) {
				next();
				optnl();
			} else if(lx.tok != TRPAREN)
				lexerr("syntax error in parameter list");
		}
		next();
		f.nparams = np;
		f.defined = 1;
		optnl();
		f.body = block();
		params = nil;
	TBEGIN =>
		next();
		optnl();
		begins = ref Rule(nil, nil, block(), 0) :: begins;
	TEND =>
		next();
		optnl();
		ends = ref Rule(nil, nil, block(), 0) :: ends;
	TLBRACE =>
		mains = ref Rule(nil, nil, block(), 0) :: mains;
	* =>
		r := ref Rule(expr(), nil, nil, 0);
		if(lx.tok == TCOMMA) {
			next();
			optnl();
			r.pat2 = expr();
		}
		if(lx.tok == TLBRACE)
			r.action = block();
		else if(lx.tok != TNL && lx.tok != TSEMI && lx.tok != TEOF)
			lexerr("syntax error");
		mains = r :: mains;
	}
}

block(): ref Node
{
	expect(TLBRACE, "{");
	stmts: list of ref Node;
	optterms();
	while(lx.tok != TRBRACE) {
		if(lx.tok == TEOF)
			lexerr("syntax error: missing }");
		stmts = stmt() :: stmts;
		optterms();
	}
	next();
	return ref Node.Block(rev(stmts));
}

rev(l: list of ref Node): list of ref Node
{
	r: list of ref Node;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# a simple statement's end
term()
{
	case lx.tok {
	TSEMI or TNL =>
		next();
	TRBRACE or TEOF =>
		;
	* =>
		lexerr("syntax error");
	}
}

saved(): Lex
{
	return lx;
}

stmt(): ref Node
{
	case lx.tok {
	TLBRACE =>
		return block();
	TSEMI =>
		next();
		return ref Node.Block(nil);
	TIF =>
		next();
		expect(TLPAREN, "(");
		c := expr();
		expect(TRPAREN, ")");
		optnl();
		t := stmt();
		save := saved();
		optterms();
		f: ref Node;
		if(lx.tok == TELSE) {
			next();
			optnl();
			f = stmt();
		} else
			lx = save;
		return ref Node.If(c, t, f);
	TWHILE =>
		next();
		expect(TLPAREN, "(");
		c := expr();
		expect(TRPAREN, ")");
		if(lx.tok == TSEMI) {
			next();
			return ref Node.While(c, ref Node.Block(nil));
		}
		optnl();
		return ref Node.While(c, stmt());
	TDO =>
		next();
		optnl();
		body := stmt();
		optterms();
		expect(TWHILE, "while");
		expect(TLPAREN, "(");
		c := expr();
		expect(TRPAREN, ")");
		term();
		return ref Node.Do(body, c);
	TFOR =>
		next();
		expect(TLPAREN, "(");
		if(lx.tok == TNAME) {
			save := saved();
			v := varnode(lx.s);
			next();
			if(lx.tok == TIN) {
				next();
				if(lx.tok == TNAME) {
					a := varnode(lx.s);
					next();
					if(lx.tok == TRPAREN) {
						next();
						optnl();
						return ref Node.Forin(v, a, stmt());
					}
				}
			}
			lx = save;
		}
		init: ref Node;
		if(lx.tok != TSEMI)
			init = simple();
		expect(TSEMI, ";");
		optnl();
		c: ref Node;
		if(lx.tok != TSEMI)
			c = expr();
		expect(TSEMI, ";");
		optnl();
		s: ref Node;
		if(lx.tok != TRPAREN)
			s = simple();
		expect(TRPAREN, ")");
		if(lx.tok == TSEMI) {
			next();
			return ref Node.For(init, c, s, ref Node.Block(nil));
		}
		optnl();
		return ref Node.For(init, c, s, stmt());
	}
	n := simple();
	term();
	return n;
}

# a statement that is not compound
simple(): ref Node
{
	case lx.tok {
	TPRINT or TPRINTF =>
		isf := lx.tok == TPRINTF;
		next();
		args: list of ref Node;
		onogt := nogt;
		nogt = 1;
		if(!endofprint()) {
			args = expr() :: nil;
			while(lx.tok == TCOMMA) {
				next();
				optnl();
				args = expr() :: args;
			}
			args = rev(args);
		}
		nogt = onogt;
		if(args != nil && tl args == nil) {
			pick g := hd args {
			Group =>
				args = g.es;
			}
		}
		if(isf && args == nil)
			lexerr("printf: no format");
		redir := RNONE;
		dest: ref Node;
		case lx.tok {
		TGT => redir = RFILE;
		TAPPEND => redir = RAPPEND;
		TPIPE => redir = RPIPE;
		}
		if(redir != RNONE) {
			next();
			dest = concat();
		}
		return ref Node.Print(isf, args, redir, dest);
	TNEXT =>
		next();
		return ref Node.Next;
	TNEXTFILE =>
		next();
		return ref Node.Nextfile;
	TBREAK =>
		next();
		return ref Node.Break;
	TCONTINUE =>
		next();
		return ref Node.Continue;
	TEXIT =>
		next();
		e: ref Node;
		if(!endofstmt())
			e = expr();
		return ref Node.Exit(e);
	TRETURN =>
		next();
		if(params == nil)
			lexerr("return not in function");
		e: ref Node;
		if(!endofstmt())
			e = expr();
		return ref Node.Return(e);
	TDELETE =>
		next();
		if(lx.tok != TNAME)
			lexerr("syntax error: delete what");
		a := varnode(lx.s);
		next();
		subs: list of ref Node;
		if(lx.tok == TLBRACKET) {
			next();
			subs = exprlist(TRBRACKET);
			if(subs == nil)
				lexerr("syntax error: empty subscript");
		}
		return ref Node.Delete(a, subs);
	}
	return ref Node.Expr(expr());
}

endofstmt(): int
{
	case lx.tok {
	TSEMI or TNL or TRBRACE or TEOF =>
		return 1;
	}
	return 0;
}

endofprint(): int
{
	case lx.tok {
	TSEMI or TNL or TRBRACE or TEOF or TGT or TAPPEND or TPIPE =>
		return 1;
	}
	return 0;
}

# expressions up to the closing token, which is consumed
exprlist(close: int): list of ref Node
{
	onogt := nogt;
	nogt = 0;
	l: list of ref Node;
	optnl();
	while(lx.tok != close) {
		l = expr() :: l;
		optnl();
		if(lx.tok == TCOMMA) {
			next();
			optnl();
		} else if(lx.tok != close)
			lexerr("syntax error in list");
	}
	next();
	nogt = onogt;
	return rev(l);
}

islvalue(n: ref Node): int
{
	case tagof n {
	tagof Node.Gvar or tagof Node.Lvar or tagof Node.Field or tagof Node.Index =>
		return 1;
	}
	return 0;
}

expr(): ref Node
{
	l := ternary();
	op := -1;
	case lx.tok {
	TASSIGN => op = -1;
	TADDASSIGN => op = OADD;
	TSUBASSIGN => op = OSUB;
	TMULASSIGN => op = OMUL;
	TDIVASSIGN => op = ODIV;
	TMODASSIGN => op = OMOD;
	TPOWASSIGN => op = OPOW;
	* =>
		return l;
	}
	if(!islvalue(l))
		lexerr("syntax error: assignment to a non-variable");
	next();
	optnl();
	return ref Node.Assign(op, l, expr());
}

ternary(): ref Node
{
	c := orexpr();
	if(lx.tok != TQUEST)
		return c;
	next();
	optnl();
	t := expr();
	optnl();
	expect(TCOLON, ":");
	optnl();
	f := expr();
	return ref Node.Cond(c, t, f);
}

orexpr(): ref Node
{
	l := andexpr();
	while(lx.tok == TOR) {
		next();
		optnl();
		l = ref Node.Or(l, andexpr());
	}
	return l;
}

andexpr(): ref Node
{
	l := inexpr();
	while(lx.tok == TAND) {
		next();
		optnl();
		l = ref Node.And(l, inexpr());
	}
	return l;
}

inexpr(): ref Node
{
	l := matchexpr();
	while(lx.tok == TIN && !noin) {
		next();
		if(lx.tok != TNAME)
			lexerr("syntax error: in what");
		a := varnode(lx.s);
		next();
		subs: list of ref Node;
		pick g := l {
		Group =>
			subs = g.es;
		* =>
			subs = l :: nil;
		}
		l = ref Node.In(subs, a);
	}
	return l;
}

matchexpr(): ref Node
{
	l := relexpr();
	while(lx.tok == TMATCH || lx.tok == TNOMATCH) {
		neg := lx.tok == TNOMATCH;
		next();
		l = ref Node.Match(neg, l, relexpr());
	}
	return l;
}

relexpr(): ref Node
{
	l := concat();
	for(;;) {
		op := -1;
		case lx.tok {
		TLT => op = OLT;
		TLE => op = OLE;
		TGT =>
			if(nogt)
				return l;
			op = OGT;
		TGE => op = OGE;
		TEQ => op = OEQ;
		TNE => op = ONE;
		TPIPE =>
			save := saved();
			next();
			if(lx.tok != TGETLINE) {
				lx = save;
				return l;
			}
			next();
			l = ref Node.Getline(GCMD, getlinevar(), l);
			continue;
		* =>
			return l;
		}
		next();
		l = ref Node.Binop(op, l, concat());
	}
}

concat(): ref Node
{
	l := additive();
	for(;;) {
		case lx.tok {
		TNUMBER or TSTRING or TNAME or TFUNCNAME or TBUILTIN or
		TDOLLAR or TNOT or TLPAREN or TINCR or TDECR =>
			;
		TGETLINE =>
			# `x getline' is not a concatenation
			return l;
		* =>
			return l;
		}
		if(lx.tok == TNOT) {
			# a ! that begins an operand, not != or !~
			return l;
		}
		l = ref Node.Binop(OCAT, l, additive());
	}
}

additive(): ref Node
{
	l := multiplicative();
	for(;;) {
		op: int;
		case lx.tok {
		TPLUS => op = OADD;
		TMINUS => op = OSUB;
		* => return l;
		}
		next();
		l = ref Node.Binop(op, l, multiplicative());
	}
}

multiplicative(): ref Node
{
	l := unary();
	for(;;) {
		op: int;
		case lx.tok {
		TSTAR => op = OMUL;
		TDIV => op = ODIV;
		TMOD => op = OMOD;
		* => return l;
		}
		next();
		l = ref Node.Binop(op, l, unary());
	}
}

unary(): ref Node
{
	case lx.tok {
	TNOT =>
		next();
		return ref Node.Unop(ONOT, unary());
	TMINUS =>
		next();
		return ref Node.Unop(ONEG, unary());
	TPLUS =>
		next();
		return ref Node.Unop(OPLUS, unary());
	}
	return power();
}

power(): ref Node
{
	b := postfix();
	if(lx.tok != TPOW)
		return b;
	next();
	# right associative, and the exponent may be signed
	e: ref Node;
	case lx.tok {
	TMINUS =>
		next();
		e = ref Node.Unop(ONEG, powoperand());
	TPLUS =>
		next();
		e = ref Node.Unop(OPLUS, powoperand());
	TNOT =>
		next();
		e = ref Node.Unop(ONOT, powoperand());
	* =>
		e = powoperand();
	}
	return ref Node.Binop(OPOW, b, e);
}

powoperand(): ref Node
{
	case lx.tok {
	TMINUS =>
		next();
		return ref Node.Unop(ONEG, powoperand());
	TPLUS =>
		next();
		return ref Node.Unop(OPLUS, powoperand());
	}
	return power();
}

postfix(): ref Node
{
	p := primary();
	if((lx.tok == TINCR || lx.tok == TDECR) && islvalue(p)) {
		inc := lx.tok == TINCR;
		next();
		return ref Node.Incdec(inc, 1, p);
	}
	return p;
}

getlinevar(): ref Node
{
	case lx.tok {
	TNAME =>
		return lvalue();
	TDOLLAR =>
		next();
		return ref Node.Field(fieldoperand());
	}
	return nil;
}

# a NAME or NAME[subscripts]
lvalue(): ref Node
{
	v := varnode(lx.s);
	next();
	if(lx.tok == TLBRACKET) {
		next();
		subs := exprlist(TRBRACKET);
		if(subs == nil)
			lexerr("syntax error: empty subscript");
		return ref Node.Index(v, subs);
	}
	return v;
}

fieldoperand(): ref Node
{
	case lx.tok {
	TINCR or TDECR =>
		inc := lx.tok == TINCR;
		next();
		lv := primary();
		if(!islvalue(lv))
			lexerr("syntax error: ++ or -- of a non-variable");
		return ref Node.Incdec(inc, 0, lv);
	TMINUS =>
		next();
		return ref Node.Unop(ONEG, fieldoperand());
	}
	return primary();
}

primary(): ref Node
{
	case lx.tok {
	TNUMBER =>
		v := lx.n;
		next();
		return ref Node.Num(v);
	TSTRING =>
		s := lx.s;
		next();
		return ref Node.Str(s);
	TDIV or TDIVASSIGN =>
		pat := lexregex();
		next();
		return ref Node.Ere(getrex(pat));
	TLPAREN =>
		next();
		onogt := nogt;
		onoin := noin;
		nogt = 0;
		noin = 0;
		optnl();
		e := expr();
		optnl();
		if(lx.tok == TCOMMA) {
			l := e :: nil;
			while(lx.tok == TCOMMA) {
				next();
				optnl();
				l = expr() :: l;
				optnl();
			}
			expect(TRPAREN, ")");
			nogt = onogt;
			noin = onoin;
			return ref Node.Group(rev(l));
		}
		expect(TRPAREN, ")");
		nogt = onogt;
		noin = onoin;
		return ref Node.Group(e :: nil);
	TDOLLAR =>
		next();
		return ref Node.Field(fieldoperand());
	TINCR or TDECR =>
		inc := lx.tok == TINCR;
		next();
		lv := primary();
		if(!islvalue(lv))
			lexerr("syntax error: ++ or -- of a non-variable");
		return ref Node.Incdec(inc, 0, lv);
	TNOT =>
		next();
		return ref Node.Unop(ONOT, unary());
	TMINUS =>
		next();
		return ref Node.Unop(ONEG, unary());
	TPLUS =>
		next();
		return ref Node.Unop(OPLUS, unary());
	TNAME =>
		return lvalue();
	TFUNCNAME =>
		name := lx.s;
		if(params != nil && params.find(name) >= 0)
			lexerr(sys->sprint("%s is a parameter, not a function", name));
		next();
		next();	# (
		args := exprlist(TRPAREN);
		return ref Node.Call(name, funcslot(name), args);
	TBUILTIN =>
		id := lx.bi;
		next();
		args: list of ref Node;
		if(lx.tok == TLPAREN) {
			next();
			args = exprlist(TRPAREN);
		} else if(id != BLENGTH)
			lexerr(sys->sprint("syntax error: %s needs (", builtins[id]));
		checkbuiltin(id, args);
		return ref Node.Builtin(id, args);
	TGETLINE =>
		next();
		lv := getlinevar();
		if(lx.tok == TLT) {
			next();
			return ref Node.Getline(GFILE, lv, getlinesrc());
		}
		return ref Node.Getline(GMAIN, lv, nil);
	}
	lexerr("syntax error");
	return nil;
}

getlinesrc(): ref Node
{
	return postfix();
}

nargs(l: list of ref Node): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}

checkbuiltin(id: int, args: list of ref Node)
{
	n := nargs(args);
	min, max: int;
	case id {
	BLENGTH => (min, max) = (0, 1);
	BSUBSTR => (min, max) = (2, 3);
	BINDEX or BATAN2 or BMATCH => (min, max) = (2, 2);
	BSPLIT => (min, max) = (2, 3);
	BSUB or BGSUB => (min, max) = (2, 3);
	BSPRINTF => (min, max) = (1, 1000000);
	BRAND => (min, max) = (0, 0);
	BSRAND or BFFLUSH => (min, max) = (0, 1);
	BINT or BSIN or BCOS or BEXP or BLOG or BSQRT => (min, max) = (1, 1);
	* => (min, max) = (1, 1);
	}
	if(n < min || n > max)
		lexerr(sys->sprint("%s: wrong number of arguments", builtins[id]));
	if(id == BSPLIT) {
		pick a := hd tl args {
		Gvar or Lvar =>
			;
		* =>
			lexerr("split: second argument must be an array");
		}
	}
	if((id == BSUB || id == BGSUB) && n == 3 && !islvalue(hd tl tl args))
		lexerr(builtins[id] + ": third argument must be a variable");
}

# ===================================================================
# Running
# ===================================================================

# what a statement asks of its caller
CNORMAL, CBREAK, CCONTINUE, CNEXT, CNEXTFILE, CEXIT, CRETURN: con iota;

frame: array of ref Var;
borrowed: array of int;
retval: Val;
exitcode := 0;
safe := 0;

fatal(s: string)
{
	if(stdout != nil)
		stdout.flush();
	sys->fprint(stderr, "awk: %s\n", s);
	raise "fail:error";
}

# the record
record := "";
recok := 1;		# record is $0; else make it from the fields
fields := array[64] of Val;
nf := 0;
fieldsok := 1;		# fields are record's; else split it
nr := 0.0;
fnr := 0.0;

fs := " ";
ofs := " ";
ors := "\n";
rs := "\n";
subsep := "\u001c";

setrecord(s: string)
{
	record = s;
	recok = 1;
	fieldsok = 0;
	recfs = fs;
}

recfs := " ";	# FS when the record was read

getrecord(): string
{
	if(!recok)
		buildrecord();
	return record;
}

addfield(s: string)
{
	if(nf+1 >= len fields) {
		nfl := array[2 * len fields] of Val;
		nfl[0:] = fields[0:nf+1];
		fields = nfl;
	}
	fields[++nf] = Val(STR|MAYBE, 0.0, s);
}

splitrecord()
{
	fieldsok = 1;
	nf = 0;
	s := record;
	if(rs == "" ) {
		# paragraph mode: newline separates fields too, when FS is
		# a blank or one character; FS="" makes it a field of its
		# own, and a regular expression leaves it be (onetrue-awk's
		# and Plan 9's fldbld and refldbld)
		if(recfs == " ") {
			splitspace(s);
			return;
		}
		if(len recfs != 1) {
			splitfs(s);
			return;
		}
		start := 0;
		for(i := 0; i <= len s; i++)
			if(i == len s || s[i] == '\n') {
				splitfs(s[start:i]);
				start = i + 1;
			}
		return;
	}
	splitfs(s);
}

splitfs(s: string)
{
	if(recfs == " ") {
		splitspace(s);
		return;
	}
	if(s == "")
		return;
	if(len recfs == 1 && recfs[0] != ' ') {
		c := recfs[0];
		if(c == '\\')
			c = '\\';
		start := 0;
		for(i := 0; i < len s; i++)
			if(s[i] == c) {
				addfield(s[start:i]);
				start = i + 1;
			}
		addfield(s[start:]);
		return;
	}
	if(recfs == "") {
		for(i := 0; i < len s; i++)
			addfield(s[i:i+1]);
		return;
	}
	re := getrex(recfs);
	pos := 0;
	for(;;) {
		(ms, me) := research(re, s, pos);
		if(ms < 0 || me == ms) {
			addfield(s[pos:]);
			return;
		}
		addfield(s[pos:ms]);
		pos = me;
		if(pos >= len s) {
			addfield("");
			return;
		}
	}
}

splitspace(s: string)
{
	n := len s;
	i := 0;
	for(;;) {
		while(i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
			i++;
		if(i >= n)
			return;
		j := i;
		while(j < n && s[j] != ' ' && s[j] != '\t' && s[j] != '\n')
			j++;
		addfield(s[i:j]);
		i = j;
	}
}

buildrecord()
{
	r := "";
	for(i := 1; i <= nf; i++) {
		if(i > 1)
			r += ofs;
		r += tostr(fields[i]);
	}
	record = r;
	recok = 1;
}

getfield(i: int): Val
{
	if(i == 0)
		return Val(STR|MAYBE, 0.0, getrecord());
	if(i < 0)
		fatal(sys->sprint("trying to access out of range field %d", i));
	if(!fieldsok)
		splitrecord();
	if(i > nf)
		return Val(STR|MAYBE, 0.0, "");	# a string, as onetrue-awk's
	return fields[i];
}

setfield(i: int, v: Val)
{
	if(i == 0) {
		setrecord(tostr(v));
		return;
	}
	if(i < 0)
		fatal(sys->sprint("trying to access out of range field %d", i));
	if(i > MAXFIELD)
		fatal(sys->sprint("trying to access out of range field %d", i));
	if(!fieldsok)
		splitrecord();
	while(nf < i)
		addfield("");
	fields[i] = v;
	recok = 0;
}

getnf(): int
{
	if(!fieldsok)
		splitrecord();
	return nf;
}

setnf(n: int)
{
	if(n < 0)
		fatal(sys->sprint("cannot set NF to a negative value %d", n));
	if(n > MAXFIELD)
		fatal(sys->sprint("cannot set NF to %d: more than %d fields", n, MAXFIELD));
	if(!fieldsok)
		splitrecord();
	while(nf < n)
		addfield("");
	nf = n;
	recok = 0;
}

getg(slot: int): Val
{
	if(slot < NSPECIAL)
		case slot {
		VNR => return mknum(nr);
		VFNR => return mknum(fnr);
		VNF => return mknum(real getnf());
		}
	v := gvars[slot];
	if(v.kind == ARRAY)
		fatal(sys->sprint("can't use array %s in scalar context", gname(slot)));
	return v.v;
}

gname(slot: int): string
{
	for(i := 0; i < len gmap.tab; i++)
		for(l := gmap.tab[i]; l != nil; l = tl l) {
			(k, v) := hd l;
			if(v == slot)
				return k;
		}
	return "?";
}

setg(slot: int, v: Val)
{
	if(slot < NSPECIAL)
		case slot {
		VNR => nr = tonum(v); return;
		VFNR => fnr = tonum(v); return;
		VNF => setnf(toint(tonum(v))); return;
		VFS => fs = tostr(v);
		VOFS => ofs = tostr(v);
		VORS => ors = tostr(v);
		VRS => rs = tostr(v);
		VSUBSEP => subsep = tostr(v);
		VCONVFMT => convfmt = tostr(v);
		VOFMT => ofmt = tostr(v);
		}
	g := gvars[slot];
	if(g.kind == ARRAY)
		fatal(sys->sprint("can't assign to %s; it's an array name.", gname(slot)));
	g.v = v;
	g.kind = SCALAR;
}

# the variable a Gvar or Lvar names
varof(n: ref Node): ref Var
{
	pick x := n {
	Gvar =>
		return gvars[x.slot];
	Lvar =>
		return frame[x.slot];
	}
	return nil;
}

arrayof(n: ref Node): ref Arr
{
	v := varof(n);
	if(v == nil)
		fatal("not an array");
	case v.kind {
	ARRAY =>
		return v.arr;
	UNTYPED =>
		v.kind = ARRAY;
		v.arr = Arr.new();
		return v.arr;
	}
	pick x := n {
	Gvar => fatal(sys->sprint("can't use scalar %s as array", x.name));
	Lvar => fatal(sys->sprint("can't use scalar %s as array", x.name));
	}
	return nil;
}

subscript(subs: list of ref Node): string
{
	s := tostr(eval(hd subs));
	for(subs = tl subs; subs != nil; subs = tl subs)
		s += subsep + tostr(eval(hd subs));
	return s;
}

setlvar(slot: int, val: Val)
{
	v := frame[slot];
	case v.kind {
	ARRAY =>
		fatal("can't assign to an array name");
	UNTYPED =>
		if(borrowed[slot]) {
			# the caller's variable, passed before it was anything:
			# a scalar is the callee's own
			v = ref Var(val, SCALAR, nil);
			frame[slot] = v;
			borrowed[slot] = 0;
			return;
		}
	}
	v.v = val;
	v.kind = SCALAR;
}

assign(lv: ref Node, v: Val)
{
	pick x := lv {
	Gvar =>
		setg(x.slot, v);
	Lvar =>
		setlvar(x.slot, v);
	Field =>
		setfield(toint(tonum(eval(x.e))), v);
	Index =>
		a := arrayof(x.arr);
		a.get(subscript(x.subs)).v = v;
	* =>
		fatal("assignment to a non-variable");
	}
}

arith(op: int, a, b: real): real
{
	case op {
	OADD => return a + b;
	OSUB => return a - b;
	OMUL => return a * b;
	ODIV =>
		if(b == 0.0)
			fatal("division by zero");
		return a / b;
	OMOD =>
		if(b == 0.0)
			fatal("division by zero in %");
		return math->fmod(a, b);
	OPOW =>
		return ipow(a, b);
	}
	return 0.0;
}

ipow(a, b: real): real
{
	if(b == math->floor(b) && b >= 0.0 && b < 1024.0) {
		n := int b;
		r := 1.0;
		x := a;
		while(n > 0) {
			if(n & 1)
				r *= x;
			x *= x;
			n >>= 1;
		}
		return r;
	}
	return math->pow(a, b);
}

compare(op: int, a, b: Val): int
{
	c: int;
	if(numeric(a) && numeric(b)) {
		x := tonum(a);
		y := tonum(b);
		if(x < y)
			c = -1;
		else if(x > y)
			c = 1;
		else if(x == y)
			c = 0;
		else
			c = 2;	# a NaN: only != holds
	} else {
		s := tostr(a);
		t := tostr(b);
		if(s < t)
			c = -1;
		else if(s > t)
			c = 1;
		else
			c = 0;
	}
	case op {
	OLT => return c == -1;
	OLE => return c == -1 || c == 0;
	OGT => return c == 1;
	OGE => return c == 1 || c == 0;
	OEQ => return c == 0;
	ONE => return c != 0;
	}
	return 0;
}

bool(b: int): Val
{
	if(b)
		return Val(NUM, 1.0, nil);
	return Val(NUM, 0.0, nil);
}

rexof(n: ref Node): ref Rex
{
	pick x := n {
	Ere =>
		return x.re;
	}
	return getrex(tostr(eval(n)));
}

eval(n: ref Node): Val
{
	pick x := n {
	Num =>
		return Val(NUM, x.v, nil);
	Str =>
		return Val(STR, 0.0, x.s);
	Ere =>
		return bool(rematch(x.re, getrecord()));
	Gvar =>
		if(x.slot < NSPECIAL)
			return getg(x.slot);
		v := gvars[x.slot];
		if(v.kind == ARRAY)
			fatal(sys->sprint("can't use array %s in scalar context", x.name));
		return v.v;
	Lvar =>
		v := frame[x.slot];
		if(v.kind == ARRAY)
			fatal(sys->sprint("can't use array %s in scalar context", x.name));
		return v.v;
	Field =>
		return getfield(toint(tonum(eval(x.e))));
	Index =>
		a := arrayof(x.arr);
		return a.get(subscript(x.subs)).v;
	Unop =>
		v := eval(x.e);
		case x.op {
		ONEG => return mknum(-tonum(v));
		OPLUS => return mknum(tonum(v));
		ONOT => return bool(!truth(v));
		}
	Binop =>
		case x.op {
		OCAT =>
			l := tostr(eval(x.l));
			return Val(STR, 0.0, l + tostr(eval(x.r)));
		OLT or OLE or OGT or OGE or OEQ or ONE =>
			l := eval(x.l);
			return bool(compare(x.op, l, eval(x.r)));
		* =>
			l := tonum(eval(x.l));
			return mknum(arith(x.op, l, tonum(eval(x.r))));
		}
	And =>
		if(!truth(eval(x.l)))
			return bool(0);
		return bool(truth(eval(x.r)));
	Or =>
		if(truth(eval(x.l)))
			return bool(1);
		return bool(truth(eval(x.r)));
	Cond =>
		if(truth(eval(x.c)))
			return eval(x.t);
		return eval(x.f);
	Match =>
		s := tostr(eval(x.l));
		m := rematch(rexof(x.r), s);
		if(x.neg)
			m = !m;
		return bool(m);
	In =>
		a := arrayof(x.arr);
		return bool(a.find(subscript(x.subs)) != nil);
	Assign =>
		if(x.op < 0) {
			v := eval(x.e);
			assign(x.lv, v);
			return v;
		}
		return opassign(x.op, x.lv, x.e);
	Incdec =>
		return incdec(x.inc, x.post, x.lv);
	Call =>
		return call(funcs[x.fnum], x.args);
	Builtin =>
		return builtin(x.id, x.args);
	Getline =>
		return getline(x.kind, x.lv, x.src);
	Group =>
		if(tl x.es != nil)
			fatal("syntax error: a list where a value was wanted");
		return eval(hd x.es);
	}
	fatal("internal error: eval of a statement");
	return uninit();
}

# op= and ++, finding the variable once
opassign(op: int, lv, e: ref Node): Val
{
	pick x := lv {
	Index =>
		el := arrayof(x.arr).get(subscript(x.subs));
		r := tonum(eval(e));
		v := mknum(arith(op, tonum(el.v), r));
		el.v = v;
		return v;
	Field =>
		i := toint(tonum(eval(x.e)));
		r := tonum(eval(e));
		v := mknum(arith(op, tonum(getfield(i)), r));
		setfield(i, v);
		return v;
	}
	r := tonum(eval(e));
	v := mknum(arith(op, tonum(eval(lv)), r));
	assign(lv, v);
	return v;
}

incdec(inc, post: int, lv: ref Node): Val
{
	d := -1.0;
	if(inc)
		d = 1.0;
	pick x := lv {
	Index =>
		el := arrayof(x.arr).get(subscript(x.subs));
		old := tonum(el.v);
		el.v = mknum(old + d);
		if(post)
			return mknum(old);
		return el.v;
	Field =>
		i := toint(tonum(eval(x.e)));
		old := tonum(getfield(i));
		setfield(i, mknum(old + d));
		if(post)
			return mknum(old);
		return mknum(old + d);
	}
	old := tonum(eval(lv));
	assign(lv, mknum(old + d));
	if(post)
		return mknum(old);
	return mknum(old + d);
}

call(f: ref Func, args: list of ref Node): Val
{
	nv := array[f.nparams] of ref Var;
	nb := array[f.nparams] of {* => 0};
	i := 0;
	for(; args != nil; args = tl args) {
		a := hd args;
		if(i >= f.nparams) {
			eval(a);
			i++;
			continue;
		}
		pick x := a {
		Gvar or Lvar =>
			v := varof(a);
			if(x.slot < NSPECIAL && tagof x == tagof Node.Gvar) {
				nv[i] = ref Var(eval(a), SCALAR, nil);
				break;
			}
			case v.kind {
			ARRAY =>
				nv[i] = v;
			UNTYPED =>
				nv[i] = v;
				nb[i] = 1;
			* =>
				nv[i] = ref Var(v.v, SCALAR, nil);
			}
		* =>
			nv[i] = ref Var(eval(a), SCALAR, nil);
		}
		i++;
	}
	for(; i < f.nparams; i++)
		nv[i] = ref Var(uninit(), UNTYPED, nil);
	(ofr, ob) := (frame, borrowed);
	(frame, borrowed) = (nv, nb);
	retval = uninit();
	c: int;
	{
		c = exec(f.body);
	} exception e {
	"*" =>
		(frame, borrowed) = (ofr, ob);
		raise e;
	}
	(frame, borrowed) = (ofr, ob);
	case c {
	CNEXT => raise "awk:next";
	CNEXTFILE => raise "awk:nextfile";
	CEXIT => raise "awk:exit";
	}
	v := retval;
	retval = uninit();
	return v;
}

exec(n: ref Node): int
{
	if(n == nil)
		return CNORMAL;
	pick x := n {
	Block =>
		for(l := x.stmts; l != nil; l = tl l) {
			c := exec(hd l);
			if(c != CNORMAL)
				return c;
		}
	Expr =>
		eval(x.e);
	Print =>
		print(x);
	If =>
		if(truth(eval(x.c)))
			return exec(x.t);
		return exec(x.f);
	While =>
		while(truth(eval(x.c))) {
			c := exec(x.body);
			if(c == CBREAK)
				break;
			if(c != CNORMAL && c != CCONTINUE)
				return c;
		}
	Do =>
		do {
			c := exec(x.body);
			if(c == CBREAK)
				break;
			if(c != CNORMAL && c != CCONTINUE)
				return c;
		} while(truth(eval(x.c)));
	For =>
		if(x.init != nil)
			exec(x.init);
		for(;;) {
			if(x.c != nil && !truth(eval(x.c)))
				break;
			c := exec(x.body);
			if(c == CBREAK)
				break;
			if(c != CNORMAL && c != CCONTINUE)
				return c;
			if(x.step != nil)
				exec(x.step);
		}
	Forin =>
		a := arrayof(x.arr);
		for(keys := a.keys(); keys != nil; keys = tl keys) {
			k := hd keys;
			if(a.find(k) == nil)
				continue;	# deleted in the loop
			assign(x.v, mkstr(k));
			c := exec(x.body);
			if(c == CBREAK)
				break;
			if(c != CNORMAL && c != CCONTINUE)
				return c;
		}
	Next =>
		return CNEXT;
	Nextfile =>
		return CNEXTFILE;
	Break =>
		return CBREAK;
	Continue =>
		return CCONTINUE;
	Exit =>
		if(x.e != nil)
			exitcode = toint(tonum(eval(x.e)));
		return CEXIT;
	Return =>
		if(x.e != nil)
			retval = eval(x.e);
		else
			retval = uninit();
		return CRETURN;
	Delete =>
		a := arrayof(x.arr);
		if(x.subs == nil)
			a.clear();
		else
			a.del(subscript(x.subs));
	* =>
		eval(n);
	}
	return CNORMAL;
}

# ===================================================================
# Builtins
# ===================================================================

randstate := array[31] of int;
randf := 3;
randr := 0;
seed := 1.0;

# glibc's random(), as onetrue-awk's rand() uses it
srandom(s: int)
{
	if(s == 0)
		s = 1;
	randstate[0] = s;
	w := big s;
	for(i := 1; i < 31; i++) {
		hi := w / big 127773;
		lo := w % big 127773;
		w = big 16807 * lo - big 2836 * hi;
		if(w < big 0)
			w += big 2147483647;
		randstate[i] = int w;
	}
	randf = 3;
	randr = 0;
	for(i = 0; i < 310; i++)
		random();
}

random(): int
{
	v := (big randstate[randf] + big randstate[randr]) & big 16rFFFFFFFF;
	randstate[randf] = int v;
	r := int (v >> 1);
	randf++;
	randr++;
	if(randf >= 31)
		randf = 0;
	if(randr >= 31)
		randr = 0;
	return r;
}

argn(args: list of ref Node, i: int): ref Node
{
	for(; i > 0 && args != nil; i--)
		args = tl args;
	if(args == nil)
		return nil;
	return hd args;
}

toupper(s: string): string
{
	r := s;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'a' && c <= 'z')
			c -= 'a' - 'A';
		else if(c >= 16rE0 && c <= 16rFE && c != 16rF7)
			c -= 16r20;
		else if(c >= 16r3B1 && c <= 16r3C9 && c != 16r3C2)
			c -= 16r20;
		else if(c >= 16r430 && c <= 16r44F)
			c -= 16r20;
		else if(c >= 16r450 && c <= 16r45F)
			c -= 16r50;
		if(c != s[i])
			r[i] = c;
	}
	return r;
}

tolower(s: string): string
{
	r := s;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		else if(c >= 16rC0 && c <= 16rDE && c != 16rD7)
			c += 16r20;
		else if(c >= 16r391 && c <= 16r3A9 && c != 16r3A2)
			c += 16r20;
		else if(c >= 16r410 && c <= 16r42F)
			c += 16r20;
		else if(c >= 16r400 && c <= 16r40F)
			c += 16r50;
		if(c != s[i])
			r[i] = c;
	}
	return r;
}

builtin(id: int, args: list of ref Node): Val
{
	case id {
	BLENGTH =>
		if(args == nil)
			return mknum(real len getrecord());
		pick a := hd args {
		Gvar or Lvar =>
			v := varof(hd args);
			if(v.kind == ARRAY)
				return mknum(real v.arr.n);
		}
		return mknum(real len tostr(eval(hd args)));
	BSUBSTR =>
		s := tostr(eval(hd args));
		k := len s + 1;
		mr := trunc(tonum(eval(hd tl args)));
		nlen: real;
		if(tl tl args != nil)
			nlen = trunc(tonum(eval(hd tl tl args)));
		# as onetrue-awk: m and n truncated, then held to the string
		if(mr <= 0.0)
			mr = 1.0;
		else if(mr > real k)
			mr = real k;
		m := int mr;
		if(tl tl args == nil)
			nlen = real k;
		if(nlen < 0.0)
			nlen = 0.0;
		else if(nlen > real (k - m))
			nlen = real (k - m);
		n := int nlen;
		return mkstr(s[m-1:m-1+n]);
	BINDEX =>
		s := tostr(eval(hd args));
		t := tostr(eval(hd tl args));
		if(t == "") {
			# onetrue-awk: the empty string is at 1 of anything but itself
			if(s == "")
				return mknum(0.0);
			return mknum(1.0);
		}
		for(i := 0; i + len t <= len s; i++)
			if(s[i] == t[0] && s[i:i+len t] == t)
				return mknum(real (i+1));
		return mknum(0.0);
	BSPLIT =>
		s := tostr(eval(hd args));
		sep := hd tl args;
		sepn := argn(args, 2);
		a := arrayof(sep);
		n: int;
		if(sepn == nil)
			n = split(s, a, fs, nil);
		else
			pick e := sepn {
			Ere =>
				n = split(s, a, nil, e.re);
			* =>
				n = split(s, a, tostr(eval(sepn)), nil);
			}
		return mknum(real n);
	BSUB or BGSUB =>
		re := rexof(hd args);
		repl := tostr(eval(hd tl args));
		target := argn(args, 2);
		if(target == nil)
			target = ref Node.Field(ref Node.Num(0.0));
		return mknum(real substitute(re, repl, target, id == BGSUB));
	BMATCH =>
		s := tostr(eval(hd args));
		re := rexof(hd tl args);
		(ms, me) := research(re, s, 0);
		if(ms < 0) {
			setg(VRSTART, mknum(0.0));
			setg(VRLENGTH, mknum(-1.0));
			return mknum(0.0);
		}
		setg(VRSTART, mknum(real (ms+1)));
		setg(VRLENGTH, mknum(real (me-ms)));
		return mknum(real (ms+1));
	BSPRINTF =>
		fmt := tostr(eval(hd args));
		return mkstr(format(fmt, evalall(tl args)));
	BSIN =>
		return mknum(math->sin(tonum(eval(hd args))));
	BCOS =>
		return mknum(math->cos(tonum(eval(hd args))));
	BATAN2 =>
		y := tonum(eval(hd args));
		return mknum(math->atan2(y, tonum(eval(hd tl args))));
	BEXP =>
		return mknum(math->exp(tonum(eval(hd args))));
	BLOG =>
		return mknum(math->log(tonum(eval(hd args))));
	BSQRT =>
		return mknum(math->sqrt(tonum(eval(hd args))));
	BINT =>
		return mknum(trunc(tonum(eval(hd args))));
	BRAND =>
		return mknum(real random() / 2147483648.0);
	BSRAND =>
		prev := seed;
		if(args == nil) {
			dt := load Daytime Daytime->PATH;
			if(dt != nil)
				seed = real dt->now();
			else
				seed = real sys->millisec();
		} else
			seed = tonum(eval(hd args));
		srandom(int toubig(seed));
		return mknum(prev);
	BTOLOWER =>
		return mkstr(tolower(tostr(eval(hd args))));
	BTOUPPER =>
		return mkstr(toupper(tostr(eval(hd args))));
	BUTF =>
		c := int trunc(tonum(eval(hd args)));
		if(c < 0 || c > 16r10FFFF)
			c = 16rFFFD;
		u := "";
		if(c != 0)
			u[0] = c;
		return mkstr(u);
	BSYSTEM =>
		if(safe)
			fatal("system is not allowed with -safe");
		cmd := tostr(eval(hd args));
		flushall();
		return mknum(real statusnum(runcmd(cmd, nil, 0, nil)));
	BCLOSE =>
		return mknum(real closestream(tostr(eval(hd args))));
	BFFLUSH =>
		if(args == nil) {
			flushall();
			return mknum(0.0);
		}
		name := tostr(eval(hd args));
		for(l := outputs; l != nil; l = tl l)
			if((hd l).name == name) {
				if((hd l).b.flush() < 0 && (hd l).kind != RPIPE) {
					lost();
					return mknum(-1.0);
				}
				return mknum(0.0);
			}
		return mknum(-1.0);
	}
	return uninit();
}

evalall(args: list of ref Node): list of Val
{
	r: list of Val;
	for(; args != nil; args = tl args)
		r = eval(hd args) :: r;
	l: list of Val;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

split(s: string, a: ref Arr, sep: string, re: ref Rex): int
{
	a.clear();
	n := 0;
	if(re == nil) {
		if(sep == " ") {
			i := 0;
			for(;;) {
				while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
					i++;
				if(i >= len s)
					break;
				j := i;
				while(j < len s && s[j] != ' ' && s[j] != '\t' && s[j] != '\n')
					j++;
				a.get(string ++n).v = mkinput(s[i:j]);
				i = j;
			}
			return n;
		}
		if(s == "")
			return 0;
		if(sep == "") {
			for(i := 0; i < len s; i++)
				a.get(string ++n).v = mkinput(s[i:i+1]);
			return n;
		}
		if(len sep == 1) {
			# newline separates too, as in onetrue-awk's and
			# Plan 9's split
			c := sep[0];
			start := 0;
			for(i := 0; i < len s; i++)
				if(s[i] == c || s[i] == '\n') {
					a.get(string ++n).v = mkinput(s[start:i]);
					start = i + 1;
				}
			a.get(string ++n).v = mkinput(s[start:]);
			return n;
		}
		re = getrex(sep);
	}
	if(s == "")
		return 0;
	pos := 0;
	for(;;) {
		(ms, me) := research(re, s, pos);
		if(ms < 0 || me == ms) {
			a.get(string ++n).v = mkinput(s[pos:]);
			return n;
		}
		a.get(string ++n).v = mkinput(s[pos:ms]);
		pos = me;
		if(pos >= len s) {
			a.get(string ++n).v = mkinput("");
			return n;
		}
	}
}

# repl with & as the match, as onetrue-awk's sub and gsub
replace(repl, m: string): string
{
	if(repl == "&")
		return m;
	r := "";
	n := len repl;
	for(i := 0; i < n; i++) {
		c := repl[i];
		if(c == '\\') {
			if(i+1 < n && repl[i+1] == '\\') {
				if(i+3 < n && repl[i+2] == '\\' && repl[i+3] == '&') {
					r += "\\&";
					i += 3;
				} else if(i+2 < n && repl[i+2] == '&') {
					r += "\\" + m;
					i += 2;
				} else {
					r += "\\\\";
					i++;
				}
			} else if(i+1 < n && repl[i+1] == '&') {
				r[len r] = '&';
				i++;
			} else
				r[len r] = '\\';
		} else if(c == '&')
			r += m;
		else
			r[len r] = c;
	}
	return r;
}

substitute(re: ref Rex, repl: string, target: ref Node, global: int): int
{
	s := tostr(eval(target));
	(ms, me) := research(re, s, 0);
	if(ms < 0)
		return 0;
	out := "";
	pos := 0;
	count := 0;
	lastend := -1;
	for(;;) {
		if(ms == me && ms == lastend) {
			# an empty match where the last one ended: skip a character
			if(ms >= len s)
				break;
			out += s[pos:ms+1];
			pos = ms + 1;
		} else {
			out += s[pos:ms] + replace(repl, s[ms:me]);
			count++;
			lastend = me;
			if(me == ms) {
				if(ms < len s)
					out += s[ms:ms+1];
				pos = ms + 1;
			} else
				pos = me;
			if(!global)
				break;
		}
		if(pos > len s)
			break;
		(ms, me) = research(re, s, pos);
		if(ms < 0)
			break;
	}
	if(pos < len s)
		out += s[pos:];
	assign(target, mkstr(out));
	return count;
}

# ===================================================================
# Input and output
# ===================================================================

SHPATH: con "/dis/sh.dis";

# Run cmd under sh(1) and give its status.  sh's own exit ends the
# thread that runs it, so the command runs in a process of its own and
# its status is read from the wait file.  If fd is not nil it is the
# command's standard input (which 0) or output (which 1); sync is told
# once the command has its copy, when the caller may let go of fd.
runcmd(cmd: string, fd: ref Sys->FD, which: int, sync: chan of int): string
{
	wf := string sys->pctl(0, nil) + "/wait";
	wfd := sys->open("#p/" + wf, Sys->OREAD);
	if(wfd == nil)
		wfd = sys->open("/prog/" + wf, Sys->OREAD);
	pidc := chan of int;
	spawn cmdproc(cmd, fd, which, pidc);
	pid := <-pidc;
	fd = nil;
	if(sync != nil)
		sync <-= 1;
	if(pid < 0)
		return "can't load sh";
	if(wfd == nil)
		return nil;
	buf := array[Sys->WAITLEN] of byte;
	for(;;) {
		n := sys->read(wfd, buf, len buf);
		if(n <= 0)
			return nil;
		w := string buf[0:n];
		if(int w != pid)
			continue;
		# pid "module":status
		for(i := 0; i < len w; i++)
			if(w[i] == ':' && i > 0 && w[i-1] == '"')
				break;
		if(i >= len w)
			return nil;
		st := w[i+1:];
		if(len st >= 5 && st[0:5] == "fail:")
			st = st[5:];
		return st;
	}
}

cmdproc(cmd: string, fd: ref Sys->FD, which: int, pidc: chan of int)
{
	if(fd != nil) {
		sys->pctl(Sys->NEWFD, fd.fd :: 0 :: 1 :: 2 :: nil);
		sys->dup(fd.fd, which);
		sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	} else
		sys->pctl(Sys->FORKFD, nil);
	fd = nil;
	sh := load Command SHPATH;
	if(sh == nil) {
		sys->fprint(stderr, "awk: can't load %s: %r\n", SHPATH);
		pidc <-= -1;
		return;
	}
	pidc <-= sys->pctl(0, nil);
	sh->init(nil, "sh" :: "-c" :: cmd :: nil);
}

statusnum(st: string): int
{
	if(st == nil || st == "")
		return 0;
	# a number at its end is the command's
	j := len st;
	while(j > 0 && isdigit(st[j-1]))
		j--;
	if(j < len st)
		return int st[j:];
	return 1;
}

Out: adt {
	name:	string;
	kind:	int;	# RFILE, RAPPEND, RPIPE, or RNONE for stdout and stderr
	b:	ref Iobuf;
	done:	chan of string;
};

In: adt {
	name:	string;
	b:	ref Iobuf;
	done:	chan of string;
	pend:	string;
	eof:	int;
};

stdout: ref Iobuf;
outputs: list of ref Out;	# in the order they were opened
inputs: list of ref In;
stdin: ref In;

# run cmd with fd as its standard input or output
spawncmd(cmd: string, fd: ref Sys->FD, which: int, sync: chan of int, done: chan of string)
{
	done <-= runcmd(cmd, fd, which, sync);
}

getoutput(name: string, kind: int): ref Out
{
	for(l := outputs; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	if(name == "/dev/stdout" || name == "-")
		return ref Out(name, RNONE, stdout, nil);
	o: ref Out;
	case kind {
	RFILE or RAPPEND =>
		if(safe)
			fatal("output redirection is not allowed with -safe");
		if(name == "/dev/stderr") {
			o = ref Out(name, RNONE, bufio->fopen(stderr, Bufio->OWRITE), nil);
			break;
		}
		b: ref Iobuf;
		if(kind == RAPPEND) {
			b = bufio->open(name, Bufio->OWRITE);
			if(b != nil)
				b.seek(big 0, Bufio->SEEKEND);
		}
		if(b == nil)
			b = bufio->create(name, Bufio->OWRITE, 8r666);
		if(b == nil)
			fatal(sys->sprint("can't redirect to %s: %r", name));
		o = ref Out(name, kind, b, nil);
	RPIPE =>
		if(safe)
			fatal("pipes are not allowed with -safe");
		flushall();
		p := array[2] of ref Sys->FD;
		if(sys->pipe(p) < 0)
			fatal(sys->sprint("can't open pipe %s: %r", name));
		sync := chan of int;
		done := chan[1] of string;
		spawn spawncmd(name, p[0], 0, sync, done);
		<-sync;
		p[0] = nil;
		o = ref Out(name, kind, bufio->fopen(p[1], Bufio->OWRITE), done);
	}
	outputs = appendout(outputs, o);
	return o;
}

appendout(l: list of ref Out, o: ref Out): list of ref Out
{
	if(l == nil)
		return o :: nil;
	return hd l :: appendout(tl l, o);
}

getinput(name: string, cmd: int): ref In
{
	for(l := inputs; l != nil; l = tl l)
		if((hd l).name == name && ((hd l).done != nil) == cmd)
			return hd l;
	i: ref In;
	if(cmd) {
		if(safe)
			fatal("pipes are not allowed with -safe");
		flushall();
		p := array[2] of ref Sys->FD;
		if(sys->pipe(p) < 0)
			return nil;
		sync := chan of int;
		done := chan[1] of string;
		spawn spawncmd(name, p[1], 1, sync, done);
		<-sync;
		p[1] = nil;
		i = ref In(name, bufio->fopen(p[0], Bufio->OREAD), done, nil, 0);
	} else {
		if(name == "-" || name == "/dev/stdin")
			return stdin;
		b := bufio->open(name, Bufio->OREAD);
		if(b == nil)
			return nil;
		i = ref In(name, b, nil, nil, 0);
	}
	inputs = i :: inputs;
	return i;
}

closestream(name: string): int
{
	r := -1;
	nl: list of ref Out;
	for(l := outputs; l != nil; l = tl l) {
		o := hd l;
		if(o.name != name) {
			nl = o :: nl;
			continue;
		}
		r = closeout(o);
	}
	outputs = nil;
	for(; nl != nil; nl = tl nl)
		outputs = hd nl :: outputs;
	ni: list of ref In;
	for(il := inputs; il != nil; il = tl il) {
		i := hd il;
		if(i.name != name) {
			ni = i :: ni;
			continue;
		}
		i.b = nil;
		r = 0;
		if(i.done != nil)
			r = statusnum(<-i.done);
	}
	inputs = ni;
	return r;
}

closeout(o: ref Out): int
{
	if(o.b.flush() < 0 && o.kind != RPIPE)
		lost();
	if(o.kind == RNONE)
		return 0;
	o.b.close();
	o.b = nil;
	if(o.done != nil)
		return statusnum(<-o.done);
	return 0;
}

flushall()
{
	if(stdout.flush() < 0)
		lost();
	for(l := outputs; l != nil; l = tl l)
		if((hd l).b.flush() < 0 && (hd l).kind != RPIPE)
			lost();
}

# output that could not be written, to a file or the standard output:
# the program goes on, and awk fails at its end
nlost := 0;

lost()
{
	if(nlost++ == 0)
		sys->fprint(stderr, "awk: write error: %r\n");
}

closeall()
{
	if(stdout.flush() < 0)
		lost();
	for(l := outputs; l != nil; l = tl l)
		closeout(hd l);
	outputs = nil;
	for(il := inputs; il != nil; il = tl il) {
		i := hd il;
		i.b = nil;
		if(i.done != nil)
			<-i.done;
	}
	inputs = nil;
}

print(x: ref Node.Print)
{
	s: string;
	if(x.printf) {
		vals := evalall(x.args);
		s = format(tostr(hd vals), tl vals);
	} else {
		if(x.args == nil)
			s = getrecord();
		else
			for(l := x.args; l != nil; l = tl l) {
				if(l != x.args)
					s += ofs;
				s += tostrout(eval(hd l));
			}
		s += ors;
	}
	if(x.redir == RNONE) {
		stdout.puts(s);
		return;
	}
	o := getoutput(tostr(eval(x.dest)), x.redir);
	o.b.puts(s);
	if(o.name == "/dev/stderr")
		o.b.flush();
}

# the next record from i, or nil at its end; a file that cannot be read has
# not ended, and what it held is not to be passed off as less
readrec(i: ref In): (string, int)
{
	(s, ok) := nextrec(i);
	if(!ok && i.b != nil && i.b.flush() == Bufio->ERROR)
		fatal(sys->sprint("error reading %s: %r", i.name));
	return (s, ok);
}

nextrec(i: ref In): (string, int)
{
	if(i.b == nil)
		return (nil, 0);
	if(rs == "\n") {
		s := i.b.gets('\n');
		if(s == nil)
			return (nil, 0);
		if(s[len s - 1] == '\n')
			s = s[0:len s - 1];
		return (s, 1);
	}
	if(rs == "") {
		s: string;
		for(;;) {
			s = i.b.gets('\n');
			if(s == nil)
				return (nil, 0);
			if(s != "\n")
				break;
		}
		if(s[len s - 1] == '\n')
			s = s[0:len s - 1];
		for(;;) {
			t := i.b.gets('\n');
			if(t == nil || t == "\n")
				break;
			if(t[len t - 1] == '\n')
				t = t[0:len t - 1];
			s += "\n" + t;
		}
		return (s, 1);
	}
	if(len rs == 1) {
		s := i.b.gets(rs[0]);
		if(s == nil)
			return (nil, 0);
		if(s[len s - 1] == rs[0])
			s = s[0:len s - 1];
		return (s, 1);
	}
	re := getrex(rs);
	for(;;) {
		if(i.pend != nil) {
			(ms, me) := research(re, i.pend, 0);
			if(ms >= 0 && me > ms && (me < len i.pend || i.eof)) {
				s := i.pend[0:ms];
				i.pend = i.pend[me:];
				return (s, 1);
			}
		}
		if(i.eof) {
			if(i.pend == nil || i.pend == "")
				return (nil, 0);
			s := i.pend;
			i.pend = nil;
			return (s, 1);
		}
		t := i.b.gets('\n');
		if(t == nil)
			i.eof = 1;
		else
			i.pend += t;
	}
}

# the main input: the files ARGV names, or the standard input
mainin: ref In;
argi := 1;
anyfile := 0;

nextmain(): (string, int)
{
	for(;;) {
		if(mainin == nil) {
			argc := int trunc(tonum(getg(VARGC)));
			for(; argi < argc; argi++) {
				el := gvars[VARGV].arr.find(string argi);
				if(el == nil)
					continue;
				a := tostr(el.v);
				if(a == "")
					continue;
				if(isassign(a)) {
					cmdassign(a);
					continue;
				}
				anyfile = 1;
				if(a == "-" || a == "/dev/stdin")
					mainin = stdin;
				else {
					b := bufio->open(a, Bufio->OREAD);
					if(b == nil)
						fatal(sys->sprint("can't open file %s: %r", a));
					mainin = ref In(a, b, nil, nil, 0);
				}
				argi++;
				setg(VFILENAME, mkstr(a));
				fnr = 0.0;
				break;
			}
			if(mainin == nil) {
				if(anyfile)
					return (nil, 0);
				anyfile = 1;
				mainin = stdin;
				fnr = 0.0;
			}
		}
		(s, ok) := readrec(mainin);
		if(ok) {
			nr += 1.0;
			fnr += 1.0;
			return (s, 1);
		}
		mainin = nil;
	}
}

getline(kind: int, lv, src: ref Node): Val
{
	s: string;
	case kind {
	GMAIN =>
		ok: int;
		(s, ok) = nextmain();
		if(!ok)
			return mknum(0.0);
	GFILE =>
		i := getinput(tostr(eval(src)), 0);
		if(i == nil)
			return mknum(-1.0);
		ok: int;
		(s, ok) = readrec(i);
		if(!ok)
			return mknum(0.0);
	GCMD =>
		i := getinput(tostr(eval(src)), 1);
		if(i == nil)
			return mknum(-1.0);
		ok: int;
		(s, ok) = readrec(i);
		if(!ok)
			return mknum(0.0);
		nr += 1.0;
		if(lv == nil)
			fnr += 1.0;
	}
	if(lv == nil)
		setrecord(s);
	else
		assign(lv, mkinput(s));
	return mknum(1.0);
}

# ===================================================================
# Main
# ===================================================================

isassign(a: string): int
{
	if(a == "" || !(isalpha(a[0]) || a[0] == '_'))
		return 0;
	for(i := 1; i < len a; i++) {
		if(a[i] == '=')
			return 1;
		if(!isword(a[i]))
			return 0;
	}
	return 0;
}

# a command line's var=value, its escapes as in a string
cmdassign(a: string)
{
	for(i := 0; a[i] != '='; i++)
		;
	name := a[0:i];
	val := a[i+1:];
	olx := lx;
	lx = Lex(val + "\"", 0, 1, 0, 0, nil, 0.0, 0);
	v := lexstring();
	lx = olx;
	slot := gmap.find(name);
	if(slot < 0)
		slot = gslot(name);
	if(funcmap.find(name) >= 0)
		fatal(sys->sprint("can't assign to %s; it's a function", name));
	setg(slot, mkinput(v));
}

runrules(rules: list of ref Rule): int
{
	for(; rules != nil; rules = tl rules) {
		c := exec((hd rules).action);
		case c {
		CEXIT =>
			return CEXIT;
		CNEXT or CNEXTFILE =>
			fatal("next used in BEGIN or END");
		}
	}
	return CNORMAL;
}

# run the rules, turning next and exit raised in functions into codes
guarded(rules: list of ref Rule, main: int): int
{
	{
		if(main)
			return mainrules();
		return runrules(rules);
	} exception {
	"awk:exit" =>
		return CEXIT;
	"awk:next" =>
		if(!main)
			fatal("next used in BEGIN or END");
		return CNEXT;
	"awk:nextfile" =>
		if(!main)
			fatal("nextfile used in BEGIN or END");
		return CNEXTFILE;
	}
}

mainrules(): int
{
	for(rl := mains; rl != nil; rl = tl rl) {
		r := hd rl;
		run := 0;
		if(r.pat == nil)
			run = 1;
		else if(r.pat2 == nil)
			run = truth(eval(r.pat));
		else if(r.inrange) {
			run = 1;
			if(truth(eval(r.pat2)))
				r.inrange = 0;
		} else if(truth(eval(r.pat))) {
			run = 1;
			if(!truth(eval(r.pat2)))
				r.inrange = 1;
		}
		if(!run)
			continue;
		if(r.action == nil) {
			stdout.puts(getrecord());
			stdout.puts(ors);
			continue;
		}
		c := exec(r.action);
		case c {
		CEXIT or CNEXT or CNEXTFILE =>
			return c;
		}
	}
	return CNORMAL;
}

run()
{
	c := guarded(begins, 0);
	if(c != CEXIT && (mains != nil || ends != nil)) {
		for(;;) {
			(s, ok) := nextmain();
			if(!ok)
				break;
			setrecord(s);
			for(;;) {
				c = guarded(nil, 1);
				if(c == CNEXT || c == CNORMAL)
					break;
				if(c == CNEXTFILE) {
					mainin = nil;
					break;
				}
				if(c == CEXIT)
					break;
			}
			if(c == CEXIT)
				break;
		}
	}
	# exit in BEGIN or the main rules still runs END
	guarded(ends, 0);
}

usage()
{
	sys->fprint(stderr, "usage: awk [-F fs] [-v var=value] [-safe] [-f progfile | 'prog'] [file ...]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	math = load Math Math->PATH;
	if(bufio == nil || math == nil) {
		sys->fprint(stderr, "awk: can't load modules: %r\n");
		raise "fail:load";
	}
	stdout = bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	stdin = ref In("-", bufio->fopen(sys->fildes(0), Bufio->OREAD), nil, nil, 0);
	gmap = Smap.new();
	funcmap = Smap.new();
	for(i := 0; i < len specials; i++)
		gslot(specials[i]);
	setg(VFS, mkstr(" "));
	setg(VOFS, mkstr(" "));
	setg(VORS, mkstr("\n"));
	setg(VRS, mkstr("\n"));
	setg(VSUBSEP, mkstr("\u001c"));
	setg(VCONVFMT, mkstr("%.6g"));
	setg(VOFMT, mkstr("%.6g"));
	setg(VFILENAME, mkstr(""));
	setg(VRSTART, mknum(0.0));
	setg(VRLENGTH, mknum(-1.0));
	srandom(1);

	if(argv != nil)
		argv = tl argv;
	prog := "";
	progset := 0;
	assigns: list of string;
	fsopt: string;
	fsset := 0;
Opts:
	while(argv != nil) {
		a := hd argv;
		if(a == "--") {
			argv = tl argv;
			break;
		}
		if(len a < 2 || a[0] != '-')
			break;
		case a[1] {
		'F' =>
			if(len a > 2)
				fsopt = a[2:];
			else {
				argv = tl argv;
				if(argv == nil)
					usage();
				fsopt = hd argv;
			}
			if(fsopt == "t")
				fsopt = "\t";
			fsset = 1;
		'v' =>
			v: string;
			if(len a > 2)
				v = a[2:];
			else {
				argv = tl argv;
				if(argv == nil)
					usage();
				v = hd argv;
			}
			if(!isassign(v))
				fatal("invalid -v argument: " + v);
			assigns = v :: assigns;
		'f' =>
			f: string;
			if(len a > 2)
				f = a[2:];
			else {
				argv = tl argv;
				if(argv == nil)
					usage();
				f = hd argv;
			}
			prog += readprog(f) + "\n";
			progset = 1;
		's' =>
			if(a != "-safe")
				usage();
			safe = 1;
		'd' or 'V' =>
			;
		'm' =>
			# Plan 9's -mr n and -mf n, room for records and fields:
			# there is no limit to raise
			if(len a == 3) {
				argv = tl argv;
				if(argv == nil)
					usage();
			}
		'-' =>
			if(a == "--version") {
				sys->print("awk version 20231127 (InferNode)\n");
				return;
			}
			usage();
		* =>
			break Opts;
		}
		argv = tl argv;
	}
	if(!progset) {
		if(argv == nil)
			usage();
		prog = hd argv;
		argv = tl argv;
	}
	if(fsset)
		setg(VFS, mkstr(fsopt));

	# ARGV, ENVIRON
	av := gvars[VARGV];
	av.kind = ARRAY;
	av.arr = Arr.new();
	av.arr.get("0").v = mkstr("awk");
	n := 1;
	for(; argv != nil; argv = tl argv)
		av.arr.get(string n++).v = mkinput(hd argv);
	setg(VARGC, mknum(real n));
	ev := gvars[VENVIRON];
	ev.kind = ARRAY;
	ev.arr = Arr.new();
	if(!safe) {
		env := load Env Env->PATH;
		if(env != nil)
			for(el := env->getall(); el != nil; el = tl el) {
				(k, v) := hd el;
				ev.arr.get(k).v = mkinput(v);
			}
	}

	{
		parse(prog);
		begins = rrev(begins);
		mains = rrev(mains);
		ends = rrev(ends);
		for(al := rsrev(assigns); al != nil; al = tl al)
			cmdassign(hd al);
		run();
	} exception e {
	"fail:*" =>
		closequiet();
		raise e;
	"out of memory*" =>
		closequiet();
		sys->fprint(stderr, "awk: %s\n", e);
		raise "fail:error";
	}
	closeall();
	if(exitcode != 0)
		raise "fail:" + string exitcode;
	if(nlost)
		raise "fail:write error";
}

closequiet()
{
	{
		if(stdout != nil)
			stdout.flush();
	} exception {
	"*" =>
		;
	}
}

rrev(l: list of ref Rule): list of ref Rule
{
	r: list of ref Rule;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

rsrev(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

readprog(f: string): string
{
	b: ref Iobuf;
	if(f == "-")
		b = bufio->fopen(sys->fildes(0), Bufio->OREAD);
	else
		b = bufio->open(f, Bufio->OREAD);
	if(b == nil)
		fatal(sys->sprint("can't open file %s: %r", f));
	s := "";
	while((t := b.gets('\n')) != nil)
		s += t;
	if(b.flush() == Bufio->ERROR)
		fatal(sys->sprint("error reading %s: %r", f));
	return s;
}
