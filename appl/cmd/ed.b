#
# Editor
#

implement Editor;

include "sys.m";
   sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "regex.m";
	regex: Regex;
	Re: import regex;
include "sh.m";
	sh: Sh;

Editor: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

EOF: con -1;
Maxnum: con 16r3fffffff;	# more lines than there can be

Line: adt {
	s:	string;		# without its newline
	g:	int;		# global has still to look at it
};

addr1: int;
addr2: int;
bformat, bnum: int;
bpagesize := 20;
col: int;
count: int;
dol: int;
dot: int;
drawctxt: ref Draw->Context;
fchange: int;
file: string;
given: int;
gfirst: int;			# no line before it has g set
globp: int;			# commands come from globs, not the standard input
globs: string;
globi: int;
lastc: int;
listf: int;
listn: int;
names := array[26] of ref Line;
oflag: int;
obuf := array[8192] of byte;
nout := 0;
pattern: Re;
peekc: int;
pflag: int;
pushed := -1;			# a byte read after one that began no rune
savedfile: string;
subnew: ref Line;
subold: ref Line;
vflag := 1;
wrapp: int;
zero: array of ref Line;	# the lines from 1; 0 is where the first goes after

Q: con "";

init(ctxt: ref Draw->Context, args: list of string)
{
	drawctxt = ctxt;

	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if (bufio == nil) {
		sys->fprint(sys->fildes(2), "can't load %s\n", Bufio->PATH);
		return;
	}
	regex = load Regex Regex->PATH;
	if (regex == nil) {
		sys->fprint(sys->fildes(2), "can't load %s\n", Regex->PATH);
		return;
	}

	if (args != nil)
		args = tl args;

	if (args != nil && hd args == "-o") {
		oflag = 1;
		vflag = 0;
		args = tl args;
	}

	if (args != nil && hd args == "-") {
		vflag = 0;
		args = tl args;
	}

	if (oflag) {
		savedfile = "/fd/1";
		setglob("a");
	} else if (args != nil) {
		savedfile = hd args;
		setglob("r");
	}
	_init();
	for(;;){
		{
			commands();
			quit();
		}exception{
		"savej" =>
			;
		}
	}
}

casee(c: int)
{
	setnoaddr();
	if(vflag && fchange) {
		fchange = 0;
		error(Q);
	}
	filename(c);
	_init();
	addr2 = 0;
	caseread();
}

casep()
{
	newline();
	printcom();
}

caseq()
{
	setnoaddr();
	newline();
	quit();
}

caseread()
{
	lastc = '\n';	# the whole of the command has been read
	io := sys->open(file, Sys->OREAD);
	if(io == nil){
		(ok, nil) := sys->stat(file);
		if(ok >= 0 && file == savedfile)
			savedfile = nil;	# it is there, and w is not to empty it
		error(file);
	}
	iobuf := bufio->fopen(io, Sys->OREAD);
	setwide();
	squeeze(0);
	c := fchange || dol != 0;
	(l, n) := getfile(iobuf);
	if(n < 0){
		# what is here is not the file: w is not to put it there
		if(file == savedfile)
			savedfile = nil;
		error(file);
	}
	insert(addr2, l, n);
	exfile();
	fchange = c;
}

