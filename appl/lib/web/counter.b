implement Counter;

#
# counter.b - counter styles (CSS Counter Styles 3)
#

include "sys.m";
	sys: Sys;

include "web/css.m";
	css: Css;
	Tok: import css;

include "web/counter.m";

Cyclic, Numeric, Alphabetic, Symbolic, Additive, Fixed, Extends, Chinese, Ethiopic: con iota;

Lowest: con int 16r80000000;
Highest: con 16r7FFFFFFF;
Longest: con 120;	# characters a value is written in, past which its fallback writes it

Cs: adt {
	name:	string;
	system:	int;
	first:	int;		# fixed: the first symbol's value
	base:	string;		# extends: of what
	syms:	array of string;
	weights:	array of int;	# additive: each symbol's, largest first
	neg0, neg1:	string;	# round a negative's digits
	prefix, suffix:	string;
	range:	list of (int, int);	# nil for auto
	padn:	int;
	pads:	string;
	fallback:	string;
	set:	int;		# which of these were given (Ssuffix ...), for one that extends another
};
Sneg, Sprefix, Ssuffix, Srange, Spad, Sfallback: con 1 << iota;

Nhash: con 31;
page: array of list of ref Cs;	# those pages define
ready: list of ref Cs;	# the predefined, as they are asked for

init(c: Css)
{
	sys = load Sys Sys->PATH;
	css = c;
	reset();
}

reset()
{
	page = nil;
}

hash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h*17 + s[i]) & 16rFFFFFF;
	return h % Nhash;
}

new(name: string, system: int, syms: array of string): ref Cs
{
	return ref Cs(name, system, 1, nil, syms, nil, "-", "", "", ". ", nil, 0, "", "decimal", 0);
}

defined(name: string): int
{
	if(page != nil)
		for(l := page[hash(name)]; l != nil; l = tl l)
			if((hd l).name == name)
				return 1;
	return 0;
}

# a name and the scopes after it
unscoped(name: string): (string, string)
{
	for(i := 0; i < len name; i++)
		if(name[i] == 1)
			return (name[0:i], name[i:]);
	return (name, "");
}

find(name: string): ref Cs
{
	(nm, sc) := unscoped(name);
	while(sc != "") {
		for(i := 1; i < len sc && sc[i] != 1; i++)
			;
		if(defined(nm + sc[0:i]))
			return find1(nm + sc[0:i]);
		sc = sc[i:];
	}
	return find1(nm);
}

find1(name: string): ref Cs
{
	if(page != nil)
		for(l := page[hash(name)]; l != nil; l = tl l)
			if((hd l).name == name)
				return hd l;
	for(r := ready; r != nil; r = tl r)
		if((hd r).name == name)
			return hd r;
	c: ref Cs;
	if(len name > 8 && name[0:8] == "symbols(")
		return anonymous(name);	# (as many as a page likes: not kept)
	c = predefined(name);
	if(c != nil)
		ready = c :: ready;
	return c;
}

disclosure(name: string): int
{
	for(k := 0; k < 9; k++) {
		c := find(name);
		if(c == nil)
			return 0;
		if(c.system != Extends)
			return c.name == "disclosure-open" || c.name == "disclosure-closed";
		name = c.base;
	}
	return 0;
}

# whether the specification defines it
given(name: string): int
{
	for(r := ready; r != nil; r = tl r)
		if((hd r).name == name)
			return 1;
	return predefined(name) != nil;
}

canon(name: string): string
{
	(bare, sc) := unscoped(name);
	if(sc != "") {
		c := find(name);
		if(c == nil)
			c = find(lower(bare) + sc);
		if(c != nil && unscoped(c.name).t1 != "")
			return unscoped(c.name).t0 + sc;
		return canon(bare);
	}
	if(defined(name))
		return name;
	n := lower(name);
	case n {
	"none" or "disc" or "circle" or "square" or "disclosure-open" or "disclosure-closed" or "decimal" =>
		return n;
	}
	if(given(n))	# (a page's own name is as it wrote it)
		return n;
	return name;
}

