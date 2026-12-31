implement Webfs;

#
# webfs - Multi-Connection HTTP Filesystem
#
# Plan 9-style Styx server exposing HTTP as a filesystem with
# clone-based multiplexing for concurrent connections.
#
# Filesystem layout:
#   /mnt/web/
#       clone           read: allocates connection N, returns "N\n"
#       ctl             read/write: global config (useragent)
#       cookies         read: the cookie jar, one cookie per line;
#                       write: a line in the same form, or "clear"
#       N/              per-connection directory
#           ctl         write: "url https://...", "method POST", "header Key: Value",
#                       "cookies off", "types text/ image/ +xml ..." (the
#                       Content-Types whose body is wanted; another's is not
#                       fetched: status as answered, body empty)
#           body        open triggers HTTP fetch; read returns response body
#                       "live on" (the answer is given as it comes: status
#                       once the header has, and a read of body past what
#                       has come waits), "stop" (the fetch is given up)
#           postbody    write: POST request body (before opening body)
#           contenttype read: response Content-Type header
#           status      read: "200 OK" or "error: ..."
#           url         read: the URL that answered, after redirects
#           header      read: the response header, "Name: value" per line
#           parsed/     subdirectory of parsed URL components
#               url scheme host port path query fragment
#
# Usage:
#   webfs /mnt/web
#   cat /mnt/web/clone              # → "1"
#   echo 'url https://example.com' > /mnt/web/1/ctl
#   cat /mnt/web/1/body             # → HTML content
#   cat /mnt/web/1/status           # → "200 OK"
#
# Fetches run concurrently: a request that needs a response waits for
# its own connection's fetch, not for anyone else's.  All connections
# share one cookie jar, so webfs is one browsing session.  Bodies sent
# gzip, deflate or brotli encoded arrive decoded.
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;

include "draw.m";

include "arg.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg: import styxservers;

include "legacy.m";

include "webclient.m";
	webclient: Webclient;
	Response, Header, Jar, Live: import webclient;

include "url.m";
	urlmod: Url;
	ParsedUrl: import urlmod;

Webfs: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
};

# File types (low byte of qid path)
Qroot: con 0;
Qclone: con 1;
Qgctl: con 2;
# Per-connection files start at 16
Qconndir: con 16;
Qctl: con 17;
Qbody: con 18;
Qpostbody: con 19;
Qcontenttype: con 20;
Qstatus: con 21;
# Parsed URL subdirectory
Qparseddir: con 22;
Qpurl: con 23;
Qpscheme: con 24;
Qphost: con 25;
Qpport: con 26;
Qppath: con 27;
Qpquery: con 28;
Qpfragment: con 29;
Qurl: con 30;
Qheader: con 31;
Qcookies: con 3;

# Per-connection state
ConnState: adt {
	id:          int;
	url:         string;
	method:      string;
	headers:     list of Header;
	postdata:    array of byte;
	resp:        ref Response;
	status:      string;
	fetched:     int;
	contenttype: string;
	gen:         int;               # bumped when the request changes
	fetching:    int;               # a fetch for gen is running
	pending:     list of ref Tmsg;  # waiting for it, newest first
	nopen:       int;               # open fids on its files
	nocookies:   int;               # "cookies off": the jar is neither sent nor filled
	types:       list of string;    # "types ...": the bodies wanted (webclient->requesttypes)
	used:        int;               # when it was made or last let go of (sys->millisec)
	once:	int;	# "redirects off": a redirect is the response
	site:	string;	# "cookies site ...": the jar is for that address's site alone
	aslive:	int;	# "live on": the answer is given as it comes
	live:	ref Live;	# the fetch running so
	ended:	int;	# the whole body has come
	cut:	string;	# or why it will not
};

# Connections nobody has open are kept, so that a client may write ctl
# and read body with separate opens; past this many the oldest go, once
# they have been left that long.  A client has nothing of a connection
# open between reading its number from clone and opening its ctl, nor
# between its ctl and its body: with only the count, a page that sent
# for more than MAXIDLE things at once (a site's forty scripts, by its
# realm) had the first of them forgotten before their ctl was opened
# ("file does not exist"), and the scripts never ran.  HARDIDLE bounds
# what clients that never come back can leave.
MAXIDLE: con 32;
IDLEMS: con 60*1000;
HARDIDLE: con 1024;

MAXID: con 16rFFFFFF;	# a connection's number is 24 bits of a qid's path
MAXPOST: con 64*1024*1024;	# the most a request's body may be
MAXHDRS: con 128;	# and its headers
Eisopen: con "file already open for I/O";