commands()
{
	a1: int;
	c, temp: int;
	lastsep: int;
	io: ref Sys->FD;

	for(;;) {
		if(pflag) {
			pflag = 0;
			addr1 = addr2 = dot;
			printcom();
		}
		c = '\n';
		for(addr1 = -1;;) {
			lastsep = c;
			a1 = address();
			c = getchr();
			if(c != ',' && c != ';')
				break;
			if(lastsep == ',')
				error(Q);
			if(a1 < 0) {
				a1 = 1;
				if(a1 > dol)
					a1--;
			}
			addr1 = a1;
			if(c == ';')
				dot = a1;
		}
		if(lastsep != '\n' && a1 < 0)
			a1 = dol;
		if((addr2=a1) < 0) {
			given = 0;
			addr2 = dot;	
		} else
			given = 1;
		if(addr1 < 0)
			addr1 = addr2;
		case c {
		'a' =>
			add(0);
			continue;

		'b' =>
			nonzero();
			browse();
			continue;

		'c' =>
			nonzero();
			newline();
			rdelete(addr1, addr2);
			append(addr1-1);
			continue;

		'd' =>
			nonzero();
			newline();
			rdelete(addr1, addr2);
			continue;

		'E' =>
			fchange = 0;
			c = 'e';
			casee(c);
			continue;

		'e' =>
			casee(c);
			continue;

		'f' =>
			setnoaddr();
			filename(c);
			putst(savedfile);
			continue;

		'g' =>
			global(1);
			continue;

		'i' =>
			add(-1);
			continue;

		'j' =>
			if(!given)
				addr2++;
			newline();
			join();
			continue;

		'k' =>
			nonzero();
			c = getchr();
			if(c < 'a' || c > 'z')
				error(Q);
			newline();
			names[c-'a'] = zero[addr2];
			continue;

		'm' =>
			move(0);
			continue;

		'n' =>
			listn++;
			newline();
			printcom();
			continue;

		'\n' =>
			if(a1 < 0) {
				a1 = dot+1;
				addr2 = a1;
				addr1 = a1;
			}
			if(lastsep==';')
				addr1 = a1;
			printcom();
			continue;

		'l' =>
			listf++;
			casep();
			continue;

		'p' or 'P' =>
			casep();
			continue;

		'Q' =>
			fchange = 0;
			caseq();
			continue;

		'q' =>
			caseq();
			continue;

		'r' =>
			filename(c);
			caseread();
			continue;

		's' =>
			nonzero();
			substitute(globp);
			continue;

		't' =>
			move(1);
			continue;

		'u' =>
			nonzero();
			newline();
			if(subnew == nil || zero[addr2] != subnew)
				error(Q);
			change(addr2, subold);
			dot = addr2;
			continue;

		'v' =>
			global(0);
			continue;

		'W' or 'w' =>
			if (c == 'W')
				wrapp++;
			setwide();
			squeeze(dol>0);
			temp = getchr();
			if(temp != 'q' && temp != 'Q') {
				peekc = temp;
				temp = 0;
			}
			filename(c);
			if(!wrapp ||
			  ((io = sys->open(file, Sys->OWRITE)) == nil) ||
			  ((sys->seek(io, big 0, Sys->SEEKEND)) < big 0))
				if((io = sys->create(file, Sys->OWRITE, 8r0666)) == nil)
					error(file);
			wrapp = 0;
			putfile(bufio->fopen(io, Sys->OWRITE));
			exfile();
			if(addr1<=1 && addr2==dol)
				fchange = 0;
			if(temp == 'Q')
				fchange = 0;
			if(temp)
				quit();
			continue;

		'=' =>
			setwide();
			squeeze(0);
			newline();
			putst(string addr2);
			continue;

		'!' =>
			callunix();
			continue;

		EOF =>
			return;

		}
		error(Q);
	}
}

printcom()
{
	a1: int;

	nonzero();
	a1 = addr1;
	do {
		if(listn)
			putstr(string a1 + "\t");
		col = 0;
		s := zero[a1++].s;
		for(i := 0; i < len s; i++)
			putchr(s[i]);
		putchr('\n');
	} while(a1 <= addr2);
	dot = addr2;
	listf = 0;
	listn = 0;
	pflag = 0;
}


address(): int
{
	sign, a, opcnt, nextopand, b, c: int;

	nextopand = -1;
	sign = 1;
	opcnt = 0;
	a = dot;
	do {
		do {
			c = getchr();
		} while(c == ' ' || c == '\t');
		if(c >= '0' && c <= '9') {
			peekc = c;
			if(!opcnt)
				a = 0;
			a += sign*getnum();
		} else
		case c {
		'$' or '.' =>
			if (c == '$')
				a = dol;
			if(opcnt)
				error(Q);

		'\'' =>
			c = getchr();
			if(opcnt || c < 'a' || c > 'z')
				error(Q);
			a = 0;
			do {
				a++;
			} while(a <= dol && names[c-'a'] != zero[a]);

		'?' or '/' =>
			if (c == '?')
				sign = -sign;
			compile(c);
			b = a;
			for(;;) {
				a += sign;
				if(a < 0)		# through 0, where b may be
					a = dol;
				if(a > dol)
					a = 0;
				if(match(a))
					break;
				if(a == b)
					error(Q);
			}
			break;

		* =>
			if(nextopand == opcnt) {
				a += sign;
				if(a < 0 || dol < a)
					continue;       # error(Q); 
			}
			if(c != '+' && c != '-' && c != '^') {
				peekc = c;
				if(opcnt == 0)
					a = -1;
				return a;
			}
			sign = 1;
			if(c != '+')
				sign = -sign;
			nextopand = ++opcnt;
			continue;
		}
		sign = 1;
		opcnt++;
	} while(0 <= a && a <= dol);
	error(Q);
	return -1;
}

