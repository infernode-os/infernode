implement Tetrisplay;

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "nn.m";
	nn: Nn;
	Net: import nn;

include "tetrissim.m";
	sim: Tetrissim;
	Game, Move: import sim;

Tetrisplay: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;

Gamma: con 0.9;

usage()
{
	sys->fprint(stderr, "usage: nn/tetrisplay [-q] [-n games] [-s seed] [-m maxpieces] [-t ms] [-W width] [-H height] net\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	nn = load Nn Nn->PATH;
	sim = load Tetrissim Tetrissim->PATH;
	arg := load Arg Arg->PATH;
	if(nn == nil || sim == nil || arg == nil){
		sys->fprint(stderr, "tetrisplay: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	sim->init();

	W := Tetrissim->W;
	H := Tetrissim->H;
	quiet := 0;
	games := 1;
	seed := 1;
	maxpieces := 0;
	delay := 0;
	arg->init(argv);
	while((o := arg->opt()) != 0)
		case o {
		'q' =>	quiet = 1;
		'n' =>	games = int arg->earg();
		's' =>	seed = int arg->earg();
		'm' =>	maxpieces = int arg->earg();
		't' =>	delay = int arg->earg();
		'W' =>	W = int arg->earg();
		'H' =>	H = int arg->earg();
		* =>	usage();
		}
	argv = arg->argv();
	if(len argv != 1)
		usage();
	(net, e) := Net.read(hd argv);
	if(net == nil){
		sys->fprint(stderr, "tetrisplay: %s\n", e);
		raise "fail:net";
	}
	nin := sim->ninputs(W, H);
	if(net.nin() != nin || net.nout() != 1){
		sys->fprint(stderr, "tetrisplay: %s is not a net for a %d by %d board\n", hd argv, W, H);
		raise "fail:net";
	}

	for(n := 0; n < games; n++){
		g := Game.new(W, H, seed + n);
		while(maxpieces == 0 || g.npieces < maxpieces){
			mv := g.moves();
			nm := len mv;
			if(nm == 0){
				g.play(nil);
				break;
			}
			x := array[nm*nin] of real;
			for(i := 0; i < nm; i++)
				sim->encode(mv[i].rows, W, H, x[i*nin:]);
			v := net.run(x, nm);
			bi := 0;
			bv := -1e30;
			for(i = 0; i < nm; i++){
				# a row now against the board's worth, as
				# tetrislearn weighs them
				q := real mv[i].cleared + Gamma*v[i];
				if(q > bv){
					bv = q;
					bi = i;
				}
			}
			g.play(mv[bi]);
			if(!quiet){
				sys->print("%s\n", g.text());
				if(delay > 0)
					sys->sleep(delay);
			}
		}
		if(quiet)
			sys->print("%d %d\n", g.nrows, g.npieces);
		else if(g.over)
			sys->print("%s\n", g.text());
	}
}
