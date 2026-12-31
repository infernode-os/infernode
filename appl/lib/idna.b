implement Idna;

#
# Internationalized host names: UTS #46's processing and RFC 3492's
# encoding.  Its mapping table is not kept: it is NFKC with the case
# folded and what shows nothing left out, made here from the data the
# JavaScript engine has (lib/js/normalize, lib/js/unicode) and bidi(2)'s.
#

include "sys.m";
	sys: Sys;
include "bidi.m";
	bidi: Bidi;
include "unorm.m";
	unorm: Unorm;

lk: chan of int;
include "idna.m";

ZWNJ: con 16r200C;
ZWJ: con 16r200D;
Longest: con 1500;	# characters in a label (DNS has 63): encode's sums stay in an int
Virama: con 9;	# (a combining class)

Props: adt {
	none:	array of int;	# in no name: ranges, first and last of each
	shown:	array of int;	# nothing: left out of one
	mark:	array of int;
	fold:	array of list of (int, int);
};
props: ref Props;

init(): string
{
	sys = load Sys Sys->PATH;
	bidi = load Bidi Bidi->PATH;
	if(bidi == nil)
		return sys->sprint("cannot load %s: %r", Bidi->PATH);
	unorm = load Unorm Unorm->PATH;
	if(unorm == nil)
		return sys->sprint("cannot load %s: %r", Unorm->PATH);
	unorm->init();
	lk = chan[1] of int;
	return nil;
}

toascii(host: string): (string, string)
{
	for(i := 0; i < len host; i++)
		if(host[i] >= 16r80)
			break;
	if(i == len host)
		return (lower(host), nil);
	p := props;
	if(p == nil) {
		lk <-= 1;	# (the tables, at the first name that needs them: once, whoever comes)
		err: string;
		if((p = props) == nil && (err = bidi->init()) == nil) {
			p = loadprops();
			if(p == nil)
				err = sys->sprint("cannot read %s: %r", PROPS);
			props = p;
		}
		<-lk;
		if(p == nil)
			return (nil, err);
	}
	s := array[len host] of int;
	for(i = 0; i < len host; i++)
		s[i] = host[i];
	e: string;
	(s, e) = mapped(p, s);
	if(e != nil)
		return (nil, e);
	r := "";
	labels: list of array of int;
	rtl := 0;
	for(st := 0; st <= len s; st = i + 1) {
		for(i = st; i < len s && s[i] != '.'; i++)
			;
		l := s[st:i];
		if(len l > Longest)
			return (nil, "a label too long");
		if(st > 0)
			r[len r] = '.';
		if(len l >= 4 && l[0] == 'x' && l[1] == 'n' && l[2] == '-' && l[3] == '-') {
			t := text(l);
			r += t;
			if(!ascii(l) || (l = decode(t[4:])) == nil || ascii(l))
				return (nil, "a label that is not an encoded one: " + t);
			(m, me) := mapped(p, l);
			if(me != nil || !same(m, l))
				return (nil, "a label that encodes no name: " + t);
		} else if(ascii(l))
			r += text(l);
		else
			r += "xn--" + encode(l);
		if((e = valid(p, l)) != nil)
			return (nil, e);
		labels = l :: labels;
		for(k := 0; k < len l; k++)
			case bidi->class(l[k]) {
			Bidi->R or Bidi->AL or Bidi->AN =>
				rtl = 1;
			}
	}
	if(rtl)
		for(; labels != nil; labels = tl labels)
			if(!directed(hd labels))
				return (nil, "a label of mixed directions");
	return (r, nil);
}

