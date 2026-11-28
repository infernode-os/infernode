# apply cmd to args list read from stdin
# obc
implement Xargs;

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "string.m";
	str: String;
include "arg.m";

Xargs: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;
waitfd: ref Sys->FD;

usage()
{
	sys->fprint(stderr, "usage: xargs [-n count] command [arg ...]\n");
	raise "fail:usage";
}

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		fatal(sys->sprint("can't load %s: %r", Bufio->PATH));
	str = load String String->PATH;
	if(str == nil)
		fatal(sys->sprint("can't load %s: %r", String->PATH));
	arg := load Arg Arg->PATH;
	if(arg == nil)
		fatal(sys->sprint("can't load %s: %r", Arg->PATH));

	# a count of 0 is one run for each line, as xargs has always done
	count := 0;
	arg->init(args);
	arg->setusage("xargs [-n count] command [arg ...]");
	while((o := arg->opt()) != 0)
		case o {
		'n' =>
			s := arg->earg();
			(count, s) = str->toint(s, 10);
			if(s != nil || count < 1)
				usage();
		* =>
			usage();
		}
	args = arg->argv();
	arg = nil;
	if(args == nil)
		usage();

	cmd := hd args;
	args = tl args;
	if(len cmd < 4 || cmd[len cmd -4:] != ".dis")
		cmd += ".dis";
	path := cmd;
	if((load Command path) == nil){
		path = "/dis/"+cmd;
		if((load Command path) == nil)
			fatal(sys->sprint("can't load %s: %r", cmd));
	}

	waitfd = sys->open("#p/"+string sys->pctl(0, nil)+"/wait", Sys->OREAD);
	if(waitfd == nil)
		fatal(sys->sprint("can't open wait file: %r"));

	b := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	if(b == nil)
		fatal(sys->sprint("no standard input: %r"));

	bad := "";
	words: list of string;	# gathered, in reverse
	nwords := 0;
	while((t := b.gets('\n')) != nil){
		if(t[len t - 1] == '\n')
			t = t[0:len t - 1];
		for(l := str->unquoted(t); l != nil; l = tl l){
			words = hd l :: words;
			nwords++;
		}
		if(nwords == 0 || (count != 0 && nwords < count))
			continue;
		if((s := run(ctxt, path, cmd, args, rev(words))) != nil)
			bad = s;
		(words, nwords) = (nil, 0);
	}
	if(nwords != 0 && (s := run(ctxt, path, cmd, args, rev(words))) != nil)
		bad = s;
	if(bad != nil)
		raise "fail:"+bad;
}

# run the command in a process of its own, as the shell does, so that a
# command that exits or raises ends that run and not xargs
run(ctxt: ref Draw->Context, path, cmd: string, args, words: list of string): string
{
	argv := cmd :: append(args, words);
	pidc := chan of int;
	spawn runcmd(ctxt, path, argv, pidc);
	return waitfor(<-pidc);
}

runcmd(ctxt: ref Draw->Context, path: string, argv: list of string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	c := load Command path;
	if(c == nil){
		sys->fprint(stderr, "xargs: can't load %s: %r\n", path);
		raise "fail:load";
	}
	c->init(ctxt, argv);
}

# the status of the process pid: nil if it ended well
waitfor(pid: int): string
{
	buf := array[Sys->WAITLEN] of byte;
	for(;;){
		n := sys->read(waitfd, buf, len buf);
		if(n <= 0)
			fatal(sys->sprint("read wait: %r"));
		w := string buf[0:n];
		if(int w != pid)
			continue;
		# pid "module":status
		for(i := 0; i < len w && w[i] != ':'; i++)
			if(w[i] == '"')
				for(i++; i < len w && w[i] != '"'; i++)
					;
		s := "";
		if(i < len w)
			s = w[i+1:];
		if(s == nil)
			return nil;
		if(len s >= 5 && s[0:5] == "fail:"){
			s = s[5:];
			if(s == nil)
				s = "failed";
		}else
			sys->fprint(stderr, "xargs: %s\n", w);
		return s;
	}
}

fatal(s: string)
{
	sys->fprint(stderr, "xargs: %s\n", s);
	raise "fail:error";
}

rev[T](l: list of T): list of T
{
	t: list of T;
	for(; l != nil; l = tl l)
		t = hd l :: t;
	return t;
}

append(h, t: list of string): list of string
{
	for(r := rev(h); r != nil; r = tl r)
		t = hd r :: t;
	return t;
}