getnum(): int
{
	r, c: int;

	r = 0;
	for(;;) {
		c = getchr();
		if(c < '0' || c > '9')
			break;
		if(r > Maxnum/10)
			r = Maxnum/10;		# past any line there is
		r = r*10 + (c-'0');
	}
	peekc = c;
	return r;
}

setwide()
{
	if(!given) {
		addr1 = 0 + (dol>0);
		addr2 = dol;
	}
}

setnoaddr()
{
	if(given)
		error(Q);
}

nonzero()
{
	squeeze(1);
}

squeeze(i: int)
{
	if(addr1 < 0+i || addr2 > dol || addr1 > addr2)
		error(Q);
}

newline()
{
	c: int;

	c = getchr();
	if(c == '\n' || c == EOF)
		return;
	if(c == 'p' || c == 'l' || c == 'n') {
		pflag++;
		if(c == 'l')
			listf++;
		else
		if(c == 'n')
			listn++;
		c = getchr();
		if(c == '\n' || c == EOF)
			return;
	}
	error(Q);
}

filename(comm: int)
{
	c: int;

	count = 0;
	c = getchr();
	if(c == '\n' || c == EOF) {
		if(savedfile == nil && comm != 'f')
			error(Q);
		file = savedfile;
		return;
	}
	if(c != ' ')
		error(Q);
	while((c=getchr()) == ' ')
		;
	if(c == '\n' || c == EOF)
		error(Q);
	file = nil;
	do {
		if(c == ' ')
			error(Q);
		file[len file] = c;
	} while((c=getchr()) != '\n' && c != EOF);
	if(savedfile == nil || comm == 'e' || comm == 'f')
		savedfile = file;
}

exfile()
{
	if(vflag)
		putst(string count);
}

error1(s: string)
{
	c: int;

	wrapp = 0;
	listf = 0;
	listn = 0;
	count = 0;
	sys->seek(sys->fildes(0), big 0, Sys->SEEKEND);	# a script that is a file ends here
	pushed = -1;
	pflag = 0;
	if(globp)
		lastc = '\n';
	globp = 0;
	peekc = lastc;
	if(lastc)
		for(;;) {
			c = getchr();
			if(c == '\n' || c == EOF)
				break;
		}
	putchr('?');
	putst(s);
}

error(s: string)
{
	error1(s);
	raise "savej";
}

setglob(s: string)
{
	globp = 1;
	globs = s;
	globi = 0;
}

getchr(): int
{
	if(lastc = peekc) {
		peekc = 0;
		return lastc;
	}
	if(globp) {
		if(globi < len globs)
			return lastc = globs[globi++];
		globp = 0;
		return EOF;
	}
	flush();
	return lastc = getrune();
}

getbyte(): int
{
	if((c := pushed) >= 0){
		pushed = -1;
		return c;
	}
	b := array[1] of byte;
	if(sys->read(sys->fildes(0), b, 1) <= 0)
		return EOF;
	return int b[0];
}

#
# a byte at a time: what follows the command may be for the program
# that ! runs
#
getrune(): int
{
	c := getbyte();
	if(c < 16r80)
		return c;
	n := 1;
	if(c >= 16rf0)
		n = 4;
	else if(c >= 16re0)
		n = 3;
	else if(c >= 16rc0)
		n = 2;
	b := array[n] of byte;
	b[0] = byte c;
	for(i := 1; i < n; i++){
		if((c = getbyte()) < 0)
			break;
		if((c & 16rc0) != 16r80){
			pushed = c;
			break;
		}
		b[i] = byte c;
	}
	(r, nil, ok) := sys->byte2char(b[0:i], 0);
	if(!ok)
		return Sys->UTFerror;
	return r;
}

#
# the lines of a text up to one that is a point
#
gettty(): (list of ref Line, int)
{
	l: list of ref Line;
	n := 0;
	gf := globp;
	for(;;) {
		s := "";
		while((c := getchr()) != '\n' && c != EOF)
			s[len s] = c;
		if(c == EOF) {
			if(gf)
				peekc = c;
			if(s == "")
				break;
		}
		if(s == ".")
			break;
		l = ref Line(s, 0) :: l;
		n++;
		if(c == EOF)
			break;
	}
	return (l, n);
}

