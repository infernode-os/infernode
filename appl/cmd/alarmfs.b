implement Alarmfs;

#
# alarmfs - one-off timers and alarms as files, at /mnt/alarm.
#
#	ctl	(w)  add <when> [words]	when: +10m, +1h30m, +45s; 17:00 or
#				17:00:30, the next there is; or
#				2026-12-23T09:00, local time
#		     cancel <id>|all	set or due
#		     done		those that are due: heard
#	new	(rw) <when> [words]	as add; the read after it on the same
#				open gives the alarm's line, as list has it
#	list	(r)  id due left state words, soonest first: due in seconds
#				since the epoch, left in seconds (less than 0
#				once due), state set or due
#	event	(r)  waits for an alarm to come due: "id due late words",
#				late in seconds; every open has its own
#
# It keeps the time and makes no sound: what reads event does that
# (/lib/sh/alarmring), so how a person is told is not decided here.  An
# alarm that comes due stays in the list, due, until it is done or
# cancelled; one nobody was reading event for is told to the first that
# does.
#
# They are kept in a file ($home/lib/alarms), and so outlive a restart;
# one that came due meanwhile is told late.
#
# With -w, a file is told when the machine must be awake for the next:
# "wake" and seconds since the epoch, or 0 (a phone's /phone/ctl).
#
# Posted as #salarm/fs (post9p(2)).
#
# Usage:	alarmfs [-S] [-m mountpoint] [-s spec] [-f file] [-w wakefile]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "env.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;

include "daytime.m";
	daytime: Daytime;

include "post9p.m";
	post9p: Post9p;

Alarmfs: module
{
	init: fn(nil: ref Draw->Context, argv: list of string);
};

Qroot, Qctl, Qnew, Qlist, Qevent: con big iota;

files := array[] of {
	("ctl", 8r220),
	("new", 8r660),
	("list", 8r440),
	("event", 8r440),
};

Maxalarms: con 200;
Maxwords: con 200;		# characters
Maxahead: con 366*24*3600;
Maxopens: con 32;		# of event
Maxqueue: con 16*1024;
Nap: con 20*1000;		# the longest sleep: a clock set, or a machine that slept, is noticed

Alarm: adt {
	id:	int;
	due:	int;
	words:	string;
	rung:	int;		# come due
	told:	int;		# and somebody was
};

Req: adt {
	srv:	ref Styxserver;
	m:	ref Tmsg;
};

# an open of event or new
Client: adt {
	srv:	ref Styxserver;
	fid:	int;
	path:	big;
	pending:	string;
	rd:	ref Tmsg.Read;
};

user := "alarm";
stderr: ref Sys->FD;
alarms: list of ref Alarm;	# soonest first
clients: list of ref Client;
nextid := 1;
store := "";
wakefile := "";
wakeset := 0;		# what it was last told

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	arg := load Arg Arg->PATH;
	env := load Env Env->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	daytime = load Daytime Daytime->PATH;
	if(arg == nil || env == nil || styx == nil || styxservers == nil || daytime == nil)
		fatal(sys->sprint("cannot load modules: %r"));
	styx->init();
	styxservers->init(styx);

	mnt := "/mnt/alarm";
	spec := "alarm";
	arg->init(argv);
	arg->setusage("alarmfs [-S] [-m mountpoint] [-s spec] [-f file] [-w wakefile]");
	while((o := arg->opt()) != 0)
		case o {
		'm' =>	mnt = arg->earg();
		's' =>	spec = arg->earg();
		'S' =>	spec = nil;
		'f' =>	store = arg->earg();
		'w' =>	wakefile = arg->earg();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();
	if((u := readfile("/dev/user")) != nil)
		user = u;
	if(store == "") {
		home := env->getenv("home");
		if(home == nil)
			home = "/usr/" + user;
		store = home + "/lib/alarms";
	}
	if(sys->stat(mnt + "/event").t0 >= 0)
		fatal(mnt + " is served already");
	if(sys->stat(mnt).t0 < 0)
		sys->create(mnt, Sys->OREAD, Sys->DMDIR|8r775);
	if((e := loadstore()) != nil)
		fatal(e);	# starting with none would write over them

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		fatal(sys->sprint("pipe: %r"));
	navops := chan of ref Navop;
	spawn navigator(navops);
	reqc := chan of ref Req;
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), Qroot);
	fds[0] = nil;
	spawn forward(srv, tchan, reqc);
	ready := chan of int;
	spawn server(reqc, spec, navops, srv.fd, ready);
	<-ready;
	if(sys->mount(fds[1], nil, mnt, Sys->MREPL, nil) < 0)
		fatal(sys->sprint("mount %s: %r", mnt));
}

