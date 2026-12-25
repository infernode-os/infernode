implement EditorFuzz;

#
# Random use of a wm/editor window, held to a model of its document:
# keys through /dev/keyboard, clicks through /dev/pointer and commands
# through its files.  In each round the document is given a text; some
# operations are made, and the editor's text and cursor must be the
# model's; undoing them all must give the text back, and redoing them
# all what they made of it.  tests/host/editor_fuzz_test.sh runs it.
#
#	editor_fuzz [-s seed] [-n rounds] [-k ops] [-v] x0 y0 x1 y1
#
# (the window's rectangle, from /chan/wmwindows).  Prints "fuzz: ok", or
# "fuzz: FAIL" with the round's seed and what was done in it.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "rand.m";
	rand: Rand;
include "keyboard.m";
	Up, Down, Left, Right, Home, End: import Keyboard;

EditorFuzz: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

DOC: con "/edit/1/";
WAIT: con 6000;		# ms for the editor to do what it was sent

X0, Y0, X1, Y1: int;
ptr, kbd: ref Sys->FD;
verbose := 0;

# the model
t: string;		# the text
p: int;			# the cursor, a position in it
a, b: int;		# the selection, if sel
sel: int;
snarf: string;
edits: int;		# changes the editor keeps to undo, at most
did: list of string;

words := array[] of {"the", "of", "x", "aa", "a", "{", "}", "[x]", "\\", "\"q\"", "$v", "'", ";", "é", "日本", "🚀", "\t", " ", "  ", "%s", "~"};

r(n: int): int
{
	return rand->rand(n);
}

text(n: int): string
{
	s := "";
	for(i := r(n+1); i > 0; i--){
		s += words[r(len words)];
		if(r(3) == 0)
			s += "\n";
		else if(r(2) == 0)
			s += " ";
	}
	return s;
}

readf(f: string): (string, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, sprint("%r"));
	d := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0){
		e := array[len d + n] of byte;
		e[0:] = d;
		e[len d:] = buf[0:n];
		d = e;
	}
	if(n < 0)
		return (nil, sprint("%r"));
	return (string d, nil);
}

write(f, s: string): string
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		return sprint("open: %r");
	d := array of byte s;
	if(sys->write(fd, d, len d) != len d)
		return sprint("%r");
	return nil;
}

key(c: int)
{
	sys->fprint(kbd, "%c", c);
}

# line and column of a position, from 0
where(q: int): (int, int)
{
	l := c := 0;
	for(i := 0; i < q; i++)
		if(t[i] == '\n'){
			l++;
			c = 0;
		}else
			c++;
	return (l, c);
}

# the position of a line and column, each brought within the text
place(l, c: int): int
{
	i := 0;
	for(; l > 0; l--){
		for(j := i; j < len t && t[j] != '\n'; j++)
			;
		if(j == len t)
			break;
		i = j+1;
	}
	for(; c > 0 && i < len t && t[i] != '\n'; c--)
		i++;
	return i;
}

lines(): int
{
	(l, nil) := where(len t);
	return l+1;
}

change(from, upto: int, s: string)
{
	t = t[0:from] + s + t[upto:];
	p = from + len s;
	sel = 0;
}

# what is selected goes first, a change of its own
cutsel(): int
{
	if(!sel)
		return 0;
	change(a, b, "");
	edits++;
	return 1;
}

find(s: string, from: int): int
{
	for(i := from; i + len s <= len t; i++)
		if(t[i:i+len s] == s)
			return i;
	return -1;
}

typed(c: int)
{
	key(c);
	cutsel();
	change(p, p, sprint("%c", c));
	edits++;
}