# ---- the predefined (§6, §7) ----

# digits that follow one another in Unicode, by their zero
digits := array[] of {
	("arabic-indic", 16r660), ("bengali", 16r9E6), ("cambodian", 16r17E0), ("khmer", 16r17E0),
	("devanagari", 16r966), ("gujarati", 16rAE6), ("gurmukhi", 16rA66), ("kannada", 16rCE6),
	("lao", 16rED0), ("malayalam", 16rD66), ("mongolian", 16r1810), ("myanmar", 16r1040),
	("oriya", 16rB66), ("persian", 16r6F0), ("tamil", 16rBE6), ("telugu", 16rC66),
	("thai", 16rE50), ("tibetan", 16rF20),
};

HIRAGANA: con "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわゐゑをん";
IROHA: con "いろはにほへとちりぬるをわかよたれそつねならむうゐのおくやまけふこえてあさきゆめみしゑひもせす";

predefined(name: string): ref Cs
{
	for(i := 0; i < len digits; i++)
		if(digits[i].t0 == name) {
			s := "";
			for(k := 0; k < 10; k++)
				s[k] = digits[i].t1 + k;
			return new(name, Numeric, chars(s));
		}
	c: ref Cs;
	case name {
	"decimal" =>
		c = new(name, Numeric, chars("0123456789"));
	"decimal-leading-zero" =>
		c = new(name, Numeric, chars("0123456789"));
		c.padn = 2;
		c.pads = "0";
	"cjk-decimal" =>
		c = new(name, Numeric, chars("〇一二三四五六七八九"));
		c.range = (0, Highest) :: nil;
		c.suffix = "、";
	"disc" =>	c = bullet(name, "•");
	"circle" =>	c = bullet(name, "◦");
	"square" =>	c = bullet(name, "▪");
	"disclosure-closed" =>	c = bullet(name, "▸");
	"disclosure-open" =>	c = bullet(name, "▾");
	"lower-alpha" or "lower-latin" =>
		c = new(name, Alphabetic, chars("abcdefghijklmnopqrstuvwxyz"));
	"upper-alpha" or "upper-latin" =>
		c = new(name, Alphabetic, chars("ABCDEFGHIJKLMNOPQRSTUVWXYZ"));
	"lower-greek" =>
		c = new(name, Alphabetic, chars("αβγδεζηθικλμνξοπρστυφχψω"));
	"hiragana" =>
		c = new(name, Alphabetic, chars(HIRAGANA));
		c.suffix = "、";
	"hiragana-iroha" =>
		c = new(name, Alphabetic, chars(IROHA));
		c.suffix = "、";
	"katakana" =>
		c = new(name, Alphabetic, chars(tokatakana(HIRAGANA)));
		c.suffix = "、";
	"katakana-iroha" =>
		c = new(name, Alphabetic, chars(tokatakana(IROHA)));
		c.suffix = "、";
	"cjk-earthly-branch" =>
		c = new(name, Fixed, chars("子丑寅卯辰巳午未申酉戌亥"));
		c.fallback = "cjk-decimal";
		c.suffix = "、";
	"cjk-heavenly-stem" =>
		c = new(name, Fixed, chars("甲乙丙丁戊己庚辛壬癸"));
		c.fallback = "cjk-decimal";
		c.suffix = "、";
	"upper-roman" =>
		c = additive(name, "1000 M 900 CM 500 D 400 CD 100 C 90 XC 50 L 40 XL 10 X 9 IX 5 V 4 IV 1 I", 1, 3999);
	"lower-roman" =>
		c = additive(name, "1000 m 900 cm 500 d 400 cd 100 c 90 xc 50 l 40 xl 10 x 9 ix 5 v 4 iv 1 i", 1, 3999);
	"armenian" or "upper-armenian" =>
		c = additive(name, "9000 Ք 8000 Փ 7000 Ւ 6000 Ց 5000 Ր 4000 Տ 3000 Վ 2000 Ս 1000 Ռ 900 Ջ 800 Պ 700 Չ 600 Ո 500 Շ 400 Ն 300 Յ 200 Մ 100 Ճ 90 Ղ 80 Ձ 70 Հ 60 Կ 50 Ծ 40 Խ 30 Լ 20 Ի 10 Ժ 9 Թ 8 Ը 7 Է 6 Զ 5 Ե 4 Դ 3 Գ 2 Բ 1 Ա", 1, 9999);
	"lower-armenian" =>
		c = additive(name, "9000 ք 8000 փ 7000 ւ 6000 ց 5000 ր 4000 տ 3000 վ 2000 ս 1000 ռ 900 ջ 800 պ 700 չ 600 ո 500 շ 400 ն 300 յ 200 մ 100 ճ 90 ղ 80 ձ 70 հ 60 կ 50 ծ 40 խ 30 լ 20 ի 10 ժ 9 թ 8 ը 7 է 6 զ 5 ե 4 դ 3 գ 2 բ 1 ա", 1, 9999);
	"georgian" =>
		c = additive(name, "10000 ჵ 9000 ჰ 8000 ჯ 7000 ჴ 6000 ხ 5000 ჭ 4000 წ 3000 ძ 2000 ც 1000 ჩ 900 შ 800 ყ 700 ღ 600 ქ 500 ფ 400 ჳ 300 ტ 200 ს 100 რ 90 ჟ 80 პ 70 ო 60 ჲ 50 ნ 40 მ 30 ლ 20 კ 10 ი 9 თ 8 ჱ 7 ზ 6 ვ 5 ე 4 დ 3 გ 2 ბ 1 ა", 1, 19999);
	"hebrew" =>
		c = additive(name, "10000 י׳ 9000 ט׳ 8000 ח׳ 7000 ז׳ 6000 ו׳ 5000 ה׳ 4000 ד׳ 3000 ג׳ 2000 ב׳ 1000 א׳ 400 ת 300 ש 200 ר 100 ק 90 צ 80 פ 70 ע 60 ס 50 נ 40 מ 30 ל 20 כ 19 יט 18 יח 17 יז 16 טז 15 טו 10 י 9 ט 8 ח 7 ז 6 ו 5 ה 4 ד 3 ג 2 ב 1 א", 1, 10999);
	"japanese-informal" =>
		c = east(name, "〇一二三四五六七八九", "十百千", 1, "マイナス", "、");
	"japanese-formal" =>
		c = east(name, "零壱弐参四伍六七八九", "拾百阡", 0, "マイナス", "、");
	"korean-hangul-formal" =>
		c = korean(name, "영일이삼사오육칠팔구십백천만억", 0);
	"korean-hanja-informal" =>
		c = korean(name, "零一二三四五六七八九十百千萬億", 1);
	"korean-hanja-formal" =>
		c = korean(name, "零壹貳參四五六七八九拾百仟萬億", 0);
	"simp-chinese-informal" =>	c = chinese(name, "零一二三四五六七八九十百千万亿", "负", 1);
	"simp-chinese-formal" =>	c = chinese(name, "零壹贰叁肆伍陆柒捌玖拾佰仟万亿", "负", 0);
	"trad-chinese-informal" or "cjk-ideographic" =>	c = chinese(name, "零一二三四五六七八九十百千萬億", "負", 1);
	"trad-chinese-formal" =>	c = chinese(name, "零壹貳參肆伍陸柒捌玖拾佰仟萬億", "負", 0);
	"ethiopic-numeric" =>
		c = new(name, Ethiopic, nil);
		c.range = (1, Highest) :: nil;
		c.suffix = "/ ";
	}
	return c;
}