# the characters a name's stand for, or why one stands for none
mapped(p: ref Props, s: array of int): (array of int, string)
{
	r := array[len s + 1] of int;
	n := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(within(p.shown, c))
			continue;
		if(within(p.none, c) && c != ZWNJ && c != ZWJ && !within(blanks, c))
			return (nil, sys->sprint("U+%.4X is in no host name", c));
		if(n + 1 >= len r) {
			nr := array[2 * len r] of int;
			nr[0:] = r;
			r = nr;
		}
		if(c == 16r130) {	# (I with a dot, whose lower case is two)
			r[n++] = 'i';
			r[n++] = 16r307;
		} else if(c >= 16r2024 && c <= 16r2026 || c >= 16r2488 && c <= 16r249B || c == 16rFE12 || c == 16rFE19 || c == 16rFE30)
			return (nil, sys->sprint("U+%.4X is in no host name", c));	# (it has a dot in it)
		else
			r[n++] = c;
	}
	(d, e) := unorm->normalize(r[0:n], Unorm->NFKD);
	if(e != nil)
		return (nil, e);
	r = array[len d] of int;
	n = 0;
	for(i = 0; i < len d; i++) {
		c := d[i];
		if(within(p.shown, c))
			continue;
		case c {
		16r345 =>	c = 16r3B9;	# (an iota below: one beside)
		16r3002 =>	c = '.';
		16r3C2 =>	;	# (a final sigma is itself)
		* =>
			for(l := p.fold[c % len p.fold]; l != nil; l = tl l)
				if((hd l).t0 == c) {
					c = (hd l).t1;
					break;
				}
		}
		r[n++] = c;
	}
	return unorm->normalize(r[0:n], Unorm->NFKC);
}

# UTS #46 4.1: whether a label may be one
valid(p: ref Props, l: array of int): string
{
	if(len l == 0)
		return nil;
	if(within(p.mark, l[0]))
		return "a label begins with a mark";
	for(i := 0; i < len l; i++) {
		c := l[i];
		if(c == ZWNJ || c == ZWJ) {	# (RFC 5892 A.1, A.2)
			if(i > 0 && unorm->ccc(l[i-1]) == Virama)
				continue;
			for(j := i - 1; j >= 0 && bidi->joining(l[j]) == Bidi->JT; j--)
				;
			for(k := i + 1; k < len l && bidi->joining(l[k]) == Bidi->JT; k++)
				;
			if(c == ZWNJ && j >= 0 && k < len l && (bidi->joining(l[j]) == Bidi->JL || bidi->joining(l[j]) == Bidi->JD) &&
			   (bidi->joining(l[k]) == Bidi->JR || bidi->joining(l[k]) == Bidi->JD))
				continue;
			return "a joiner that joins nothing";
		}
		if(within(p.none, c))
			return sys->sprint("U+%.4X is in no host name", c);
	}
	return nil;
}

# RFC 5893 2: a label's characters are of one direction
directed(l: array of int): int
{
	if(len l == 0)
		return 1;
	first := bidi->class(l[0]);
	if(first != Bidi->L && first != Bidi->R && first != Bidi->AL)
		return 0;
	rtl := first != Bidi->L;
	en := an := 0;
	last := first;
	for(i := 0; i < len l; i++) {
		c := bidi->class(l[i]);
		case c {
		Bidi->R or Bidi->AL =>
			if(!rtl)
				return 0;
		Bidi->AN =>
			if(!rtl)
				return 0;
			an = 1;
		Bidi->L =>
			if(rtl)
				return 0;
		Bidi->EN =>
			en = 1;
		Bidi->ES or Bidi->CS or Bidi->ET or Bidi->ON or Bidi->BN or Bidi->NSM =>
			;
		* =>
			return 0;
		}
		if(c != Bidi->NSM)
			last = c;
	}
	if(rtl)
		return !(en && an) && (last == Bidi->R || last == Bidi->AL || last == Bidi->EN || last == Bidi->AN);
	return last == Bidi->L || last == Bidi->EN;
}

# ---- Punycode (RFC 3492) ----

Base: con 36;
Tmin: con 1;
Tmax: con 26;
Most: con 16r7FFFFFFF;

adapt(d, n, first: int): int
{
	if(first)
		d /= 700;
	else
		d /= 2;
	d += d / n;
	for(k := 0; d > (Base - Tmin) * Tmax / 2; k += Base)
		d /= Base - Tmin;
	return k + (Base - Tmin + 1) * d / (d + 38);
}