# a finished fetch
Done: adt {
	conn:	ref ConnState;
	gen:	int;
	resp:	ref Response;
	err:	string;
	more:	int;	# the header, or more of the body, and not its end
};

stderr: ref Sys->FD;
user: string;
vers: int;

# Connection pool
conns: array of ref ConnState;
nconns: int;
nextid: int;

# Global config
useragent := "Mozilla/5.0 (Inferno) Webfs/1.0";
jar: ref Jar;
done: chan of ref Done;
inflight: int;	# fetches that have yet to report on done

# webfs is an exception to the core (/lib/sh/core): the public web has
# not moved to CNSA's TLS.  Its serve loop, and the fetchers it starts,
# have the legacy pieces (legacy(2)), and its HTTP client is loaded
# there, as the TLS under it loads its pieces when it is initialised;
# the caller's name space, where /mnt/web is mounted, keeps the core.
loadweb(): string
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil)
		return sys->sprint("cannot load %s: %r", Legacy->PATH);
	if((e := legacy->bind()) != nil)
		return e;
	webclient = load Webclient Webclient->PATH;
	if(webclient == nil)
		return sys->sprint("cannot load %s: %r", Webclient->PATH);
	if((e = webclient->init()) != nil)
		return e;
	jar = Jar.new();
	return nil;
}

usage()
{
	sys->fprint(stderr, "Usage: webfs [-D] [mountpoint]\n");
	raise "fail:usage";
}

nomod(s: string)
{
	sys->fprint(stderr, "webfs: can't load %s: %r\n", s);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	stderr = sys->fildes(2);

	styx = load Styx Styx->PATH;
	if(styx == nil)
		nomod(Styx->PATH);
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		nomod(Styxservers->PATH);
	styxservers->init(styx);


	urlmod = load Url Url->PATH;
	if(urlmod == nil)
		nomod(Url->PATH);
	urlmod->init();

	arg := load Arg Arg->PATH;
	if(arg == nil)
		nomod(Arg->PATH);
	arg->init(args);

	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		* =>	usage();
		}
	args = arg->argv();
	arg = nil;

	mountpt := "/mnt/web";
	if(args != nil)
		mountpt = hd args;

	# Initialize connection pool
	conns = array[0] of ref ConnState;
	nconns = 0;
	nextid = 1;
	vers = 0;
	done = chan of ref Done;

	sys->pctl(Sys->FORKFD, nil);

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr, "webfs: can't create pipe: %r\n");
		raise "fail:pipe";
	}

	# the serve loop loads the HTTP client, in a name space of its own
	# (see loadweb), and says whether it could
	errc := chan of string;
	spawn server(fds[0], errc);
	fds[0] = nil;
	if((e := <-errc) != nil) {
		sys->fprint(stderr, "webfs: webclient init: %s\n", e);
		raise "fail:init";
	}

	ensuredir(mountpt);

	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(stderr, "webfs: mount failed: %r\n");
		raise "fail:mount";
	}
}

# Allocate a new connection, return its ID
newconn(): ref ConnState
{
	# A connection's number is 24 bits of its files' qids: past that
	# it was another connection's files. The numbers go round, past
	# those still in use.
	for(;;){
		if(nextid <= 0 || nextid > MAXID)
			nextid = 1;
		if(findconn(nextid) == nil)
			break;
		nextid++;
	}
	id := nextid++;
	c := ref ConnState(id, "", "GET", nil, nil, nil, "", 0, "", 0, 0, nil, 0, 0, nil, sys->millisec(), 0, nil, 0, nil, 0, nil);

	# The pool is never changed where it stands: the navigator, a
	# process of its own, walks it while this one adds and removes,
	# and met a slot not yet filled or just emptied (nil, and it died:
	# every walk after waited for ever). A new array takes the old
	# one's place in one assignment.
	nc := array[len conns + 1] of ref ConnState;
	nc[0:] = conns;
	nc[len conns] = c;
	conns = nc;
	nconns = len conns;
	vers++;
	reap();
	return c;
}

# Forget the oldest idle connections beyond MAXIDLE that have been idle
# IDLEMS, and any beyond HARDIDLE, with their responses.
reap()
{
	idle := 0;
	now := sys->millisec();
	a := conns;	# freeconn replaces conns
	for(i := len a - 1; i >= 0; i--) {
		c := a[i];
		if(c.nopen > 0 || c.fetching || c.pending != nil)
			continue;
		if(++idle > HARDIDLE || idle > MAXIDLE && now - c.used >= IDLEMS)
			freeconn(c.id);
	}
}

