implement Csfilter;

#
# csfilter - a connection server that translates only the names it is
# given (csfilter(8))
#
#	ndb/csfilter [-p] pattern ...
#
# Serves /net/cs in the caller's name space, in front of the one that
# was there, from a #s instance of its own bound before /net.  A query
# for a host the patterns name goes to the connection server behind,
# which a Prog of csfilter's reads in the name space as it was before
# the bind; its translations are kept only if their addresses are
# public (publicnet's check, the one the fetch tools use) unless -p.
# What a dial is answered with is what it dials, so the address checked
# is the address connected to.
#
#	mount {ndb/csfilter -s [-p] [pattern ...]} /mnt/csfilter
#
# -s serves a directory on standard input instead, its patterns changed
# while it runs: cs, the same file, and ctl, the patterns one a line,
# which takes `allow pattern' and `remove pattern'.  The name space to
# be confined is given cs alone (bind it over /net/cs, unmount the
# directory); ctl has no name there, as the connection is a pipe's and
# not posted in #s, and nothing is walked to from cs, which is a file.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "string.m";
	str: String;

include "publicnet.m";
	publicnet: Publicnet;

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import Styx;

include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator: import styxservers;
	nametree: Nametree;
	Tree: import nametree;

include "audit.m";

Csfilter: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Pat: adt {
	host:	string;	# lower case; "*" any; "*.x" below x
	port:	string;	# nil: any
};

Given: adt {		# an address answered for a name a pattern allows
	addr:	string;
	port:	string;
	host:	string;
};

Reply: adt {
	fid:	int;
	lines:	list of string;
	err:	string;
	n:	int;			# bytes the write asked for
	host:	string;			# the host asked for
	tag:	int;			# -s: the write's
	gone:	int;			# -s: flushed, or its fid clunked
	wc:	chan of (int, string);	# its answer, given once the lines are kept
};

Qroot, Qcs, Qctl: con iota;

pats: list of ref Pat;		# in the order given
private := 0;
given: list of ref Given;
ngiven := 0;
Maxgiven: con 512;
Maxqueries: con 64;
Maxpats: con 1024;
Maxctl: con 4096;	# a longer write comes in pieces, and a piece may end in a name's middle
stderr: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	str = load String String->PATH;
	publicnet = load Publicnet Publicnet->PATH;
	arg := load Arg Arg->PATH;
	if(str == nil || publicnet == nil || arg == nil) {
		sys->fprint(stderr, "csfilter: cannot load: %r\n");
		raise "fail:load";
	}
	publicnet->init();
	arg->init(args);
	arg->setusage("ndb/csfilter [-p] pattern ... | mount {ndb/csfilter -s [-p] [pattern ...]} dir");
	onstdin := 0;
	while((c := arg->opt()) != 0)
		case c {
		'p' =>
			private = 1;
		's' =>
			onstdin = 1;
		* =>
			arg->usage();
		}
	args = arg->argv();
	if(args == nil && !onstdin)
		arg->usage();
	for(; args != nil; args = tl args) {
		p := pattern(hd args);
		if(p == nil) {
			sys->fprint(stderr, "csfilter: not a pattern: %q\n", hd args);
			raise "fail:usage";
		}
		pats = add(pats, p);
	}
	if(onstdin) {
		serve9p();
		return;
	}

	# The Prog that asks the connection server behind keeps the name
	# space as it is now, before the filter is bound over it.
	ready := chan of int;
	fioc := chan of ref Sys->FileIO;
	spawn serve(ready, fioc);
	<-ready;
	svc := "#scsfilter" + string sys->pctl(0, nil);
	if(sys->bind(svc, "/net", Sys->MBEFORE) < 0) {
		sys->fprint(stderr, "csfilter: bind %s /net: %r\n", svc);
		fioc <-= nil;
		raise "fail:bind";
	}
	fio := sys->file2chan("/net", "cs");
	if(fio == nil) {
		sys->fprint(stderr, "csfilter: file2chan /net/cs: %r\n");
		fioc <-= nil;
		raise "fail:file2chan";
	}
	fioc <-= fio;
	# A server already mounted dials through the /net/cs of the name
	# space it was started in; Charon uses the webfs it finds.
	# (stderr is serve's descriptor by now, and no use here.)
	(ok, d) := sys->stat("/mnt/web/clone");
	if(ok >= 0 && d.dtype == 'M')
		sys->fprint(sys->fildes(2), "csfilter: warning: the webfs at /mnt/web was started before this filter and is not confined by it: start another\n");
}

