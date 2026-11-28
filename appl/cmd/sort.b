implement Sort;

#
# sort lines, by keys as Plan 9's sort(1) takes them; stable
#

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "draw.m";
include "string.m";
	str: String;

Sort: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

# key and global flags
Fb, Fd, Ff, Fi, Fn, Fg, FM, Fr, Fw: con 1<<iota;

Pos: adt {
	field:	int;	# from 0
	char:	int;	# from 0; for an end, -1 is the end of the field
};

Key: adt {
	start:	Pos;
	end:	Pos;	# field -1: to the end of the line
	flags:	int;
	bflags:	int;	# -b for the start and the end, apart
};

Rec: adt {
	line:	string;	# without its newline
	keys:	array of string;
	nums:	array of real;
};

stderr: ref Sys->FD;
keys: list of ref Key;	# in order
nkeys := 0;
keyf: array of int;	# each key's flags, as it compares
gflags := 0;
tab := -1;	# field separator, -1 for blanks
uflag := 0;
cflag := 0;

Usage: con "usage: sort [-cmubdfinrgMw] [-t c] [-k pos1[,pos2]] ... [+pos1 [-pos2]] ... [-o file] [file ...]\n";

usage()
{
	sys->fprint(stderr, "%s", Usage);
	raise "fail:usage";
}

fatal(s: string)
{
	sys->fprint(stderr, "sort: %s\n", s);
	raise "fail:"+s;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		fatal(sys->sprint("cannot load %s: %r", Bufio->PATH));
	str = load String String->PATH;
	if(str == nil)
		fatal(sys->sprint("cannot load %s: %r", String->PATH));

	outfile := "";
	files: list of string;
	if(args != nil)
		args = tl args;
	rkeys: list of ref Key;
	oldkey: ref Key;	# +pos1 waiting for its -pos2
	for(; args != nil; args = tl args){
		a := hd args;
		if(a == "--"){
			for(args = tl args; args != nil; args = tl args)
				files = hd args :: files;
			break;
		}
		if(len a > 1 && a[0] == '+' && isdigit(a[1])){
			oldkey = ref Key(oldpos(a[1:], 0), Pos(-1, 0), 0, 0);
			(oldkey.flags, oldkey.bflags) = keyflags(a[1:], 1);
			rkeys = oldkey :: rkeys;
			continue;
		}
		if(len a > 1 && a[0] == '-' && isdigit(a[1])){
			if(oldkey == nil)
				usage();
			oldkey.end = oldpos(a[1:], 1);
			(f, b) := keyflags(a[1:], 2);
			oldkey.flags |= f;
			oldkey.bflags |= b;
			oldkey = nil;
			continue;
		}
		oldkey = nil;
		if(len a < 2 || a[0] != '-'){
			files = a :: files;
			continue;
		}
		for(i := 1; i < len a; i++){
			c := a[i];
			case c {
			'c' =>	cflag = 1;
			'm' =>	;	# the inputs are sorted again: the same lines
			'u' =>	uflag = 1;
			'b' =>	gflags |= Fb;
			'd' =>	gflags |= Fd;
			'f' =>	gflags |= Ff;
			'i' =>	gflags |= Fi;
			'n' =>	gflags |= Fn;
			'g' =>	gflags |= Fg;
			'M' =>	gflags |= FM;
			'r' =>	gflags |= Fr;
			'w' =>	gflags |= Fw;
			't' or 'k' or 'o' or 'T' =>
				v: string;
				if(i+1 < len a)
					v = a[i+1:];
				else if((args = tl args) != nil)
					v = hd args;
				else
					usage();
				i = len a;
				case c {
				't' =>
					if(len v != 1)
						fatal("field separator must be one character: "+v);
					tab = v[0];
				'k' =>
					rkeys = newkey(v) :: rkeys;
				'o' =>
					outfile = v;
				'T' =>
					;	# no temporary files
				}
			* =>
				usage();
			}
		}
	}
	for(; rkeys != nil; rkeys = tl rkeys){
		keys = hd rkeys :: keys;
		nkeys++;
	}
	if(nkeys == 0)
		keyf = array[] of {gflags & ~Fb};
	else{
		keyf = array[nkeys] of int;
		i := 0;
		for(l := keys; l != nil; l = tl l)
			(keyf[i++], nil) = kflags(hd l);
	}
	if(files == nil)
		files = "-" :: nil;
	else
		files = rev(files);

	# read every file whole, before an -o file is made
	a := array[1000] of ref Rec;
	n := 0;
	for(; files != nil; files = tl files){
		f := hd files;
		b: ref Iobuf;
		if(f == "-")
			b = bufio->fopen(sys->fildes(0), Bufio->OREAD);
		else
			b = bufio->open(f, Bufio->OREAD);
		if(b == nil)
			fatal(sys->sprint("cannot open %s: %r", f));
		while((s := b.gets('\n')) != nil){
			if(s[len s - 1] == '\n')
				s = s[0:len s - 1];
			if(n >= len a){
				b2 := array[2*len a] of ref Rec;
				b2[0:] = a;
				a = b2;
			}
			a[n++] = mkrec(s);
		}
	}
	a = a[0:n];

	if(cflag){
		for(i := 1; i < n; i++){
			c := cmp(a[i-1], a[i]);
			if(c > 0 || (uflag && c == 0))
				fatal(sys->sprint("disorder: %s", a[i].line));
		}
		return;
	}

	mergesort(a, array[n] of ref Rec);

	out := sys->fildes(1);
	if(outfile != nil){
		out = sys->create(outfile, Sys->OWRITE, 8r666);
		if(out == nil)
			fatal(sys->sprint("cannot create %s: %r", outfile));
	}
	ob := bufio->fopen(out, Bufio->OWRITE);
	for(i := 0; i < n; i++){
		if(uflag && i > 0 && cmp(a[i-1], a[i]) == 0)
			continue;
		ob.puts(a[i].line);
		ob.putc('\n');
	}
	if(ob.flush() < 0)
		fatal(sys->sprint("write error: %r"));
}