threshold(k, bias: int): int
{
	if(k <= bias)
		return Tmin;
	if(k >= bias + Tmax)
		return Tmax;
	return k - bias;
}

digit(d: int): int
{
	if(d < 26)
		return 'a' + d;
	return '0' + d - 26;
}

encode(l: array of int): string
{
	r := "";
	for(i := 0; i < len l; i++)
		if(l[i] < 16r80)
			r[len r] = l[i];
	basic := done := len r;
	if(basic > 0)
		r[len r] = '-';
	n := 16r80;
	delta := 0;
	bias := 72;
	while(done < len l) {
		m := Most;
		for(i = 0; i < len l; i++)
			if(l[i] >= n && l[i] < m)
				m = l[i];
		delta += (m - n) * (done + 1);
		n = m;
		for(i = 0; i < len l; i++) {
			if(l[i] < n)
				delta++;
			if(l[i] != n)
				continue;
			q := delta;
			for(k := Base; ; k += Base) {
				t := threshold(k, bias);
				if(q < t)
					break;
				r[len r] = digit(t + (q - t) % (Base - t));
				q = (q - t) / (Base - t);
			}
			r[len r] = digit(q);
			bias = adapt(delta, done + 1, done == basic);
			delta = 0;
			done++;
		}
		delta++;
		n++;
	}
	return r;
}

decode(s: string): array of int	# nil if it is none
{
	b := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '-')
			b = i;
	r := array[len s] of int;
	for(i = 0; i < b; i++)
		r[i] = s[i];
	nr := b;
	if(b > 0)
		b++;
	n := 16r80;
	bias := 72;
	i = 0;
	while(b < len s) {
		old := i;
		w := 1;
		for(k := Base; ; k += Base) {
			if(b >= len s)
				return nil;
			c := s[b++];
			d: int;
			if(c >= 'a' && c <= 'z')
				d = c - 'a';
			else if(c >= '0' && c <= '9')
				d = c - '0' + 26;
			else
				return nil;
			if(d > (Most - i) / w)
				return nil;
			i += d * w;
			t := threshold(k, bias);
			if(d < t)
				break;
			if(w > Most / (Base - t))
				return nil;
			w *= Base - t;
		}
		bias = adapt(i - old, nr + 1, old == 0);
		if(i / (nr + 1) > 16r10FFFF - n)
			return nil;
		n += i / (nr + 1);
		i %= nr + 1;
		for(j := nr; j > i; j--)
			r[j] = r[j-1];
		r[i++] = n;
		nr++;
	}
	if(nr == 0)
		return nil;
	return r[0:nr];
}

# ----

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

text(l: array of int): string
{
	s := "";
	for(i := 0; i < len l; i++)
		s[i] = l[i];
	return s;
}

ascii(l: array of int): int
{
	for(i := 0; i < len l; i++)
		if(l[i] >= 16r80)
			return 0;
	return 1;
}

same(a, b: array of int): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

within(r: array of int, c: int): int	# c is in one of the ranges r, in order
{
	a := 0;
	b := len r / 2;
	while(a < b) {
		m := (a + b) / 2;
		if(c < r[2*m])
			b = m;
		else if(c > r[2*m+1])
			a = m + 1;
		else
			return 1;
	}
	return 0;
}

# characters that are none's in a name and yet stand for others (a wide
# blank, a dot): what they stand for is looked at instead
blanks := array[] of {16rA0, 16rA0, 16r2000, 16r200A, 16r202F, 16r202F, 16r205F, 16r205F, 16r3000, 16r3000};

