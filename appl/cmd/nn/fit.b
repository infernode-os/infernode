implement Fit;

#
# nn/fit - fit a net to examples: lines of numbers, a net's inputs
# then the outputs wanted for them
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "nn.m";
	nn: Nn;
	Net, Examples: import nn;

Fit: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;

usage()
{
	sys->fprint(stderr, "usage: nn/fit [-l 'in hidden ... out'] [-a act] [-o outact] [-n epochs] [-b batch] [-r rate] [-s seed] [-t held] net [file ...]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	nn = load Nn Nn->PATH;
	arg := load Arg Arg->PATH;
	if(nn == nil || arg == nil){
		sys->fprint(stderr, "fit: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();

	layers: string;
	hidden := Nn->Tanh;
	out := Nn->Linear;
	epochs := 100;
	batch := 32;
	rate := 0.001;
	seed := 1;
	held: string;
	arg->init(argv);
	while((o := arg->opt()) != 0)
		case o {
		'l' =>	layers = arg->earg();
		'a' =>
			hidden = nn->actnum(arg->earg());
			if(hidden < 0)
				usage();
		'o' =>
			out = nn->actnum(arg->earg());
			if(out < 0)
				usage();
		'n' =>	epochs = int arg->earg();
		'b' =>	batch = int arg->earg();
		'r' =>	rate = real arg->earg();
		's' =>	seed = int arg->earg();
		't' =>	held = arg->earg();
		* =>	usage();
		}
	argv = arg->argv();
	if(argv == nil || batch < 1)
		usage();
	file := hd argv;
	argv = tl argv;

	net: ref Net;
	if(layers != nil){
		(n, l) := sys->tokenize(layers, " \t,");
		if(n < 2)
			usage();
		sizes := array[n] of int;
		for(i := 0; l != nil; l = tl l){
			sizes[i] = int hd l;
			if(sizes[i] < 1)
				usage();
			i++;
		}
		nn->seed(seed);
		net = Net.new(sizes, hidden, out);
	}else{
		nn->seed(seed);
		e: string;
		(net, e) = Net.read(file);
		if(net == nil){
			sys->fprint(stderr, "fit: %s\n", e);
			raise "fail:net";
		}
	}
	{
		if(argv == nil)
			argv = "/fd/0" :: nil;
		(ex, xerr) := Examples.read(argv, net.nin(), net.nout());
		if(ex == nil){
			sys->fprint(stderr, "fit: %s\n", xerr);
			raise "fail:examples";
		}
		hx: ref Examples;
		if(held != nil){
			# examples it is not fitted to: its loss on them after each pass
			(hx, xerr) = Examples.read(held :: nil, net.nin(), net.nout());
			if(hx == nil){
				sys->fprint(stderr, "fit: %s\n", xerr);
				raise "fail:examples";
			}
		}
		for(e := 1; e <= epochs; e++){
			l := net.pass(ex, batch, rate);
			if(hx != nil)
				sys->print("%d %g %g\n", e, l, net.loss(hx.x, hx.y, hx.n));
			else
				sys->print("%d %g\n", e, l);
		}
	} exception e {
	"out of memory*" =>
		# nothing is written: a net that was there is as it was
		sys->fprint(stderr, "fit: %s: the examples and the net do not fit (a number is 8 bytes; emu -pheap= sets the heap's size)\n", e);
		raise "fail:memory";
	}
	err := net.write(file);
	if(err != nil){
		sys->fprint(stderr, "fit: %s\n", err);
		raise "fail:write";
	}
}
