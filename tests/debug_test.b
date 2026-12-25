implement DebugTest;

# debug(2) against a program it starts (tests/debug_target.b, run under
# the interpreter, as only interpreted code stops at a breakpoint): a
# breakpoint set by source line and reached, the stack with each frame's
# function and line, locals of each kind read through the heap file, a
# step into, over and out of a call, globals, the end of the program, and
# a program that dies. Needs emu -D (prog(3)'s dbgctl and heap are
# refused without it) and skips without; turns the JIT off for its
# target, so it runs under -c0 and -c1. On a 64-bit host debug(2) read
# the stack at 32-bit columns and addresses into ints, and dis(2)'s src
# read the type digests as the source path: nothing here worked.

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "debug.m";
	debug: Debug;
	Prog, Exp, Module, Src, Pos, Sym: import debug;

include "testing.m";
	testing: Testing;
	T: import testing;

DebugTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/debug_test.b";
TARGET: con "/dis/tests/debug_target.dis";
TARGETSRC: con "/tests/debug_target.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# The line of the target's source whose comment holds MARK:name.
mark(t: ref T, name: string): int
{
	fd := sys->open(TARGETSRC, Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("open %s: %r", TARGETSRC));
	buf := array[16384] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		t.fatal(sys->sprint("read %s: %r", TARGETSRC));
	line := 1;
	s := string buf[0:n];
	start := 0;
	for(i := 0; i < len s; i++){
		if(s[i] != '\n')
			continue;
		(nil, at) := str->splitstrl(s[start:i], "MARK:"+name);
		if(at != nil){
			rest := at[len "MARK:" + len name:];
			if(rest == nil || rest[0] == ' ' || rest[0] == '\t')
				return line;
		}
		line++;
		start = i+1;
	}
	t.fatal("no MARK:"+name+" in "+TARGETSRC);
	return 0;
}

# Continue, for at most 5 s: what stopped it ("breakpoint", "exited",
# "broken: ..."), from the kernel's answer to the write.
cont(t: ref T, p: ref Prog): string
{
	c := chan of string;
	spawn conter(p, c);
	tick := chan of int;
	spawn timer(tick, 5000);
	alt{
	e := <-c =>
		if(str->prefix("child: ", e))
			e = e[len "child: ":];
		return e;
	<-tick =>
		t.fatal("cont: not stopped in 5 s");
	}
	return nil;
}

conter(p: ref Prog, c: chan of string)
{
	c <-= p.cont();
}

# Wait for the Prog's next debug event, for at most ms.
event(t: ref T, p: ref Prog, ms: int): string
{
	c := chan of string;
	spawn waitevent(p, c);
	tick := chan of int;
	spawn timer(tick, ms);
	alt{
	e := <-c =>
		return e;
	<-tick =>
		t.fatal(sys->sprint("no debug event in %d ms", ms));
	}
	return nil;
}