chars(s: string): array of string
{
	a := array[len s] of string;
	for(i := 0; i < len s; i++)
		a[i] = s[i:i+1];
	return a;
}

# hiragana as katakana
tokatakana(s: string): string
{
	for(i := 0; i < len s; i++)
		s[i] += 16r60;
	return s;
}

bullet(name, s: string): ref Cs
{
	c := new(name, Cyclic, array[] of {s});
	c.suffix = " ";
	return c;
}

additive(name, l: string, lo, hi: int): ref Cs
{
	(n, w) := sys->tokenize(l, " ");
	c := new(name, Additive, array[n/2] of string);
	c.weights = array[n/2] of int;
	for(i := 0; i < n/2; i++) {
		c.weights[i] = int hd w;
		c.syms[i] = hd tl w;
		w = tl tl w;
	}
	c.range = (lo, hi) :: nil;
	return c;
}

# Japanese: a symbol for each digit of each power of ten;
# bare: a single thousand, hundred or ten is its marker alone
east(name, d, m: string, bare: int, neg, suffix: string): ref Cs
{
	c := new(name, Additive, array[37] of string);
	c.weights = array[37] of int;
	k := 0;
	w := 1000;
	for(p := 2; p >= 0; p--) {
		for(i := 9; i > 0; i--) {
			c.weights[k] = i*w;
			c.syms[k] = d[i:i+1] + m[p:p+1];
			if(i == 1 && bare)
				c.syms[k] = m[p:p+1];
			k++;
		}
		w /= 10;
	}
	for(i := 9; i >= 0; i--) {
		c.weights[k] = i;
		c.syms[k++] = d[i:i+1];
	}
	c.range = (-9999, 9999) :: nil;
	c.neg0 = neg;
	c.suffix = suffix;
	c.fallback = "cjk-decimal";
	return c;
}

