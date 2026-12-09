implement TetrissimTest;

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "tetrissim.m";
	sim: Tetrissim;
	Game, Move: import sim;

TetrissimTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/tetrissim_test.b";

passed := 0;
failed := 0;
skipped := 0;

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

# on an empty board each shape has as many drops as its rotations
# have columns to stand in
testMoves(t: ref T)
{
	want := array[] of {7+10, 9, 8+9+8+9, 8+9, 8+9, 8+9+8+9, 8+9+8+9};
	for(s := 0; s < Tetrissim->Nshapes; s++){
		g := Game.new(10, 22, 1);
		g.curr = s;
		mv := g.moves();
		t.asserteq(len mv, want[s], sys->sprint("shape %d: drops", s));
		for(i := 0; i < len mv; i++){
			cells := 0;
			for(y := 0; y < 22; y++)
				for(x := 0; x < 10; x++)
					if(mv[i].rows[y] & (1<<x))
						cells++;
			if(cells != 4)
				t.error(sys->sprint("shape %d drop %d: %d cells", s, i, cells));
			if(mv[i].rows[21] == 0)
				t.error(sys->sprint("shape %d drop %d: not on the floor", s, i));
			if(mv[i].cleared != 0)
				t.error(sys->sprint("shape %d drop %d: cleared a row", s, i));
		}
	}
	t.asserteq(sim->nrots(0), 2, "nrots of the bar");
	t.asserteq(sim->nrots(2), 4, "nrots of the T");
	t.asserteq(sim->nrots(9), 0, "nrots of no shape");
}

# a bar stood in the last column of two rows otherwise full clears
# both, and what was above comes down
testClear(t: ref T)
{
	g := Game.new(10, 22, 1);
	g.rows[21] = 16r1ff;
	g.rows[20] = 16r1ff;
	g.rows[19] = 16r001;
	g.curr = 0;
	found := 0;
	for(mv := g.moves(); len mv > 0; mv = mv[1:]){
		m := mv[0];
		if(m.cleared == 0)
			continue;
		found++;
		t.asserteq(m.cleared, 2, "rows cleared");
		t.asserteq(m.rows[21], 16r201, "what was above, and the bar's rest, on the floor");
		t.asserteq(m.rows[20], 16r200, "the bar's top");
		t.asserteq(m.rows[19], 0, "nothing above");
		g.play(m);
		t.asserteq(g.nrows, 2, "the game's rows");
		t.asserteq(g.npieces, 1, "the game's pieces");
		break;
	}
	t.asserteq(found, 1, "one drop clears");
}

# a drop that would rest above the top is no move; with none the game
# is over
testOver(t: ref T)
{
	g := Game.new(10, 22, 1);
	for(y := 0; y < 22; y++)
		g.rows[y] = 16r3fe;		# all but column 0, to the top
	g.curr = 1;				# the square: nowhere
	t.asserteq(len g.moves(), 0, "no room for the square");
	g.curr = 0;				# the bar stands in column 0
	mv := g.moves();
	t.asserteq(len mv, 1, "one place for the bar");
	t.asserteq(mv[0].cleared, 4, "and it clears four");
	g.curr = 1;
	g.play(nil);
	t.assert(g.over, "over");
	t.asserteq(len g.moves(), 0, "no moves when over");
}

# pieces fall straight: a bar is not slid under an overhang
testStraight(t: ref T)
{
	g := Game.new(10, 22, 1);
	g.rows[20] = 16r00f;		# a roof over columns 0-3 of the floor row
	g.curr = 0;
	for(mv := g.moves(); len mv > 0; mv = mv[1:])
		if(mv[0].rows[21] & 16r00f)
			t.error("a piece under the roof");
}

testSeed(t: ref T)
{
	a := Game.new(10, 22, 5);
	b := Game.new(10, 22, 5);
	c := Game.new(10, 22, 6);
	same := 1;
	differ := 0;
	seen := array[Tetrissim->Nshapes] of {* => 0};
	for(i := 0; i < 200; i++){
		if(a.curr != b.curr)
			same = 0;
		if(a.curr != c.curr)
			differ = 1;
		seen[a.curr]++;
		a.play(a.moves()[0]);
		b.play(b.moves()[0]);
		c.play(c.moves()[0]);
		if(a.over || b.over || c.over)
			break;
		a.rows = array[22] of {* => 0};
		b.rows = array[22] of {* => 0};
		c.rows = array[22] of {* => 0};
	}
	t.assert(same, "same seed, same pieces");
	t.assert(differ, "another seed, other pieces");
	for(i = 0; i < len seen; i++)
		t.assert(seen[i] > 10, sys->sprint("shape %d dealt %d times in 200", i, seen[i]));
}

testEncode(t: ref T)
{
	t.asserteq(sim->ninputs(10, 22), 12*24, "ninputs");
	rows := array[3] of {* => 0};
	rows[2] = 5;
	x := array[sim->ninputs(4, 3)] of {* => 9.0};
	sim->encode(rows, 4, 3, x);
	want := array[] of {
		1, 0, 0, 0, 0, 1,
		1, 0, 0, 0, 0, 1,
		1, 0, 0, 0, 0, 1,
		1, 1, 0, 1, 0, 1,
		1, 1, 1, 1, 1, 1,
	};
	t.asserteq(len x, len want, "values");
	for(i := 0; i < len want; i++)
		if(x[i] != real want[i])
			t.error(sys->sprint("value %d is %g", i, x[i]));
}

testText(t: ref T)
{
	g := Game.new(4, 4, 1);
	g.rows[3] = 3;
	t.assertseq(g.text(), "....\n....\n....\n##..\npieces 0 rows 0\n", "text");
	ok := 0;
	{
		Game.new(3, 22, 1);
	} exception {
	"tetrissim:*" =>
		ok = 1;
	}
	t.assert(ok, "a board too narrow refused");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	sim = load Tetrissim Tetrissim->PATH;

	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(sim == nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Tetrissim->PATH);
		raise "fail:cannot load tetrissim";
	}

	testing->init();
	sim->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Moves", testMoves);
	run("Clear", testClear);
	run("Over", testOver);
	run("Straight", testStraight);
	run("Seed", testSeed);
	run("Encode", testEncode);
	run("Text", testText);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
