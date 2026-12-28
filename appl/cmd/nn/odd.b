implement Odd;

#
# nn/odd - the lines of values that are out of the ordinary: a line's
# score is its worst value as a multiple of that value's mean over an
# ordinary set, and the bar is the score all but a share of the
# ordinary lines are under
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "nn.m";
	nn: Nn;

Odd: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;
Maxvalues: con 4096;

usage()
{
	sys->fprint(stderr, "usage: nn/odd [-q share] [-a] ordinary [file ...]\n");
	raise "fail:usage";
}

# a line's values and its name; nil at a line that has none
values(s, file: string, lno: int, buf: array of real): (array of real, string)
{
	(n, name) := nn->numbers(s, buf);
	if(n == 0)
		return (nil, nil);
	if(n < 0 || n > len buf){
		sys->fprint(stderr, "odd: %s:%d: not a line of values\n", file, lno);
		raise "fail:values";
	}
	v := array[n] of real;
	v[0:] = buf[0:n];
	return (v, name);
}

score(v, mean: array of real): (real, int)
{
	b := 0.0;
	w := 0;
	for(i := 0; i < len v && i < len mean; i++){
		x := v[i] / (mean[i] + 0.001);
		if(x > b){
			b = x;
			w = i;
		}
	}
	return (b, w+1);
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	nn = load Nn Nn->PATH;
	if(nn == nil || bufio == nil){
		sys->fprint(stderr, "odd: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	if(argv != nil)
		argv = tl argv;
	q := 0.001;
	all := 0;
	for(; argv != nil && len hd argv == 2 && (hd argv)[0] == '-'; argv = tl argv)
		case hd argv {
		"-a" =>
			all = 1;
		"-q" =>
			argv = tl argv;
			if(argv == nil)
				usage();
			q = real hd argv;
		* =>
			usage();
		}
	if(argv == nil || q < 0.0 || q >= 1.0)
		usage();
	buf := array[Maxvalues] of real;
	b := bufio->open(hd argv, Sys->OREAD);
	if(b == nil){
		sys->fprint(stderr, "odd: %s: %r\n", hd argv);
		raise "fail:open";
	}
	rows: list of array of real;
	nr := 0;
	mean: array of real;
	for(lno := 1; (s := b.gets('\n')) != nil; lno++){
		(v, nil) := values(s, hd argv, lno, buf);
		if(v == nil)
			continue;
		if(mean == nil)
			mean = array[len v] of {* => 0.0};
		if(len v != len mean){
			sys->fprint(stderr, "odd: %s:%d: %d values, not %d\n", hd argv, lno, len v, len mean);
			raise "fail:values";
		}
		for(i := 0; i < len v; i++)
			mean[i] += v[i];
		rows = v :: rows;
		nr++;
	}
	if(b.flush() == Bufio->ERROR){
		sys->fprint(stderr, "odd: %s: read error: %r\n", hd argv);
		raise "fail:read";
	}
	b.close();
	if(nr == 0){
		sys->fprint(stderr, "odd: %s: no lines of values\n", hd argv);
		raise "fail:values";
	}
	for(i := 0; i < len mean; i++)
		mean[i] /= real nr;
	# the bar: the greatest of the ordinary scores but for the share over it
	k := int (q * real nr) + 1;
	top := array[k] of {* => 0.0};	# the k greatest, least first
	for(; rows != nil; rows = tl rows){
		(x, nil) := score(hd rows, mean);
		if(x <= top[0])
			continue;
		for(j := 0; j+1 < k && top[j+1] < x; j++)
			top[j] = top[j+1];
		top[j] = x;
	}
	bar := top[0];
	argv = tl argv;
	if(argv == nil)
		argv = "/fd/0" :: nil;
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	for(; argv != nil; argv = tl argv){
		b = bufio->open(hd argv, Sys->OREAD);
		if(b == nil){
			sys->fprint(stderr, "odd: %s: %r\n", hd argv);
			raise "fail:open";
		}
		for(lno = 1; (s = b.gets('\n')) != nil; lno++){
			(v, name) := values(s, hd argv, lno, buf);
			if(v == nil)
				continue;
			if(len v != len mean){
				sys->fprint(stderr, "odd: %s:%d: %d values, not %d\n", hd argv, lno, len v, len mean);
				raise "fail:values";
			}
			(x, w) := score(v, mean);
			if(all || x > bar){
				out.puts(sys->sprint("%.2f %d", x, w));
				if(name != "")
					out.puts(" # " + name);
				out.puts("\n");
			}
		}
		if(b.flush() == Bufio->ERROR){
			sys->fprint(stderr, "odd: %s: read error: %r\n", hd argv);
			raise "fail:read";
		}
		b.close();
	}
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "odd: write error: %r\n");
		raise "fail:write";
	}
}