# -k f[.c][flags][,f[.c][flags]]
newkey(s: string): ref Key
{
	k := ref Key(Pos(0, 0), Pos(-1, 0), 0, 0);
	(f, c, r) := posnum(s);
	if(f < 1 || c < 0)
		fatal("bad key position: "+s);
	if(c == 0)
		c = 1;
	k.start = Pos(f-1, c-1);
	(fl, b, r2) := flagchars(r, 1);
	(k.flags, k.bflags, r) = (fl, b, r2);
	if(r != nil){
		if(r[0] != ',')
			fatal("bad key: "+s);
		(f, c, r) = posnum(r[1:]);
		if(f < 1 || c < 0)
			fatal("bad key position: "+s);
		# a char of 0, or none, is the end of the field
		k.end = Pos(f-1, c-1);
		(fl, b, r) = flagchars(r, 2);
		k.flags |= fl;
		k.bflags |= b;
		if(r != nil)
			fatal("bad key: "+s);
	}
	return k;
}

# the old form's f[.c], from 0; an end's char of 0 is the start of field f
oldpos(s: string, end: int): Pos
{
	(f, c, nil) := posnum(s);
	if(f < 0 || c < 0)
		fatal("bad key position: "+s);
	if(!end)
		return Pos(f, c);
	if(c == 0)
		return Pos(f-1, -1);	# the end of the field before
	return Pos(f, c-1);	# up to the character before c
}

keyflags(s: string, which: int): (int, int)
{
	(nil, nil, r) := posnum(s);
	(f, b, rest) := flagchars(r, which);
	if(rest != nil)
		fatal("bad key: "+s);
	return (f, b);
}

posnum(s: string): (int, int, string)
{
	f, c: int;
	(f, s) = number(s);
	c = 0;
	if(s != nil && s[0] == '.'){
		(c, s) = number(s[1:]);
		if(c < 0)
			return (f, -1, s);
	}
	return (f, c, s);
}

number(s: string): (int, string)
{
	if(s == nil || !isdigit(s[0]))
		return (-1, s);
	n := 0;
	for(i := 0; i < len s && isdigit(s[i]); i++){
		n = 10*n + s[i]-'0';
		if(n > 1000000)
			fatal("key position too large");
	}
	return (n, s[i:]);
}

# key flags; b applies to the start (1) or the end (2) of the key
flagchars(s: string, which: int): (int, int, string)
{
	f := 0;
	b := 0;
	for(i := 0; i < len s; i++)
		case s[i] {
		'b' =>	b |= which;
		'd' =>	f |= Fd;
		'f' =>	f |= Ff;
		'i' =>	f |= Fi;
		'n' =>	f |= Fn;
		'g' =>	f |= Fg;
		'M' =>	f |= FM;
		'r' =>	f |= Fr;
		'w' =>	f |= Fw;
		* =>
			return (f, b, s[i:]);
		}
	return (f, b, nil);
}

isdigit(c: int): int
{
	return c >= '0' && c <= '9';
}

isblank(c: int): int
{
	return c == ' ' || c == '\t';
}

# the flags a key compares by: its own, or with none the global ones
kflags(k: ref Key): (int, int)
{
	if(k.flags == 0 && k.bflags == 0){
		b := 0;
		if(gflags & Fb)
			b = 3;
		return (gflags & ~Fb, b);
	}
	return (k.flags, k.bflags);
}

mkrec(s: string): ref Rec
{
	r := ref Rec(s, nil, nil);
	if(nkeys == 0){
		t := s;
		if(gflags & Fb)
			t = t[skipblanks(t, 0, len t):];
		r.keys = array[] of {transform(t, keyf[0])};
		r.nums = array[] of {numof(t, keyf[0])};
		return r;
	}
	r.keys = array[nkeys] of string;
	r.nums = array[nkeys] of real;
	i := 0;
	for(l := keys; l != nil; l = tl l){
		k := hd l;
		(f, b) := kflags(k);
		t := keytext(s, k, b);
		r.keys[i] = transform(t, f);
		r.nums[i] = numof(t, f);
		i++;
	}
	return r;
}