#
# the lines of a file, last first; -1 of them if it could not be read
#
getfile(b: ref Iobuf): (list of ref Line, int)
{
	l: list of ref Line;
	n := 0;
	while((s := b.gets('\n')) != nil) {
		if(s[len s - 1] == '\n')
			s = s[0:len s - 1];
		else
			putst("'\\n' appended");
		count += len s + 1;
		l = ref Line(s, 0) :: l;
		n++;
	}
	if(b.flush() == Bufio->ERROR)
		return (nil, -1);
	return (l, n);
}

putfile(b: ref Iobuf)
{
	if(dol > 0)
		for(a1 := addr1; a1 <= addr2; a1++) {
			s := zero[a1].s;
			count += len s + 1;
			if(b.puts(s) < 0 || b.putc('\n') < 0)
				error(Q);
		}
	if(b.flush() < 0)
		error(Q);
	b.close();
}

append(a: int)
{
	(l, n) := gettty();
	insert(a, l, n);
}

#
# put n lines, last first, after line a
#
insert(a: int, l: list of ref Line, n: int)
{
	dot = a + n;
	if(n == 0)
		return;
	if(dol+n >= len zero) {
		z := array[dol + n + dol/2 + 512] of ref Line;
		z[0:] = zero[0:dol+1];
		zero = z;
	}
	if(a < dol)
		zero[a+n+1:] = zero[a+1:dol+1];
	for(i := a+n; i > a; i--) {
		zero[i] = hd l;
		l = tl l;
	}
	dol += n;
	fchange = 1;
}

#
# line a is now l, to its mark too
#
change(a: int, l: ref Line)
{
	for(i := 0; i < len names; i++)
		if(names[i] == zero[a])
			names[i] = l;
	zero[a] = l;
	fchange = 1;
}

add(i: int)
{
	if(i && (given || dol > 0)) {
		addr1--;
		addr2--;
	}
	squeeze(0);
	newline();
	append(addr2);
}

browse()
{
	forward, n: int;

	forward = 1;
	peekc = getchr();
	if(peekc != '\n'){
		if(peekc == '-' || peekc == '+') {
			if(peekc == '-')
				forward = 0;
			getchr();
		}
		n = getnum();
		if(n > 0)
			bpagesize = n;
	}
	newline();
	if(pflag) {
		bformat = listf;
		bnum = listn;
	} else {
		listf = bformat;
		listn = bnum;
	}
	if(forward) {
		addr1 = addr2;
		addr2 += bpagesize;
		if(addr2 > dol)
			addr2 = dol;
	} else {
		addr1 = addr2-bpagesize;
		if(addr1 <= 0)
			addr1 = 0+1;
	}
	printcom();
}

callunix()
{
	buf: string;
	c: int;

	if (sh == nil)
		sh = load Sh Sh->PATH;
	if (sh == nil) {
		putst("can't load shell");
		return;
	}
	setnoaddr();
	while((c=getchr()) != EOF && c != '\n')
		buf[len buf] = c;
	flush();
	sh->system(drawctxt, buf);
 	if(vflag)
 		putst("!");
}

quit()
{
	if(vflag && fchange && dol!=0) {
		fchange = 0;
		error(Q);
	}
	flush();
	exit;
}

rdelete(ad1, ad2: int)
{
	if(ad2 < dol)
		zero[ad1:] = zero[ad2+1:dol+1];
	n := ad2+1 - ad1;
	for(i := dol-n+1; i <= dol; i++)
		zero[i] = nil;
	dol -= n;
	if(gfirst > ad1)
		gfirst = ad1;
	dot = ad1;
	if(dot > dol)
		dot = dol;
	fchange = 1;
}

gdelete()
{
	n := 0;
	for(a1 := 1; a1 <= dol; a1++)
		if(zero[a1].g)
			dot = n+1;
		else
			zero[++n] = zero[a1];
	if(n == dol)
		return;
	for(a1 = n+1; a1 <= dol; a1++)
		zero[a1] = nil;
	dol = n;
	if(dot > dol)
		dot = dol;
	fchange = 1;
}