op(): string
{
	case r(24) {
	0 to 6 =>
		w := words[r(len words)];
		for(i := 0; i < len w; i++)
			typed(w[i]);
		return "type " + w;
	7 =>
		typed('\n');
		return "newline";
	8 =>
		key('\b');
		if(!cutsel() && p > 0){
			change(p-1, p, "");
			edits++;
		}
		return "backspace";
	9 =>
		key(16r7f);
		if(!cutsel() && p < len t){
			change(p, p+1, "");
			edits++;
		}
		return "delete";
	10 to 12 =>
		(l, c) := where(p);
		sel = 0;
		case r(6) {
		0 =>	key(Up); if(l > 0) p = place(l-1, c); return "up";
		1 =>	key(Down); if(l < lines()-1) p = place(l+1, c); return "down";
		2 =>	key(Left); if(p > 0) p--; return "left";
		3 =>	key(Right); if(p < len t) p++; return "right";
		4 =>	key(Home); p = place(l, 0); return "home";
		* =>	key(End); p = place(l, 1<<30); return "end";
		}
	13 =>
		key(1);
		sel = 1; a = 0; b = p = len t;
		return "select all";
	14 =>
		key(3);
		if(sel && a < b)
			snarf = t[a:b];
		return "copy";
	15 =>
		key(24);
		if(sel && a < b)
			snarf = t[a:b];
		cutsel();
		return "cut";
	16 =>
		key(22);
		if(snarf != ""){
			cutsel();
			change(p, p, snarf);
			edits++;
		}
		return "paste";
	17 =>
		(l, c) := (r(lines()+2), r(12));
		s := text(3);
		if(s == "")
			s = "x";
		sync();
		e := write(DOC+"ctl", sprint("insert %d %d %s", l+1, c+1, s));
		if(e != nil)
			fail("insert: " + e);
		if(l >= lines())
			l = lines()-1;
		p = place(l, c);
		change(p, p, s);
		edits++;
		return sprint("insert %d %d %s", l+1, c+1, s);
	18 =>
		(l, c) := (r(lines()+2), r(12));
		(m, d) := (r(lines()+2), r(12));
		sync();
		e := write(DOC+"ctl", sprint("delete %d %d %d %d", l+1, c+1, m+1, d+1));
		if(e != nil)
			fail("delete: " + e);
		(i, j) := (place(l, c), place(m, d));
		if(l >= lines())
			i = len t;
		if(m >= lines())
			j = len t;
		if(i > j)
			(i, j) = (j, i);
		change(i, j, "");
		edits++;
		return sprint("delete %d %d %d %d", l+1, c+1, m+1, d+1);
	19 =>
		(f, w) := (words[r(len words)], words[r(len words)]);
		if(f == "\t" || f[0] == ' ')
			f = "a";
		sync();
		e := write(DOC+"ctl", "replace " + f + "\t" + w);
		if(e != nil)
			fail("replace: " + e);
		i := find(f, p);
		if(i < 0)
			i = find(f, 0);
		if(i >= 0){
			change(i, i+len f, w);
			edits++;
		}
		return "replace " + f + "\t" + w;
	20 =>
		(f, w) := (words[r(len words)], words[r(len words)]);
		if(f == "\t" || f[0] == ' ')
			f = "the";
		q := p;
		n := 0;
		s := "";
		for(i := 0; i < len t; )
			if(i+len f <= len t && t[i:i+len f] == f){
				s += w;
				i += len f;
				n++;
			}else
				s[len s] = t[i++];
		if(n > 20)		# more than it keeps to undo
			return "";
		sync();
		e := write(DOC+"ctl", "replaceall " + f + "\t" + w);
		if(e != nil)
			fail("replaceall: " + e);
		if(n > 0){
			(l, c) := where(q);
			t = s;
			p = place(l, c);
			sel = 0;
			edits += n;
		}
		return "replaceall " + f + "\t" + w;
	21 =>
		l := r(lines()+2);
		sync();
		e := write(DOC+"ctl", sprint("goto %d", l+1));
		if(e != nil)
			fail("goto: " + e);
		if(l >= lines())
			l = lines()-1;
		p = place(l, 0);
		return sprint("goto %d", l+1);
	22 =>
		f := words[r(len words)];
		if(f == "\t" || f[0] == ' ')
			f = "x";
		sync();
		e := write(DOC+"ctl", "find " + f);
		if(e != nil)
			fail("find: " + e);
		i := -1;
		if(p < len t)
			i = find(f, p+1);
		if(i < 0)
			i = find(f, 0);
		if(i >= 0){
			sel = 1;
			p = a = i;
			b = i + len f;
		}
		return "find " + f;
	23 =>
		sync();
		(x, y) := (X0 + r(X1-X0), Y0 + r(Y1-Y0));
		sys->fprint(ptr, "m %d %d 1", x, y);
		sys->fprint(ptr, "m %d %d 0", x, y);
		# nothing says that a click has been taken: the cursor still
		# for half a second
		sel = 0;
		(l, c) := addr();
		for(i := 0; i < 10; i++){
			sys->sleep(50);
			(l1, c1) := addr();
			if(l1 != l || c1 != c)
				i = 0;
			(l, c) = (l1, c1);
		}
		p = place(l, c);
		(lw, cw) := where(p);
		if(l != lw || c != cw)
			fail(sprint("a click put the cursor at line %d col %d, not in the text", l+1, c+1));
		return sprint("click %d %d", x, y);
	}
	return "";
}

