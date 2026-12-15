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
NBUCKET: con 8192;
NCACHE: con 4096;

Pat: adt {
	key:	string;
	digits:	array of byte;	# len key + 1
};

# a language's patterns: from FILE.pat (and the exceptions of FILE.hyp,
# if there is one), with the letters they are written in and the least
# letters before a break and after it (their hyphenmins, which Chromium
# keeps: "classes" overflows an English column, never class-es)
Lang: adt {
	file:	string;
	minl, minr:	int;
	loaded:	int;	# 0 not yet, 1 read, -1 cannot be
	pats:	array of list of ref Pat;
	maxpat:	int;
	letters:	array of byte;	# by character below 16r180: 1 where a pattern has it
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
			ref Lang("en-us", 2, 3, 0, nil, 0, nil, nil, nil, 0),
			ref Lang("de-1996", 2, 2, 0, nil, 0, nil, nil, nil, 0),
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
	L.pats = array[NBUCKET] of list of ref Pat;
	L.letters = array[16r180] of {* => byte 0};
	while((line := b.gets('\n')) != nil) {
		key := "";
		digits := array[len line + 1] of {* => byte 0};
		n := 0;
		for(i := 0; i < len line; i++) {
			c := line[i];
			if(c >= '0' && c <= '9')
				digits[n] = byte (c - '0');
			else if(c == '\n' || c == '\r' || c == ' ')
				;
			else {
				key[n++] = c;
				if(c != '.' && c < len L.letters)
					L.letters[c] = byte 1;
			}
		}
		if(n == 0)
			continue;
		p := ref Pat(key, digits[0:n+1]);
		h := hash(key);
		L.pats[h] = p :: L.pats[h];
		if(n > L.maxpat)
			L.maxpat = n;
	}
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
	return c >= 0 && c < len L.letters && int L.letters[c];
}

hash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h * 31 + s[i]) & 16r7FFFFFFF;
	return h % NBUCKET;
}

lookup(L: ref Lang, s: string): array of byte
{
	for(l := L.pats[hash(s)]; l != nil; l = tl l)
		if((hd l).key == s)
			return (hd l).digits;
	return nil;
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
	d := "." + w + ".";
	v := array[len d + 1] of {* => byte 0};
	for(i := 0; i < len d; i++)
		for(j := i + 1; j <= len d && j - i <= L.maxpat; j++) {
			p := lookup(L, d[i:j]);
			if(p == nil)
				continue;
			for(k := 0; k < len p; k++)
				if(p[k] > v[i+k])
					v[i+k] = p[k];
		}
	# v[k] is the place before d[k]: before w[m] is v[m+1]
	for(m := 1; m < n; m++)
		if(int v[m+1] & 1)
			brk[m] = byte 1;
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