chinese(name, s, neg: string, informal: int): ref Cs
{
	c := new(name, Chinese, chars(s));
	c.first = informal;	# (any value: the optional extended range)
	c.neg0 = neg;
	c.suffix = "、";
	c.fallback = "cjk-decimal";
	return c;
}

korean(name, s: string, informal: int): ref Cs
{
	c := chinese(name, s, "마이너스 ", informal | 2);
	c.suffix = ", ";
	return c;
}

# ---- writing a value ----

represent(name: string, v: int): string
{
	return write(name, v, 0);
}

marker(name: string, v: int): string
{
	if(name == "none")
		return "";
	c := find(name);
	if(c == nil)
		c = find("decimal");
	p := settle(c);
	return p.prefix + write(name, v, 0) + p.suffix;
}

# whether what c extends comes round to c: each style in such a circle
# extends decimal instead, those that lead to it extend it still
# (§3.1.7; system-extends-invalid)
circular(c: ref Cs): int
{
	seen: list of string;
	for(x := c; x != nil && x.system == Extends && !member(x.name, seen); ) {
		seen = x.name :: seen;
		x = find(x.base);
		if(x != nil && x.name == c.name)
			return 1;
	}
	return 0;
}

# c with what it extends filled in
settle(c: ref Cs): ref Cs
{
	if(c.system != Extends)
		return c;
	r := ref *c;
	x := c;
	while(x.system == Extends) {
		b := find(x.base);
		if(b == nil || circular(x))
			b = find("decimal");
		x = b;
		take := x.set | (Sneg|Sprefix|Ssuffix|Srange|Spad|Sfallback);
		if(x.system == Extends)
			take = x.set;
		take &= ~r.set;
		if(take & Sneg)
			(r.neg0, r.neg1) = (x.neg0, x.neg1);
		if(take & Sprefix)
			r.prefix = x.prefix;
		if(take & Ssuffix)
			r.suffix = x.suffix;
		if(take & Srange)
			r.range = x.range;
		if(take & Spad)
			(r.padn, r.pads) = (x.padn, x.pads);
		if(take & Sfallback)
			r.fallback = x.fallback;
		r.set |= take;
	}
	(r.system, r.first, r.syms, r.weights) = (x.system, x.first, x.syms, x.weights);
	return r;
}

