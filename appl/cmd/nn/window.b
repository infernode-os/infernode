implement Window;

#
# nn/window - "key event" lines as examples for a net that says what
# comes next: the events before each event of its key, then the event
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Window: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;

# a string's place among strings: small open hash tables
Tab: adt {
	keys:	array of list of (string, int);
	n:	int;
	find:	fn(t: self ref Tab, s: string): int;	# -1 if not there
	add:	fn(t: self ref Tab, s: string, v: int);
};

hash(s: string, n: int): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h*31 + s[i]) & 16r7fffffff;
	return h % n;
}

Tab.find(t: self ref Tab, s: string): int
{
	for(l := t.keys[hash(s, len t.keys)]; l != nil; l = tl l){
		(k, v) := hd l;
		if(k == s)
			return v;
	}
	return -1;
}

Tab.add(t: self ref Tab, s: string, v: int)
{
	h := hash(s, len t.keys);
	t.keys[h] = (s, v) :: t.keys[h];
	t.n++;
}

usage()
{
	sys->fprint(stderr, "usage: nn/window [-k n] vocabulary [file ...]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil){
		sys->fprint(stderr, "window: cannot load bufio: %r\n");
		raise "fail:load";
	}
	if(argv != nil)
		argv = tl argv;
	K := 3;
	if(argv != nil && hd argv == "-k"){
		if(tl argv == nil)
			usage();
		K = int hd tl argv;
		argv = tl tl argv;
	}
	if(argv == nil || K < 1 || K > 64)
		usage();

	# the vocabulary: place 0 an event not in it, 1 before the first
	voc := ref Tab(array[1021] of list of (string, int), 0);
	V := 2;
	f := bufio->open(hd argv, Sys->OREAD);
	if(f == nil){
		sys->fprint(stderr, "window: %s: %r\n", hd argv);
		raise "fail:open";
	}
	while((s := f.gets('\n')) != nil){
		(n, l) := sys->tokenize(s, " \t\r\n");
		if(n == 0 || voc.find(hd l) >= 0)
			continue;
		voc.add(hd l, V++);
	}
	if(f.flush() == Bufio->ERROR){
		sys->fprint(stderr, "window: %s: read error: %r\n", hd argv);
		raise "fail:read";
	}
	f.close();
	if(V == 2){
		sys->fprint(stderr, "window: %s: no words\n", hd argv);
		raise "fail:vocabulary";
	}
	# each place's values, as text
	oh := array[V] of string;
	for(i := 0; i < V; i++){
		t := "";
		for(j := 0; j < V; j++)
			if(j == i)
				t += "1 ";
			else
				t += "0 ";
		oh[i] = t;
	}

	argv = tl argv;
	if(argv == nil)
		argv = "/fd/0" :: nil;
	keys := ref Tab(array[4093] of list of (string, int), 0);
	hist: array of array of int;	# a key's last K events, newest first
	hist = array[64] of array of int;
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	for(; argv != nil; argv = tl argv){
		f = bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "window: %s: %r\n", hd argv);
			raise "fail:open";
		}
		for(lno := 1; (s = f.gets('\n')) != nil; lno++){
			(n, l) := sys->tokenize(s, " \t\r\n");
			if(n == 0)
				continue;
			if(n != 2){
				sys->fprint(stderr, "window: %s:%d: %d words, not a key and an event\n", hd argv, lno, n);
				raise "fail:events";
			}
			key := hd l;
			e := voc.find(hd tl l);
			if(e < 0)
				e = 0;
			k := keys.find(key);
			if(k < 0){
				k = keys.n;
				keys.add(key, k);
				if(k >= len hist){
					nh := array[2*len hist] of array of int;
					nh[0:] = hist;
					hist = nh;
				}
				hist[k] = array[K] of {* => 1};
			}
			h := hist[k];
			for(c := 0; c < K; c++)
				out.puts(oh[h[c]]);
			out.puts(oh[e]);
			out.puts("# " + key + "\n");
			for(c = K-1; c > 0; c--)
				h[c] = h[c-1];
			h[0] = e;
		}
		if(f.flush() == Bufio->ERROR){
			sys->fprint(stderr, "window: %s: read error: %r\n", hd argv);
			raise "fail:read";
		}
		f.close();
	}
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "window: write error: %r\n");
		raise "fail:write";
	}
}