_init()
{
	names = array[26] of ref Line;
	subnew = subold = nil;
	zero = array[512] of ref Line;
	zero[0] = ref Line("", 0);
	dot = dol = 0;
}

global(k: int)
{
	globuf: string;
	c, a1: int;

	if(globp)
		error(Q);
	setwide();
	squeeze(dol > 0);
	c = getchr();
	if(c == '\n' || c == EOF)
		error(Q);
	compile(c);
	while((c=getchr()) != '\n' && c != EOF) {
		if(c == '\\') {
			c = getchr();
			if(c == EOF)
				error(Q);
			if(c != '\n')
				globuf[len globuf] = '\\';
		}
		globuf[len globuf] = c;
	}
	if(globuf == nil)
		globuf = "p";
	globuf[len globuf] = '\n';
	for(a1=1; a1<=dol; a1++)
		zero[a1].g = a1 >= addr1 && a1 <= addr2 && match(a1) == k;

	# Special case: g/.../d (avoid n^2 algorithm)
	if(globuf == "d\n") {
		gdelete();
		return;
	}
	gfirst = 1;
	while(gfirst <= dol) {
		if(zero[gfirst].g) {
			zero[gfirst].g = 0;
			dot = gfirst;
			setglob(globuf);
			commands();
		} else
			gfirst++;
	}
}

join()
{
	nonzero();
	s := "";
	for(a1 := addr1; a1 <= addr2; a1++)
		s += zero[a1].s;
	change(addr1, ref Line(s, 0));
	if(addr1 < addr2)
		rdelete(addr1+1, addr2);
	dot = addr1;
}

substitute(inglob: int)
{
	n := getnum();
	if(n == 0)
		n = 1;
	(gsubf, rhs, esc) := compsub();
	for(a1 := addr1; a1 <= addr2; a1++) {
		(ok, s) := dosub(zero[a1].s, n, gsubf, rhs, esc);
		if(!ok)
			continue;
		inglob = 1;
		l: list of ref Line;
		nl := -1;
		for(i := j := 0; i <= len s; i++)
			if(i == len s || s[i] == '\n') {
				if(++nl == 0) {
					subold = zero[a1];
					subnew = ref Line(s[j:i], 0);
				} else
					l = ref Line(s[j:i], 0) :: l;
				j = i+1;
			}
		change(a1, subnew);
		insert(a1, l, nl);
		a1 += nl;
		addr2 += nl;
	}
	if(inglob == 0)
		error(Q);
}

#
# the rest of s: whether it ends in g, the text, and a string as long
# whose characters are 1 where the text's follows a \\
#
compsub(): (int, string, string)
{
	rhs, esc: string;

	seof := getchr();
	if(seof == '\n' || seof == ' ' || seof == EOF)
		error(Q);
	compile(seof);
	for(;;) {
		c := getchr();
		e := 0;
		if(c == '\\') {
			c = getchr();
			if(c == EOF)
				error(Q);
			e = 1;
		} else if(c == EOF || c == '\n' && (!globp || globi >= len globs)) {
			peekc = c;
			pflag++;
			break;
		} else if(c == seof)
			break;
		rhs[len rhs] = c;
		esc[len esc] = e;
	}
	peekc = getchr();
	g := peekc == 'g';
	if(g)
		peekc = 0;
	newline();
	return (g, rhs, esc);
}

#
# as sed(1) has it: ^ is the start of the line, not of what is left of
# it, and an empty match where the last one ended is no match
#
dosub(s: string, n, gsubf: int, rhs, esc: string): (int, string)
{
	out := "";
	start := 0;		# what is left to look at
	copied := 0;		# what of s is in out
	last := -1;		# where the last match ended
	done := 0;
	while(start <= len s) {
		m := regex->executese(pattern, s, (start, len s), start == 0, 1);
		if(m == nil)
			break;
		(l, r) := m[0];
		if(l == r && l == last) {
			start = l+1;
			last = -1;
			continue;
		}
		start = last = r;
		if(--n > 0)
			continue;
		out += s[copied:l] + replacement(s, m, rhs, esc);
		copied = r;
		done = 1;
		if(!gsubf)
			break;
	}
	return (done, out + s[copied:]);
}