write(name: string, v, depth: int): string
{
	if(name == "none")
		return "";
	c := find(name);
	if(c == nil)
		return string v;
	c = settle(c);
	(s, ok) := (string nil, 0);
	if(inrange(c, v))
		(s, ok) = digitsof(c, v);
	if(ok)
		return s;
	if(depth > 8 || c.name == "decimal")
		return string v;
	return write(c.fallback, v, depth + 1);
}

inrange(c: ref Cs, v: int): int
{
	l := c.range;
	if(l == nil)
		case c.system {
		Alphabetic or Symbolic =>
			return v >= 1;
		Additive =>
			return v >= 0;
		* =>
			return 1;
		}
	for(; l != nil; l = tl l)
		if(v >= (hd l).t0 && v <= (hd l).t1)
			return 1;
	return 0;
}

digitsof(c: ref Cs, v: int): (string, int)
{
	n := len c.syms;
	neg := 0;
	u := big v;
	case c.system {
	Cyclic =>
		k := (v - 1) % n;
		if(v == Lowest)
			k = int ((big v - big 1) % big n);
		if(k < 0)
			k += n;
		return (padded(c, c.syms[k], 0), 1);
	Fixed =>
		k := big v - big c.first;
		if(k < big 0 || k >= big n)
			return (nil, 0);
		return (padded(c, c.syms[int k], 0), 1);
	}
	if(v < 0) {
		neg = 1;
		u = -u;
	}
	s := "";
	case c.system {
	Numeric =>
		if(u == big 0)
			s = c.syms[0];
		for(; u > big 0; u /= big n)
			s = c.syms[int (u % big n)] + s;
	Alphabetic =>
		if(u == big 0)
			return (nil, 0);
		while(u > big 0) {
			u--;
			s = c.syms[int (u % big n)] + s;
			u /= big n;
		}
	Symbolic =>
		if(u == big 0)
			return (nil, 0);
		m := (u + big n - big 1) / big n;
		sy := c.syms[int ((u - big 1) % big n)];
		if(m * big len sy > big Longest)
			return (nil, 0);
		for(; m > big 0; m--)
			s += sy;
	Additive =>
		for(i := 0; i < n; i++) {
			w := big c.weights[i];
			if(w == big 0) {
				if(u == big 0 && s == "")
					s = c.syms[i];
				continue;
			}
			m := u / w;
			if(m * big len c.syms[i] > big Longest)
				return (nil, 0);
			u -= m * w;
			for(; m > big 0; m--)
				s += c.syms[i];
		}
		if(u != big 0 || s == "" && v == 0)
			return (nil, 0);
	Chinese =>
		if(u == big 0) {
			s = c.syms[0];
			break;
		}
		s = grouped(c, u);
	Ethiopic =>
		s = ethiopic(int u);
	}
	return (padded(c, s, neg), 1);
}

# s's characters, a base and the marks on it one (descriptor-pad)
graphemes(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(i == 0 || !(c >= 16r300 && c <= 16r36F || c >= 16r1AB0 && c <= 16r1AFF || c >= 16r1DC0 && c <= 16r1DFF ||
		   c >= 16r20D0 && c <= 16r20FF || c >= 16rFE00 && c <= 16rFE0F || c >= 16rFE20 && c <= 16rFE2F || c == 16r200D))
			n++;
	}
	return n;
}

padded(c: ref Cs, s: string, neg: int): string
{
	n := c.padn - graphemes(s);
	if(neg)
		n -= graphemes(c.neg0) + graphemes(c.neg1);
	if(n > 0 && n * len c.pads <= Longest) {
		p := "";
		for(; n > 0; n--)
			p += c.pads;
		s = p + s;
	}
	if(neg)
		return c.neg0 + s + c.neg1;
	return s;
}

