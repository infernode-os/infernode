implement Events;

#
# nn/events - a log's lines as "key event" lines: the key a field of
# the line, the event the line's shape, its numbers and long ids gone
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Events: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;

usage()
{
	sys->fprint(stderr, "usage: nn/events [-k field] [-s field] [-w words] [file ...]\n");
	raise "fail:usage";
}

isdigit(c: int): int
{
	return c >= '0' && c <= '9';
}

ishex(c: int): int
{
	return isdigit(c) || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F';
}

# a word's shape: each run of digits a 0; a word of eight or more
# that is all hex digits, an id, an X
shape(w: string): string
{
	if(len w >= 8){
		for(i := 0; i < len w && ishex(w[i]); i++)
			;
		if(i == len w)
			return "X";
	}
	s := "";
	for(i := 0; i < len w; i++){
		c := w[i];
		if(isdigit(c)){
			while(i+1 < len w && isdigit(w[i+1]))
				i++;
			c = '0';
		}else if(c == '#')
			c = '_';	# a # begins an example's name
		s[len s] = c;
	}
	return s;
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	arg := load Arg Arg->PATH;
	if(bufio == nil || arg == nil){
		sys->fprint(stderr, "events: cannot load modules: %r\n");
		raise "fail:load";
	}
	key := 0;
	skip := 1;
	words := 6;
	arg->init(argv);
	while((o := arg->opt()) != 0)
		case o {
		'k' =>	key = int arg->earg();
		's' =>	skip = int arg->earg();
		'w' =>	words = int arg->earg();
		* =>	usage();
		}
	argv = arg->argv();
	if(key < 0 || skip < 1 || words < 1)
		usage();
	if(argv == nil)
		argv = "/fd/0" :: nil;
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	for(; argv != nil; argv = tl argv){
		f := bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "events: %s: %r\n", hd argv);
			raise "fail:open";
		}
		while((s := f.gets('\n')) != nil){
			(n, l) := sys->tokenize(s, " \t\r\n");
			if(n == 0)
				continue;
			k := "-";
			ev := "";
			nw := 0;
			for(i := 1; l != nil; l = tl l){
				if(i == key)
					k = hd l;
				else if(i >= skip && nw < words){
					if(nw > 0)
						ev += "_";
					ev += shape(hd l);
					nw++;
				}
				i++;
			}
			if(ev == "")
				continue;
			out.puts(k + " " + ev + "\n");
		}
		if(f.flush() == Bufio->ERROR){
			sys->fprint(stderr, "events: %s: read error: %r\n", hd argv);
			raise "fail:read";
		}
		f.close();
	}
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "events: write error: %r\n");
		raise "fail:write";
	}
}
