implement Hyphen;

#
# Liang's hyphenation (Word Hy-phen-a-tion by Com-put-er, 1983), as TeX
# and Android do it, over lib/web/hyphen's patterns.  A pattern is
# letters with digits between them; where a word (with a dot at each
# end) holds the letters, the digits are laid over the places between,
# the greatest kept, and an odd one is a place a break may come.  The
# exceptions file gives some words their hyphens outright.
#

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "web/hyphen.m";

MINWORD: con 5;	# letters a word needs to be hyphenated (Blink's)
NBUCKET: con 8192;	# the cache's
NCACHE: con 4096;
NPAT: con 32768;	# the patterns'
DOT: con 1;	# a word's end, among the letters' numbers

# a language's patterns: from FILE.pat (and the exceptions of FILE.hyp,
# if there is one), with the letters they are written in and the least
# letters before a break and after it (their hyphenmins, which Chromium
# keeps: "classes" overflows an English column, never class-es)
Lang: adt {
	file:	string;
	minl, minr:	int;
	loaded:	int;	# 0 not yet, 1 read, -1 cannot be
	# the patterns, in one array of bytes (each a string, an array and a
	# list cell, German's took 50 MB): where the next that hashes alike
	# is (three bytes, 0 for none), how many letters, their numbers, and
	# the digits before, between and after them; heads has each hash's first
	pats:	array of byte;
	heads:	array of int;
	maxpat:	int;
	letters:	array of byte;	# by character below 16r180: its number where a pattern has it, from DOT+1
	exceptions:	list of (string, array of byte);
	cache:	array of list of (string, array of byte);
	ncached:	int;
};

langs: array of ref Lang;	# English's, German's: made at the first use

# the patterns for a language tag, its primary subtag in any case: en
# (American English's), de (German's, the reformed spelling of 1996)
langof(lang: string): ref Lang
{
	if(len lang < 2 || len lang > 2 && lang[2] != '-' && lang[2] != '_')
		return nil;
	if(langs == nil)
		langs = array[] of {
			ref Lang("en-us", 2, 3, 0, nil, nil, 0, nil, nil, nil, 0),
			ref Lang("de-1996", 2, 2, 0, nil, nil, 0, nil, nil, nil, 0),
		};
	p := lower(lang[0]) * 256 + lower(lang[1]);
	L: ref Lang;
	case p {
	'e' * 256 + 'n' =>	L = langs[0];
	'd' * 256 + 'e' =>	L = langs[1];
	* =>	return nil;
	}
	if(loadpats(L) <= 0)
		return nil;
	return L;
}

known(lang: string): int
{
	return langof(lang) != nil;
}

lower(c: int): int
{
	if(c >= 'A' && c <= 'Z' || c >= 16rC0 && c <= 16rDE && c != 16rD7)
		return c + 16r20;
	return c;
}

loadpats(L: ref Lang): int
{
	if(L.loaded != 0)
		return L.loaded;
	L.loaded = -1;
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return L.loaded;
	b := bufio->open(DIR + L.file + ".pat", Bufio->OREAD);
	if(b == nil)
		return L.loaded;
	pats := array[65536] of byte;
	heads := array[NPAT] of {* => 0};
	letters := array[16r180] of {* => byte 0};
	nlet := DOT;
	o := 1;
	while((line := b.gets('\n')) != nil) {
		n := 0;
		for(i := 0; i < len line; i++)
			if(!(line[i] >= '0' && line[i] <= '9') && line[i] > ' ')
				n++;
		if(n == 0 || n > 255)
			continue;
		if(o + 2*n + 5 > len pats) {
			np := array[2 * len pats + 2*n + 5] of byte;
			np[0:] = pats[0:o];
			pats = np;
		}
		k := o + 4;	# its next letter's place
		g := k + n;	# and its next digit's
		pats[g] = byte 0;
		h := 0;
		for(i = 0; i < len line; i++) {
			c := line[i];
			if(c >= '0' && c <= '9')
				pats[g] = byte (c - '0');
			else if(c > ' ') {
				v := DOT;
				if(c != '.') {
					if(c >= len letters)
						break;	# (a letter no word is looked up with)
					if(letters[c] == byte 0) {
						if(nlet == 255)
							break;
						letters[c] = byte ++nlet;
					}
					v = int letters[c];
				}
				pats[k++] = byte v;
				pats[++g] = byte 0;
				h = hashon(h, v);
			}
		}
		if(k != o + 4 + n)
			continue;
		h %= NPAT;
		(pats[o], pats[o+1], pats[o+2], pats[o+3]) = (byte (heads[h] >> 16), byte (heads[h] >> 8), byte heads[h], byte n);
		heads[h] = o;
		o += 2*n + 5;
		if(n > L.maxpat)
			L.maxpat = n;
	}
	L.pats = array[o] of byte;
	L.pats[0:] = pats[0:o];
	(L.heads, L.letters) = (heads, letters);
	b = bufio->open(DIR + L.file + ".hyp", Bufio->OREAD);
	if(b != nil)
		while((hl := b.gets('\n')) != nil) {
			w := "";
			brk := array[len hl] of {* => byte 0};
			for(i := 0; i < len hl; i++) {
				c := hl[i];
				if(c == '-')
					brk[len w] = byte 1;
				else if(c != '\n' && c != '\r' && c != ' ')
					w[len w] = c;
			}
			if(w != "")
				L.exceptions = (w, brk[0:len w]) :: L.exceptions;
		}
	L.cache = array[NBUCKET] of list of (string, array of byte);
	L.loaded = 1;
	return L.loaded;
}