# where field f starts: blanks begin a field when there is no -t
fieldstart(s: string, f: int): int
{
	i := 0;
	for(; f > 0; f--){
		if(i >= len s)
			return len s;
		if(tab >= 0){
			while(i < len s && s[i] != tab)
				i++;
			if(i < len s)
				i++;
		}else{
			while(i < len s && isblank(s[i]))
				i++;
			while(i < len s && !isblank(s[i]))
				i++;
		}
	}
	return i;
}

fieldend(s: string, i: int): int
{
	if(tab >= 0){
		while(i < len s && s[i] != tab)
			i++;
	}else{
		while(i < len s && isblank(s[i]))
			i++;
		while(i < len s && !isblank(s[i]))
			i++;
	}
	return i;
}

skipblanks(s: string, i, e: int): int
{
	while(i < e && isblank(s[i]))
		i++;
	return i;
}

keytext(s: string, k: ref Key, b: int): string
{
	i := fieldstart(s, k.start.field);
	fe := fieldend(s, i);
	if(b & 1)
		i = skipblanks(s, i, fe);
	i += k.start.char;
	if(i > len s)
		i = len s;
	e := len s;
	if(k.end.field >= 0){
		j := fieldstart(s, k.end.field);
		je := fieldend(s, j);
		if(k.end.char < 0)
			e = je;
		else{
			if(b & 2)
				j = skipblanks(s, j, je);
			e = j + k.end.char + 1;
			if(e > je)
				e = je;
		}
	}
	if(e < i)
		e = i;
	return s[i:e];
}

transform(s: string, f: int): string
{
	if(f & (Fn|Fg|FM))
		return nil;
	if(f & (Fd|Fi|Fw)){
		t := "";
		for(i := 0; i < len s; i++){
			c := s[i];
			if(f & Fw && isblank(c))
				continue;
			if(f & Fi && (c < 8r40 || c == 8r177))
				continue;
			if(f & Fd && !(isblank(c) || isdigit(c) || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c > 8r177))
				continue;
			t[len t] = c;
		}
		s = t;
	}
	if(f & Ff)
		s = str->tolower(s);
	return s;
}

months := array[] of {"jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"};

numof(s: string, f: int): real
{
	i := 0;
	while(i < len s && isblank(s[i]))
		i++;
	if(f & FM){
		if(i+3 > len s)
			return 0.0;
		m := str->tolower(s[i:i+3]);
		for(j := 0; j < len months; j++)
			if(months[j] == m)
				return real (j+1);
		return 0.0;
	}
	if(!(f & (Fn|Fg)))
		return 0.0;
	# an optional sign, digits with a point, and for -g an exponent
	st := i;
	if(i < len s && (s[i] == '-' || s[i] == '+'))
		i++;
	nd := 0;
	for(; i < len s && isdigit(s[i]); i++)
		nd++;
	if(i < len s && s[i] == '.')
		for(i++; i < len s && isdigit(s[i]); i++)
			nd++;
	if(nd == 0)
		return 0.0;
	if(f & Fg && i < len s && (s[i] == 'e' || s[i] == 'E')){
		j := i+1;
		if(j < len s && (s[j] == '-' || s[j] == '+'))
			j++;
		if(j < len s && isdigit(s[j])){
			for(; j < len s && isdigit(s[j]); j++)
				;
			i = j;
		}
	}
	return real s[st:i];
}

cmp(a, b: ref Rec): int
{
	for(i := 0; i < len a.keys; i++){
		f := keyf[i];
		c := 0;
		if(f & (Fn|Fg|FM)){
			if(a.nums[i] < b.nums[i])
				c = -1;
			else if(a.nums[i] > b.nums[i])
				c = 1;
		}else if(a.keys[i] < b.keys[i])
			c = -1;
		else if(a.keys[i] > b.keys[i])
			c = 1;
		if(c != 0){
			if(f & Fr)
				c = -c;
			return c;
		}
	}
	return 0;
}

# stable: of two equal, the first stays first
mergesort(a, b: array of ref Rec)
{
	r := len a;
	if(r > 1){
		m := (r-1)/2 + 1;
		mergesort(a[0:m], b[0:m]);
		mergesort(a[m:r], b[m:r]);
		b[0:] = a[0:r];
		for((i, j, k) := (0, m, 0); i < m && j < r; k++){
			if(cmp(b[i], b[j]) > 0)
				a[k] = b[j++];
			else
				a[k] = b[i++];
		}
		if(i < m)
			a[k:] = b[i:m];
		else if(j < r)
			a[k:] = b[j:r];
	}
}

rev[T](l: list of T): list of T
{
	r: list of T;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}
