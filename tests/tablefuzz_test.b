implement TablefuzzTest;

#
# The table engine (appl/xenith/doc/tabdoc.b, docengine(2)) given what
# no table is: random text of separators, quotes, line ends, bytes that
# are no UTF-8, NULs, tables damaged at random, and random calls, wild
# points, sizes and handles among them.  Nothing may raise, and what
# the engine promises must hold whatever it is given:
#
#	a cell that is drawn is on the sheet, and is what source says is
#	there; its characters in the text are the cell's (less "" for ");
#	placed gives the same back; cells are in the text's order;
#	between two cells there is only what separates them;
#	find finds each cell by what is in it;
#	painting stays inside the rectangle asked for.
#
#	-n rounds (300), -s seed (the time)
#

include "sys.m";
	sys: Sys;
	sprint: import sys;

include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;

include "arg.m";

include "rand.m";
	rand: Rand;

include "docengine.m";
	e: Docengine;
	Run, Style: import Docengine;

include "testing.m";
	testing: Testing;
	T: import testing;

TablefuzzTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/tablefuzz_test.b";

passed := 0;
failed := 0;
skipped := 0;

display: ref Display;
rounds := 300;
seed := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

rnd(n: int): int
{
	if(n <= 0)
		return 0;
	return rand->rand(n);
}

# ---- what it is given ----

bits := array[] of {
	"\t", "\t", "\t", ",", ",", ",", ";", "\n", "\n", "\n", "\r\n", "\r",
	"\"", "\"", "\"\"", "\"\"\"", "a", "word", "two words", " ", "  ",
	"12", "-3.5", "1,234.00", "$5", "(40)", "6e-7", "e", "-", "+",
	"http://x.y/z", "https://", "é", "東京", "\u202e", "\u0301", "\U0001f680",
	"\u0000", "\ufeff", "\u007f", "ABC", "abc",
};

soup(): array of byte
{
	s := "";
	# few kinds of piece at a time go deeper than all of them
	k := 2 + rnd(8);
	pick1 := array[k] of string;
	for(i := 0; i < k; i++)
		pick1[i] = bits[rnd(len bits)];
	n := rnd(200);
	for(i = 0; i < n; i++)
		if(rnd(20) == 0)
			s += bits[rnd(len bits)];
		else
			s += pick1[rnd(k)];
	if(rnd(30) == 0)
		for(i = 1 + rnd(3000); i > 0; i--)
			s += pick1[0];
	return array of byte s;
}

table(): array of byte
{
	sep := (array[] of {"\t", ",", ";"})[rnd(3)];
	nc := 1 + rnd(12);
	if(rnd(10) == 0)
		nc = 100;
	s := "";
	for(r := rnd(40); r >= 0; r--)
		for(c := 0; c < nc; c++){
			t := "";
			for(n := rnd(4); n > 0; n--)
				t += bits[12 + rnd(len bits - 12)];
			if(rnd(5) == 0)
				t = "\"" + t + "\"";
			s += t;
			if(c < nc - 1)
				s += sep;
			else
				s += "\n";
		}
	return array of byte s;
}

# bytes changed, taken out or put in, as no text has them
damage(b: array of byte): array of byte
{
	for(k := 1 + rnd(6); k > 0 && len b > 0; k--){
		i := rnd(len b);
		case rnd(3) {
		0 =>	b[i] = byte rnd(256);
		1 =>	b = b[0:i];
		2 =>
			n := rnd(len b - i);
			a := array[len b + n] of byte;
			a[0:] = b[0:i+n];
			a[i+n:] = b[i:];
			b = a;
		}
	}
	return b;
}

wild(): int
{
	case rnd(8) {
	0 =>	return -1;
	1 =>	return 16r7FFFFFFF;
	2 =>	return int 16r80000000;
	3 =>	return -rnd(100000);
	4 =>	return rnd(16r7FFFFFFF);
	}
	return rnd(3000);
}

# ---- what must hold ----