# whether c is a letter of L's patterns, in either case
haslet(L: ref Lang, c: int): int
{
	c = lower(c);
	return c >= 0 && c < len L.letters && L.letters[c] != byte 0;
}

hash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h * 31 + s[i]) & 16r7FFFFFFF;
	return h % NBUCKET;
}

# the hash of a pattern a letter longer
hashon(h, v: int): int
{
	return (h * 31 + v) & 16r7FFFFFFF;
}

points(w: string, lang: string): array of byte
{
	return pointslim(w, lang, 0, 0, 0);
}

pointslim(w: string, lang: string, minword, minl, minr: int): array of byte
{
	if(minword <= 0)
		minword = MINWORD;
	L := langof(lang);
	if(L == nil || len w < minword)
		return nil;
	if(minl <= 0)
		minl = L.minl;
	if(minr <= 0)
		minr = L.minr;
	brk := points0(L, w);
	if(brk == nil)
		return nil;
	r := array[len brk] of {* => byte 0};
	any := 0;
	for(i := minl; i <= len brk - minr; i++)
		if(int brk[i]) {
			r[i] = byte 1;
			any = 1;
		}
	if(!any)
		return nil;
	return r;
}

# every place the patterns allow in w, whatever the limits
points0(L: ref Lang, w: string): array of byte
{
	lw := "";
	for(i := 0; i < len w; i++) {
		if(!haslet(L, w[i]))
			return nil;	# only the letters the patterns are written in
		lw[i] = lower(w[i]);
	}
	h := hash(lw);
	for(cl := L.cache[h]; cl != nil; cl = tl cl)
		if((hd cl).t0 == lw)
			return (hd cl).t1;
	brk := liang(L, lw);
	if(L.ncached >= NCACHE) {
		L.cache = array[NBUCKET] of list of (string, array of byte);
		L.ncached = 0;
	}
	L.cache[h] = (lw, brk) :: L.cache[h];
	L.ncached++;
	return brk;
}

liang(L: ref Lang, w: string): array of byte
{
	n := len w;
	brk := array[n] of {* => byte 0};
	for(el := L.exceptions; el != nil; el = tl el)
		if((hd el).t0 == w) {
			e := (hd el).t1;
			for(i := 1; i < n; i++)
				brk[i] = e[i];
			return brk;
		}
	d := array[n + 2] of byte;	# the letters' numbers, a dot at each end
	d[0] = d[n+1] = byte DOT;
	for(i := 0; i < n; i++)
		d[i+1] = L.letters[w[i]];
	v := array[len d + 1] of {* => byte 0};
	p := L.pats;
	for(i = 0; i < len d; i++) {
		h := 0;
		for(m := 1; m <= L.maxpat && i + m <= len d; m++) {
			h = hashon(h, int d[i+m-1]);
			for(o := L.heads[h % NPAT]; o != 0; o = int p[o] << 16 | int p[o+1] << 8 | int p[o+2]) {
				if(int p[o+3] != m)
					continue;
				for(k := 0; k < m && p[o+4+k] == d[i+k]; k++)
					;
				if(k < m)
					continue;
				o += 4 + m;
				for(k = 0; k <= m; k++)
					if(p[o+k] > v[i+k])
						v[i+k] = p[o+k];
				break;
			}
		}
	}
	# v[k] is the place before d[k]: before w[m] is v[m+1]
	for(i = 1; i < n; i++)
		if(int v[i+1] & 1)
			brk[i] = byte 1;
	return brk;
}

isletter(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z';
}

hyphenate(s: string, lang: string): string
{
	return hyphenatelim(s, lang, 0, 0, 0);
}

hyphenatelim(s: string, lang: string, minword, minl, minr: int): string
{
	L := langof(lang);
	if(L == nil)
		return s;
	out := "";
	changed := 0;
	i := 0;
	while(i < len s) {
		if(!haslet(L, s[i])) {
			out[len out] = s[i++];
			continue;
		}
		j := i;
		while(j < len s && haslet(L, s[j]))
			j++;
		w := s[i:j];
		# a word of the patterns' letters alone: not one joined to
		# digits or other letters (an accented one the patterns do
		# not have), nor one with its own soft hyphens; nor a
		# capitalized one, but in German, whose nouns all are
		alone := (i == 0 || !wordchar(s[i-1])) && (j == len s || !wordchar(s[j]));
		brk: array of byte;
		if(alone && (lower(w[0]) == w[0] || L == langs[1]))
			brk = pointslim(w, lang, minword, minl, minr);
		for(k := 0; k < len w; k++) {
			if(brk != nil && int brk[k]) {
				out[len out] = 16rAD;
				changed = 1;
			}
			out[len out] = w[k];
		}
		i = j;
	}
	if(!changed)
		return s;
	return out;
}

# what a word goes on through: a letter of any script, a digit, a soft
# hyphen, a joiner
wordchar(c: int): int
{
	return isletter(c) || c >= '0' && c <= '9' || c == 16rAD || c == 16r200D || c >= 16rC0 && c != 16rD7 && c != 16rF7 && c < 16r2000;
}