# Find connection by ID
findconn(id: int): ref ConnState
{
	a := conns;
	for(i := 0; i < len a; i++)
		if(a[i].id == id)
			return a[i];
	return nil;
}

# Free a connection
freeconn(id: int)
{
	a := conns;
	for(i := 0; i < len a; i++) {
		if(a[i].id == id) {
			nc := array[len a - 1] of ref ConnState;
			nc[0:] = a[0:i];
			nc[i:] = a[i+1:];
			conns = nc;
			nconns = len conns;
			vers++;
			return;
		}
	}
}

# Encode qid path: connid << 8 | filetype
MKPATH(connid, filetype: int): big
{
	return big ((connid << 8) | filetype);
}

# Decode connection ID from qid path
CONNID(path: big): int
{
	return (int path >> 8) & 16rFFFFFF;
}

# Decode file type from qid path
FTYPE(path: big): int
{
	return int path & 16rFF;
}

# Start c's fetch, if it needs one; m waits for it.  Returns 0 if
# c's response is already there and m can be answered now.
needfetch(c: ref ConnState, m: ref Tmsg): int
{
	if(c.fetched)
		return 0;
	c.pending = m :: c.pending;
	if(c.fetching)
		return 1;
	c.fetching = 1;
	if(c.url == "") {
		spawn fetchdone(ref Done(c, c.gen, nil, "no URL set", 0));
		return 1;
	}

	hdrs := c.headers;
	has_ua := 0;
	has_ae := 0;
	for(h := hdrs; h != nil; h = tl h)
		case tolower((hd h).name) {
		"user-agent" =>
			has_ua = 1;
		"accept-encoding" =>
			has_ae = 1;
		"accept" =>
			# (events are wanted as they are sent, and an encoded
			# body is had whole)
			if(c.aslive && tolower((hd h).value) == "text/event-stream" && !has_ae) {
				hdrs = Header("Accept-Encoding", "identity") :: hdrs;
				has_ae = 1;
			}
		}
	if(!has_ua)
		hdrs = Header("User-Agent", useragent) :: hdrs;
	if(!has_ae)
		hdrs = Header("Accept-Encoding", "gzip, deflate, br") :: hdrs;
	j := jar;
	if(c.nocookies)
		j = nil;
	inflight++;
	c.ended = 0;
	c.cut = nil;
	c.live = nil;
	if(c.aslive) {
		c.live = ref Live(chan[1] of ref Response, 0);
		end := chan of ref Done;
		spawn relay(c, c.gen, c.live.got, end);
		spawn fetcher(c, c.gen, c.method, c.url, hdrs, c.postdata, j, c.types, c.once, c.site, c.live, end);
	} else
		spawn fetcher(c, c.gen, c.method, c.url, hdrs, c.postdata, j, c.types, c.once, c.site, nil, done);
	return 1;
}

fetcher(c: ref ConnState, gen: int, method, url: string, hdrs: list of Header, body: array of byte, j: ref Jar, types: list of string, once: int, site: string, l: ref Live, end: chan of ref Done)
{
	resp: ref Response;
	err: string;
	{
		if(l != nil)
			(resp, err) = webclient->requestlive(method, url, hdrs, body, j, types, once, site, l);
		else if(site != nil)
			(resp, err) = webclient->requestsite(method, url, hdrs, body, j, types, once, site);
		else if(once)
			(resp, err) = webclient->requestonce(method, url, hdrs, body, j, types);
		else
			(resp, err) = webclient->requesttypes(method, url, hdrs, body, j, types);
	} exception e {
	"*" =>
		resp = nil;
		err = "fetch failed: " + e;
	}
	if(l != nil)
		l.got <-= nil;	# (that is all of it)
	end <-= ref Done(c, gen, resp, err, 0);
}

# what has come of a live fetch, told to the serve loop as it can take
# it, and then how it ended
relay(c: ref ConnState, gen: int, got: chan of ref Response, end: chan of ref Done)
{
	while((r := <-got) != nil)
		done <-= ref Done(c, gen, r, nil, 1);
	done <-= <-end;
}

fetchdone(d: ref Done)
{
	done <-= d;
}

