implement Debugfs;

#
# debugfs - debug(2) served as files (debugfs(4))
#
#	clone			read: a new session's number, N; the session goes
#				when no file of it is open
#	N/ctl			write: start, attach, bpt, cont, step, next, out,
#				stop, kill; read: the breakpoints
#	N/event			read: one event a read, waiting for it
#	N/procs			read: the session's Progs, where each is
#	N/stack			write a pid, read its frames
#	N/vars			write "pid frame index...", read the children
#
# With -s secret the tree is at <mountpoint>/<secret> and the root lists
# nothing, so a client that is told the name may walk to it and no other
# finds it: an editor exports the mount on the loopback for one session.
#
# The kernel allows debugging only in an emu started with -D, and only
# interpreted code stops: run it under -D -c0 (emu(1), prog(3)).
#
# One loop answers every request and owns all state. A Prog that is run
# (cont or a step) is run by a process of its own, which blocks in its
# write to dbgctl until the Prog stops and then tells the loop what
# stopped it; another reads each Prog's events (a spawn, a module
# loaded, an exit). When one Prog stops at a breakpoint or a step, the
# others are stopped too, and cont continues them all, as Go's debugger
# does with goroutines.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "string.m";
	str: String;

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop: import styxservers;

include "debug.m";
	debug: Debug;
	Prog, Exp, Module, Sym, Src, Pos: import debug;

include "dis.m";
	dis: Dis;

Debugfs: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

Qroot, Qtop, Qclone, Qsess, Qctl, Qevent, Qprocs, Qstack, Qvars: con iota;

Dprog: adt {
	pid:		int;
	p:		ref Prog;
	state:		string;		# running, stopped, exited
	started:	int;		# started here (killed at the end), not attached (let go)
	stopping:	int;		# told to stop because another stopped
	atbpt:		int;		# the pc it was last told stopped at a breakpoint, or -1
	runner:		int;		# the pid of the Prog running it (a cont, a step, an attach's grab), or 0
};

Bpt: adt {
	file:	string;		# as asked, an Inferno path
	line:	int;		# as asked
	at:	int;		# the line it was set at; -1 while its module is not loaded
	dis:	string;
	pc:	int;
};

Mod: adt {
	dis:	string;
	src:	string;		# its source, from the .dis
	sym:	ref Sym;
};

Sess: adt {
	id:		int;
	refs:		int;
	owner:		string;
	progs:		list of ref Dprog;
	bpts:		list of ref Bpt;
	events:		list of string;		# newest first
	reads:		list of ref Tmsg.Read;	# waiting for an event
	pausing:	int;			# a stop asked for: its first stop is told
};

Maxsessions: con 32;
Maxevents: con 1024;

user := "inferno";
secret: string;
sessions: list of ref Sess;
nextid := 1;
mods: list of ref Mod;
opens: list of (int, int);		# fid, session
answers: list of (int, big);		# fid, the offset its answer starts at (-1: the next read's)
srv: ref Styxserver;
stderr: ref Sys->FD;

donec: chan of (int, int, string, string);	# session, pid, how, what stopped it
evc: chan of (int, int, string);		# session, pid, event

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	str = load String String->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	debug = load Debug Debug->PATH;
	dis = load Dis Dis->PATH;
	arg := load Arg Arg->PATH;
	if(str == nil || styx == nil || styxservers == nil || debug == nil || dis == nil || arg == nil)
		fatal(sys->sprint("cannot load modules: %r"));
	styx->init();
	styxservers->init(styx);
	debug->init();
	dis->init();

	mnt := "/mnt/debug";
	arg->init(argv);
	arg->setusage("debugfs [-m mountpoint] [-s secret]");
	while((o := arg->opt()) != 0)
		case o {
		'm' =>	mnt = arg->earg();
		's' =>	secret = arg->earg();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();
	if(secret != nil && (secret == "." || secret == ".." || str->splitl(secret, "/").t1 != nil))
		fatal("bad secret");

	if((u := readfile("/dev/user")) != nil)
		user = u;
	if(sys->stat(mnt).t0 < 0)
		sys->create(mnt, Sys->OREAD, Sys->DMDIR|8r775);

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		fatal(sys->sprint("pipe: %r"));
	navops := chan of ref Navop;
	spawn navigator(navops);
	(tc, s) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	srv = s;
	fds[0] = nil;
	donec = chan of (int, int, string, string);
	evc = chan of (int, int, string);
	spawn serve(tc, navops);
	if(sys->mount(fds[1], nil, mnt, Sys->MREPL, nil) < 0)
		fatal(sys->sprint("mount %s: %r", mnt));
}

