implement Tetrislearn;

#
# A network that learns Tetris by playing it.  It is given a board
# after a piece has landed, as cells, and says how much reward it
# expects from there; it plays by trying every place for the piece
# and taking the board it values most.  It learns from its own games:
# the value of a board is moved towards what the board turned out to
# be worth, the rewards that followed it (temporal differences with
# eligibility, on afterstates).  Nothing of the game is told to it but
# the cells, a reward for each piece placed and each row cleared, and
# that the game ended.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "math.m";
	math: Math;

include "nn.m";
	nn: Nn;
	Net: import nn;

include "tetrissim.m";
	sim: Tetrissim;
	Game, Move: import sim;

Tetrislearn: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

# a board the player chose, and what it turned out to be worth
Sample: adt {
	rows:	array of int;
	target:	real;
};

Chunk: con 256;		# boards of a game kept before they are valued
Memsize: con 30000;	# boards remembered
Batch: con 64;		# of them to a step
Warmup: con 1000;	# remembered before the first step
Rate: con 0.001;
Gamma: con 0.9;		# what a reward a move later is worth now; tetrisplay's too
Lambda: con 0.8;	# how far the outcome is believed over the net
Rowreward: con 1.0;
Piecereward: con 0.1;
Deathcost: con 1.0;

stderr: ref Sys->FD;
mem: array of ref Sample;
nmem := 0;
memi := 0;
rstate := big 16r9e3779b97f4a7c15;
W := Tetrissim->W;
H := Tetrissim->H;

usage()
{
	sys->fprint(stderr, "usage: nn/tetrislearn [-g games] [-s seed] [-f filters] [-W width] [-H height] [-j grid -n name] net\n");
	raise "fail:usage";
}

# what a board turned out to be worth: the reward that followed, and
# then part what the net said of the next board, part what that board
# turned out to be worth
back(rew, val, ret: real): real
{
	return rew + Gamma*((1.0-Lambda)*val + Lambda*ret);
}

remember(s: ref Sample)
{
	mem[memi] = s;
	memi = (memi+1) % len mem;
	if(nmem < len mem)
		nmem++;
}

# a board seen in a mirror is as good a board
flip(rows: array of int): array of int
{
	r := array[len rows] of int;
	for(y := 0; y < len rows; y++){
		v := 0;
		for(x := 0; x < W; x++)
			if(rows[y] & (1<<x))
				v |= 1 << (W-1-x);
		r[y] = v;
	}
	return r;
}