loadprops(): ref Props
{
	fd := sys->open(PROPS, Sys->OREAD);
	if(fd == nil)
		return nil;
	p := ref Props(nil, nil, nil, array[1021] of list of (int, int));
	none := set(array[0] of int);
	add(none, 16r2FF0, 16r2FFF);	# (how an ideograph is made)
	add(none, 16r31EF, 16r31EF);
	add(none, 16rFFFC, 16rFFFD);
	assigned, ignored: array of int;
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
				if(i > st + 2 && (b[st] == byte 'f' || b[st] == byte 'p' && (b[st+2] == byte 'g' || b[st+2] == byte 'D'))) {
					(nil, f) := sys->tokenize(string b[st:i], " ");
					if(hd f == "f") {
						c := hex(hd tl f).t0;
						p.fold[c % len p.fold] = (c, hex(hd tl tl f).t0) :: p.fold[c % len p.fold];
					} else
						case hd tl f {
						"gc=Cn" =>
							assigned = ranges(tl tl f);
							adds(none, assigned);
						"gc=Cc" or "gc=Cf" or "gc=Co" or "gc=Cs" or "gc=Zs" or "gc=Zl" or "gc=Zp" =>
							adds(none, ranges(tl tl f));
						"gc=M" =>
							p.mark = ranges(tl tl f);
						"Default_Ignorable_Code_Point" =>
							ignored = ranges(tl tl f);
						}
				}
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
	# (the ASCII controls are the URL's to refuse, with its other delimiters)
	shown := set(ignored);
	cut(shown, assigned);
	cut(shown, array[] of {ZWNJ, ZWJ, 16r61C, 16r61C, 16r200E, 16r200F, 16r202A, 16r202E, 16r2066, 16r2069, 16rE0000, 16rE007F});
	p.shown = listed(shown);
	cut(none, array[] of {0, 16r7F});
	p.none = listed(none);
	return p;
}

# a set of characters, a bit each
set(r: array of int): array of byte
{
	b := array[16r110000 / 8] of {* => byte 0};
	adds(b, r);
	return b;
}

adds(b: array of byte, r: array of int)
{
	for(i := 0; i < len r; i += 2)
		add(b, r[i], r[i+1]);
}

add(b: array of byte, from, last: int)
{
	for(c := from; c <= last; c++)
		if((c & 7) == 0 && c + 7 <= last) {
			b[c>>3] = byte 16rFF;
			c += 7;
		} else
			b[c>>3] |= byte (1 << (c & 7));
}

cut(b: array of byte, r: array of int)
{
	for(i := 0; i < len r; i += 2)
		for(c := r[i]; c <= r[i+1]; c++)
			if((c & 7) == 0 && c + 7 <= r[i+1]) {
				b[c>>3] = byte 0;
				c += 7;
			} else
				b[c>>3] &= byte ~(1 << (c & 7));
}

listed(b: array of byte): array of int
{
	r := array[256] of int;
	n := 0;
	in := 0;
	for(c := 0; c <= 16r110000; c++) {
		if(c < 16r110000 && (c & 7) == 0 && (b[c>>3] == byte 0 && !in || b[c>>3] == byte 16rFF && in)) {
			c += 7;
			continue;
		}
		is := c < 16r110000 && (int b[c>>3] & (1 << (c & 7))) != 0;
		if(is == in)
			continue;
		if(n == len r) {
			nr := array[2 * n] of int;
			nr[0:] = r;
			r = nr;
		}
		if(is)
			r[n++] = c;
		else
			r[n++] = c - 1;
		in = is;
	}
	return r[0:n];
}

ranges(f: list of string): array of int
{
	r := array[2 * len f] of int;
	for(i := 0; f != nil; f = tl f) {
		(a, b) := hex(hd f);
		r[i++] = a;
		r[i++] = b;
	}
	return r;
}

hex(s: string): (int, int)	# a or a-b
{
	a := v := 0;
	two := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= '0' && c <= '9')
			v = v * 16 + c - '0';
		else if(c >= 'a' && c <= 'f')
			v = v * 16 + c - 'a' + 10;
		else if(c >= 'A' && c <= 'F')
			v = v * 16 + c - 'A' + 10;
		else {
			a = v;
			v = 0;
			two = 1;
		}
	}
	if(!two)
		a = v;
	return (a, v);
}