fatal(s: string)
{
	sys->fprint(stderr, "debugfs: %s\n", s);
	raise "fail:" + s;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[256] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

# ---- the requests ----

serve(tc: chan of ref Tmsg, navops: chan of ref Navop)
{
Serve:
	for(;;) alt{
	m := <-tc =>
		if(m == nil)
			break Serve;
		pick tm := m {
		Readerror =>
			break Serve;
		* =>
			request(m);
		}
	(sid, pid, how, r) := <-donec =>
		stopped(sid, pid, how, r);
	(sid, pid, e) := <-evc =>
		progevent(sid, pid, e);
	}
	for(sl := sessions; sl != nil; sl = tl sl)
		endsess(hd sl);
	sessions = nil;
	navops <-= nil;
}

request(m: ref Tmsg)
{
	pick tm := m {
	Open =>
		f := srv.getfid(tm.fid);
		if(f != nil && (int f.path & 16rFF) == Qclone && len sessions >= Maxsessions){
			srv.reply(ref Rmsg.Error(tm.tag, "too many sessions"));
			return;
		}
		f = srv.open(tm);
		if(f == nil)
			return;
		t := int f.path & 16rFF;
		case t {
		Qclone =>
			s := ref Sess(nextid++, 1, f.uname, nil, nil, nil, nil, 0);
			sessions = s :: sessions;
			opens = (tm.fid, s.id) :: opens;
			f.data = array of byte sys->sprint("%d\n", s.id);
		Qctl or Qevent or Qprocs or Qstack or Qvars =>
			s := session(int (f.path >> 8));
			if(s == nil)
				return;
			s.refs++;
			opens = (tm.fid, s.id) :: opens;
			f.data = nil;
		}
	Read =>
		(f, err) := srv.canread(tm);
		if(f == nil){
			srv.reply(ref Rmsg.Error(tm.tag, err));
			return;
		}
		t := int f.path & 16rFF;
		if(t == Qroot || t == Qtop || t == Qsess){
			srv.read(tm);
			return;
		}
		if(t == Qclone){
			srv.reply(styxservers->readbytes(tm, f.data));
			return;
		}
		s := session(int (f.path >> 8));
		if(s == nil){
			srv.reply(ref Rmsg.Error(tm.tag, Styxservers->Enotfound));
			return;
		}
		case t {
		Qctl =>
			srv.reply(styxservers->readstr(tm, bpttext(s)));
		Qprocs =>
			srv.reply(styxservers->readstr(tm, procstext(s)));
		Qstack or Qvars =>
			# the answer to the last query, from the first read after it,
			# whatever that read's offset: a shell writes and reads on one
			# descriptor, and its read follows its write
			base := answerbase(tm.fid, tm.offset);
			tm.offset -= base;
			if(tm.offset < big 0)
				tm.offset = big 0;
			srv.reply(styxservers->readbytes(tm, f.data));
		Qevent =>
			s.reads = tm :: s.reads;
			tell(s);
		}
	Write =>
		(f, err) := srv.canwrite(tm);
		if(f == nil){
			srv.reply(ref Rmsg.Error(tm.tag, err));
			return;
		}
		t := int f.path & 16rFF;
		s := session(int (f.path >> 8));
		if(s == nil){
			srv.reply(ref Rmsg.Error(tm.tag, Styxservers->Enotfound));
			return;
		}
		text := string tm.data;
		case t {
		Qctl =>
			(nil, lines) := sys->tokenize(text, "\n");
			for(; lines != nil; lines = tl lines)
				if((err = ctl(s, hd lines)) != nil)
					break;
		Qstack =>
			(err, f.data) = stacktext(s, text);
			newanswer(tm.fid);
		Qvars =>
			(err, f.data) = varstext(s, text);
			newanswer(tm.fid);
		* =>
			err = Styxservers->Eperm;
		}
		if(err != nil)
			srv.reply(ref Rmsg.Error(tm.tag, err));
		else
			srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
	Flush =>
		for(sl := sessions; sl != nil; sl = tl sl){
			s := hd sl;
			rl: list of ref Tmsg.Read;
			for(r := s.reads; r != nil; r = tl r)
				if((hd r).tag != tm.oldtag)
					rl = hd r :: rl;
			s.reads = rl;
		}
		srv.reply(ref Rmsg.Flush(tm.tag));
	Clunk =>
		f := srv.clunk(tm);
		if(f == nil)
			return;
		nl: list of (int, int);
		sid := 0;
		for(o := opens; o != nil; o = tl o)
			if((hd o).t0 == tm.fid && sid == 0)
				sid = (hd o).t1;
			else
				nl = hd o :: nl;
		opens = nl;
		dropanswer(tm.fid);
		if(sid != 0 && (s := session(sid)) != nil){
			rl: list of ref Tmsg.Read;
			for(r := s.reads; r != nil; r = tl r)
				if((hd r).fid != tm.fid)
					rl = hd r :: rl;
			s.reads = rl;
			if(--s.refs == 0){
				endsess(s);
				sl: list of ref Sess;
				for(l := sessions; l != nil; l = tl l)
					if(hd l != s)
						sl = hd l :: sl;
				sessions = sl;
			}
		}
	* =>
		srv.default(m);
	}
}

newanswer(fid: int)
{
	dropanswer(fid);
	answers = (fid, big -1) :: answers;
}

dropanswer(fid: int)
{
	nl: list of (int, big);
	for(a := answers; a != nil; a = tl a)
		if((hd a).t0 != fid)
			nl = hd a :: nl;
	answers = nl;
}

answerbase(fid: int, off: big): big
{
	for(a := answers; a != nil; a = tl a)
		if((hd a).t0 == fid){
			if((hd a).t1 >= big 0)
				return (hd a).t1;
			dropanswer(fid);
			answers = (fid, off) :: answers;
			return off;
		}
	return big 0;
}

session(id: int): ref Sess
{
	for(sl := sessions; sl != nil; sl = tl sl)
		if((hd sl).id == id)
			return hd sl;
	return nil;
}

# The session is gone: what it started dies, what it attached goes on.
endsess(s: ref Sess)
{
	for(pl := s.progs; pl != nil; pl = tl pl){
		dp := hd pl;
		if(dp.state == "exited")
			continue;
		if(dp.started || dp.state == "broken")
			dp.p.kill();
		else
			letgo(s, dp);
		dp.state = "exited";
	}
	for(r := s.reads; r != nil; r = tl r)
		srv.reply(ref Rmsg.Error((hd r).tag, "session gone"));
	s.reads = nil;
}

# An attached Prog let go, running as it was. A run still waiting in the
# kernel (an attach's grab of a Prog blocked in a system call) holds it:
# its runner is killed, which ends the wait and gives it back (dbgstep's
# error path), and start would otherwise be refused ("prog debugged").
letgo(s: ref Sess, dp: ref Dprog)
{
	if(dp.runner != 0){
		fd := sys->open(sys->sprint("/prog/%d/ctl", dp.runner), Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
		dp.runner = 0;
	}
	for(bl := s.bpts; bl != nil; bl = tl bl)
		if((hd bl).at >= 0)
			dp.p.delbpt((hd bl).dis, (hd bl).pc);
	dp.p.unstop();
	dp.p.start();
	dp.state = "exited";
}

# ---- events ----

event(s: ref Sess, e: string)
{
	s.events = e :: s.events;
	if(len s.events > Maxevents)
		s.events = droplast(s.events);
	tell(s);
}

droplast(l: list of string): list of string
{
	r: list of string;
	for(; l != nil && tl l != nil; l = tl l)
		r = hd l :: r;
	n: list of string;
	for(; r != nil; r = tl r)
		n = hd r :: n;
	return n;
}

# Answer waiting reads, oldest read the oldest event.
tell(s: ref Sess)
{
	while(s.reads != nil && s.events != nil){
		rl := rev(s.reads);
		r := hd rl;
		s.reads = rev(tl rl);
		el := revs(s.events);
		e := hd el;
		s.events = revs(tl el);
		srv.reply(styxservers->readstr(r, e + "\n"));
	}
}

rev(l: list of ref Tmsg.Read): list of ref Tmsg.Read
{
	r: list of ref Tmsg.Read;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

revs(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# ---- ctl ----

ctl(s: ref Sess, line: string): string
{
	toks := str->unquoted(line);
	if(toks == nil)
		return nil;
	cmd := hd toks;
	toks = tl toks;
	case cmd {
	"start" =>
		if(toks == nil)
			return "usage: start path arg...";
		path := hd toks;
		(p, err) := debug->startprog(path, "/", nil, toks);
		if(p == nil)
			return "start: " + err;
		addprog(s, p, 1);
		event(s, sys->sprint("stopped %d entry", p.id));
		modules(s, p);
	"attach" =>
		if(len toks != 1)
			return "usage: attach pid";
		pid := int hd toks;
		if(prog(s, pid) != nil)
			return "already debugged";
		(p, err) := debug->prog(pid);
		if(p == nil)
			return "attach: " + err;
		# grabbed by a runner, as a cont is: a Prog blocked in a system
		# call (a server waiting for a request) runs no instruction until
		# the call returns, and the grab waits for one. It is "running"
		# until then; "stopped pid pause" says it has stopped.
		dp := addprog(s, p, 0);
		dp.state = "running";
		dp.runner = spawnrun(s, dp, "grab");
	"bpt" =>
		if(toks == nil)
			return "usage: bpt add|del file line, bpt clear";
		case hd toks {
		"add" or "del" =>
			if(len toks != 3)
				return "usage: bpt add|del file line";
			file := hd tl toks;
			ln := int hd tl tl toks;
			if(ln <= 0)
				return "bad line";
			if(hd toks == "add"){
				for(bl := s.bpts; bl != nil; bl = tl bl)
					if((hd bl).file == file && (hd bl).line == ln)
						return nil;
				b := ref Bpt(file, ln, -1, nil, 0);
				s.bpts = b :: s.bpts;
				resolve(s, b);
			}else{
				nb: list of ref Bpt;
				for(bl := s.bpts; bl != nil; bl = tl bl){
					b := hd bl;
					if(b.file == file && b.line == ln)
						unset(s, b);
					else
						nb = b :: nb;
				}
				s.bpts = nb;
			}
		"clear" =>
			for(bl := s.bpts; bl != nil; bl = tl bl)
				unset(s, hd bl);
			s.bpts = nil;
		* =>
			return "usage: bpt add|del file line, bpt clear";
		}
	"cont" =>
		s.pausing = 0;
		for(pl := s.progs; pl != nil; pl = tl pl){
			dp := hd pl;
			if(dp.state == "stopped")
				run(s, dp, "cont");
			else if(dp.state == "broken")
				finish(s, dp);
			else if(dp.state == "running" && dp.stopping){
				# told to stop while blocked (on a channel, say), so not
				# stopped yet: it would stop when it woke, after this cont
				dp.stopping = 0;
				dp.p.unstop();
			}
		}
	"step" or "next" or "out" =>
		if(len toks != 1)
			return "usage: " + cmd + " pid";
		dp := prog(s, int hd toks);
		if(dp == nil)
			return "no such prog";
		if(dp.state == "broken")
			return "broken: it can only be looked at, or ended by cont or kill";
		if(dp.state != "stopped")
			return "not stopped";
		run(s, dp, cmd);
	"stop" =>
		for(pl := s.progs; pl != nil; pl = tl pl){
			dp := hd pl;
			if(dp.state == "running"){
				dp.stopping = 1;
				s.pausing = 1;
				dp.p.stop();
			}
		}
	"kill" =>
		for(pl := s.progs; pl != nil; pl = tl pl){
			dp := hd pl;
			if(dp.state == "exited")
				continue;
			if(dp.state == "broken")
				finish(s, dp);
			else if(dp.started)
				dp.p.kill();
			else{
				letgo(s, dp);
				event(s, sys->sprint("exited %d", dp.pid));
			}
		}
	* =>
		return "unknown command " + cmd;
	}
	return nil;
}

prog(s: ref Sess, pid: int): ref Dprog
{
	for(pl := s.progs; pl != nil; pl = tl pl)
		if((hd pl).pid == pid)
			return hd pl;
	return nil;
}

addprog(s: ref Sess, p: ref Prog, started: int): ref Dprog
{
	dp := ref Dprog(p.id, p, "stopped", started, 0, -1, 0);
	s.progs = append(s.progs, dp);
	for(bl := s.bpts; bl != nil; bl = tl bl)
		if((hd bl).at >= 0)
			p.setbpt((hd bl).dis, (hd bl).pc);
	spawn eventer(s.id, p.id, p);
	return dp;
}

append(l: list of ref Dprog, d: ref Dprog): list of ref Dprog
{
	r: list of ref Dprog;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	n := d :: nil;
	for(; r != nil; r = tl r)
		n = hd r :: n;
	return n;
}

# Run a stopped Prog until it next stops.
#
# The kernel looks for a breakpoint at the pc it moves to after each
# instruction, so a Prog standing on one it has not been told of (one
# just spawned at its function's first instruction, or started with a
# breakpoint on init's first line) would run past it: it is told it has
# stopped there instead.
run(s: ref Sess, dp: ref Dprog, how: string)
{
	if(how == "cont" && (pc := standing(s, dp)) >= 0 && pc != dp.atbpt){
		dp.atbpt = pc;
		dp.state = "running";
		stopped(s.id, dp.pid, how, "breakpoint");
		return;
	}
	dp.atbpt = -1;
	dp.p.unstop();
	dp.state = "running";
	dp.stopping = 0;
	dp.runner = spawnrun(s, dp, how);
}

spawnrun(s: ref Sess, dp: ref Dprog, how: string): int
{
	pidc := chan of int;
	spawn runner(s.id, dp.pid, dp.p, how, pidc);
	return <-pidc;
}

runner(sid, pid: int, p: ref Prog, how: string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	r: string;
	case how {
	"cont" =>	r = p.cont();
	"step" =>	r = p.step(Debug->StepStmt);
	"next" =>	r = p.step(Debug->StepOver);
	"out" =>	r = p.step(Debug->StepOut);
	"grab" =>	r = p.grab();
	}
	donec <-= (sid, pid, how, r);
}

# The pc of the breakpoint the Prog stands on, or -1.
standing(s: ref Sess, dp: ref Dprog): int
{
	(stk, err) := dp.p.stack();
	if(err != nil || len stk == 0)
		return -1;
	for(bl := s.bpts; bl != nil; bl = tl bl){
		b := hd bl;
		if(b.at >= 0 && b.pc == stk[0].pc && b.dis == stk[0].m.path)
			return b.pc;
	}
	return -1;
}

eventer(sid, pid: int, p: ref Prog)
{
	for(;;){
		e := p.event();
		if(e == nil || str->prefix("error: ", e)){
			evc <-= (sid, pid, "gone");
			return;
		}
		evc <-= (sid, pid, e);
	}
}

# What a run came to.
stopped(sid, pid: int, how, r: string)
{
	s := session(sid);
	if(s == nil)
		return;
	dp := prog(s, pid);
	if(dp == nil || dp.state == "exited" || dp.state == "broken")
		return;
	dp.runner = 0;
	if(str->prefix("child: ", r))
		r = r[len "child: ":];
	if(r == "exited" || str->prefix("broken", r)){
		exited(s, dp, r);
		return;
	}
	dp.state = "stopped";
	why := "pause";
	if(r == "breakpoint")
		why = "breakpoint";
	else if(how == "grab"){
		if(r != nil){	# gone before it ran again
			dp.state = "exited";
			event(s, sys->sprint("exited %d", pid));
			return;
		}
		modules(s, dp.p);
	}else if(r == "" && how != "cont")
		why = "step";
	if(dp.stopping){
		dp.stopping = 0;
		if(why == "pause" && !s.pausing)
			return;
	}
	if(why == "pause")
		s.pausing = 0;
	if(why == "breakpoint" && dp.atbpt < 0){
		(stk, nil) := dp.p.stack();
		if(len stk > 0)
			dp.atbpt = stk[0].pc;
	}
	event(s, sys->sprint("stopped %d %s", pid, why));
	if(why != "pause")
		stopothers(s, dp);
}

# One has stopped, at a breakpoint, a step or where it broke: so do the rest.
stopothers(s: ref Sess, dp: ref Dprog)
{
	for(pl := s.progs; pl != nil; pl = tl pl){
		q := hd pl;
		if(q != dp && q.state == "running"){
			q.stopping = 1;
			q.p.stop();
		}
	}
}

# A Prog's end. The kernel keeps a Prog a debugger holds when it ends,
# broken (prog(3)), until it is killed. One that broke is kept so that
# its stack and variables can be read where it broke, the others stopped
# with it, until cont or kill ends it (finish); one that exited is let
# go at once. (Each Prog that ended was left so, for as long as emu ran.)
exited(s: ref Sess, dp: ref Dprog, r: string)
{
	if(dp.state == "exited" || dp.state == "broken")
		return;
	if(str->prefix("broken", r)){
		dp.state = "broken";
		msg := r[len "broken":];
		if(str->prefix(": ", msg))
			msg = msg[2:];
		event(s, sys->sprint("broken %d %s", dp.pid, msg));
		stopothers(s, dp);
		return;
	}
	dp.state = "exited";
	dp.p.kill();
	event(s, sys->sprint("exited %d", dp.pid));
}

# A broken Prog ended.
finish(s: ref Sess, dp: ref Dprog)
{
	dp.state = "exited";
	dp.p.kill();
	event(s, sys->sprint("exited %d", dp.pid));
}

progevent(sid, pid: int, e: string)
{
	s := session(sid);
	if(s == nil)
		return;
	dp := prog(s, pid);
	if(dp == nil)
		return;
	if(str->prefix("new ", e)){
		kid := int e[len "new ":];
		if(prog(s, kid) != nil)
			return;
		(p, nil) := debug->prog(kid);
		if(p == nil)
			return;
		k := addprog(s, p, dp.started);
		event(s, sys->sprint("new %d", kid));
		# a running session runs its new Prog; a stopped one holds it
		if(dp.state == "running" && !dp.stopping)
			run(s, k, "cont");
		return;
	}
	if(str->prefix("load ", e)){
		addmod(e[len "load ":]);
		for(bl := s.bpts; bl != nil; bl = tl bl)
			if((hd bl).at < 0)
				resolve(s, hd bl);
		return;
	}
	if(e == "exited" || str->prefix("broken", e)){
		exited(s, dp, e);
		return;
	}
	if(e == "gone" && dp.state != "exited" && dp.state != "broken")
		exited(s, dp, "exited");
}

# ---- modules and breakpoints ----

# A module the session's Progs run or load, with its symbols: beside its
# source, where mk puts them, or else beside the .dis, where limbo -o
# (tools/compile-limbo.sh) puts them.
addmod(path: string): ref Mod
{
	for(ml := mods; ml != nil; ml = tl ml)
		if((hd ml).dis == path)
			return hd ml;
	m := ref Mod(path, dis->src(path), nil);
	if(m.src != nil && suffix(".b", m.src))
		(m.sym, nil) = debug->sym(m.src[0:len m.src - 2] + ".sbl");
	if(m.sym == nil && suffix(".dis", path))
		(m.sym, nil) = debug->sym(path[0:len path - 4] + ".sbl");
	mods = m :: mods;
	return m;
}

modules(s: ref Sess, p: ref Prog)
{
	(stk, nil) := p.stack();
	for(i := 0; i < len stk; i++)
		addmod(stk[i].m.path);
	for(bl := s.bpts; bl != nil; bl = tl bl)
		if((hd bl).at < 0)
			resolve(s, hd bl);
}

resolve(s: ref Sess, b: ref Bpt)
{
	for(ml := mods; ml != nil; ml = tl ml){
		m := hd ml;
		if(m.sym == nil || m.src != b.file)
			continue;
		pc := m.sym.srctopc(ref Src((b.file, b.line, 0), (b.file, b.line, 0)));
		if(pc < 0)
			continue;
		b.at = m.sym.pctosrc(pc).start.line;
		b.dis = m.dis;
		b.pc = pc;
		for(pl := s.progs; pl != nil; pl = tl pl)
			if((hd pl).state != "exited")
				(hd pl).p.setbpt(b.dis, b.pc);
		return;
	}
}

unset(s: ref Sess, b: ref Bpt)
{
	if(b.at < 0)
		return;
	for(pl := s.progs; pl != nil; pl = tl pl)
		if((hd pl).state != "exited")
			(hd pl).p.delbpt(b.dis, b.pc);
}

bpttext(s: ref Sess): string
{
	t := "";
	for(bl := s.bpts; bl != nil; bl = tl bl){
		b := hd bl;
		at := "pending";
		if(b.at >= 0)
			at = string b.at;
		t = sys->sprint("bpt %s %d %s\n", b.file, b.line, at) + t;
	}
	return t;
}

# ---- what a stopped Prog shows ----

stopstack(s: ref Sess, pid: int): (string, array of ref Exp)
{
	dp := prog(s, pid);
	if(dp == nil)
		return ("no such prog", nil);
	if(dp.state != "stopped" && dp.state != "broken")
		return ("not stopped", nil);
	(stk, err) := dp.p.stack();
	if(err != nil)
		return (err, nil);
	for(i := 0; i < len stk; i++){
		addmod(stk[i].m.path);
		stk[i].m.stdsym();
		stk[i].findsym();
	}
	return (nil, stk);
}

# The source file of a frame: its module's directory and the .sbl's name.
srcfile(e: ref Exp, f: string): string
{
	if(f != nil && f[0] == '/')
		return f;
	m := addmod(e.m.path);
	if(m.src == nil)
		return f;
	(d, nil) := str->splitr(m.src, "/");
	return d + f;
}

where(e: ref Exp): (string, int, int)
{
	src := e.src();
	if(src == nil)
		return ("?", 0, 0);
	return (srcfile(e, src.start.file), src.start.line, src.start.pos);
}

procstext(s: ref Sess): string
{
	t := "";
	for(pl := s.progs; pl != nil; pl = tl pl){
		dp := hd pl;
		at := "- -";
		if(dp.state == "stopped" || dp.state == "broken"){
			(nil, stk) := stopstack(s, dp.pid);
			if(len stk > 0){
				(f, l, nil) := where(stk[0]);
				at = sys->sprint("%s:%d %s", f, l, stk[0].name);
			}
		}
		t += sys->sprint("%d %s %s\n", dp.pid, dp.state, at);
	}
	return t;
}

stacktext(s: ref Sess, q: string): (string, array of byte)
{
	(n, w) := sys->tokenize(q, " \t\n");
	if(n != 1)
		return ("usage: pid", nil);
	(err, stk) := stopstack(s, int hd w);
	if(err != nil)
		return (err, nil);
	t := "";
	for(i := 0; i < len stk; i++){
		(f, l, c) := where(stk[i]);
		t += sys->sprint("%d\t%s\t%s\t%d\t%d\t%s\n", i, stk[i].name, f, l, c, stk[i].m.path);
	}
	return (nil, array of byte t);
}

varstext(s: ref Sess, q: string): (string, array of byte)
{
	(n, w) := sys->tokenize(q, " \t\n");
	if(n < 2)
		return ("usage: pid frame index...", nil);
	(err, stk) := stopstack(s, int hd w);
	if(err != nil)
		return (err, nil);
	w = tl w;
	fr := int hd w;
	if(fr < 0 || fr >= len stk)
		return ("no such frame", nil);
	kids := stk[fr].expand();
	for(w = tl w; w != nil; w = tl w){
		i := int hd w;
		if(i < 0 || i >= len kids)
			return ("no such child", nil);
		kids = kids[i].expand();
	}
	t := "";
	for(i := 0; i < len kids; i++){
		c := kids[i];
		(v, more) := c.val();
		if(more == 0 && len c.expand() > 0)
			more = 1;
		t += sys->sprint("%d\t%s\t%s\t%d\t%s\n", i, c.name, escape(c.typename()), more != 0, escape(v));
	}
	return (nil, array of byte t);
}

escape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'\t' =>	r += "\\t";
		'\n' =>	r += "\\n";
		'\\' =>	r += "\\\\";
		* =>	r[len r] = s[i];
		}
	return r;
}

suffix(x, s: string): int
{
	return len s >= len x && s[len s - len x:] == x;
}

# ---- the tree ----

qid(t, id: int): big
{
	return big id << 8 | big t;
}

top(): int
{
	if(secret != nil)
		return Qtop;
	return Qroot;
}

children(p: big): list of big
{
	t := int p & 16rFF;
	id := int (p >> 8);
	k: list of big;
	if(t == Qroot && secret != nil)
		return nil;
	case t {
	Qroot or Qtop =>
		for(sl := sessions; sl != nil; sl = tl sl)
			k = qid(Qsess, (hd sl).id) :: k;
		k = qid(Qclone, 0) :: k;
	Qsess =>
		k = qid(Qctl, id) :: qid(Qevent, id) :: qid(Qprocs, id) :: qid(Qstack, id) :: qid(Qvars, id) :: nil;
	}
	return k;
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil){
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			n.reply <-= walk(n.path, n.name);
		Readdir =>
			i := 0;
			for(kids := children(n.path); kids != nil; kids = tl kids){
				if(i >= n.offset && i < n.offset + n.count)
					n.reply <-= dirgen(hd kids);
				i++;
			}
			n.reply <-= (nil, nil);
		}
	}
}

