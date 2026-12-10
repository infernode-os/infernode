implement Loss;

#
# nn/loss - how far a net is from each example: a line of the loss
# for a line of inputs and the outputs wanted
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

Loss: module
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
		sys->fprint(stderr, "loss: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	if(argv != nil)
		argv = tl argv;
	each := 0;
	if(argv != nil && hd argv == "-e"){
		each = 1;
		argv = tl argv;
	}
	if(argv == nil || (hd argv)[0] == '-'){
		sys->fprint(stderr, "usage: nn/loss [-e] net [file ...]\n");
		raise "fail:usage";
	}
	(net, e) := Net.read(hd argv);
	if(net == nil){
		sys->fprint(stderr, "loss: %s\n", e);
		raise "fail:net";
	}
	argv = tl argv;
	if(argv == nil)
		argv = "/fd/0" :: nil;
	nin := net.nin();
	nout := net.nout();
	x := array[nin] of real;
	y := array[nout] of real;
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	for(; argv != nil; argv = tl argv){
		f := bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "loss: %s: %r\n", hd argv);
			raise "fail:open";
		}
		for(lno := 1; (s := f.gets('\n')) != nil; lno++){
			# a # and what follows it name the line: copied to the output
			label := "";
			for(c := 0; c < len s; c++)
				if(s[c] == '#'){
					label = s[c:];
					if(label[len label-1] == '\n')
						label = label[0:len label-1];
					s = s[0:c];
					break;
				}
			(n, l) := sys->tokenize(s, " \t\r\n");
			if(n == 0)
				continue;
			if(n != nin + nout){
				sys->fprint(stderr, "loss: %s:%d: %d numbers, not %d\n", hd argv, lno, n, nin+nout);
				raise "fail:examples";
			}
			for(i := 0; i < nin; i++){
				x[i] = real hd l;
				l = tl l;
			}
			for(i = 0; i < nout; i++){
				y[i] = real hd l;
				l = tl l;
			}
			if(each){
				# each output's own error, squared
				p := net.run(x, 1);
				for(i = 0; i < nout; i++){
					if(i > 0)
						out.puts(" ");
					d := p[i] - y[i];
					out.puts(sys->sprint("%g", d*d));
				}
			}else
				out.puts(sys->sprint("%g", net.loss(x, y, 1)));
			if(label != nil)
				out.puts(" " + label);
			out.puts("\n");
		}
		f.close();
	}
	out.flush();
}