# Chinese and Korean, four digits at a time, each four but the last
# marked (§7.1): the digits are the first ten symbols, then ten, a
# hundred and a thousand, then ten thousand and a hundred million.  The
# informal styles leave out the one of a ten; Chinese has a zero for
# those between, Korean a space after each four.
grouped(c: ref Cs, u: big): string
{
	s := "";
	zero := 0;
	informal := c.first & 1;
	korean := c.first & 2;
	pw := big 100000000;
	for(g := 2; g >= 0; g--) {
		x := int (u / pw % big 10000);
		pw /= big 10000;
		if(x == 0) {
			zero = s != "";
			continue;
		}
		if(korean && s != "")
			s += " ";
		w := 1000;
		for(p := 3; p >= 0; p--) {
			d := x / w % 10;
			w /= 10;
			if(d == 0) {
				zero = s != "";
				continue;
			}
			if(zero && !korean)
				s += c.syms[0];
			zero = 0;
			if(!(informal && d == 1 && (!korean && p == 1 && x < 20 || korean && (p > 0 || g > 0 && x == 1))))
				s += c.syms[d];
			if(p > 0)
				s += c.syms[9 + p];
		}
		zero = 0;
		if(g > 0)
			s += c.syms[12 + g];
	}
	return s;
}

# pairs of digits, hundreds and ten thousands marked by turns (§7.2)
ethiopic(v: int): string
{
	if(v == 1)
		return "፩";
	s := "";
	for(k := 0; v > 0; k++) {
		g := v % 100;
		v /= 100;
		t := "";
		if(g != 0 && !(g == 1 && (v == 0 || k & 1))) {
			c := "";
			if(g >= 10)
				c[len c] = 16r1372 + g/10 - 1;
			if(g % 10 != 0)
				c[len c] = 16r1369 + g%10 - 1;
			t = c;
		}
		if(k & 1) {
			if(g != 0)
				t += "፻";
		} else if(k > 0)
			t += "፼";
		s = t + s;
	}
	return s;
}

# ---- @counter-style (§3) ----

define(prelude, blk: array of ref Tok): int
{
	p := solid(prelude);
	if(len p != 1 || p[0].kind != Css->Kident)
		return 0;
	(name, sc) := unscoped(p[0].s);
	case lower(name) {
	"none" or "decimal" or "disc" or "square" or "circle" or "disclosure-open" or "disclosure-closed" or
	"initial" or "inherit" or "unset" or "revert" or "revert-layer" or "default" =>
		return 0;
	}
	if(given(lower(name)))
		name = lower(name);	# (a predefined name is so in any case)
	if(sc != "") {
		for(i := 1; i < len sc && sc[i] != 1; i++)
			;
		name += sc[0:i];
	}
	c := new(name, Symbolic, nil);
	hassyms := 0;
	adds: array of string;
	weights: array of int;
	for(l := declarations(blk); l != nil; l = tl l) {
		(d, x) := hd l;
		if(len x == 0)
			continue;
		case d {
		"system" =>
			(ok, sy, first, base) := system(x);
			if(ok)
				(c.system, c.first, c.base) = (sy, first, base);
		"symbols" =>
			a := array[len x] of string;
			for(i := 0; i < len x; i++) {
				ok: int;
				(ok, a[i]) = symbol(x[i]);
				if(!ok)
					break;
			}
			if(i == len x) {
				c.syms = a;
				hassyms = 1;
			}
		"additive-symbols" =>
			(a, w) := weighted(x);
			if(a != nil)
				(adds, weights) = (a, w);
		"negative" =>
			if(len x > 2)
				break;
			(ok, a) := symbol(x[0]);
			b := "";
			if(ok && len x == 2)
				(ok, b) = symbol(x[1]);
			if(ok) {
				(c.neg0, c.neg1) = (a, b);
				c.set |= Sneg;
			}
		"prefix" or "suffix" =>
			(ok, a) := symbol(x[0]);
			if(!ok || len x != 1)
				break;
			if(d == "prefix") {
				c.prefix = a;
				c.set |= Sprefix;
			} else {
				c.suffix = a;
				c.set |= Ssuffix;
			}
		"range" =>
			(ok, r) := ranges(x);
			if(ok) {
				c.range = r;
				c.set |= Srange;
			}
		"pad" =>
			if(len x != 2)
				break;
			(n, y) := (x[0], x[1]);
			if(!whole(n))
				(n, y) = (y, n);
			(ok, a) := symbol(y);
			if(ok && whole(n) && n.n >= 0.0) {
				(c.padn, c.pads) = (int n.n, a);
				c.set |= Spad;
			}
		"fallback" =>
			if(len x == 1 && x[0].kind == Css->Kident && lower(x[0].s) != "none") {
				c.fallback = canon(x[0].s) + sc;
				c.set |= Sfallback;
			}
		}
	}
	case c.system {
	Cyclic or Symbolic or Fixed =>
		if(len c.syms < 1)
			return 0;
	Alphabetic or Numeric =>
		if(len c.syms < 2)
			return 0;
	Additive =>
		if(adds == nil)
			return 0;
		(c.syms, c.weights) = (adds, weights);
	Extends =>
		if(hassyms || adds != nil)
			return 0;
		c.base += sc;
	}
	if(page == nil)
		page = array[Nhash] of list of ref Cs;
	h := hash(name);
	page[h] = c :: page[h];	# the last defined is found first
	return 1;
}

