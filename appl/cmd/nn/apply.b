implement Apply;

#
# nn/apply - a net's outputs for each line of inputs
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "nn.m";
	nn: Nn;
	Net: import nn;

Apply: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr := sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	nn = load Nn Nn->PATH;
	if(nn == nil || bufio == nil){
		sys->fprint(stderr, "apply: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	if(argv != nil)
		argv = tl argv;
	if(argv == nil){
		sys->fprint(stderr, "usage: nn/apply net [file ...]\n");
		raise "fail:usage";
	}
	(net, e) := Net.read(hd argv);
	if(net == nil){
		sys->fprint(stderr, "apply: %s\n", e);
		raise "fail:net";
	}
	argv = tl argv;
	if(argv == nil)
		argv = "/fd/0" :: nil;
	nin := net.nin();
	nout := net.nout();
	v := array[nin+nout] of real;
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	for(; argv != nil; argv = tl argv){
		f := bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "apply: %s: %r\n", hd argv);
			raise "fail:open";
		}
		for(lno := 1; (s := f.gets('\n')) != nil; lno++){
			# a # and what follows it name the line: copied to the output
			(n, label) := nn->numbers(s, v);
			if(n == 0)
				continue;
			# the outputs wanted may follow, as fit takes them
			if(n != nin && n != nin + nout){
				if(n < 0)
					sys->fprint(stderr, "apply: %s:%d: a word that is no number\n", hd argv, lno);
				else
					sys->fprint(stderr, "apply: %s:%d: %d numbers, not %d\n", hd argv, lno, n, nin);
				raise "fail:inputs";
			}
			x := v[0:nin];
			y := net.run(x, 1);
			for(i := 0; i < nout; i++){
				if(i > 0)
					out.puts(" ");
				out.puts(sys->sprint("%g", y[i]));
			}
			if(label != nil)
				out.puts(" # " + label);
			out.puts("\n");
		}
		if(f.flush() == Bufio->ERROR){
			sys->fprint(stderr, "apply: %s: read error: %r\n", hd argv);
			raise "fail:read";
		}
		f.close();
	}
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "apply: write error: %r\n");
		raise "fail:write";
	}
}