forward(srv: ref Styxserver, tchan: chan of ref Tmsg, reqc: chan of ref Req)
{
	for(;;) {
		m := <-tchan;
		if(m != nil && tagof m == tagof Tmsg.Readerror)
			m = nil;
		reqc <-= ref Req(srv, m);
		if(m == nil)
			return;
	}
}

fatal(s: string)
{
	sys->fprint(stderr, "alarmfs: %s\n", s);
	raise "fail:error";
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	buf := array[8192] of byte;
	n := 0;
	a := array[0] of byte;
	while((n = sys->read(fd, buf, len buf)) > 0) {
		na := array[len a + n] of byte;
		na[0:] = a;
		na[len a:] = buf[0:n];
		a = na;
	}
	s = string a;
	return s;
}

server(reqc: chan of ref Req, spec: string, navops: chan of ref Navop, mfd: ref Sys->FD, ready: chan of int)
{
	sys->pctl(Sys->NEWFD|Sys->FORKNS, mfd.fd :: 2 :: nil);
	stderr = sys->fildes(2);
	conns := chan of ref Sys->FD;
	posted := 0;
	if(spec != nil) {
		post9p = load Post9p Post9p->PATH;
		if(post9p == nil)
			sys->fprint(stderr, "alarmfs: cannot load post9p: %r: not posted\n");
		else {
			post9p->init();
			(nil, perr) := post9p->post(spec, conns);
			if(perr != nil)
				sys->fprint(stderr, "alarmfs: post #s%s: %s\n", spec, perr);
			else
				posted = 1;
		}
	}
	ready <-= 1;

	nconn := 1;
	tickc := chan[16] of int;
	gen := 0;
	asleep := 0;	# until, by the clock

Serve:
	for(;;) {
		ring();
		# one sleeper is enough, unless an alarm sooner than it wakes was set
		d := nextdue();
		tellwake(d);
		if(d != 0) {
			ms := Nap;
			if(d - daytime->now() < Nap/1000)
				ms = (d - daytime->now()) * 1000;
			if(ms < 100)
				ms = 100;
			at := sys->millisec() + ms;
			if(asleep == 0 || at < asleep - 50) {
				asleep = at;
				spawn sleeper(++gen, ms, tickc);
			}
		}
		alt {
		g := <-tickc =>
			if(g == gen)
				asleep = 0;
		fd := <-conns =>
			(tc, srv) := Styxserver.new(fd, Navigator.new(navops), Qroot);
			spawn forward(srv, tc, reqc);
			nconn++;
		r := <-reqc =>
			if(r.m == nil) {
				drop(r.srv, -1);
				if(--nconn == 0 && !posted)
					break Serve;
				break;
			}
			request(r.srv, r.m);
		}
	}
	navops <-= nil;
}

sleeper(gen, ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= gen;
}

request(srv: ref Styxserver, gm: ref Tmsg)
{
	pick m := gm {
	Open =>
		pf := srv.getfid(m.fid);
		if(pf != nil && !pf.isopen && pf.path == Qevent && nevents() >= Maxopens) {
			srv.reply(ref Rmsg.Error(m.tag, "too many opens of event"));
			return;
		}
		f := srv.open(m);
		if(f != nil && (f.path == Qevent || f.path == Qnew))
			clients = ref Client(srv, m.fid, f.path, nil, nil) :: clients;
	Read =>
		(f, err) := srv.canread(m);
		if(f == nil) {
			srv.reply(ref Rmsg.Error(m.tag, err));
			return;
		}
		case f.path {
		Qlist =>
			# whole at the first read, and that text for the rest
			if(m.offset == big 0 || f.data == nil)
				f.data = array of byte listing();
			srv.reply(styxservers->readbytes(m, f.data));
		Qnew =>
			# what the last write made, once, wherever the reader's
			# offset is: after the write, or back at 0
			c := client(srv, m.fid);
			b := array[0] of byte;
			if(c != nil) {
				b = array of byte c.pending;
				if(len b > m.count)
					b = b[0:m.count];
				c.pending = nil;
			}
			srv.reply(ref Rmsg.Read(m.tag, b));
		Qevent =>
			c := client(srv, m.fid);
			if(c == nil || c.rd != nil) {
				srv.reply(ref Rmsg.Error(m.tag, "a read is already waiting"));
				return;
			}
			c.rd = m;
			give(c);
		* =>
			srv.read(m);
		}
	Write =>
		(f, err) := srv.canwrite(m);
		if(f == nil) {
			srv.reply(ref Rmsg.Error(m.tag, err));
			return;
		}
		s := string m.data;
		while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == '\r'))
			s = s[0:len s - 1];
		case f.path {
		Qctl =>
			err = command(s);
		Qnew =>
			a: ref Alarm;
			(a, err) = add(s);
			c := client(srv, m.fid);
			if(a != nil && c != nil)
				c.pending = line(a);
		* =>
			err = Styxservers->Eperm;
		}
		if(err != nil)
			srv.reply(ref Rmsg.Error(m.tag, err));
		else
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
	Flush =>
		for(l := clients; l != nil; l = tl l)
			if((hd l).srv == srv && (hd l).rd != nil && (hd l).rd.tag == m.oldtag)
				(hd l).rd = nil;
		srv.default(gm);
	Clunk =>
		drop(srv, m.fid);
		srv.clunk(m);
	* =>
		srv.default(gm);
	}
}