# without white space
solid(v: array of ref Tok): array of ref Tok
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			n++;
	r := array[n] of ref Tok;
	n = 0;
	for(i = 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			r[n++] = v[i];
	return r;
}

# a block's descriptors in order, each name lower case with its value
declarations(blk: array of ref Tok): list of (string, array of ref Tok)
{
	r: list of (string, array of ref Tok);
	v := solid(blk);
	for(i := 0; i < len v; i++) {
		for(e := i; e < len v && v[e].kind != Css->Ksemicolon; e++)
			;
		if(e - i >= 2 && v[i].kind == Css->Kident && v[i+1].kind == Css->Kcolon)
			r = (lower(v[i].s), v[i+2:e]) :: r;
		i = e;
	}
	f: list of (string, array of ref Tok);
	for(; r != nil; r = tl r)
		f = hd r :: f;
	return f;
}

whole(t: ref Tok): int
{
	return t.kind == Css->Knumber && t.flag & 1;
}

symbol(t: ref Tok): (int, string)
{
	if(t.kind == Css->Kstring)
		return (1, t.s);
	if(t.kind == Css->Kident)
		case lower(t.s) {
		"initial" or "inherit" or "unset" or "revert" or "revert-layer" or "default" =>
			return (0, nil);
		* =>
			return (1, t.s);
		}
	return (0, nil);
}

system(x: array of ref Tok): (int, int, int, string)
{
	if(x[0].kind != Css->Kident || len x > 2)
		return (0, 0, 0, nil);
	s := -1;
	case lower(x[0].s) {
	"cyclic" =>	s = Cyclic;
	"numeric" =>	s = Numeric;
	"alphabetic" =>	s = Alphabetic;
	"symbolic" =>	s = Symbolic;
	"additive" =>	s = Additive;
	"fixed" =>
		if(len x == 1)
			return (1, Fixed, 1, nil);
		return (whole(x[1]), Fixed, int x[1].n, nil);
	"extends" =>
		if(len x != 2 || x[1].kind != Css->Kident || lower(x[1].s) == "none")
			return (0, 0, 0, nil);
		return (1, Extends, 1, canon(x[1].s));
	}
	return (s >= 0 && len x == 1, s, 1, nil);
}