walk(p: big, name: string): (ref Sys->Dir, string)
{
	t := int p & 16rFF;
	if(name == ".."){
		case t {
		Qsess =>	return dirgen(qid(top(), 0));
		* =>		return dirgen(qid(Qroot, 0));
		}
	}
	if(t == Qroot && secret != nil){
		if(name == secret)
			return dirgen(qid(Qtop, 0));
		return (nil, Styxservers->Enotfound);
	}
	if(t != Qroot && t != Qtop && t != Qsess)
		return (nil, Styxservers->Enotdir);
	for(k := children(p); k != nil; k = tl k){
		(d, nil) := dirgen(hd k);
		if(d != nil && d.name == name)
			return (d, nil);
	}
	return (nil, Styxservers->Enotfound);
}

dirgen(p: big): (ref Sys->Dir, string)
{
	t := int p & 16rFF;
	id := int (p >> 8);
	d := ref sys->zerodir;
	d.qid.path = p;
	d.uid = d.gid = d.muid = user;
	isdir := 0;
	case t {
	Qroot =>	(d.name, isdir) = (".", 1);
	Qtop =>		(d.name, isdir) = (secret, 1);
	Qclone =>	(d.name, d.mode) = ("clone", 8r444);
	* =>
		s := session(id);
		if(s == nil)
			return (nil, Styxservers->Enotfound);
		d.uid = d.gid = s.owner;
		case t {
		Qsess =>	(d.name, isdir) = (string id, 1);
		Qctl =>		(d.name, d.mode) = ("ctl", 8r660);
		Qevent =>	(d.name, d.mode) = ("event", 8r440);
		Qprocs =>	(d.name, d.mode) = ("procs", 8r440);
		Qstack =>	(d.name, d.mode) = ("stack", 8r660);
		Qvars =>	(d.name, d.mode) = ("vars", 8r660);
		* =>		return (nil, Styxservers->Enotfound);
		}
	}
	if(isdir){
		d.qid.qtype = Sys->QTDIR;
		d.mode = Sys->DMDIR | 8r555;
		if(t == Qroot && secret != nil)
			d.mode = Sys->DMDIR | 8r111;
	}
	return (d, nil);
}