addr(): (int, int)
{
	(s, e) := readf(DOC+"addr");
	(n, f) := sys->tokenize(s, " \n");
	if(e != nil || n != 2)
		fail("addr: " + s + e);
	return (int hd f - 1, int hd tl f - 1);
}

# Wait until the editor's text and cursor are the model's.
sync()
{
	s, e: string;
	l, c: int;
	(lw, cw) := where(p);
	for(i := 0; i < WAIT; i += 20){
		(s, e) = readf(DOC+"body");
		if(e != nil)
			fail("body: " + e);
		(l, c) = addr();
		if(s == t && l == lw && c == cw)
			return;
		sys->sleep(20);
	}
	if(s != t)
		fail(sprint("the text is\n%q\nnot\n%q", s, t));
	fail(sprint("the cursor is at line %d col %d, not %d %d", l+1, c+1, lw+1, cw+1));
}

# the text alone, after n of a key
settle(what: string, k, n: int, want: string)
{
	for(; n > 0; n--)
		key(k);
	s: string;
	for(i := 0; i < WAIT; i += 50){
		(s, nil) = readf(DOC+"body");
		if(s == want){
			sys->sleep(100);	# and stays so
			(s, nil) = readf(DOC+"body");
			if(s == want)
				return;
		}
		sys->sleep(50);
	}
	fail(sprint("%s: the text is\n%q\nnot\n%q", what, s, want));
}

fail(s: string)
{
	sys->print("fuzz: FAIL seed %d: %s\n", seed, s);
	l: list of string;
	for(; did != nil; did = tl did)
		l = hd did :: l;
	for(; l != nil; l = tl l)
		sys->print("  %q\n", hd l);
	raise "fail:fuzz";
}

seed: int;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	rand = load Rand Rand->PATH;
	seed = 1;
	rounds := 20;
	ops := 25;
	args = tl args;
	while(args != nil && (hd args)[0] == '-'){
		case hd args {
		"-s" =>	args = tl args; seed = int hd args;
		"-n" =>	args = tl args; rounds = int hd args;
		"-k" =>	args = tl args; ops = int hd args;
		"-v" =>	verbose = 1;
		}
		args = tl args;
	}
	X0 = int hd args + 24; args = tl args;	# past the scroll bar
	Y0 = int hd args + 30; args = tl args;	# below the title bar
	X1 = int hd args - 8; args = tl args;
	Y1 = int hd args - 30;			# above the status line
	ptr = sys->open("/dev/pointer", Sys->OWRITE);
	kbd = sys->open("/dev/keyboard", Sys->OWRITE);
	if(ptr == nil || kbd == nil){
		sys->print("fuzz: FAIL no input: %r\n");
		raise "fail:input";
	}
	for(; rounds > 0; rounds--){
		rand->init(seed);
		did = nil;
		start := text(12);
		t = start;
		p = sel = edits = 0;
		snarf = text(3);
		if(snarf == "")
			snarf = "snarfed";
		if((e := write("/chan/snarf", snarf)) != nil)
			fail("snarf: " + e);
		fd := sys->open(DOC+"body", Sys->OWRITE);
		if(fd == nil || sys->write(fd, array of byte t, len array of byte t) < 0)
			fail(sprint("body: %r"));
		fd = nil;
		did = sprint("text %q, snarf %q", t, snarf) :: nil;
		for(i := 0; i < ops && edits < 70; i++){
			s := op();
			if(s != "")
				did = s :: did;
			if(verbose)
				sys->print("  %q\n", s);
			if(r(3) == 0)
				sync();
		}
		sync();
		finish := t;
		did = "undo all" :: did;
		settle("undone", 26, 100, start);
		did = "redo all" :: did;
		settle("redone", 25, 100, finish);
		seed++;
	}
	sys->print("fuzz: ok\n");
}