ranges(x: array of ref Tok): (int, list of (int, int))
{
	if(len x == 1 && x[0].kind == Css->Kident && lower(x[0].s) == "auto")
		return (1, nil);
	r: list of (int, int);
	for(i := 0; i < len x; i += 3) {
		if(i + 1 >= len x || i + 2 < len x && x[i+2].kind != Css->Kcomma || i + 3 == len x)
			return (0, nil);
		e := array[2] of int;
		for(k := 0; k < 2; k++) {
			t := x[i+k];
			if(t.kind == Css->Kident && lower(t.s) == "infinite") {
				e[k] = Lowest;
				if(k)
					e[k] = Highest;
			} else if(whole(t))
				e[k] = bounded(t.n);
			else
				return (0, nil);
		}
		if(e[0] > e[1])
			return (0, nil);
		r = (e[0], e[1]) :: r;
	}
	return (1, r);
}

bounded(r: real): int
{
	if(r > 2147483647.0)
		return Highest;
	if(r < -2147483648.0)
		return Lowest;
	return int r;
}

weighted(x: array of ref Tok): (array of string, array of int)
{
	n := (len x + 1) / 3;
	if(len x != 3*n - 1)
		return (nil, nil);
	a := array[n] of string;
	w := array[n] of int;
	for(i := 0; i < n; i++) {
		(t, y) := (x[3*i], x[3*i+1]);
		if(!whole(t))
			(t, y) = (y, t);
		ok: int;
		(ok, a[i]) = symbol(y);
		if(!ok || !whole(t) || t.n < 0.0 || i < n - 1 && x[3*i+2].kind != Css->Kcomma)
			return (nil, nil);
		w[i] = bounded(t.n);
		if(i > 0 && w[i] >= w[i-1])
			return (nil, nil);
	}
	return (a, w);
}

# ---- symbols() (§5) ----

symbols(args: array of ref Tok): string
{
	x := solid(args);
	i := 0;
	ty := "symbolic";
	if(len x > 0 && x[0].kind == Css->Kident) {
		ty = lower(x[0].s);
		i = 1;
	}
	n := len x - i;
	case ty {
	"cyclic" or "symbolic" or "fixed" =>
		if(n < 1)
			return nil;
	"numeric" or "alphabetic" =>
		if(n < 2)
			return nil;
	* =>
		return nil;
	}
	s := "symbols(";
	if(ty != "symbolic")
		s += ty + " ";
	for(k := i; k < len x; k++) {
		if(x[k].kind != Css->Kstring)
			return nil;
		if(k > i)
			s += " ";
		s += "\"";
		for(j := 0; j < len x[k].s; j++) {
			if(x[k].s[j] == '"' || x[k].s[j] == '\\')
				s += "\\";
			s[len s] = x[k].s[j];
		}
		s += "\"";
	}
	return s + ")";
}

anonymous(name: string): ref Cs
{
	i := len "symbols(";
	b := i;
	while(i < len name && name[i] != ' ' && name[i] != '"')
		i++;
	sys_ := Symbolic;
	case name[b:i] {
	"cyclic" =>	sys_ = Cyclic;
	"fixed" =>	sys_ = Fixed;
	"numeric" =>	sys_ = Numeric;
	"alphabetic" =>	sys_ = Alphabetic;
	}
	l: list of string;
	while(i < len name) {
		if(name[i++] != '"')
			continue;
		s := "";
		for(; i < len name && name[i] != '"'; i++) {
			if(name[i] == '\\')
				i++;
			s[len s] = name[i];
		}
		i++;
		l = s :: l;
	}
	if(l == nil)
		return nil;
	a := array[len l] of string;
	for(k := len a - 1; k >= 0; k--) {
		a[k] = hd l;
		l = tl l;
	}
	c := new(name, sys_, a);
	c.suffix = " ";
	return c;
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}