nevents(): int
{
	n := 0;
	for(l := clients; l != nil; l = tl l)
		if((hd l).path == Qevent)
			n++;
	return n;
}

client(srv: ref Styxserver, fid: int): ref Client
{
	for(l := clients; l != nil; l = tl l)
		if((hd l).srv == srv && (hd l).fid == fid)
			return hd l;
	return nil;
}

# an open gone; fid -1, a connection's all
drop(srv: ref Styxserver, fid: int)
{
	nl: list of ref Client;
	for(l := clients; l != nil; l = tl l)
		if((hd l).srv != srv || fid >= 0 && (hd l).fid != fid)
			nl = hd l :: nl;
	clients = nl;
}

# a waiting read given what has come, whole lines when they fit
give(c: ref Client)
{
	if(c.rd == nil || c.pending == nil)
		return;
	b := array of byte c.pending;
	n := len b;
	if(n > c.rd.count) {
		n = c.rd.count;
		for(i := n; i > 0; i--)
			if(b[i-1] == byte '\n')
				break;
		if(i > 0)
			n = i;
	}
	c.srv.reply(ref Rmsg.Read(c.rd.tag, b[0:n]));
	c.pending = string b[n:];
	if(c.pending == "")
		c.pending = nil;
	c.rd = nil;
}

# ---- the alarms ----

# when the next set one is due, or 0
nextdue(): int
{
	for(l := alarms; l != nil; l = tl l)
		if(!(hd l).rung)
			return (hd l).due;
	return 0;
}

tellwake(t: int)
{
	if(wakefile == "" || t == wakeset)
		return;
	fd := sys->open(wakefile, Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "wake %d", t) < 0) {
		sys->fprint(stderr, "alarmfs: %s: %r: alarms may be late while this machine sleeps\n", wakefile);
		wakefile = "";
		return;
	}
	wakeset = t;
}

# those come due, told to every reader of event; one due with no reader
# waits for one
ring()
{
	now := daytime->now();
	changed := 0;
	for(l := alarms; l != nil; l = tl l) {
		a := hd l;
		if(a.due > now)
			break;
		if(!a.rung) {
			a.rung = 1;
			changed = 1;
		}
		if(a.told || nevents() == 0)
			continue;
		a.told = 1;
		s := sys->sprint("%d %d %d", a.id, a.due, now - a.due);
		if(a.words != "")
			s += " " + a.words;
		for(cl := clients; cl != nil; cl = tl cl) {
			c := hd cl;
			if(c.path != Qevent || len c.pending > Maxqueue)
				continue;
			c.pending += s + "\n";
			give(c);
		}
	}
	if(changed)
		save();
}

line(a: ref Alarm): string
{
	state := "set";
	if(a.rung)
		state = "due";
	s := sys->sprint("%d %d %d %s", a.id, a.due, a.due - daytime->now(), state);
	if(a.words != "")
		s += " " + a.words;
	return s + "\n";
}

listing(): string
{
	s := "";
	for(l := alarms; l != nil; l = tl l)
		s += line(hd l);
	return s;
}

insert(a: ref Alarm)
{
	r: list of ref Alarm;
	l := alarms;
	for(; l != nil && (hd l).due <= a.due; l = tl l)
		r = hd l :: r;
	l = a :: l;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	alarms = l;
}

