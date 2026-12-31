implement Unorm;

#
# Unicode normalization (UAX #15).  Hangul syllables are made and taken
# apart by arithmetic.  A string of characters below U+00A0, or below
# U+00C0 for the canonical forms, has nothing to change.
#

include "sys.m";
	sys: Sys;
include "unorm.m";

NH: con 1021;

Data: adt {
	ccc:	array of list of (int, int);
	canon, compat:	array of list of (int, array of int);
	comp:	array of list of (int, int, int);
};
data: ref Data;

init()
{
	sys = load Sys Sys->PATH;
}

normalize(s: array of int, form: int): (array of int, string)
{
	compat := form == NFKC || form == NFKD;
	compose := form == NFC || form == NFKC;
	lim := 16rC0;
	if(compat)
		lim = 16rA0;
	for(i := 0; i < len s; i++)
		if(s[i] >= lim)
			break;
	if(i == len s)
		return (s, nil);
	t := data;
	if(t == nil) {
		t = loadnorm();
		if(t == nil)
			return (nil, sys->sprint("cannot read %s: %r", DATA));
		data = t;	# (once whole: another process may be here too)
	}

	# the code points, decomposed
	buf := array[len s * 2 + 4] of int;
	n := 0;
	for(i = 0; i < len s; i++) {
		c := s[i];
		d: array of int;
		if(c >= SBase && c < SBase + SCount) {
			si := c - SBase;
			ti := si % TCount;
			d = array[2 + (ti != 0)] of int;
			d[0] = LBase + si / NCount;
			d[1] = VBase + (si % NCount) / TCount;
			if(ti != 0)
				d[2] = TBase + ti;
		} else {
			if(compat)
				d = look(t.compat, c);
			if(d == nil)
				d = look(t.canon, c);
		}
		if(d == nil)
			d = array[] of {c};
		if(n + len d > len buf) {
			nb := array[2 * (n + len d)] of int;
			nb[0:] = buf[0:n];
			buf = nb;
		}
		buf[n:] = d;
		n += len d;
	}

	# canonical order: each run of characters with a class sorted by it,
	# stably
	for(i = 1; i < n; i++) {
		cc := class(t, buf[i]);
		if(cc == 0)
			continue;
		for(j := i; j > 0; j--) {
			pc := class(t, buf[j-1]);
			if(pc <= cc)
				break;
			(buf[j-1], buf[j]) = (buf[j], buf[j-1]);
		}
	}

	if(compose && n > 0) {
		sp := 0;
		starter := buf[0];
		last := class(t, starter);
		if(last != 0)
			last = 256;
		k := 1;
		for(i = 1; i < n; i++) {
			c := buf[i];
			cc := class(t, c);
			m := composed(t, starter, c);
			if(m >= 0 && (last < cc || last == 0)) {
				buf[sp] = m;
				starter = m;
				continue;
			}
			if(cc == 0) {
				sp = k;
				starter = c;
			}
			last = cc;
			buf[k++] = c;
		}
		n = k;
	}
	return (buf[0:n], nil);
}

SBase: con 16rAC00;
LBase: con 16r1100;
VBase: con 16r1161;
TBase: con 16r11A7;
LCount: con 19;
VCount: con 21;
TCount: con 28;
NCount: con VCount * TCount;
SCount: con LCount * NCount;

composed(t: ref Data, a, b: int): int
{
	if(a >= LBase && a < LBase + LCount && b >= VBase && b < VBase + VCount)
		return SBase + ((a - LBase) * VCount + (b - VBase)) * TCount;
	if(a >= SBase && a < SBase + SCount && (a - SBase) % TCount == 0 && b > TBase && b < TBase + TCount)
		return a + (b - TBase);
	for(l := t.comp[(a * 31 + b) % NH]; l != nil; l = tl l) {
		(x, y, z) := hd l;
		if(x == a && y == b)
			return z;
	}
	return -1;
}

class(t: ref Data, c: int): int
{
	if(c < 16r300)
		return 0;
	for(l := t.ccc[c % NH]; l != nil; l = tl l)
		if((hd l).t0 == c)
			return (hd l).t1;
	return 0;
}

look(t: array of list of (int, array of int), c: int): array of int
{
	for(l := t[c % NH]; l != nil; l = tl l)
		if((hd l).t0 == c)
			return (hd l).t1;
	return nil;
}


ccc(c: int): int
{
	if(c < 16r300)
		return 0;
	if(data == nil)
		data = loadnorm();
	if(data == nil)
		return 0;
	return class(data, c);
}

loadnorm(): ref Data
{
	fd := sys->open(DATA, Sys->OREAD);
	if(fd == nil)
		return nil;
	t := ref Data(array[NH] of list of (int, int), array[NH] of list of (int, array of int),
		array[NH] of list of (int, array of int), array[NH] of list of (int, int, int));
	b := array[Sys->ATOMICIO] of byte;
	n := 0;
	for(;;) {
		k := sys->read(fd, b[n:], len b - n);
		if(k < 0)
			return nil;
		if(k == 0)
			break;
		n += k;
		st := 0;
		for(i := 0; i < n; i++)
			if(b[i] == byte '\n') {
				entry(t, string b[st:i]);
				st = i + 1;
			}
		b[0:] = b[st:n];
		n -= st;
		if(n == len b) {
			nb := array[2 * n] of byte;
			nb[0:] = b;
			b = nb;
		}
	}
	return t;
}

entry(t: ref Data, ln: string)
{
	if(len ln < 3 || ln[0] == '#')
		return;
	(nil, f) := sys->tokenize(ln[2:], " ");
	if(f == nil)
		return;
	c := hexnum(hd f);
	f = tl f;
	case ln[0] {
	'c' =>
		t.ccc[c % NH] = (c, int hd f) :: t.ccc[c % NH];
	'd' or 'k' =>
		d := array[len f] of int;
		for(i := 0; f != nil; f = tl f)
			d[i++] = hexnum(hd f);
		if(ln[0] == 'd')
			t.canon[c % NH] = (c, d) :: t.canon[c % NH];
		else
			t.compat[c % NH] = (c, d) :: t.compat[c % NH];
	'm' =>
		y := hexnum(hd f);
		z := hexnum(hd tl f);
		t.comp[(c * 31 + y) % NH] = (c, y, z) :: t.comp[(c * 31 + y) % NH];
	}
}

hexnum(s: string): int
{
	v := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= '0' && c <= '9')
			v = v * 16 + c - '0';
		else if(c >= 'a' && c <= 'f')
			v = v * 16 + c - 'a' + 10;
		else if(c >= 'A' && c <= 'F')
			v = v * 16 + c - 'A' + 10;
	}
	return v;
}