# A fetch finished: record it and answer what waited for it.
finish(srv: ref Styxserver, d: ref Done)
{
	c := d.conn;
	if(!d.more) {
		c.fetching = 0;
		c.ended = 1;
		c.live = nil;
		c.used = sys->millisec();
		inflight--;
	}
	if(d.gen == c.gen && c.fetched && (d.more || d.err != nil)) {
		# (the header is known: this is more of the body, or its end)
		c.cut = d.err;
		if(d.resp != nil)
			c.resp = d.resp;
	} else if(d.gen == c.gen) {
		if(d.err == nil && d.resp == nil)
			d.err = "no response";
		if(d.err != nil) {
			c.status = "error: " + d.err;
			c.resp = nil;
			c.contenttype = "";
		} else {
			c.resp = d.resp;
			c.status = string d.resp.statuscode + " " + d.resp.status;
			c.contenttype = d.resp.hdrval("Content-Type");
			if(c.contenttype == nil)
				c.contenttype = "";
		}
		c.fetched = 1;
		vers++;
	}
	# a stale fetch leaves fetched unset, so these start the new one
	p := c.pending;
	c.pending = nil;
	r: list of ref Tmsg;
	for(; p != nil; p = tl p)
		r = hd p :: r;
	for(; r != nil; r = tl r)
		handle(srv, hd r);
}

# Forget a flushed request that is waiting for a fetch.
flushpending(tag: int)
{
	a := conns;
	for(i := 0; i < len a; i++) {
		c := a[i];
		keep: list of ref Tmsg;
		for(p := c.pending; p != nil; p = tl p)
			if((hd p).tag != tag)
				keep = hd p :: keep;
		c.pending = nil;
		for(; keep != nil; keep = tl keep)
			c.pending = hd keep :: c.pending;
	}
}

# The processes that serve, in a name space of their own, taken before
# the mount is made.  The navigator and the reader of requests ran in
# the caller's, and kept it for as long as they lived, this server's
# own mount in it: so the server never saw its last client go, and
# whatever else that name space held was held too.  /lib/charon/confine
# starts a webfs for each browser, and each stayed when its browser
# left, with the launcher's name space, the export behind it and that
# export's servers: sixteen processes a visit.  A server whose mount no
# name space has any more ends, as its serve loop always meant it to.
server(fd: ref Sys->FD, errc: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	navops := chan of ref Navop;
	spawn navigator(navops);
	(tchan, srv) := Styxserver.new(fd, Navigator.new(navops), big Qroot);
	fd = nil;
	serveloop(tchan, srv, errc, navops);
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, errc: chan of string, navops: chan of ref Navop)
{
	sys->pctl(Sys->FORKNS|Sys->NEWFD, 1::2::srv.fd.fd::nil);
	if((e := loadweb()) != nil) {
		errc <-= e;
		return;
	}
	errc <-= nil;

Serve:
	for(;;) alt {
	gm := <-tchan =>
		if(gm == nil)
			break Serve;
		if(tagof gm == tagof Tmsg.Readerror) {
			pick m := gm {
			Readerror =>
				sys->fprint(stderr, "webfs: fatal read error: %s\n", m.error);
			}
			break Serve;
		}
		handle(srv, gm);
	d := <-done =>
		finish(srv, d);
	}
	navops <-= nil;
	# Fetches still out had no one to report to, and waited to for
	# ever, each with its connection and what it had read. They are
	# heard out, and what they say is dropped.
	for(i := 0; i < len conns; i++)
		if(conns[i].live != nil)
			conns[i].live.stop = 1;
	if(inflight > 0)
		spawn drain(inflight);
}

drain(n: int)
{
	while(n > 0)
		if(!(<-done).more)
			n--;
}

