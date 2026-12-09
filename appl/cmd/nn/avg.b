implement Avg;

#
# nn/avg - the mean of networks of one shape: federated averaging
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "nn.m";
	nn: Nn;
	Net: import nn;

Avg: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;

usage()
{
	sys->fprint(stderr, "usage: nn/avg out net ...\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	nn = load Nn Nn->PATH;
	arg := load Arg Arg->PATH;
	if(nn == nil || arg == nil){
		sys->fprint(stderr, "avg: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	arg->init(argv);
	while(arg->opt() != 0)
		usage();
	argv = arg->argv();
	if(len argv < 2)
		usage();
	out := hd argv;
	argv = tl argv;

	# a running mean: the k'th net moves it 1/k of the way
	sum: ref Net;
	k := 0;
	for(; argv != nil; argv = tl argv){
		(n, e) := Net.read(hd argv);
		if(n == nil){
			sys->fprint(stderr, "avg: %s\n", e);
			raise "fail:net";
		}
		k++;
		if(sum == nil){
			sum = n;
			continue;
		}
		{
			sum.blend(n, 1.0 / real k);
		} exception {
		"nn:*" =>
			sys->fprint(stderr, "avg: %s is not of the shape of %s\n", hd argv, out);
			raise "fail:shape";
		}
	}
	e := sum.write(out);
	if(e != nil){
		sys->fprint(stderr, "avg: %s\n", e);
		raise "fail:write";
	}
}
