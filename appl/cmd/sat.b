implement Satcmd;

#
# sat [-p proof] [file] - whether DIMACS clauses can all be true: sat(1).
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "arg.m";
include "sat.m";
	sat: Sat;
	Solver: import sat;

Satcmd: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	sat = load Sat Sat->PATH;
	arg := load Arg Arg->PATH;
	if(bufio == nil || sat == nil || arg == nil)
		fatal(sys->sprint("cannot load a module: %r"));
	sat->init();
	arg->init(args);
	arg->setusage("sat [-p proof] [file]");
	pfile := "";
	while((c := arg->opt()) != 0)
		case c {
		'p' =>	pfile = arg->earg();
		* =>	arg->usage();
		}
	args = arg->argv();
	if(len args > 1)
		arg->usage();
	in: ref Iobuf;
	name := "stdin";
	if(args == nil)
		in = bufio->fopen(sys->fildes(0), Bufio->OREAD);
	else{
		name = hd args;
		in = bufio->open(name, Bufio->OREAD);
	}
	if(in == nil)
		fatal(sys->sprint("cannot open %s: %r", name));
	(nv, cls, err) := sat->readcnf(in);
	if(err != nil)
		fatal(name + ": " + err);
	s := Solver.new(nv);
	pb: ref Iobuf;
	if(pfile != nil){
		pb = bufio->create(pfile, Bufio->OWRITE, 8r666);
		if(pb == nil)
			fatal(sys->sprint("cannot create %s: %r", pfile));
		s.proof(pb);
	}
	for(; cls != nil; cls = tl cls)
		if(!s.add(hd cls))
			break;
	r := !s.unsat && s.solve(nil);
	if(pb != nil && pb.flush() != 0)
		fatal(sys->sprint("cannot write %s: %r", pfile));
	out := bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	if(!r){
		out.puts("s UNSATISFIABLE\n");
		out.flush();
		return;
	}
	out.puts("s SATISFIABLE\n");
	line := "v";
	for(v := 1; v <= nv; v++){
		x := v;
		if(s.value(v) == 0)
			x = -v;
		w := " " + string x;
		if(len line + len w > 78){
			out.puts(line + "\n");
			line = "v";
		}
		line += w;
	}
	out.puts(line + " 0\n");
	out.flush();
}

fatal(s: string)
{
	sys->fprint(sys->fildes(2), "sat: %s\n", s);
	raise "fail:" + s;
}