replacement(s: string, m: array of (int, int), rhs, esc: string): string
{
	t := "";
	for(i := 0; i < len rhs; i++) {
		c := rhs[i];
		n := -1;
		if(c == '&' && !esc[i])
			n = 0;
		else if(c >= '1' && c <= '9' && esc[i])
			n = c - '0';
		if(n < 0) {
			t[len t] = c;
			continue;
		}
		if(n >= len m)
			error(Q);
		(l, r) := m[n];
		if(l >= 0 && r >= l)
			t += s[l:r];
	}
	return t;
}

move(cflag: int)
{
	_adt, ad1, ad2: int;

	nonzero();
	if((_adt = address()) < 0)	# address() guarantees addr is in range 
		error(Q);
	newline();
	if(cflag) {
		ad1 = dol;
		l: list of ref Line;
		for(a1 := addr1; a1 <= addr2; a1++)
			l = ref Line(zero[a1].s, 0) :: l;
		insert(ad1++, l, addr2-addr1+1);
		ad2 = dol;
	} else {
		ad2 = addr2;
		for(ad1 = addr1; ad1 <= ad2;)
			zero[ad1++].g = 0;
		ad1 = addr1;
	}
	if(gfirst > addr1)
		gfirst = addr1;
	if(gfirst > _adt)
		gfirst = _adt;
	if(gfirst < 1)
		gfirst = 1;
	ad2++;
	if(_adt<ad1) {
		dot = _adt + (ad2-ad1);
		if((++_adt)==ad1)
			return;
		reverse(_adt, ad1);
		reverse(ad1, ad2);
		reverse(_adt, ad2);
	} else
	if(_adt >= ad2) {
		dot = _adt++;
		reverse(ad1, ad2);
		reverse(ad2, _adt);
		reverse(ad1, _adt);
	} else
		error(Q);
	fchange = 1;
}

reverse(a1, a2: int)
{
	t: ref Line;

	for(;;) {
		t = zero[--a2];
		if(a2 <= a1)
			return;
		zero[a2] = zero[a1];
		zero[a1++] = t;
	}
}

compile(eof: int)
{
	c: int;

	if((c = getchr()) == '\n' || c == EOF) {
		peekc = c;
		c = eof;
	}
	if(c == eof) {
		if(pattern == nil)
			error(Q);
		return;
	}
	pattern = nil;
	program := "";
	do {
		
		if(c == '\\') {
			program[len program] = '\\';
			if((c = getchr()) == '\n' || c == EOF)
				error(Q);
		}
		program[len program] = c;
	} while((c = getchr()) != eof && c != '\n' && c != EOF);
	if(c == '\n' || c == EOF)
		peekc = c;
	diag: string;
	(pattern, diag) = regex->compile(program, 1);
	if(diag != nil || pattern == nil) {
		pattern = nil;
		error(Q);
	}
}

match(a: int): int
{
	if(a == 0)
		return 0;
	return regex->execute(pattern, zero[a].s) != nil;
}

putst(s: string)
{
	putstr(s + "\n");
}

putstr(s: string)
{
	f := listf;
	listf = 0;
	for(x := 0; x < len s; x++)
		putchr(s[x]);
	listf = f;
}

lastout: int;

putchr(c: int)
{
	if(listf) {
		if(c == '\n') {
			if(lastout == ' ')
				putrunes("\\n");
		} else {
			if(col > (72-6-2)) {
				col = 8;
				putrunes("\\\n\t");
			}
			col++;
			case c {
			'\b' =>
				putrunes("\\");
				c = 'b';
				col++;
			'\t' =>
				putrunes("\\");
				c = 't';
				col++;
			'\\' =>
				putrunes("\\");
				col++;
			* =>
				if(c < ' ' || c >= 8r0177) {
					s := sys->sprint("\\x%.4x", c);
					putrunes(s[0:len s - 1]);
					c = s[len s - 1];
					col += len s - 1;
				}
			}
		}
	}
	lastout = c;
	if(nout > len obuf - Sys->UTFmax)
		flush();
	nout += sys->char2byte(c, obuf, nout);
}

putrunes(s: string)
{
	if(nout > len obuf - Sys->UTFmax*len s)
		flush();
	for(i := 0; i < len s; i++)
		nout += sys->char2byte(s[i], obuf, nout);
}

flush()
{
	if(nout == 0)
		return;
	fd := 1;
	if(oflag)
		fd = 2;
	sys->write(sys->fildes(fd), obuf, nout);
	nout = 0;
}
