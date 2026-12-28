implement Group;

#
# nn/group - lines "value # name" brought together by name: for each
# name its greatest value (or with -m the mean of its values)
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "nn.m";
	nn: Nn;

Group: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

G: adt {
	name:	string;
	n:	int;
	sum:	real;
	max:	real;
};

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr := sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	nn = load Nn Nn->PATH;
	if(nn == nil || bufio == nil){
		sys->fprint(stderr, "group: cannot load modules: %r\n");
		raise "fail:load";
	}
	nn->init();
	if(argv != nil)
		argv = tl argv;
	mean := 0;
	all := 0;
	for(; argv != nil && len hd argv == 2 && (hd argv)[0] == '-'; argv = tl argv)
		case hd argv {
		"-m" =>	mean = 1;
		"-a" =>	all = 1;
		* =>
			sys->fprint(stderr, "usage: nn/group [-m] [-a] [file ...]\n");
			raise "fail:usage";
		}
	if(argv == nil)
		argv = "/fd/0" :: nil;
	tab := array[4093] of list of ref G;
	order: list of ref G;	# newest first
	v := array[1] of real;
	for(; argv != nil; argv = tl argv){
		f := bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "group: %s: %r\n", hd argv);
			raise "fail:open";
		}
		for(lno := 1; (s := f.gets('\n')) != nil; lno++){
			(n, name) := nn->numbers(s, v);
			if(n == 0)
				continue;
			if(n != 1){
				sys->fprint(stderr, "group: %s:%d: not one number and a name\n", hd argv, lno);
				raise "fail:values";
			}
			h := 0;
			for(i := 0; i < len name; i++)
				h = (h*31 + name[i]) & 16r7fffffff;
			h %= len tab;
			g: ref G;
			for(l := tab[h]; l != nil; l = tl l)
				if((hd l).name == name){
					g = hd l;
					break;
				}
			if(g == nil){
				g = ref G(name, 0, 0.0, v[0]);
				tab[h] = g :: tab[h];
				order = g :: order;
			}
			g.n++;
			g.sum += v[0];
			if(v[0] > g.max)
				g.max = v[0];
		}
		if(f.flush() == Bufio->ERROR){
			sys->fprint(stderr, "group: %s: read error: %r\n", hd argv);
			raise "fail:read";
		}
		f.close();
	}
	# in the order the names first came
	rev: list of ref G;
	for(; order != nil; order = tl order)
		rev = hd order :: rev;
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	for(; rev != nil; rev = tl rev){
		g := hd rev;
		if(all)
			out.puts(sys->sprint("%g %g %d # %s\n", g.max, g.sum / real g.n, g.n, g.name));
		else if(mean)
			out.puts(sys->sprint("%g # %s\n", g.sum / real g.n, g.name));
		else
			out.puts(sys->sprint("%g # %s\n", g.max, g.name));
	}
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "group: write error: %r\n");
		raise "fail:write";
	}
}