command(s: string): string
{
	(verb, rest) := word(s);
	case verb {
	"add" =>
		(nil, err) := add(rest);
		return err;
	"cancel" =>
		(which, more) := word(rest);
		if(which == "" || more != "")
			return "usage: cancel <id>|all";
		if(which != "all" && !digits(which))
			return "cancel: not an alarm's number: " + which;
		n := 0;
		nl: list of ref Alarm;
		for(l := alarms; l != nil; l = tl l)
			if(which == "all" || string (hd l).id == which)
				n++;
			else
				nl = hd l :: nl;
		if(n == 0 && which != "all")
			return "no alarm " + which;
		alarms = rev(nl);
		return save();
	"done" =>
		if(rest != "")
			return "usage: done";
		nl: list of ref Alarm;
		for(l := alarms; l != nil; l = tl l)
			if(!(hd l).rung)
				nl = hd l :: nl;
		alarms = rev(nl);
		return save();
	}
	return "usage: add <when> [words] | cancel <id>|all | done";
}

rev(l: list of ref Alarm): list of ref Alarm
{
	r: list of ref Alarm;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

add(s: string): (ref Alarm, string)
{
	(w, words) := word(s);
	if(w == "")
		return (nil, "usage: add <when> [words]");
	if(len alarms >= Maxalarms)
		return (nil, sys->sprint("there are %d alarms already", Maxalarms));
	now := daytime->now();
	(due, err) := when(w, now);
	if(err != nil)
		return (nil, err);
	if(due <= now)
		return (nil, w + " is past");
	if(due - now > Maxahead)
		return (nil, w + " is more than a year away");
	# one line, whatever is written: list's and the store's lines are their records
	t := "";
	for(i := 0; i < len words && i < Maxwords; i++) {
		c := words[i];
		if(c < ' ' || c == 16r7f || c >= 16r80 && c < 16ra0 || c == 16r2028 || c == 16r2029)
			c = ' ';
		t[len t] = c;
	}
	a := ref Alarm(nextid++, due, t, 0, 0);
	insert(a);
	if((e := save()) != nil) {
		command("cancel " + string a.id);
		return (nil, "not kept: " + e);
	}
	return (a, nil);
}

# the first word and what follows it
word(s: string): (string, string)
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	j := i;
	while(j < len s && s[j] != ' ' && s[j] != '\t')
		j++;
	k := j;
	while(k < len s && (s[k] == ' ' || s[k] == '\t'))
		k++;
	return (s[i:j], s[k:]);
}

digits(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return len s > 0 && len s < 9;
}

Badwhen: con "when: +10m, +1h30m, +45s, 17:00, or 2026-12-23T09:00";

when(w: string, now: int): (int, string)
{
	if(w[0] == '+') {
		# the units once each, the larger first
		t := 0;
		units := array[] of {('d', 86400), ('h', 3600), ('m', 60), ('s', 1)};
		u := 0;
		n := "";
		for(i := 1; i < len w; i++) {
			if(w[i] >= '0' && w[i] <= '9') {
				n[len n] = w[i];
				continue;
			}
			for(; u < len units; u++)
				if(units[u].t0 == w[i])
					break;
			if(u == len units || !digits(n) || int n > Maxahead / units[u].t1)
				return (0, Badwhen);
			t += int n * units[u].t1;
			u++;
			n = "";
		}
		if(n != "" || t == 0)
			return (0, Badwhen);
		return (now + t, nil);
	}
	tm := daytime->local(now);
	day := 0;
	for(i := 0; i < len w; i++)
		if(w[i] == 'T')
			break;
	if(i < len w) {
		(n, l) := sys->tokenize(w[0:i], "-");
		if(n != 3 || !digits(hd l) || !digits(hd tl l) || !digits(hd tl tl l) || len w[0:i] != 10)
			return (0, Badwhen);
		tm.year = int hd l - 1900;
		tm.mon = int hd tl l - 1;
		tm.mday = int hd tl tl l;
		if(tm.year < 100 || tm.year > 137 || tm.mon < 0 || tm.mon > 11 || tm.mday < 1 || tm.mday > 31)
			return (0, Badwhen);
		day = 1;
		w = w[i+1:];
	}
	(n, l) := sys->tokenize(w, ":");
	if(n < 2 || n > 3 || !digits(hd l) || !digits(hd tl l) || len hd tl l != 2)
		return (0, Badwhen);
	tm.hour = int hd l;
	tm.min = int hd tl l;
	tm.sec = 0;
	if(n == 3) {
		if(!digits(hd tl tl l))
			return (0, Badwhen);
		tm.sec = int hd tl tl l;
	}
	if(tm.hour > 23 || tm.min > 59 || tm.sec > 59)
		return (0, Badwhen);
	due := epoch(tm);
	# the clock's hand, not 24 hours: the two differ when the clocks change
	if(day) {
		c := daytime->local(due);
		if(c.mday != tm.mday || c.mon != tm.mon)
			return (0, "no such day");
	} else if(due <= now) {
		tm.mday++;		# the epoch of the 32nd is that of the 1st after
		due = epoch(tm);
	}
	return (due, nil);
}

