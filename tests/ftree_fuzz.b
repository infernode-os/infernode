implement FtreeFuzz;

#
# Random use of a wm/ftree window, held to a model of what it shows: a
# tree of files with names Tk's command language would trip on, opened,
# closed and selected by commands to ftree's ctl, by the keys and by
# clicks on its rows, and changed under it.  After each step ftree's
# view file must be the model's; a click selects the row it is on only
# if each row before it is one row.  tests/host/ftree_fuzz_test.sh runs it.
#
#	ftree_fuzz [-s seed] [-n steps] [-v] tree files
#
# (the folder ftree shows, empty, and where
# #sftree/fs is mounted).  Prints "fuzz: ok", or "fuzz: FAIL" and why.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "rand.m";
	rand: Rand;
include "readdir.m";
	readdir: Readdir;
include "keyboard.m";
	Up, Down, Left, Right, Home, End: import Keyboard;

FtreeFuzz: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Most: con 26;		# files and folders, all on the screen at once
Row0: con 16;		# the first row's middle, and from row to row
Rowht: con 22;

Mn: adt {
	path, name:	string;
	depth:	int;
	isdir, open, read:	int;
	length:	big;
	kids:	cyclic array of ref Mn;
	up:	cyclic ref Mn;
};

root: ref Mn;
rows: array of ref Mn;
sel: int;
tree, files: string;
seq, count: int;

names := array[] of {"a", "b}", "{c", "d\\", "[e]", "$f", "\"g", "h;i", "j k", "%s", "'l", "é日🚀", "}; exit; {", "-m", "#n", "~", "o{}", "[exit]"};

r(n: int): int
{
	return rand->rand(n);
}

readf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return sprint("(open %s: %r)", f);
	d := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0){
		e := array[len d + n] of byte;
		e[0:] = d;
		e[len d:] = buf[0:n];
		d = e;
	}
	return string d;
}

tell(s: string): string
{
	fd := sys->open(files + "/ctl", Sys->OWRITE);
	if(fd == nil)
		return sprint("open: %r");
	d := array of byte s;
	if(sys->write(fd, d, len d) != len d)
		return sprint("%r");
	return nil;
}

key(c: int)
{
	fd := sys->open("/dev/keyboard", Sys->OWRITE);
	sys->fprint(fd, "%c", c);
	sys->sleep(150);	# a key that changes nothing cannot be waited for
}

ptr(x, y, b: int)
{
	fd := sys->open("/dev/pointer", Sys->OWRITE);
	sys->fprint(fd, "m %d %d %d", x, y, b);
}

# a file or folder made somewhere in the tree
make(dir: string)
{
	if(count >= Most)
		return;
	p := dir + "/" + names[r(len names)] + string seq++;
	perm := 8r644;
	if(r(3) == 0)
		perm = Sys->DMDIR | 8r755;
	mode := Sys->OWRITE;
	if(perm & Sys->DMDIR)
		mode = Sys->OREAD;
	fd := sys->create(p, mode, perm);
	if(fd == nil)
		fail(sprint("create %s: %r", p));
	count++;
	if((perm & Sys->DMDIR) == 0)
		sys->write(fd, array[2000] of {* => byte 'x'}, r(2000));
}

rm(p: string)
{
	(d, n) := readdir->init(p, Readdir->NONE);
	for(i := 0; i < n; i++)
		rm(p + "/" + d[i].name);
	if(sys->remove(p) >= 0)
		count--;
}

folders(p: string, l: list of string): list of string
{
	l = p :: l;
	(d, n) := readdir->init(p, Readdir->NONE);
	for(i := 0; i < n; i++)
		if(d[i].mode & Sys->DMDIR)
			l = folders(p + "/" + d[i].name, l);
	return l;
}

somefolder(): string
{
	l := folders(tree, nil);
	for(i := r(len l); i > 0; i--)
		l = tl l;
	return hd l;
}

load1(m: ref Mn)
{
	if(m.read)
		return;
	m.read = 1;
	(d, n) := readdir->init(m.path, Readdir->NAME);
	if(n < 0)
		n = 0;
	m.kids = array[n] of ref Mn;
	j := 0;
	for(want := Sys->DMDIR; ; want = 0){
		for(i := 0; i < n; i++)
			if((d[i].mode & Sys->DMDIR) == want)
				m.kids[j++] = ref Mn(m.path + "/" + d[i].name, d[i].name,
					m.depth+1, want != 0, 0, 0, d[i].length, nil, m);
		if(want == 0)
			break;
	}
}

shut(m: ref Mn)
{
	m.open = 0;
	for(i := 0; i < len m.kids; i++)
		shut(m.kids[i]);
}

show(m: ref Mn, l: list of ref Mn): list of ref Mn
{
	l = m :: l;
	if(m.open)
		for(i := 0; i < len m.kids; i++)
			l = show(m.kids[i], l);
	return l;
}

lay()
{
	l := show(root, nil);
	rows = array[len l] of ref Mn;
	for(i := len l - 1; i >= 0; i--){
		rows[i] = hd l;
		l = tl l;
	}
	if(sel >= len rows)
		sel = len rows - 1;
}

mkroot()
{
	for(i := len tree - 1; i > 0 && tree[i-1] != '/'; i--)
		;
	root = ref Mn(tree, tree[i:], 0, 1, 1, 0, big 0, nil, nil);
	load1(root);
}

opened(m: ref Mn, l: list of string): list of string
{
	if(m.open)
		l = m.path :: l;
	for(i := 0; i < len m.kids; i++)
		l = opened(m.kids[i], l);
	return l;
}