uniform(): real
{
	x := rstate;
	x ^= x << 13;
	x ^= (x >> 7) & big 16r01ffffffffffffff;
	x ^= x << 17;
	rstate = x;
	return real ((x >> 11) & big 16r1fffffffffffff) / 9007199254740992.0;
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	math = load Math Math->PATH;
	nn = load Nn Nn->PATH;
	sim = load Tetrissim Tetrissim->PATH;
	arg := load Arg Arg->PATH;
	if(nn == nil || sim == nil || arg == nil){
		sys->fprint(stderr, "tetrislearn: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	sim->init();

	games := -1;
	seed := 1;
	filters := 8;
	grid, name: string;
	arg->init(argv);
	while((o := arg->opt()) != 0)
		case o {
		'g' =>	games = int arg->earg();
		's' =>	seed = int arg->earg();
		'f' =>	filters = int arg->earg();
		'W' =>	W = int arg->earg();
		'H' =>	H = int arg->earg();
		'j' =>	grid = arg->earg();
		'n' =>	name = arg->earg();
		* =>	usage();
		}
	argv = arg->argv();
	if(len argv != 1 || filters < 1 || W < 4 || W > 30 || H < 4)
		usage();
	if((grid == nil) != (name == nil) || name != nil && !goodname(name))
		usage();
	file := hd argv;

	nin := sim->ninputs(W, H);
	net: ref Net;
	if(sys->open(file, Sys->OREAD) != nil){
		e: string;
		(net, e) = Net.read(file);
		if(net == nil){
			sys->fprint(stderr, "tetrislearn: %s\n", e);
			raise "fail:net";
		}
		if(net.nin() != nin || net.nout() != 1){
			sys->fprint(stderr, "tetrislearn: %s is not a net for a %d by %d board\n", file, W, H);
			raise "fail:net";
		}
	}else{
		# filters that each look at three cells by three, the walls
		# and floor among them, the same everywhere on the board;
		# how much each finds in each column; and two layers to
		# weigh that up
		nn->seed(seed);
		net = Net.empty(nin);
		net.conv(H+2, W+2, 1, 3, 3, filters, Nn->Relu);
		net.pool(H, W, filters, H, 1);
		net.dense(64, Nn->Relu);
		net.dense(1, Nn->Linear);
	}
	rstate ^= big seed << 24;
	if(grid != nil){
		# a grid's nodes begin from its net, so that their weights
		# can be averaged; it waits for one to be there
		sys->create(grid + "/nodes", Sys->OREAD, Sys->DMDIR|8r775);
		while(adopt(net, grid) == nil){
			if(lasterr != nil){
				sys->fprint(stderr, "tetrislearn: %s\n", lasterr);
				raise "fail:grid";
			}
			sys->sleep(1000);
		}
	}
	if(games == 0){
		e := net.write(file);
		if(e != nil){
			sys->fprint(stderr, "tetrislearn: %s\n", e);
			raise "fail:write";
		}
		return;
	}

	mem = array[Memsize] of ref Sample;
	bx := array[Batch*nin] of real;
	by := array[Batch] of real;
	traj := array[Chunk] of ref Sample;
	rew := array[Chunk] of real;	# of the move after each board
	val := array[Chunk] of real;	# and what the net said of the board it left

	ngames := 0;
	srows := 0;
	spieces := 0;
	sloss := 0.0;
	nloss := 0;
	best := 0;
	t0 := sys->millisec();
	tlast := t0;
	sys->print("# games rows/game pieces/game most-rows loss seconds\n");
	for(game := 1; games < 0 || game <= games; game++){
		g := Game.new(W, H, seed*1000003 + game);
		nt := 0;
		for(;;){
			mv := g.moves();
			nm := len mv;
			if(nm == 0)
				break;
			x := array[nm*nin] of real;
			for(i := 0; i < nm; i++)
				sim->encode(mv[i].rows, W, H, x[i*nin:]);
			v := net.run(x, nm);
			bi := 0;
			bv := -1e30;
			for(i = 0; i < nm; i++){
				q := Rowreward*real mv[i].cleared + Gamma*v[i];
				if(q > bv){
					bv = q;
					bi = i;
				}
			}
			if(nt > 0){
				rew[nt-1] = Piecereward + Rowreward*real mv[bi].cleared;
				val[nt-1] = v[bi];
			}
			if(nt == Chunk){
				# a long game: what its boards so far were worth,
				# taking the net's word for the last of them
				ret := val[nt-2];
				for(i = nt-2; i >= 0; i--){
					ret = back(rew[i], val[i], ret);
					traj[i].target = ret;
					remember(traj[i]);
				}
				traj[0] = traj[nt-1];
				nt = 1;
			}
			traj[nt++] = ref Sample(mv[bi].rows, 0.0);
			g.play(mv[bi]);

			if(nmem >= Warmup){
				for(i = 0; i < Batch; i++){
					m := mem[int (uniform() * real nmem) % nmem];
					if(uniform() < 0.5)
						sim->encode(flip(m.rows), W, H, bx[i*nin:]);
					else
						sim->encode(m.rows, W, H, bx[i*nin:]);
					by[i] = m.target;
				}
				sloss += net.train(bx, by, Batch, Rate);
				nloss++;
			}
		}
		# the game is lost: the last board was worth that, and the
		# ones before it what followed them
		ret := -Deathcost;
		for(i := nt-1; i >= 0; i--){
			if(i < nt-1)
				ret = back(rew[i], val[i], ret);
			traj[i].target = ret;
			remember(traj[i]);
		}

		ngames++;
		srows += g.nrows;
		spieces += g.npieces;
		if(g.nrows > best)
			best = g.nrows;
		now := sys->millisec();
		if(ngames >= 20 || now - tlast >= 30000 || game == games){
			l := 0.0;
			if(nloss > 0)
				l = sloss / real nloss;
			sys->print("%d %.1f %.1f %d %.4f %d\n", game,
				real srows / real ngames, real spieces / real ngames,
				best, l, (now - t0)/1000);
			ngames = srows = spieces = nloss = 0;
			sloss = 0.0;
			tlast = now;
			e := net.write(file);
			if(e != nil){
				sys->fprint(stderr, "tetrislearn: %s\n", e);
				raise "fail:write";
			}
			if(grid != nil){
				# what this node has learned, for the grid's mean;
				# then the mean, when there is a new one
				e = net.write(grid + "/nodes/" + name + ".nn");
				if(e != nil)
					sys->fprint(stderr, "tetrislearn: %s\n", e);
				adopt(net, grid);
				if(lasterr != nil)
					sys->fprint(stderr, "tetrislearn: %s\n", lasterr);
			}
		}
	}
}

# the grid's net as last adopted
seen: Sys->Dir;
lasterr: string;

# take the grid's net if it is new since the last: nil if there is
# none, or none new; lasterr set if it is not a net for this one
adopt(net: ref Net, grid: string): ref Net
{
	lasterr = nil;
	f := grid + "/net.nn";
	(ok, d) := sys->stat(f);
	if(ok < 0)
		return nil;
	if(d.qid.path == seen.qid.path && d.qid.vers == seen.qid.vers && d.mtime == seen.mtime && d.length == seen.length)
		return nil;
	(g, e) := Net.read(f);
	if(g == nil){
		# being replaced as it was read: the next time
		if(sys->stat(f).t0 < 0)
			return nil;
		lasterr = e;
		return nil;
	}
	{
		net.blend(g, 1.0);
	} exception {
	"nn:*" =>
		lasterr = f + ": not a net of this shape";
		return nil;
	}
	seen = d;
	return g;
}

# a node's name is a file's
goodname(s: string): int
{
	if(s == "" || s == "." || s == ".." || len s > 64)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '/' || s[i] <= ' ')
			return 0;
	return 1;
}