handle(srv: ref Styxserver, gm: ref Tmsg)
{
		pick m := gm {
		Open =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.open(m);
				break;
			}

			mode := styxservers->openmode(m.mode);
			if(mode < 0) {
				srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
				break;
			}
			# This open is webfs's own, not the library's, and asked
			# neither of the library's questions. A fid opened twice
			# counted its connection open twice and closed once, so
			# the connection and its response were kept for good; and
			# the files' modes were for show: the cookies, 0600, were
			# anyone's to read.
			if(c.isopen) {
				srv.reply(ref Rmsg.Error(m.tag, Eisopen));
				break;
			}
			(od, nil) := dirgen(c.path);
			if(od == nil) {
				srv.reply(ref Rmsg.Error(m.tag, Enotfound));
				break;
			}
			if(!styxservers->openok(c.uname, m.mode, od.mode, od.uid, od.gid)) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}

			ft := FTYPE(c.path);
			# Trigger fetch when body is opened for reading
			if(ft == Qbody && (mode == Sys->OREAD || mode == Sys->ORDWR)) {
				connid := CONNID(c.path);
				conn := findconn(connid);
				if(conn != nil && needfetch(conn, gm))
					break;
			}

			if((conn := findconn(CONNID(c.path))) != nil)
				conn.nopen++;
			qid := Qid(c.path, 0, c.qtype);
			c.open(mode, qid);
			srv.reply(ref Rmsg.Open(m.tag, qid, srv.iounit()));

		Read =>
			(c, err) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}

			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}

			ft := FTYPE(c.path);
			connid := CONNID(c.path);

			case ft {
			Qclone =>
				# the read after the number is the end of the file:
				# it made a second connection, which put out the
				# oldest idle one, another client's
				if(m.offset != big 0) {
					srv.reply(ref Rmsg.Read(m.tag, array[0] of byte));
					break;
				}
				conn := newconn();
				data := array of byte (string conn.id + "\n");
				srv.reply(styxservers->readbytes(m, data));

			Qgctl =>
				data := array of byte ("useragent " + useragent + "\n");
				srv.reply(styxservers->readbytes(m, data));

			Qctl =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				info := "url " + conn.url + "\n" +
					"method " + conn.method + "\n";
				for(h := conn.headers; h != nil; h = tl h)
					info += "header " + (hd h).name + ": " + (hd h).value + "\n";
				if(conn.types != nil) {
					info += "types";
					for(t := conn.types; t != nil; t = tl t)
						info += " " + hd t;
					info += "\n";
				}
				srv.reply(styxservers->readbytes(m, array of byte info));

			Qbody =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				if(needfetch(conn, gm))
					break;
				if(conn.fetching && conn.aslive && (conn.resp == nil || m.offset >= big len conn.resp.body)) {
					conn.pending = gm :: conn.pending;
					break;
				}
				if(conn.cut != nil && (conn.resp == nil || m.offset >= big len conn.resp.body)) {
					srv.reply(ref Rmsg.Error(m.tag, conn.cut));
					break;
				}
				if(conn.resp != nil && conn.resp.body != nil)
					srv.reply(styxservers->readbytes(m, conn.resp.body));
				else
					srv.reply(styxservers->readbytes(m, array[0] of byte));

			Qpostbody =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				if(conn.postdata != nil)
					srv.reply(styxservers->readbytes(m, conn.postdata));
				else
					srv.reply(styxservers->readbytes(m, array[0] of byte));

			Qcontenttype =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				if(needfetch(conn, gm))
					break;
				srv.reply(styxservers->readbytes(m, array of byte conn.contenttype));

			Qstatus =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				if(needfetch(conn, gm))
					break;
				srv.reply(styxservers->readbytes(m, array of byte conn.status));

			Qurl or Qheader =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				if(needfetch(conn, gm))
					break;
				val := "";
				if(conn.resp != nil && ft == Qurl)
					val = conn.resp.url + "\n";
				else if(conn.resp != nil) {
					for(h := conn.resp.headers; h != nil; h = tl h)
						val += (hd h).name + ": " + (hd h).value + "\n";
				}
				srv.reply(styxservers->readbytes(m, array of byte val));

			Qcookies =>
				srv.reply(styxservers->readbytes(m, array of byte jar.text()));

			# Parsed URL components
			Qpurl or Qpscheme or Qphost or Qpport or
			Qppath or Qpquery or Qpfragment =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				val := parsedfield(conn, ft);
				srv.reply(styxservers->readbytes(m, array of byte val));

			* =>
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}

		Write =>
			(c, merr) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, merr));
				break;
			}

			ft := FTYPE(c.path);
			connid := CONNID(c.path);
			data := string m.data;

			# Strip trailing newline
			if(len data > 0 && data[len data - 1] == '\n')
				data = data[0:len data - 1];

			case ft {
			Qgctl =>
				# Global ctl: "useragent <string>"
				if(hasprefix(data, "useragent "))
					useragent = data[len "useragent ":];
				else {
					srv.reply(ref Rmsg.Error(m.tag, "unknown ctl command"));
					break;
				}
				vers++;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));

			Qcookies =>
				# one cookie per line, as read gives them, or "clear"
				(nil, lines) := sys->tokenize(data, "\n");
				err: string;
				for(; lines != nil && err == nil; lines = tl lines)
					if(hd lines == "clear")
						jar.clear();
					else
						err = jar.add(hd lines);
				if(err != nil) {
					srv.reply(ref Rmsg.Error(m.tag, err));
					break;
				}
				srv.reply(ref Rmsg.Write(m.tag, len m.data));

			Qctl =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				cerr := connctl(conn, data);
				if(cerr != nil) {
					srv.reply(ref Rmsg.Error(m.tag, cerr));
					break;
				}
				srv.reply(ref Rmsg.Write(m.tag, len m.data));

			Qpostbody =>
				conn := findconn(connid);
				if(conn == nil) {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
					break;
				}
				# a body larger than one message comes in several
				# writes: each lands at its offset, and offset 0
				# starts a new body
				off := int m.offset;
				if(off < 0 || off > len conn.postdata)
					off = len conn.postdata;
				if(m.offset == big 0)
					off = 0;
				if(off + len m.data > MAXPOST) {
					srv.reply(ref Rmsg.Error(m.tag, "post body too large"));
					break;
				}
				body := array[off + len m.data] of byte;
				body[0:] = conn.postdata[0:off];
				body[off:] = m.data;
				conn.postdata = body;
				conn.fetched = 0;
				conn.gen++;
				vers++;
				srv.reply(ref Rmsg.Write(m.tag, len m.data));

			* =>
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}

		Flush =>
			flushpending(m.oldtag);
			srv.default(gm);

		Clunk =>
			closed(srv.clunk(m));

		Remove =>
			closed(srv.remove(m));

		* =>
			srv.default(gm);
		}
}