undouble(s: string): string
{
	t := "";
	for(i := 0; i < len s; i++){
		t[len t] = s[i];
		if(s[i] == '"' && i + 1 < len s && s[i+1] == '"')
			i++;
	}
	return t;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

check(h: int, src: string): string
{
	sz := e->sheetsize(h, 0);
	if(sz.x <= 0 || sz.y <= 0)
		return sprint("a sheet of %d by %d", sz.x, sz.y);
	# source tells what is at a point of the view as last painted, the
	# header and first column held over what they cover: from the top
	im := display.newimage(Rect((0, 0), (10, 10)), Draw->RGB24, 0, Draw->Blue);
	if((err := e->paint(h, 0, 100, im, im.r, Point(0, 0))) != nil)
		return "paint: " + err;
	runs := e->runs(h, 0);
	last := 0;
	for(i := 0; i < len runs; i++){
		r := runs[i];
		if(r.r.min.x < 0 || r.r.min.y < 0 || r.r.max.x > sz.x || r.r.max.y > sz.y || r.r.dx() <= 0 || r.r.dy() <= 0)
			return sprint("cell %d %q is at %d %d %d %d of a sheet of %d by %d", i, r.text,
				r.r.min.x, r.r.min.y, r.r.max.x, r.r.max.y, sz.x, sz.y);
		(w, q0, q1) := e->source(h, 0, r.r.min.add(Point(1, 1)));
		if(w == nil || w.text != r.text)
			return sprint("cell %d %q is not what source has there", i, r.text);
		if(q0 < last || q1 < q0 || q1 > len src)
			return sprint("cell %d %q is characters %d to %d, after %d", i, r.text, q0, q1, last);
		for(j := last; j < q0; j++)
			case src[j] {
			'\t' or ',' or ';' or '\n' or '\r' or '"' or 16rFEFF =>
				;
			* =>
				return sprint("character %d, %q, is in no cell", j, src[j:j+1]);
			}
		last = q1;
		if(src[q0:q1] != r.text && undouble(src[q0:q1]) != r.text)
			return sprint("cell %d %q is %q in the text", i, r.text, src[q0:q1]);
		(n, p, a0, a1) := e->placed(h, q0);
		if(n != 0 || p == nil || a0 != q0 || a1 != q1 || !p.r.eq(w.r))
			return sprint("cell %d %q is not placed where it is", i, r.text);
	}
	for(; last < len src; last++)
		case src[last] {
		'\t' or ',' or ';' or '\n' or '\r' or '"' or 16rFEFF =>
			;
		* =>
			return sprint("character %d, %q, at the end, is in no cell", last, src[last:last+1]);
		}
	for(k := 0; k < 5 && len runs > 0; k++){
		r := runs[rnd(len runs)];
		(ok, rs) := e->find(h, 0, lower(r.text));
		for(i = 0; i < len rs; i++)
			if(rs[i].eq(r.r))
				break;
		if(!ok || i == len rs)
			return sprint("%q is not found where it is", r.text);
	}
	return nil;
}

painting(h: int): string
{
	sz := e->sheetsize(h, 0);
	im := display.newimage(Rect((0, 0), (60 + rnd(300), 40 + rnd(200))), Draw->RGB24, 0, Draw->Blue);
	if(im == nil)
		return "no image";
	r := Rect((10, 10), (11 + rnd(im.r.dx() - 20), 11 + rnd(im.r.dy() - 20)));
	org := Point(rnd(sz.x), rnd(sz.y));
	if(rnd(4) == 0)
		org = Point(rnd(200) - 100, rnd(200) - 100);
	if((err := e->paint(h, 0, 100, im, r, org)) != nil)
		return "paint: " + err;
	# nothing outside r
	b := array[im.r.dx() * 3] of byte;
	for(y := 0; y < im.r.dy(); y++){
		im.readpixels(Rect((0, y), (im.r.dx(), y + 1)), b);
		for(x := 0; x < im.r.dx(); x++)
			if(!Point(x, y).in(r) && (b[3*x] != byte 16rFF || b[3*x+1] != byte 0 || b[3*x+2] != byte 0))
				return sprint("painted at %d %d, outside %d %d %d %d", x, y, r.min.x, r.min.y, r.max.x, r.max.y);
	}
	return nil;
}

calls(h: int)
{
	for(k := 0; k < 30; k++){
		hh := h;
		if(rnd(10) == 0)
			hh = wild();
		n := 0;
		if(rnd(10) == 0)
			n = wild();
		p := Point(wild(), wild());
		case rnd(9) {
		0 =>	e->source(hh, n, p);
		1 =>	e->placed(hh, wild());
		2 =>	e->lineat(hh, n, wild());
		3 =>	e->lineto(hh, wild());
		4 =>	e->linkat(hh, n, p);
		5 =>	e->links(hh);
		6 =>	e->find(hh, n, bits[rnd(len bits)]);
		7 =>	e->sheetsize(hh, n);
		8 =>	e->sheettext(hh, n);
		}
	}
}

one(b: array of byte, name: string): string
{
	src := string b;
	(h, err) := e->open(b, name, ref Style(1 + rnd(2000), nil, nil, nil, nil, nil, nil, 0));
	if(h < 0)
		return "open: " + err;
	for(k := 0; k < 3 && err == nil; k++){
		if((err = check(h, src)) == nil && (err = painting(h)) == nil)
			calls(h);
		if(err == nil)
			err = e->restyle(h, ref Style((array[] of {-5, 0, 1, 30, 5000, 100000, rnd(3000)})[rnd(7)],
				nil, nil, nil, nil, nil, nil, 0));
	}
	if(err != nil)
		err += sprint(" (at width %d)", e->sheetsize(h, 0).x);
	e->close(h);
	return err;
}

testFuzz(t: ref T)
{
	if(display == nil)
		t.skip("no /dev/draw");
	t.log(sprint("seed %d", seed));
	names := array[] of {"/x/a.csv", "/x/a.tsv", "/x/a.tab", "/x/a"};
	bad := 0;
	for(i := 0; i < rounds && bad < 5; i++){
		rand->init(seed + i);	# a round can be run alone: -n 1 -s seed
		b: array of byte;
		if(rnd(2))
			b = soup();
		else
			b = table();
		if(rnd(3) == 0)
			b = damage(b);
		name := names[rnd(len names)];
		err: string;
		{
			err = one(b, name);
		} exception s {
		"*" =>
			err = "raised " + s;
		}
		if(err != nil){
			bad++;
			s := string b;
			if(len s > 400)
				s = s[0:400] + "...";
			t.error(sprint("-n 1 -s %d: %s: %s, of %q", seed + i, name, err, s));
		}
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	rand = load Rand Rand->PATH;
	testing = load Testing Testing->PATH;
	arg := load Arg Arg->PATH;
	if(testing == nil || arg == nil || rand == nil){
		sys->fprint(sys->fildes(2), "tablefuzz_test: cannot load modules: %r\n");
		raise "fail:cannot load modules";
	}
	testing->init();
	seed = sys->millisec() & 16rFFFFFF;
	arg->init(args);
	while((c := arg->opt()) != 0)
		case c {
		'n' =>	rounds = int arg->earg();
		's' =>	seed = int arg->earg();
		'v' =>	testing->verbose(1);
		}

	display = Display.allocate(nil);
	if(display != nil){
		e = load Docengine "/dis/xenith/doc/tabdoc.dis";
		if(e == nil || e->init(display) != nil)
			raise "fail:cannot load the engine";
	}
	run("Fuzz", testFuzz);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
