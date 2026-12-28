implement Sort;

include "sys.m";
	sys: Sys;
include "bufio.m";
include "draw.m";
include "arg.m";

Sort: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

usage()
{
	sys->fprint(sys->fildes(2), "usage: sort [-nr] [file]\n");
	raise "fail:usage";
}

Incr: con 2000;		# growth quantum for record array

init(nil : ref Draw->Context, args : list of string)
{
	bio : ref Bufio->Iobuf;

	sys = load Sys Sys->PATH;
	stderr := sys->fildes(2);
	bufio := load Bufio Bufio->PATH;
	if (bufio == nil) {
		sys->fprint(stderr, "sort: cannot load %s: %r\n", Bufio->PATH);
		raise "fail:bad module";
	}
	Iobuf: import bufio;
	arg := load Arg Arg->PATH;
	if (arg == nil) {
		sys->fprint(stderr, "sort: cannot load %s: %r\n", Arg->PATH);
		raise "fail:bad module";
	}

	nflag := 0;
	rflag := 0;
	arg->init(args);
	while ((opt := arg->opt()) != 0) {
		case opt {
		'n' =>
			nflag = 1;
		'r' =>
			rflag = 1;
		* =>
			usage();
		}
	}
	args = arg->argv();
	if (len args > 1)
		usage();
	if (args != nil) {
		bio = bufio->open(hd args, Bufio->OREAD);
		if (bio == nil) {
			sys->fprint(stderr, "sort: cannot open %s: %r\n", hd args);
			raise "fail:open file";
		}
	}
	else
		bio = bufio->fopen(sys->fildes(0), Bufio->OREAD);
	a := array[Incr] of string;
	n := 0;
	while ((s := bio.gets('\n')) != nil) {
		if (n >= len a) {
			b := array[len a + Incr] of string;
			b[0:] = a;
			a = b;
		}
		if (s[len s-1] == '\n')
			s = s[0:len s-1];
		a[n++] = s;
	}
	if(bio.flush() == Bufio->ERROR){
		sys->fprint(sys->fildes(2), "sort: read error: %r\n");
		raise "fail:read error";
	}
	# keys, not the lines, are compared; -n's are 64 bits, as a size or
	# a time in ms is
	key: array of big;
	if (nflag) {
		key = array[n] of big;
		for (i := 0; i < n; i++)
			key[i] = big a[i];
	}
	x := array[n] of int;
	for (i := 0; i < n; i++)
		x[i] = i;
	mergesort(a, key, rflag, x, array[n] of int, n);

	stdout := bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	for (i = 0; i < n; i++) {
		stdout.puts(a[x[i]]);
		stdout.putc('\n');
	}
	if(stdout.flush() == Bufio->ERROR){
		sys->fprint(sys->fildes(2), "sort: write error: %r\n");
		raise "fail:write error";
	}
}

# x is indices of a (and of key, if there is one)
mergesort(a: array of string, key: array of big, rev: int, x, y: array of int, r: int)
{
	if (r > 1) {
		m := (r-1)/2 + 1;
		mergesort(a, key, rev, x[0:m], y[0:m], m);
		mergesort(a, key, rev, x[m:r], y[m:r], r-m);
		y[0:] = x[0:r];
		for ((i, j, k) := (0, m, 0); i < m && j < r; k++) {
			# the second only if it is strictly before the first,
			# -r or not: the sort is stable
			(p, q) := (y[i], y[j]);
			if (rev)
				(p, q) = (q, p);
			after: int;
			if (key != nil)
				after = key[p] > key[q];
			else
				after = a[p] > a[q];
			if (after)
				x[k] = y[j++];
			else
				x[k] = y[i++];
		}
		if (i < m)
			x[k:] = y[i:m];
		else if (j < r)
			x[k:] = y[j:r];
	}
}