pattern(s: string): ref Pat
{
	s = str->tolower(s);
	port: string;
	(s, port) = str->splitl(s, "!");
	if(port != nil) {
		port = port[1:];
		if(port == "" || !digits(port))
			return nil;
	}
	if(s == "" || s == "*.")
		return nil;
	for(i := 0; i < len s; i++)
		if(s[i] <= ' ' || s[i] == '/' || s[i] == '!' || s[i] == '*' && !(i == 0 && (len s == 1 || s[1] == '.')))
			return nil;
	return ref Pat(s, port);
}

digits(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

serve(ready: chan of int, fioc: chan of ref Sys->FileIO)
{
	sys->pctl(Sys->FORKNS|Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	stderr = sys->fildes(2);	# this Prog's, which the caller's redirection leaves
	ready <-= 1;
	fio := <-fioc;
	if(fio == nil)
		return;
	done := chan[Maxqueries] of ref Reply;
	replies: list of ref Reply;
	nq := 0;
	for(;;) alt {
	r := <-done =>
		nq--;
		replies = r :: drop(replies, r.fid);
		for(l := r.lines; l != nil; l = tl l)
			remember(hd l, r.host);
		if(r.err != nil)
			r.wc <-= (0, "csfilter: " + r.err);
		else
			r.wc <-= (r.n, nil);
	(nil, data, fid, wc) := <-fio.write =>
		replies = drop(replies, fid);
		if(wc == nil)
			continue;
		if(nq >= Maxqueries) {
			wc <-= (0, "csfilter: too many queries outstanding");
			continue;
		}
		nq++;
		spawn query(ref Reply(fid, nil, nil, len data, nil, 0, 0, wc), string data, done);
	(nil, nil, fid, rc) := <-fio.read =>
		if(rc == nil) {
			replies = drop(replies, fid);
			continue;
		}
		r := find(replies, fid);
		if(r == nil)
			rc <-= (nil, "csfilter: no query");
		else if(r.lines == nil)
			rc <-= (nil, nil);
		else {
			rc <-= (array of byte hd r.lines, nil);
			r.lines = tl r.lines;
		}
	}
}

find(l: list of ref Reply, fid: int): ref Reply
{
	for(; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

drop(l: list of ref Reply, fid: int): list of ref Reply
{
	r: list of ref Reply;
	for(; l != nil; l = tl l)
		if((hd l).fid != fid)
			r = hd l :: r;
	return r;
}

# Each query is answered, whatever happens to it: the serving loop
# keeps its lines, then answers its write.
query(r: ref Reply, q: string, done: chan of ref Reply)
{
	{
		r.err = translate(r, q);
	} exception e {
	"*" =>
		r.err = e;
	}
	if(r.err != nil) {
		sys->fprint(stderr, "csfilter: refused %s: %s\n", printable(q), r.err);
		r.lines = nil;
	}
	done <-= r;
}

translate(r: ref Reply, q: string): string
{
	if(q == "" || q[0] == '!')
		return "attribute queries are not answered";
	(nf, f) := sys->tokenize(q, "!");
	if(nf < 2 || nf > 3 || q[len q - 1] == '!' || contains(q, "!!"))
		return "not an address";
	host := str->tolower(hd tl f);
	r.host = host;
	port := "";
	if(nf == 3)
		port = hd tl tl f;
	if(!allowed(host, nil) && !wasgiven(host, nil))
		return "host not allowed";

	fd := sys->open("/net/cs", Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("no connection server: %r");
	if(sys->fprint(fd, "%s", q) < 0)
		return sys->sprint("%r");
	sys->seek(fd, big 0, Sys->SEEKSTART);
	buf := array[Sys->NAMEMAX] of byte;
	kept, why: string;
	lines: list of string;
	while((m := sys->read(fd, buf, len buf)) > 0) {
		line := string buf[0:m];
		(addr, aport) := lineaddr(line);
		if(addr == nil)
			why = "an answer that is no address";
		else if(port != "" && digits(port) && aport != port)
			why = "an answer for another port";
		else if(!private && publicnet->publicipv4(addr) != 1)
			why = "private or reserved address " + addr;
		else if(!allowed(host, aport) && !wasgiven(host, aport))
			why = "port " + aport + " not allowed";
		else {
			lines = line :: lines;
			kept = line;
		}
	}
	if(kept == nil) {
		if(why == nil)
			why = "no translation";
		return why;
	}
	for(; lines != nil; lines = tl lines)
		r.lines = hd lines :: r.lines;
	return nil;
}

# "/net/tcp/clone 1.2.3.4!80" -> ("1.2.3.4", "80")
lineaddr(line: string): (string, string)
{
	(nil, a) := str->splitl(line, " ");
	if(a == nil)
		return (nil, nil);
	a = str->drop(a[1:], " ");
	a = str->take(a, "^ \t\r\n");
	for(i := len a - 1; i >= 0; i--)
		if(a[i] == '!')
			return (a[0:i], a[i+1:]);
	return (a, "");
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

# port nil: at any port
allowed(host, port: string): int
{
	for(l := pats; l != nil; l = tl l) {
		p := hd l;
		if(port != nil && p.port != nil && p.port != port)
			continue;
		if(p.host == "*" || p.host == host)
			return 1;
		if(len p.host > 2 && p.host[0:2] == "*." && len host > len p.host - 1 &&
		   host[len host - (len p.host - 1):] == p.host[1:])
			return 1;
	}
	return 0;
}

# An address given for an allowed name, at that port, may be asked for
# again: a dial that checks a translation first then dials its address.
wasgiven(host, port: string): int
{
	for(l := given; l != nil; l = tl l)
		if((hd l).addr == host && (port == nil || (hd l).port == port))
			return 1;
	return 0;
}

# An address is kept with each name it was given for, so that it stays
# while one of them is allowed.  One given for itself, as it had been
# given before, is not kept again: it would outlive the name.
remember(line, host: string)
{
	(addr, port) := lineaddr(line);
	if(addr == nil || port == "" || !allowed(host, port))
		return;
	for(l := given; l != nil; l = tl l)
		if((hd l).addr == addr && (hd l).port == port && (hd l).host == host)
			return;
	if(ngiven >= Maxgiven) {
		given = nil;
		ngiven = 0;
	}
	given = ref Given(addr, port, host) :: given;
	ngiven++;
}

# the lines still allowed to one that asked for host
still(lines: list of string, host: string): list of string
{
	r: list of string;
	for(; lines != nil; lines = tl lines) {
		(nil, port) := lineaddr(hd lines);
		if(allowed(host, port) || wasgiven(host, port))
			r = hd lines :: r;
	}
	l: list of string;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

samepat(p, q: ref Pat): int
{
	return p.host == q.host && p.port == q.port;
}

# l with p at its end, if it is not there
add(l: list of ref Pat, p: ref Pat): list of ref Pat
{
	if(l == nil)
		return p :: nil;
	if(samepat(hd l, p))
		return l;
	return hd l :: add(tl l, p);
}

# l without p, and whether it was there
without(l: list of ref Pat, p: ref Pat): (list of ref Pat, int)
{
	if(l == nil)
		return (nil, 0);
	if(samepat(hd l, p))
		return (tl l, 1);
	(t, found) := without(tl l, p);
	return (hd l :: t, found);
}

pattext(p: ref Pat): string
{
	if(p.port != nil)
		return p.host + "!" + p.port;
	return p.host;
}

ctltext(): string
{
	s := "";
	for(l := pats; l != nil; l = tl l)
		s += pattext(hd l) + "\n";
	return s;
}

#
# -s: cs and ctl, on standard input
#

serve9p()
{
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	nametree = load Nametree Nametree->PATH;
	if(styx == nil || styxservers == nil || nametree == nil) {
		sys->fprint(stderr, "csfilter: cannot load: %r\n");
		raise "fail:load";
	}
	# the connection server behind is the one there is now, whatever
	# is bound over it later in the name space this was started in
	sys->pctl(Sys->FORKNS|Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	stderr = sys->fildes(2);
	styx->init();
	styxservers->init(styx);
	nametree->init();
	user := readuser();
	(tree, treeop) := nametree->start();
	tree.create(big Qroot, dir(".", Sys->DMDIR|8r555, Qroot, user));
	tree.create(big Qroot, dir("cs", 8r666, Qcs, user));
	tree.create(big Qroot, dir("ctl", 8r600, Qctl, user));
	(tc, srv) := Styxserver.new(sys->fildes(0), Navigator.new(treeop), big Qroot);

	done := chan[Maxqueries] of ref Reply;
	asked: list of ref Reply;	# writes not yet answered
	replies: list of ref Reply;
	nq := 0;
Serve:
	for(;;) alt {
	r := <-done =>
		nq--;
		if(r.gone)
			continue;
		l: list of ref Reply;
		for(; asked != nil; asked = tl asked)
			if(hd asked != r)
				l = hd asked :: l;
		asked = l;
		# the patterns may have changed since it was asked
		if(r.err == nil && (r.lines = still(r.lines, r.host)) == nil) {
			r.err = "host not allowed";
			sys->fprint(stderr, "csfilter: refused %s: %s\n", printable(r.host), r.err);
		}
		replies = r :: drop(replies, r.fid);
		for(s := r.lines; s != nil; s = tl s)
			remember(hd s, r.host);
		if(r.err != nil)
			srv.reply(ref Rmsg.Error(r.tag, "csfilter: " + r.err));
		else
			srv.reply(ref Rmsg.Write(r.tag, r.n));
	m := <-tc =>
		if(m == nil)
			break Serve;
		pick t := m {
		Readerror =>
			break Serve;
		Read =>
			(c, e) := srv.canread(t);
			if(c == nil)
				srv.reply(ref Rmsg.Error(t.tag, e));
			else case int c.path {
			Qcs =>
				r := find(replies, t.fid);
				if(r == nil)
					srv.reply(ref Rmsg.Error(t.tag, "csfilter: no query"));
				else {
					# a line a read, wherever it is read from
					b: array of byte;
					if(r.lines != nil) {
						b = array of byte hd r.lines;
						r.lines = tl r.lines;
						if(len b > t.count)
							b = b[0:t.count];
					}
					srv.reply(ref Rmsg.Read(t.tag, b));
				}
			Qctl =>
				srv.reply(styxservers->readstr(t, ctltext()));
			* =>
				srv.read(t);
			}
		Write =>
			(c, e) := srv.canwrite(t);
			if(c == nil)
				srv.reply(ref Rmsg.Error(t.tag, e));
			else if(int c.path == Qctl) {
				old := pats;
				e = ctl(t.data, c.uname);
				if(e != nil) {
					srv.reply(ref Rmsg.Error(t.tag, "csfilter: " + e));
					continue;
				}
				if(pats != old) {
					forget();
					for(l := replies; l != nil; l = tl l)
						(hd l).lines = still((hd l).lines, (hd l).host);
				}
				srv.reply(ref Rmsg.Write(t.tag, len t.data));
			} else {
				replies = drop(replies, t.fid);
				if(nq >= Maxqueries) {
					srv.reply(ref Rmsg.Error(t.tag, "csfilter: too many queries outstanding"));
					continue;
				}
				nq++;
				r := ref Reply(t.fid, nil, nil, len t.data, nil, t.tag, 0, nil);
				asked = r :: asked;
				spawn query(r, string t.data, done);
			}
		Flush =>
			asked = giveup(asked, t.oldtag, -1);
			srv.reply(ref Rmsg.Flush(t.tag));
		Clunk =>
			asked = giveup(asked, -1, t.fid);
			replies = drop(replies, t.fid);
			srv.default(m);
		* =>
			srv.default(m);
		}
	}
	tree.quit();
}

# the writes of tag, or of fid, no longer waited for
giveup(l: list of ref Reply, tag, fid: int): list of ref Reply
{
	r: list of ref Reply;
	for(; l != nil; l = tl l)
		if((hd l).tag == tag || (hd l).fid == fid)
			(hd l).gone = 1;
		else
			r = hd l :: r;
	return r;
}

# The addresses given for names no longer allowed are refused again.
forget()
{
	l: list of ref Given;
	ngiven = 0;
	for(; given != nil; given = tl given)
		if(allowed((hd given).host, (hd given).port)) {
			l = hd given :: l;
			ngiven++;
		}
	given = l;
}

# A write of lines, each `allow pattern' or `remove pattern': all of
# them are done, or none and the reason given.
ctl(data: array of byte, who: string): string
{
	if(len data > Maxctl)
		return sys->sprint("a write of more than %d bytes", Maxctl);
	(nil, lines) := sys->tokenize(string data, "\n");
	new := pats;
	recs: list of (string, string);
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " \t");
		if(n == 0)
			continue;
		if(n != 2 || hd f != "allow" && hd f != "remove")
			return "want allow pattern or remove pattern";
		p := pattern(hd tl f);
		if(p == nil)
			return "not a pattern: " + printable(hd tl f);
		if(hd f == "allow")
			new = add(new, p);
		else {
			found: int;
			(new, found) = without(new, p);
			if(!found)
				return "no such pattern: " + pattext(p);
		}
		recs = (hd f, pattext(p)) :: recs;
	}
	if(len new > Maxpats)
		return sys->sprint("more than %d patterns", Maxpats);
	if(recs == nil)
		return nil;
	e := record(recs, who);
	if(e == nil)
		pats = new;
	return e;
}

# One audit record for each line, before the change is in force.  Where
# auditing is required, what cannot be recorded is not done.
record(recs: list of (string, string), who: string): string
{
	(req, nil) := sys->stat(Audit->ONFILE);
	audit := load Audit Audit->PATH;
	if(audit == nil) {
		if(req >= 0)
			return sys->sprint("not changed: cannot load %s: %r", Audit->PATH);
		return nil;
	}
	audit->init();
	r: list of (string, string);
	for(; recs != nil; recs = tl recs)
		r = hd recs :: r;
	for(; r != nil; r = tl r) {
		(op, pat) := hd r;
		msg := sys->sprint("op=%s pattern=%s by=%s", op, audit->value(pat), audit->value(who));
		if(audit->log("csfilter", "grant", msg) != 0 && req >= 0)
			return sys->sprint("not changed: required audit record not written: %r");
	}
	return nil;
}

readuser(): string
{
	fd := sys->open("/dev/user", Sys->OREAD);
	buf := array[Sys->NAMEMAX] of byte;
	if(fd == nil || (n := sys->read(fd, buf, len buf)) <= 0)
		return "inferno";
	return string buf[0:n];
}

dir(name: string, perm: int, path: int, user: string): Sys->Dir
{
	d := sys->zerodir;
	d.name = name;
	d.uid = d.gid = user;
	d.qid.path = big path;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	d.mode = perm;
	return d;
}

printable(s: string): string
{
	if(len s > 200)
		s = s[0:200];
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			s[i] = '?';
	return s;
}
