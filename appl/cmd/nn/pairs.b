implement Pairs;

#
# nn/pairs - how unlikely each event is after the one before it, by
# counting: the simple model a net over nn/window's examples is to be
# set beside.  The same lines nn/loss prints.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "math.m";
	math: Math;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Pairs: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;

Tab: adt {
	keys:	array of list of ref (string, int);
	find:	fn(t: self ref Tab, s: string, make: int): ref (string, int);
};

Tab.find(t: self ref Tab, s: string, make: int): ref (string, int)
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h*31 + s[i]) & 16r7fffffff;
	h %= len t.keys;
	for(l := t.keys[h]; l != nil; l = tl l)
		if((hd l).t0 == s)
			return hd l;
	if(!make)
		return nil;
	e := ref (s, 0);
	t.keys[h] = e :: t.keys[h];
	return e;
}

# a key's last event, kept as a table from key to event
last(t: array of list of (string, string), key: string): string
{
	h := 0;
	for(i := 0; i < len key; i++)
		h = (h*31 + key[i]) & 16r7fffffff;
	for(l := t[h % len t]; l != nil; l = tl l){
		(k, e) := hd l;
		if(k == key)
			return e;
	}
	return "^";
}

setlast(t: array of list of (string, string), key, ev: string)
{
	h := 0;
	for(i := 0; i < len key; i++)
		h = (h*31 + key[i]) & 16r7fffffff;
	h %= len t;
	nl: list of (string, string);
	for(l := t[h]; l != nil; l = tl l){
		(k, nil) := hd l;
		if(k != key)
			nl = hd l :: nl;
	}
	t[h] = (key, ev) :: nl;
}

events(file: string, f: ref Iobuf, lno: int): (string, string, int)
{
	for(;;){
		s := f.gets('\n');
		if(s == nil)
			return (nil, nil, 0);
		(n, l) := sys->tokenize(s, " \t\r\n");
		if(n == 0)
			continue;
		if(n != 2){
			sys->fprint(stderr, "pairs: %s:%d: %d words, not a key and an event\n", file, lno, n);
			raise "fail:events";
		}
		return (hd l, hd tl l, 1);
	}
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	math = load Math Math->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil || math == nil){
		sys->fprint(stderr, "pairs: cannot load modules: %r\n");
		raise "fail:load";
	}
	if(argv != nil)
		argv = tl argv;
	if(argv == nil || hd argv != nil && (hd argv)[0] == '-'){
		sys->fprint(stderr, "usage: nn/pairs ordinary ... < events\n");
		raise "fail:usage";
	}
	pair := ref Tab(array[16381] of list of ref (string, int));	# "before after" -> times
	before := ref Tab(array[4093] of list of ref (string, int));	# before -> times
	seen := ref Tab(array[4093] of list of ref (string, int));
	V := 0;
	for(; argv != nil; argv = tl argv){
		f := bufio->open(hd argv, Sys->OREAD);
		if(f == nil){
			sys->fprint(stderr, "pairs: %s: %r\n", hd argv);
			raise "fail:open";
		}
		lasts := array[4093] of list of (string, string);
		for(lno := 1;; lno++){
			(key, ev, ok) := events(hd argv, f, lno);
			if(!ok)
				break;
			p := last(lasts, key);
			pair.find(p + " " + ev, 1).t1++;
			before.find(p, 1).t1++;
			e := seen.find(ev, 1);
			if(e.t1++ == 0)
				V++;
			setlast(lasts, key, ev);
		}
		if(f.flush() == Bufio->ERROR){
			sys->fprint(stderr, "pairs: %s: read error: %r\n", hd argv);
			raise "fail:read";
		}
		f.close();
	}
	in := bufio->fopen(sys->fildes(0), Sys->OREAD);
	out := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	lasts := array[4093] of list of (string, string);
	for(lno := 1;; lno++){
		(key, ev, ok) := events("/fd/0", in, lno);
		if(!ok)
			break;
		p := last(lasts, key);
		c := 0;
		t := 0;
		e := pair.find(p + " " + ev, 0);
		if(e != nil)
			c = e.t1;
		e = before.find(p, 0);
		if(e != nil)
			t = e.t1;
		# one added to every count, an event never seen among them
		out.puts(sys->sprint("%g # %s\n", -math->log(real (c + 1) / real (t + V + 1)), key));
		setlast(lasts, key, ev);
	}
	if(in.flush() == Bufio->ERROR){
		sys->fprint(stderr, "pairs: %s: read error: %r\n", "/fd/0");
		raise "fail:read";
	}
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "pairs: write error: %r\n");
		raise "fail:write";
	}
}