# A fid is gone; if it was open on a connection's file, that's one less.
closed(f: ref Fid)
{
	if(f != nil && f.isopen && (conn := findconn(CONNID(f.path))) != nil) {
		conn.nopen--;
		conn.used = sys->millisec();
		if(conn.nopen == 0 && conn.live != nil)
			conn.live.stop = 1;	# (nobody is there to have the rest)
	}
}

# Process connection ctl commands
# RFC 9110's token
token(s: string): int
{
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9')
			continue;
		case c {
		'!' or '#' or '$' or '%' or '&' or '\'' or '*' or '+' or '-' or '.' or '^' or '_' or '`' or '|' or '~' =>
			;
		* =>
			return 0;
		}
	}
	return len s > 0;
}

connctl(c: ref ConnState, data: string): string
{
	if(data == "stop") {
		if(c.live != nil)
			c.live.stop = 1;
		return nil;
	}
	if(c.live != nil && !(c.live.stop))
		c.live.stop = 1;	# (what follows changes the request)
	if(data == "live on" || data == "live off") {
		c.aslive = data == "live on";
		c.fetched = 0;
		c.gen++;
		vers++;
		return nil;
	}
	if(hasprefix(data, "url ")) {
		c.url = data[len "url ":];
		c.fetched = 0;
		c.gen++;
		c.resp = nil;
		c.status = "";
		c.contenttype = "";
		vers++;
		return nil;
	}
	if(hasprefix(data, "method ")) {
		m := data[len "method ":];
		case um := toupper(m) {
		"GET" or "POST" or "PUT" or "DELETE" or "HEAD" or "OPTIONS" =>
			c.method = um;	# (these in any case, any other as it is: RFC 9110 9.1)
		"CONNECT" or "TRACE" or "TRACK" =>
			return "invalid method: " + m;
		* =>
			if(!token(m))
				return "invalid method: " + m;
			c.method = m;
		}
		c.fetched = 0;
		c.gen++;
		vers++;
		return nil;
	}
	if(data == "cookies off" || data == "cookies on") {
		c.nocookies = data == "cookies off";
		c.site = nil;
		c.fetched = 0;
		c.gen++;
		vers++;
		return nil;
	}
	if(hasprefix(data, "cookies site ")) {
		c.nocookies = 0;
		c.site = data[len "cookies site ":];
		c.fetched = 0;
		c.gen++;
		vers++;
		return nil;
	}
	if(data == "redirects off" || data == "redirects on") {
		c.once = data == "redirects off";
		c.fetched = 0;
		c.gen++;
		vers++;
		return nil;
	}
	if(hasprefix(data, "types ") || data == "types") {
		(nil, c.types) = sys->tokenize(data[len "types":], " \t");
		c.fetched = 0;
		c.gen++;
		vers++;
		return nil;
	}
	if(hasprefix(data, "header ")) {
		hdr := data[len "header ":];
		# Find ": " separator
		for(i := 0; i < len hdr; i++) {
			if(hdr[i] == ':' && (i+1 == len hdr || hdr[i+1] == ' ')) {	# (a value may be empty)
				if(len c.headers >= MAXHDRS)
					return "too many headers";
				v := "";
				if(i+2 < len hdr)
					v = hdr[i+2:];
				c.headers = Header(hdr[0:i], v) :: c.headers;
				c.fetched = 0;
				c.gen++;
				vers++;
				return nil;
			}
		}
		return "bad header format (use: header Name: Value)";
	}
	return "unknown ctl command: " + data;
}

