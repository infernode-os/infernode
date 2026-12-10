implement Fit;

#
# nn/fit - fit a net to examples: lines of numbers, a net's inputs
# then the outputs wanted for them
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "nn.m";
	nn: Nn;
	Net: import nn;

Fit: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;
rstate := big 16r9e3779b97f4a7c15;

usage()
{
	sys->fprint(stderr, "usage: nn/fit [-l 'in hidden ... out'] [-a act] [-o outact] [-n epochs] [-b batch] [-r rate] [-s seed] net [file ...]\n");
	raise "fail:usage";
}

rnd(n: int): int
{
	x := rstate;
	x ^= x << 13;
	x ^= (x >> 7) & big 16r01ffffffffffffff;
	x ^= x << 17;
	rstate = x;
	return int ((x >> 16) & big 16r7fffffff) % n;
}

isnum(s: string): int
{
	c := s[0];
	return c >= '0' && c <= '9' || c == '-' || c == '+' || c == '.';
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	nn = load Nn Nn->PATH;
	arg := load Arg Arg->PATH;
	if(nn == nil || bufio == nil || arg == nil){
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
		e: string;
		(net, e) = Net.read(file);
		if(net == nil){
			sys->fprint(stderr, "fit: %s\n", e);
			raise "fail:net";
		}
	}
	rstate ^= big seed << 24;
	nin := net.nin();
	nout := net.nout();

	# the examples, in pieces
	xs: list of array of real;
	nex := 0;
	if(argv == nil)
		argv = "/fd/0" :: nil;
	for(; argv != nil; argv = tl argv){
		f := bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "fit: %s: %r\n", hd argv);
			raise "fail:open";
		}
		for(lno := 1; (s := f.gets('\n')) != nil; lno++){
			# a # and what follows it name the example, for apply and loss
			for(c := 0; c < len s; c++)
				if(s[c] == '#'){
					s = s[0:c];
					break;
				}
			(n, l) := sys->tokenize(s, " \t\r\n");
			if(n == 0)
				continue;
			if(n != nin + nout){
				sys->fprint(stderr, "fit: %s:%d: %d numbers, not %d\n", hd argv, lno, n, nin+nout);
				raise "fail:examples";
			}
			a := array[n] of real;
			for(i := 0; l != nil; l = tl l){
				if(!isnum(hd l)){
					sys->fprint(stderr, "fit: %s:%d: %s is no number\n", hd argv, lno, hd l);
					raise "fail:examples";
				}
				a[i++] = real hd l;
			}
			xs = a :: xs;
			nex++;
		}
		f.close();
	}
	if(nex == 0){
		sys->fprint(stderr, "fit: no examples\n");
		raise "fail:examples";
	}
	ex := array[nex] of array of real;
	for(i := nex-1; i >= 0; i--){
		ex[i] = hd xs;
		xs = tl xs;
	}
	if(batch > nex)
		batch = nex;

	bx := array[batch*nin] of real;
	by := array[batch*nout] of real;
	for(e := 1; e <= epochs; e++){
		# a new order each time through
		for(i = nex-1; i > 0; i--){
			j := rnd(i+1);
			t := ex[i];
			ex[i] = ex[j];
			ex[j] = t;
		}
		sum := 0.0;
		nb := 0;
		for(i = 0; i + batch <= nex; i += batch){
			for(k := 0; k < batch; k++){
				bx[k*nin:] = ex[i+k][0:nin];
				by[k*nout:] = ex[i+k][nin:];
			}
			sum += net.train(bx, by, batch, rate);
			nb++;
		}
		sys->print("%d %g\n", e, sum / real nb);
	}
	err := net.write(file);
	if(err != nil){
		sys->fprint(stderr, "fit: %s\n", err);
		raise "fail:write";
	}
}