reopen(m: ref Mn, l: list of string)
{
	for(o := l; o != nil; o = tl o)
		if(m.isdir && hd o == m.path){
			load1(m);
			m.open = 1;
		}
	for(i := 0; i < len m.kids; i++)
		reopen(m.kids[i], l);
}

refresh()
{
	was := rows[sel].path;
	l := opened(root, nil);
	mkroot();
	reopen(root, l);
	sel = 0;
	lay();
	for(i := 0; i < len rows; i++)
		if(rows[i].path == was)
			sel = i;
}

size(n: big): string
{
	if(n < big 1024)
		return string n;
	return string (n / big 1024) + "K";
}

view(): string
{
	s := sprint("File tree: %s\nItems 1-%d of %d\n\n", tree, len rows, len rows);
	for(i := 0; i < len rows; i++){
		m := rows[i];
		if(i == sel)
			s += "* ";
		for(j := 0; j < m.depth; j++)
			s += "  ";
		if(m.open)
			s += "v ";
		else if(m.isdir)
			s += "> ";
		else
			s += "  ";
		s += m.name;
		if(m.isdir)
			s += "/";
		else
			s += "  " + size(m.length);
		s += "\n";
	}
	return s;
}

did: list of string;

fail(why: string)
{
	sys->print("fuzz: FAIL %s\n", why);
	n := 0;
	for(l := did; l != nil && n < 8; l = tl l)
		sys->print("fuzz: before that, %s\n", hd l);
	raise "fail:fuzz";
}

check()
{
	want := view();
	got: string;
	for(t := 0; t < 60; t++){
		if((got = readf(files + "/view")) == want)
			return;
		sys->sleep(50);
	}
	fail(sprint("after %s\nshown:\n%s\nnot:\n%s", hd did, got, want));
}

step(): string
{
	m := rows[sel];
	case r(12) {
	0 or 1 =>
		sel = (sel + 1 + r(len rows)) % len rows;
		p := rows[sel].path;
		for(i := 0; i < len p; i++)
			if(p[i] == ' '){
				click();	# ctl takes no blank
				return "a click on " + p;
			}
		e := tell("select " + p);
		if(e != nil)
			fail("select " + p + ": " + e);
		return "select " + p;
	2 or 3 =>
		if(!m.isdir)
			return nil;
		load1(m);
		m.open = 1;
		if((e := tell("expand")) != nil)
			fail("expand: " + e);
		return "expand " + m.path;
	4 =>
		if(!m.isdir)
			return nil;
		shut(m);
		if((e := tell("collapse")) != nil)
			fail("collapse: " + e);
		return "collapse " + m.path;
	5 =>
		if(len rows < 2)
			return nil;
		sel = (sel + 1 + r(len rows - 1)) % len rows;
		click();
		return "a click on " + rows[sel].path;
	6 or 7 =>
		case r(6) {
		0 =>
			key(Up);
			if(sel > 0)
				sel--;
			return "Up";
		1 =>
			key(Down);
			if(sel < len rows - 1)
				sel++;
			return "Down";
		2 =>
			key(Home);
			sel = 0;
			return "Home";
		3 =>
			key(End);
			sel = len rows - 1;
			return "End";
		4 =>
			if(!m.isdir)
				return nil;	# would open the file
			key(Right);
			if(m.open)
				shut(m);
			else{
				load1(m);
				m.open = 1;
			}
			return "Right on " + m.path;
		5 =>
			key(Left);
			if(m.open)
				shut(m);
			else if(m.up != nil)
				for(i := 0; i < len rows; i++)
					if(rows[i] == m.up)
						sel = i;
			return "Left on " + m.path;
		}
	8 or 9 =>
		for(i := r(4); i >= 0; i--)
			make(somefolder());
		tell("refresh");
		refresh();
		return "files made";
	10 =>
		p := somefolder();
		if(p == tree || count < Most/2)
			return nil;
		rm(p);
		tell("refresh");
		refresh();
		return p + " removed";
	11 =>
		bad := array[] of {"cd /nosuch", "bind /nosuch " + tree, "unmount " + tree,
			"select " + tree + "/nosuch", "nosuch", "scroll", "bind", "cd", " "};
		c := bad[r(len bad)];
		if(tell(c) == nil)
			fail("'" + c + "' cannot be done, and ctl took it");
		if(len c > 5 && c[0:5] == "bind ")
			sel = 0;	# it selects what it is to bind on
		return c;
	}
	return nil;
}

click()
{
	sys->sleep(600);	# not a double click
	y := Row0 + sel*Rowht;
	ptr(300, y, 0);
	ptr(300, y, 1);
	ptr(300, y, 0);
	sys->sleep(150);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	rand = load Rand Rand->PATH;
	readdir = load Readdir Readdir->PATH;
	seed := 1;
	n := 200;
	verbose := 0;
	for(args = tl args; args != nil && len hd args > 1 && (hd args)[0] == '-'; args = tl args)
		case hd args {
		"-v" =>
			verbose = 1;
		"-s" =>
			args = tl args;
			seed = int hd args;
		"-n" =>
			args = tl args;
			n = int hd args;
		}
	if(len args != 2){
		sys->fprint(sys->fildes(2), "usage: ftree_fuzz [-s seed] [-n steps] [-v] tree files\n");
		raise "fail:usage";
	}
	tree = hd args;
	files = hd tl args;
	rand->init(seed);

	for(i := 0; i < 8; i++)
		make(somefolder());
	did = "the start" :: nil;
	mkroot();
	sel = 0;
	lay();
	tell("refresh");
	check();
	for(i = 0; i < n; i++){
		s := step();
		if(s == nil)
			continue;
		did = s :: did;
		if(verbose)
			sys->print("%d %s\n", i, s);
		lay();
		check();
	}
	sys->print("fuzz: ok seed %d, %d steps\n", seed, n);
}
