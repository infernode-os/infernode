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

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "string.m";
	str: String;

include "publicnet.m";
	publicnet: Publicnet;

Csfilter: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Pat: adt {
	host:	string;	# lower case; "*" any; "*.x" below x
	port:	string;	# nil: any
};

Reply: adt {
	fid:	int;
	lines:	list of string;
	err:	string;
	n:	int;			# bytes the write asked for
	wc:	chan of (int, string);	# its answer, given once the lines are kept
};

pats: list of ref Pat;
private := 0;
given: list of (string, string);	# (address, port) answered for an allowed name
ngiven := 0;
Maxgiven: con 512;
Maxqueries: con 64;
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
	arg->setusage("ndb/csfilter [-p] pattern ...");
	while((c := arg->opt()) != 0)
		case c {
		'p' =>
			private = 1;
		* =>
			arg->usage();
		}
	args = arg->argv();
	if(args == nil)
		arg->usage();
	for(; args != nil; args = tl args) {
		p := pattern(hd args);
		if(p == nil) {
			sys->fprint(stderr, "csfilter: not a pattern: %q\n", hd args);
			raise "fail:usage";
		}
		pats = p :: pats;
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
			remember(hd l);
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
		spawn query(fid, string data, len data, wc, done);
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
query(fid: int, q: string, n: int, wc: chan of (int, string), done: chan of ref Reply)
{
	r := ref Reply(fid, nil, nil, n, wc);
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
		if((hd l).t0 == host && (port == nil || (hd l).t1 == port))
			return 1;
	return 0;
}

remember(line: string)
{
	(addr, port) := lineaddr(line);
	if(addr == nil || port == "" || wasgiven(addr, port))
		return;
	if(ngiven >= Maxgiven) {
		given = nil;
		ngiven = 0;
	}
	given = (addr, port) :: given;
	ngiven++;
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