waitevent(p: ref Prog, c: chan of string)
{
	c <-= p.event();
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

start(t: ref T, args: list of string): ref Prog
{
	(p, err) := debug->startprog(TARGET, "/", nil, "debug_target" :: args);
	if(p == nil)
		t.fatal("startprog: "+err);
	return p;
}

stack(t: ref T, p: ref Prog): array of ref Exp
{
	(s, err) := p.stack();
	if(err != nil)
		t.fatal("stack: "+err);
	if(len s == 0)
		t.fatal("stack: no frames");
	for(i := 0; i < len s; i++){
		s[i].m.stdsym();
		s[i].findsym();
	}
	return s;
}

# The target's module, with its symbols.
targetmod(t: ref T, p: ref Prog): ref Module
{
	s := stack(t, p);
	for(i := 0; i < len s; i++)
		if(s[i].m.path == TARGET)
			return s[i].m;
	t.fatal("target not on the stack: "+s[0].m.path);
	return nil;
}

# Break at the line marked name and run to it.
breakat(t: ref T, p: ref Prog, name: string)
{
	m := targetmod(t, p);
	if(m.sym == nil)
		t.fatal("no symbols for "+m.path+" (.sbl): "+m.sbl());
	line := mark(t, name);
	pc := m.sym.srctopc(ref Src((TARGETSRC, line, 0), (TARGETSRC, line, 0)));
	if(pc < 0)
		t.fatal(sys->sprint("no pc for line %d", line));
	src := m.sym.pctosrc(pc);
	t.asserteq(src.start.line, line, "the breakpoint's pc is on its line");
	if((err := p.setbpt(m.dis(), pc)) != nil)
		t.fatal("setbpt: "+err);
	# a stop is the answer to the write that ran to it
	e := cont(t, p);
	t.assertseq(e, "breakpoint", "stopped at the breakpoint");
	p.delbpt(m.dis(), pc);
}

line(e: ref Exp): int
{
	s := e.src();
	if(s == nil)
		return -1;
	return s.start.line;
}

# The value of a variable of a frame (or a field), by name.
value(t: ref T, vs: array of ref Exp, name: string): (string, ref Exp)
{
	for(i := 0; i < len vs; i++)
		if(vs[i].name == name)
			return (vs[i].val().t0, vs[i]);
	names := "";
	for(i = 0; i < len vs; i++)
		names += " "+vs[i].name;
	t.fatal("no variable "+name+" among"+names);
	return (nil, nil);
}

# /dev/jit set to v; what it was. Nil, and nothing done, given nil.
jit(v: string): string
{
	if(v == nil)
		return nil;
	fd := sys->open("/dev/jit", Sys->ORDWR);
	if(fd == nil)
		return nil;
	buf := array[16] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	b := array of byte v;
	if(sys->pwrite(fd, b, len b, big 0) != len b)
		return nil;
	return string buf[0:n];
}

finish(p: ref Prog)
{
	p.kill();
}

testBreakpoint(t: ref T)
{
	p := start(t, nil);
	breakat(t, p, "sum");
	s := stack(t, p);
	t.assertseq(s[0].m.path, TARGET, "top frame in the target");
	t.asserteq(line(s[0]), mark(t, "sum"), "top frame at the breakpoint's line");
	t.assert(len s >= 2, "a caller below it");
	if(len s >= 2)
		t.asserteq(line(s[1]), mark(t, "call"), "the caller at its call");
	t.assertnotnil(s[0].srcstr(), "a source string");
	finish(p);
}

testLocals(t: ref T)
{
	p := start(t, nil);
	breakat(t, p, "after");
	s := stack(t, p);
	vs := framevars(t, s[0]);
	t.assert(len vs > 0, "init's frame has variables");
	(v, nil) := value(t, vs, "n");
	t.assertseq(v, "42", "int");
	(v, nil) = value(t, vs, "s");
	t.assertseq(v, "[5] \"hello\"", "string, with its length");
	(v, nil) = value(t, vs, "b");
	t.assertseq(v, "1099511627776", "big");
	(v, nil) = value(t, vs, "r");
	t.assertseq(v, "2.5", "real");
	(v, nil) = value(t, vs, "t");
	t.assertseq(v, "43", "a call's result: sum(42, len args), args being the program's name");
	e: ref Exp;
	(v, e) = value(t, vs, "l");
	t.assert(v != "nil", "list: "+v);
	cells := 0;
	for(x := e; x != nil && cells < 10; ){
		k := x.expand();
		if(len k == 0)
			break;
		(hv, nil) := value(t, k, "hd");
		cells++;
		t.assertseq(hv, string cells, sys->sprint("list cell %d", cells));
		x = nil;
		for(j := 0; j < len k; j++)
			if(k[j].name == "tl" && k[j].val().t0 != "nil")
				x = k[j];
	}
	t.asserteq(cells, 3, "three cells");
	(v, e) = value(t, vs, "p");
	t.assert(v != "nil", "ref adt: "+v);
	f := e.expand();
	(fv, nil) := value(t, f, "x");
	t.assertseq(fv, "3", "adt field x");
	(fv, nil) = value(t, f, "y");
	t.assertseq(fv, "-4", "adt field y, negative");
	(fv, nil) = value(t, f, "name");
	t.assertseq(fv, "[2] \"pt\"", "adt field name");
	finish(p);
}

testGlobals(t: ref T)
{
	p := start(t, nil);
	breakat(t, p, "after");
	vs := globals(t, p);
	(v, nil) := value(t, vs, "count");
	t.assertseq(v, "7", "a global int");
	(v, nil) = value(t, vs, "label");
	t.assertseq(v, "[4] \"glo2\"", "a global string");
	finish(p);
}

# A frame's arguments and locals: it expands to the groups locals, args
# and module, as deb(1) shows them.
framevars(t: ref T, f: ref Exp): array of ref Exp
{
	g := f.expand();
	vs: array of ref Exp;
	for(i := 0; i < len g; i++)
		if(g[i].name == "locals" || g[i].name == "args"){
			k := g[i].expand();
			nv := array[len vs + len k] of ref Exp;
			nv[0:] = vs;
			nv[len vs:] = k;
			vs = nv;
		}
	if(vs == nil)
		t.fatal("a frame with no locals or args");
	return vs;
}

# The module's globals, as wm/deb reads them: the frame's module's data.
globals(t: ref T, p: ref Prog): array of ref Exp
{
	s := stack(t, p);
	for(i := 0; i < len s; i++){
		vs := s[i].expand();
		for(j := 0; j < len vs; j++)
			if(vs[j].name == "module")
				return vs[j].expand();
	}
	t.fatal("no module variable in any frame");
	return nil;
}

testStep(t: ref T)
{
	p := start(t, nil);
	breakat(t, p, "call");
	# over the call, to the next line
	if((err := p.step(Debug->StepOver)) != nil)
		t.fatal("step over: "+err);
	s := stack(t, p);
	t.asserteq(line(s[0]), mark(t, "after"), "step over went over the call to the next line");
	finish(p);

	p = start(t, nil);
	breakat(t, p, "call");
	# into sum
	if((err = p.step(Debug->StepStmt)) != nil)
		t.fatal("step: "+err);
	s = stack(t, p);
	t.asserteq(line(s[0]), mark(t, "sum"), "step went into sum");
	(v, nil) := value(t, framevars(t, s[0]), "a");
	t.assertseq(v, "42", "sum's argument");
	# out of it, back in init: at the call, or past it if the call was
	# the line's last instruction (as Go's debugger also lands)
	if((err = p.step(Debug->StepOut)) != nil)
		t.fatal("step out: "+err);
	s = stack(t, p);
	l := line(s[0]);
	t.assert(l == mark(t, "call") || l == mark(t, "after"),
		sys->sprint("step out returned to init (line %d)", l));
	t.asserteq(len s, 1, "one frame fewer: init alone");
	finish(p);
}

testExit(t: ref T)
{
	p := start(t, nil);
	e := cont(t, p);
	t.assertseq(e, "exited", "the program ran to its end");
}

# Two threads ask for one Prog's stack at once, as wm/deb's stepping
# thread and its window do.  Each did a seek and a read on the one file,
# so one could read from where the other had left off: no frames, and
# wm/deb or debug(2)'s step died of looking at the first.
testStackTwice(t: ref T)
{
	p := start(t, nil);
	breakat(t, p, "sum");
	c := chan of int;
	for(i := 0; i < 2; i++)
		spawn stacks(p, c);
	bad := <-c;
	bad += <-c;
	t.asserteq(bad, 0, "stacks that were not the two frames there are");
	finish(p);
}

stacks(p: ref Prog, c: chan of int)
{
	bad := 0;
	for(i := 0; i < 2000; i++){
		(s, err) := p.stack();
		if(err != nil || len s != 2)
			bad++;
	}
	c <-= bad;
}

testBroken(t: ref T)
{
	p := start(t, "die" :: nil);
	e := cont(t, p);
	t.assert(str->prefix("broken", e), "the program died: "+e);
	t.assert(str->splitstrl(e, "nil").t1 != nil, "of a nil dereference: "+e);
	p.kill();
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	testing = load Testing Testing->PATH;
	# Only interpreted code stops, and debug(2) finds the program it
	# starts by stepping its own spawn: load it and the target with the
	# JIT off, under -c1 too, and put it back after.
	was := jit("0");
	debug = load Debug Debug->PATH;
	if(testing == nil || str == nil){
		sys->fprint(sys->fildes(2), "cannot load testing or string: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	if(debug == nil){
		jit(was);
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Debug->PATH);
		raise "fail:cannot load debug";
	}
	debug->init();

	# The kernel refuses /prog/n/dbgctl and heap unless debugging was
	# allowed when emu started; say so rather than fail.
	(p, err) := debug->startprog(TARGET, "/", nil, "debug_target" :: nil);
	if(p == nil){
		jit(was);
		if(str->splitstrl(err, "permission denied").t1 != nil)
			raise "skip:the kernel refuses debugging here (" + err + ")";
		sys->fprint(sys->fildes(2), "debug_test: startprog: %s\n", err);
		raise "fail:startprog";
	}
	p.kill();

	run("Breakpoint", testBreakpoint);
	run("Locals", testLocals);
	run("Globals", testGlobals);
	run("Step", testStep);
	run("StackTwice", testStackTwice);
	run("Exit", testExit);
	run("Broken", testBroken);

	jit(was);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