# a local time's epoch, by the zone's offset at that time
epoch(tm: ref Daytime->Tm): int
{
	t := *tm;
	t.zone = "GMT";
	t.tzoff = 0;
	g := daytime->tm2epoch(ref t);
	off := daytime->local(g).tzoff;
	off = daytime->local(g - off).tzoff;
	return g - off;
}

# ---- kept ----

# "id due rung words" a line.  Written beside and renamed: a machine that
# stops in the middle has the old or the new.
save(): string
{
	s := "";
	for(l := alarms; l != nil; l = tl l) {
		a := hd l;
		s += sys->sprint("%d %d %d %s\n", a.id, a.due, a.rung, a.words);
	}
	nf := store + ".new";
	fd := sys->create(nf, Sys->OWRITE|Sys->OTRUNC, 8r600);
	if(fd == nil) {
		# its directory, the first time
		for(i := len store - 1; i > 0 && store[i] != '/'; i--)
			;
		if(i > 0)
			sys->create(store[0:i], Sys->OREAD, Sys->DMDIR|8r700);
		fd = sys->create(nf, Sys->OWRITE|Sys->OTRUNC, 8r600);
	}
	if(fd == nil)
		return bad(sys->sprint("%s: %r", nf));
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return bad(sys->sprint("%s: %r", nf));
	fd = nil;
	d := sys->nulldir;
	for(i := len store - 1; i > 0 && store[i] != '/'; i--)
		;
	d.name = store[i+1:];
	sys->remove(store);
	if(sys->wstat(nf, d) < 0)
		return bad(sys->sprint("%s: %r", store));
	return nil;
}

bad(e: string): string
{
	sys->fprint(stderr, "alarmfs: %s\n", e);
	return e;
}

loadstore(): string
{
	f := store;
	if(sys->stat(f).t0 < 0) {
		f = store + ".new";
		if(sys->stat(f).t0 < 0)
			return nil;
	}
	s := readfile(f);
	if(s == nil && sys->stat(f).t1.length > big 0)
		return sys->sprint("cannot read %s: %r", f);
	(nil, l) := sys->tokenize(s, "\n");
	for(; l != nil; l = tl l) {
		(id, r1) := word(hd l);
		(due, r2) := word(r1);
		(rung, words) := word(r2);
		n := int id;
		t := int due;
		if(n <= 0 || t <= 0 || (rung != "0" && rung != "1")) {
			sys->fprint(stderr, "alarmfs: %s: passed over: %s\n", f, hd l);
			continue;
		}
		# one that had come due is told again: whether it was heard is not known
		insert(ref Alarm(n, t, words, 0, 0));
		if(n >= nextid)
			nextid = n + 1;
	}
	return nil;
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			if(n.path != Qroot) {
				n.reply <-= (nil, Styxservers->Enotdir);
				continue;
			}
			if(n.name == "..") {
				n.reply <-= dirgen(Qroot);
				continue;
			}
			for(i := 0; i < len files; i++)
				if(files[i].t0 == n.name)
					break;
			if(i < len files)
				n.reply <-= dirgen(Qctl + big i);
			else
				n.reply <-= (nil, Styxservers->Enotfound);
		Readdir =>
			if(n.path == Qroot)
				for(i := n.offset; i < len files && i < n.offset + n.count; i++)
					n.reply <-= dirgen(Qctl + big i);
			n.reply <-= (nil, nil);
		}
	}
}

dirgen(p: big): (ref Sys->Dir, string)
{
	d := ref sys->zerodir;
	d.qid.path = p;
	d.uid = d.gid = user;
	if(p == Qroot) {
		d.name = ".";
		d.qid.qtype = Sys->QTDIR;
		d.mode = Sys->DMDIR | 8r555;
		return (d, nil);
	}
	i := int (p - Qctl);
	if(i < 0 || i >= len files)
		return (nil, Styxservers->Enotfound);
	(d.name, d.mode) = files[i];
	return (d, nil);
}