# Get parsed URL field value
parsedfield(c: ref ConnState, ft: int): string
{
	if(c.url == "")
		return "";
	pu := urlmod->makeurl(c.url);
	if(pu == nil)
		return "";
	case ft {
	Qpurl =>      return pu.tostring();
	Qpscheme =>   return schemename(pu.scheme);
	Qphost =>     return pu.host;
	Qpport =>     return pu.port;
	Qppath =>     return pu.path;
	Qpquery =>    return pu.query;
	Qpfragment => return pu.frag;
	}
	return "";
}

schemename(scheme: int): string
{
	case scheme {
	Url->HTTP =>   return "http";
	Url->HTTPS =>  return "https";
	Url->FTP =>    return "ftp";
	Url->FILE =>   return "file";
	}
	return "unknown";
}

# --- Directory generation ---

dir(qid: Sys->Qid, name: string, length: big, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.length = length;
	return d;
}

dirgen(p: big): (ref Sys->Dir, string)
{
	ft := FTYPE(p);
	connid := CONNID(p);

	case ft {
	Qroot =>
		return (dir(Qid(p, vers, Sys->QTDIR), "/", big 0, 8r755), nil);

	Qclone =>
		return (dir(Qid(p, vers, Sys->QTFILE), "clone", big 0, 8r444), nil);

	Qgctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);

	Qcookies =>
		# the jar's own count of its changes: a reader that kept the
		# text asks only whether it is still the jar's
		return (dir(Qid(p, jar.vers, Sys->QTFILE), "cookies", big 0, 8r600), nil);

	Qconndir =>
		return (dir(Qid(p, vers, Sys->QTDIR), string connid, big 0, 8r755), nil);

	Qurl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "url", big 0, 8r444), nil);

	Qheader =>
		return (dir(Qid(p, vers, Sys->QTFILE), "header", big 0, 8r444), nil);

	Qctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);

	Qbody =>
		return (dir(Qid(p, vers, Sys->QTFILE), "body", big 0, 8r444), nil);

	Qpostbody =>
		return (dir(Qid(p, vers, Sys->QTFILE), "postbody", big 0, 8r644), nil);

	Qcontenttype =>
		return (dir(Qid(p, vers, Sys->QTFILE), "contenttype", big 0, 8r444), nil);

	Qstatus =>
		return (dir(Qid(p, vers, Sys->QTFILE), "status", big 0, 8r444), nil);

	Qparseddir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "parsed", big 0, 8r555), nil);

	Qpurl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "url", big 0, 8r444), nil);

	Qpscheme =>
		return (dir(Qid(p, vers, Sys->QTFILE), "scheme", big 0, 8r444), nil);

	Qphost =>
		return (dir(Qid(p, vers, Sys->QTFILE), "host", big 0, 8r444), nil);

	Qpport =>
		return (dir(Qid(p, vers, Sys->QTFILE), "port", big 0, 8r444), nil);

	Qppath =>
		return (dir(Qid(p, vers, Sys->QTFILE), "path", big 0, 8r444), nil);

	Qpquery =>
		return (dir(Qid(p, vers, Sys->QTFILE), "query", big 0, 8r444), nil);

	Qpfragment =>
		return (dir(Qid(p, vers, Sys->QTFILE), "fragment", big 0, 8r444), nil);
	}

	return (nil, Enotfound);
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);

		Walk =>
			ft := FTYPE(n.path);
			connid := CONNID(n.path);

			case ft {
			Qroot =>
				case n.name {
				".." =>
					;  # stay at root
				"clone" =>
					n.path = MKPATH(0, Qclone);
				"ctl" =>
					n.path = MKPATH(0, Qgctl);
				"cookies" =>
					n.path = MKPATH(0, Qcookies);
				* =>
					# Try as connection ID
					id := strtoint(n.name);
					if(id > 0 && findconn(id) != nil)
						n.path = MKPATH(id, Qconndir);
					else {
						n.reply <-= (nil, Enotfound);
						continue;
					}
				}
				n.reply <-= dirgen(n.path);

			Qconndir =>
				case n.name {
				".." =>
					n.path = big Qroot;
				"ctl" =>
					n.path = MKPATH(connid, Qctl);
				"body" =>
					n.path = MKPATH(connid, Qbody);
				"postbody" =>
					n.path = MKPATH(connid, Qpostbody);
				"contenttype" =>
					n.path = MKPATH(connid, Qcontenttype);
				"status" =>
					n.path = MKPATH(connid, Qstatus);
				"url" =>
					n.path = MKPATH(connid, Qurl);
				"header" =>
					n.path = MKPATH(connid, Qheader);
				"parsed" =>
					n.path = MKPATH(connid, Qparseddir);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qparseddir =>
				case n.name {
				".." =>
					n.path = MKPATH(connid, Qconndir);
				"url" =>
					n.path = MKPATH(connid, Qpurl);
				"scheme" =>
					n.path = MKPATH(connid, Qpscheme);
				"host" =>
					n.path = MKPATH(connid, Qphost);
				"port" =>
					n.path = MKPATH(connid, Qpport);
				"path" =>
					n.path = MKPATH(connid, Qppath);
				"query" =>
					n.path = MKPATH(connid, Qpquery);
				"fragment" =>
					n.path = MKPATH(connid, Qpfragment);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			* =>
				n.reply <-= (nil, "not a directory");
			}

		Readdir =>
			ft := FTYPE(m.path);
			connid := CONNID(m.path);

			case ft {
			Qroot =>
				# Root: clone, ctl, plus connection directories
				entries: list of big;
				entries = MKPATH(0, Qclone) :: entries;
				entries = MKPATH(0, Qgctl) :: entries;
				entries = MKPATH(0, Qcookies) :: entries;
				a := conns;
				for(i := 0; i < len a; i++)
					entries = MKPATH(a[i].id, Qconndir) :: entries;

				# Reverse to preserve order
				rev: list of big;
				for(; entries != nil; entries = tl entries)
					rev = hd entries :: rev;
				entries = rev;

				i = 0;
				for(e := entries; e != nil; e = tl e) {
					if(i >= n.offset && n.count > 0) {
						n.reply <-= dirgen(hd e);
						n.count--;
					}
					i++;
				}
				n.reply <-= (nil, nil);

			Qconndir =>
				files := array[] of {
					MKPATH(connid, Qctl),
					MKPATH(connid, Qbody),
					MKPATH(connid, Qpostbody),
					MKPATH(connid, Qcontenttype),
					MKPATH(connid, Qstatus),
					MKPATH(connid, Qurl),
					MKPATH(connid, Qheader),
					MKPATH(connid, Qparseddir),
				};
				i := n.offset;
				for(; i < len files && n.count > 0; i++) {
					n.reply <-= dirgen(files[i]);
					n.count--;
				}
				n.reply <-= (nil, nil);

			Qparseddir =>
				files := array[] of {
					MKPATH(connid, Qpurl),
					MKPATH(connid, Qpscheme),
					MKPATH(connid, Qphost),
					MKPATH(connid, Qpport),
					MKPATH(connid, Qppath),
					MKPATH(connid, Qpquery),
					MKPATH(connid, Qpfragment),
				};
				i := n.offset;
				for(; i < len files && n.count > 0; i++) {
					n.reply <-= dirgen(files[i]);
					n.count--;
				}
				n.reply <-= (nil, nil);

			* =>
				n.reply <-= (nil, "not a directory");
			}
		}
	}
}

# --- Helpers ---

ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;

	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			ensuredir(path[0:i]);
			break;
		}
	}

	fd = sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd == nil)
		sys->fprint(stderr, "webfs: cannot create directory %s: %r\n", path);
}

rf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[Sys->NAMEMAX] of byte;
	n := sys->read(fd, b, len b);
	if(n < 0)
		return nil;
	return string b[0:n];
}

strtoint(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return -1;
		# no number so long is a connection's: with more digits it
		# wrapped, to the number of one that was
		if(i >= 9)
			return -1;
		n = n * 10 + (c - '0');
	}
	if(len s == 0)
		return -1;
	return n;
}

toupper(s: string): string
{
	b := array of byte s;
	for(i := 0; i < len b; i++) {
		c := int b[i];
		if(c >= 'a' && c <= 'z')
			b[i] = byte (c - 'a' + 'A');
	}
	return string b;
}

tolower(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		r[len r] = c;
	}
	return r;
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}
