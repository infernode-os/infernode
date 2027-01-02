implement Originfs;

#
# originfs - webfs as one origin's page may use it.
#
# A page's realm sees this, not webfs, at /mnt/web (docs/JS-ENGINE.md
# §6.2).  It is started by the realm while it confines itself, forks its
# own name space (which still has webfs), and is mounted in the realm's;
# a script, or a bug in the engine, can do only what this lets through,
# because nothing else of the network is in the realm's name space.
#
#	clone		read: a request directory's number
#	cookies		the jar's cookies this origin's documents may see
#			(not HttpOnly; Secure only for an https page);
#			writing a line in webfs's form sets one for this
#			origin's host or a domain above it, never HttpOnly
#	N/ctl		written before the request: url (http or https only),
#			method, header (the Fetch standard's forbidden
#			request headers are dropped), mode (cors, no-cors or
#			same-origin; cors when not said) and credentials
#			(omit, same-origin or include; same-origin when not
#			said); own, a header the browser itself sends (of
#			Cache-Control, Pragma and Last-Event-ID); live on, the
#			answer is to be had as it comes: N/status once the
#			header has, and a read of N/body waits for more; stop,
#			at any time, the request is given up; cache, how the
#			answers kept of earlier ones are used (Fetch's cache
#			modes: default, no-store, reload, no-cache, force-cache
#			or only-if-cached)
#	N/postbody	the request body
#	N/body, status, url, contenttype, header
#			the response, as webfs's, once this has let it
#			through; reading one makes the request
#
# What the realm cannot do through it: name a file: or other URL, send
# Cookie, Origin, Host or Referer of its own, read the jar's HttpOnly
# cookies, or read a response another origin did not offer it.  A
# cross-origin cors request carries this origin, is preflighted when it
# is not simple, and is given back only if the response allows this
# origin, with only the headers CORS exposes.  A cross-origin no-cors
# request (a classic script the page loads) is given back unless it is
# HTML, XML or JSON, as Opaque Response Blocking has it: a page can run
# another site's script, not read another site's documents.  Cookies go
# with a request when its credentials say so.
#
# Not done: SameSite (webfs's jar does not keep it), partitioned jars,
# Content-Security-Policy.  Each place a request is redirected to is
# judged as the first was (Fetch 4.4).
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import Styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Fid: import styxservers;
	nametree: Nametree;
	Tree: import nametree;
include "web/httpcache.m";
	httpcache: Httpcache;
include "web/originfs.m";

# paths: 0 root, 1 clone, 2 cookies; a request's are (N << 4) | its kind
Qroot, Qclone, Qcookies: con iota;
Kdir, Kctl, Kpostbody, Kbody, Kstatus, Kurl, Kctype, Kheader: con 1 + iota;
Knames := array[] of {"", "", "ctl", "postbody", "body", "status", "url", "contenttype", "header"};

Req: adt {
	n:	int;
	url:	string;
	method:	string;
	headers:	list of string;	# "Name: value", most recent first
	own:	list of string;	# the browser's own, which no preflight asks about
	mode:	string;
	creds:	string;
	redirect:	string;	# "follow", "error" or "manual"
	post:	array of byte;
	started:	int;
	done:	int;
	opens:	int;
	pending:	list of ref Tmsg.Read;
	# the response, once done
	status:	string;
	rurl:	string;
	ctype:	string;
	header:	string;
	body:	array of byte;
	live:	int;	# "live on": given as it comes
	ended:	int;	# all of it has
	cut:	string;	# or why it will not
	stop:	int;	# it is given up
	ctl:	ref Sys->FD;	# of webfs's request, while there is one
	cache:	string;	# the Fetch standard's cache mode
	kept:	ref Kept;	# what its answer is to be kept as, once it has all come
};

Kept: adt {
	key:	string;
	asked:	list of string;
	resp:	ref Resp;
};

pageorigin: string;
pagehttps := 0;
webfs: string;
reqs: array of ref Req;
nreq := 0;
user := "web";

serve(fd: ref Sys->FD, o: string, w: string, ready: chan of string)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	nametree = load Nametree Nametree->PATH;
	if(styx == nil || styxservers == nil || nametree == nil) {
		ready <-= sys->sprint("originfs: cannot load its modules: %r");
		return;
	}
	styx->init();
	styxservers->init(styx);
	nametree->init();
	httpcache = load Httpcache Httpcache->PATH;	# (without it nothing is kept)
	if(httpcache != nil && httpcache->init() != nil)
		httpcache = nil;
	# the realm changes its name space next: this keeps its own, and
	# none of the realm's descriptors
	sys->pctl(Sys->FORKNS, nil);
	sys->pctl(Sys->NEWFD, fd.fd :: nil);
	pageorigin = o;
	pagehttps = len o > 8 && o[0:8] == "https://";
	webfs = w;
	reqs = array[16] of ref Req;
	(tree, treeop) := nametree->start();
	tree.create(big Qroot, dir(".", Sys->DMDIR|8r555, Qroot));
	tree.create(big Qroot, dir("clone", 8r444, Qclone));
	tree.create(big Qroot, dir("cookies", 8r666, Qcookies));
	(tc, srv) := Styxserver.new(fd, Navigator.new(treeop), big Qroot);
	ready <-= nil;
	donec := chan of ref Req;
	for(;;) alt {
	m := <-tc =>
		if(m == nil) {
			stopall();
			tree.quit();
			return;
		}
		pick tm := m {
		Readerror =>
			stopall();
			tree.quit();
			return;
		* =>
			tmsg(srv, tree, m, donec);
		}
	r := <-donec =>
		r.done = 1;
		l := r.pending;
		r.pending = nil;
		for(; l != nil; l = tl l)
			answer(srv, r, hd l);
		release(tree, r);
	}
}

dir(name: string, perm: int, path: int): Sys->Dir
{
	d := sys->zerodir;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.qid.path = big path;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	else
		d.qid.qtype = Sys->QTFILE;
	d.mode = perm;
	return d;
}

# the page has gone: what is still coming for it need not
stopall()
{
	for(i := 1; i <= nreq; i++)
		if((r := reqs[i]) != nil && r.started && !r.ended)
			stopreq(r);
}

stopreq(r: ref Req)
{
	r.stop = 1;
	if((c := r.ctl) != nil)
		sys->fprint(c, "stop");
}

reqof(path: big): (ref Req, int)
{
	p := int path;
	n := p >> 4;
	if(n < 1 || n > nreq || reqs[n] == nil)
		return (nil, 0);
	return (reqs[n], p & 16rF);
}

tmsg(srv: ref Styxserver, tree: ref Tree, m: ref Tmsg, donec: chan of ref Req)
{
	pick tm := m {
	Open =>
		f := srv.open(tm);
		if(f != nil) {
			(r, nil) := reqof(f.path);
			if(r != nil && f.path > big 16)
				r.opens++;
		}
	Clunk =>
		f := srv.getfid(tm.fid);
		if(f != nil && f.isopen) {
			(r, nil) := reqof(f.path);
			if(r != nil) {
				if(--r.opens == 0 && r.live && r.started && !r.ended)
					stopreq(r);
				srv.clunk(tm);
				release(tree, r);
				return;
			}
		}
		srv.clunk(tm);
	Stat =>
		f := srv.getfid(tm.fid);
		if(f != nil && int f.path == Qcookies) {
			# the version counts the changes to this origin's cookies:
			# a reader that kept them asks only this
			cookiesread();
			d := dir("cookies", 8r666, Qcookies);
			d.qid.vers = cookvers;
			srv.reply(ref Rmsg.Stat(tm.tag, d));
			return;
		}
		srv.default(m);
	Read =>
		(f, err) := srv.canread(tm);
		if(f == nil) {
			srv.reply(ref Rmsg.Error(tm.tag, err));
			return;
		}
		if(f.qtype & Sys->QTDIR) {
			srv.read(tm);
			return;
		}
		case int f.path {
		Qclone =>
			r := newreq(tree);
			if(r == nil) {
				srv.reply(ref Rmsg.Error(tm.tag, "originfs: cannot make a request"));
				return;
			}
			srv.reply(styxservers->readstr(tm, string r.n));
			return;
		Qcookies =>
			srv.reply(styxservers->readstr(tm, cookiesread()));
			return;
		}
		(r, k) := reqof(f.path);
		if(r == nil) {
			srv.reply(ref Rmsg.Error(tm.tag, styxservers->Enotfound));
			return;
		}
		case k {
		Kctl =>
			srv.reply(styxservers->readstr(tm, ctltext(r)));
		Kpostbody =>
			srv.reply(styxservers->readbytes(tm, r.post));
		* =>
			if(r.done) {
				answer(srv, r, tm);
				return;
			}
			r.pending = tm :: r.pending;
			if(!r.started) {
				r.started = 1;
				spawn perform(r, donec);
			}
		}
	Write =>
		(f, err) := srv.canwrite(tm);
		if(f == nil) {
			srv.reply(ref Rmsg.Error(tm.tag, err));
			return;
		}
		if(int f.path == Qcookies) {
			if((e := cookieswrite(string tm.data)) != nil)
				srv.reply(ref Rmsg.Error(tm.tag, e));
			else
				srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
			return;
		}
		(r, k) := reqof(f.path);
		if(r == nil) {
			srv.reply(ref Rmsg.Error(tm.tag, styxservers->Eperm));
			return;
		}
		if(k == Kctl && trim(string tm.data) == "stop") {
			if(r.started && !r.ended)
				stopreq(r);
			srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
			return;
		}
		if(r.started) {
			srv.reply(ref Rmsg.Error(tm.tag, "originfs: the request is made"));
			return;
		}
		case k {
		Kctl =>
			if((e := ctl(r, string tm.data)) != nil)
				srv.reply(ref Rmsg.Error(tm.tag, e));
			else
				srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
		Kpostbody =>
			if(r.post == nil)
				r.post = array[0] of byte;
			off := int tm.offset;
			if(off < 0 || off > len r.post)
				off = len r.post;
			nb := array[off + len tm.data] of byte;
			nb[0:] = r.post[0:off];
			nb[off:] = tm.data;
			r.post = nb;
			srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
		* =>
			srv.reply(ref Rmsg.Error(tm.tag, styxservers->Eperm));
		}
	Flush =>
		for(i := 1; i <= nreq; i++) {
			r := reqs[i];
			if(r == nil)
				continue;
			kept: list of ref Tmsg.Read;
			for(l := r.pending; l != nil; l = tl l)
				if((hd l).tag != tm.oldtag)
					kept = hd l :: kept;
			r.pending = kept;
		}
		srv.reply(ref Rmsg.Flush(tm.tag));
	* =>
		srv.default(m);
	}
}

newreq(tree: ref Tree): ref Req
{
	n := nreq + 1;
	if(n >= len reqs) {
		a := array[2 * len reqs] of ref Req;
		a[0:] = reqs;
		reqs = a;
	}
	q := n << 4;
	if(tree.create(big Qroot, dir(string n, Sys->DMDIR|8r555, q | Kdir)) != nil)
		return nil;
	for(k := Kctl; k <= Kheader; k++) {
		perm := 8r444;
		if(k == Kctl || k == Kpostbody)
			perm = 8r666;
		tree.create(big (q | Kdir), dir(Knames[k], perm, q | k));
	}
	nreq = n;
	r := ref Req(n, nil, "GET", nil, nil, "cors", "same-origin", "follow", nil, 0, 0, 0, nil, nil, nil, nil, nil, nil, 0, 0, nil, 0, nil, "default", nil);
	reqs[n] = r;
	return r;
}

# a request done with, and no file of it open, is let go
release(tree: ref Tree, r: ref Req)
{
	if(!r.done || !r.ended || r.opens > 0 || r.pending != nil)
		return;
	q := r.n << 4;
	for(k := Kctl; k <= Kheader; k++)
		tree.remove(big (q | k));
	tree.remove(big (q | Kdir));
	reqs[r.n] = nil;
}

answer(srv: ref Styxserver, r: ref Req, m: ref Tmsg.Read)
{
	f := srv.getfid(m.fid);
	if(f == nil) {
		srv.reply(ref Rmsg.Error(m.tag, styxservers->Ebadfid));
		return;
	}
	(nil, k) := reqof(f.path);
	case k {
	Kbody =>
		if(m.offset >= big len r.body) {
			if(!r.ended) {
				r.pending = m :: r.pending;
				return;
			}
			if(r.cut != nil) {
				srv.reply(ref Rmsg.Error(m.tag, r.cut));
				return;
			}
		}
		srv.reply(styxservers->readbytes(m, r.body));
	Kstatus =>
		srv.reply(styxservers->readstr(m, r.status + "\n"));
	Kurl =>
		srv.reply(styxservers->readstr(m, r.rurl + "\n"));
	Kctype =>
		srv.reply(styxservers->readstr(m, r.ctype + "\n"));
	Kheader =>
		srv.reply(styxservers->readstr(m, r.header));
	* =>
		srv.reply(ref Rmsg.Error(m.tag, styxservers->Eperm));
	}
}

ctltext(r: ref Req): string
{
	s := "url " + r.url + "\nmethod " + r.method + "\nmode " + r.mode + "\ncredentials " + r.creds + "\nredirect " + r.redirect + "\n";
	for(l := rev(r.headers); l != nil; l = tl l)
		s += "header " + hd l + "\n";
	return s;
}

ctl(r: ref Req, s: string): string
{
	(nil, lines) := sys->tokenize(s, "\n");
	for(; lines != nil; lines = tl lines) {
		ln := trim(hd lines);
		(verb, arg) := splitword(ln);
		case verb {
		"url" =>
			case lower(scheme(arg)) {
			"http" or "https" =>
				r.url = arg;
			* =>
				return "originfs: not an http or https URL";
			}
		"method" =>
			case m := upper(arg) {
			"GET" or "HEAD" or "POST" or "PUT" or "DELETE" or "OPTIONS" =>
				r.method = m;
			"CONNECT" or "TRACE" or "TRACK" =>
				return "originfs: method not allowed";
			* =>
				r.method = arg;	# (webfs says if it is none)
			}
		"header" =>
			(name, nil) := splitheader(arg);
			if(name == nil)
				return "originfs: bad header";
			if(!forbidden(lower(name)))
				r.headers = arg :: r.headers;
		"own" =>
			(name, nil) := splitheader(arg);
			case lower(name) {
			"cache-control" or "pragma" or "last-event-id" =>
				r.own = arg :: r.own;
			* =>
				return "originfs: not a header of the browser's";
			}
		"mode" =>
			case arg {
			"cors" or "no-cors" or "same-origin" =>
				r.mode = arg;
			* =>
				return "originfs: bad mode";
			}
		"redirect" =>
			case arg {
			"follow" or "error" or "manual" =>
				r.redirect = arg;
			* =>
				return "originfs: bad redirect";
			}
		"credentials" =>
			case arg {
			"omit" or "same-origin" or "include" =>
				r.creds = arg;
			* =>
				return "originfs: bad credentials";
			}
		"cache" =>
			case arg {
			"default" or "no-store" or "reload" or "no-cache" or "force-cache" or "only-if-cached" =>
				r.cache = arg;
			* =>
				return "originfs: bad cache";
			}
		"live" =>
			r.live = arg == "on";
		"cookies" =>
			# webfs's form: off is omit, on is include
			case arg {
			"off" =>
				r.creds = "omit";
			"on" =>
				r.creds = "include";
			* =>
				return "originfs: bad cookies";
			}
		"" =>
			;
		* =>
			return "originfs: unknown ctl " + verb;
		}
	}
	return nil;
}

# the Fetch standard's forbidden request headers
forbidden(n: string): int
{
	case n {
	"accept-charset" or "accept-encoding" or "access-control-request-headers" or
	"access-control-request-method" or "connection" or "content-length" or "cookie" or
	"cookie2" or "date" or "dnt" or "expect" or "host" or "keep-alive" or "origin" or
	"referer" or "set-cookie" or "te" or "trailer" or "transfer-encoding" or "upgrade" or
	"via" =>
		return 1;
	}
	return prefix(n, "proxy-") || prefix(n, "sec-");
}

# ---- the request ----

Resp: adt {
	status:	string;	# "200 HTTP/1.1 200 OK", or "error: why"
	url:	string;
	ctype:	string;
	header:	string;
	body:	array of byte;
	fd:	ref Sys->FD;	# or it is to be read from here (a live request's)
};

perform(r: ref Req, donec: chan of ref Req)
{
	{
		if((fd := perform1(r)) != nil) {
			donec <-= r;	# (the header; now the body, as it comes)
			follow(r, fd, donec);
			if(r.cut == nil && !r.stop && (k := r.kept) != nil)
				httpcache->keep(k.key, k.asked, k.resp.status, k.resp.ctype, k.resp.header, r.body);
		}
	} exception e {
	"*" =>
		if(r.done)
			r.cut = "originfs: " + e;
		else {
			r.status = "error: originfs: " + e;
			r.body = nil;
			r.header = "";
		}
	}
	r.ctl = nil;
	r.ended = 1;
	donec <-= r;
}

follow(r: ref Req, fd: ref Sys->FD, donec: chan of ref Req)
{
	a := array[65536] of byte;
	a[0:] = r.body;	# (what has been read already)
	n := len r.body;
	for(;;) {
		if(n == len a) {
			na := array[2 * len a] of byte;
			na[0:] = a;
			a = na;
		}
		k := sys->read(fd, a[n:], len a - n);
		if(k < 0)
			r.cut = sys->sprint("%r");
		if(k <= 0)
			return;
		n += k;
		r.body = a[0:n];
		donec <-= r;
	}
}

# the request made, and its answer in r; or what its body is to be read
# from, for one that is live
perform1(r: ref Req): ref Sys->FD
{
	if(r.url == nil) {
		fail(r, "no url");
		return nil;
	}
	url := r.url;
	method := r.method;
	post := r.post;
	headers := rev(r.headers);
	creds := r.creds == "include";
	crossed := 0;	# another origin has been asked: what comes back is as from one
	org := pageorigin;	# whose request it is; "null" once sent on by another
	resp: ref Resp;
	for(hop := 0;; hop++) {
		same := origin(url) == pageorigin && !crossed;
		if(!same && r.mode == "same-origin") {
			fail(r, "cross-origin request in same-origin mode");
			return nil;
		}
		cookies := creds || r.creds == "same-origin" && same;
		cors := !same && r.mode == "cors";
		if(!same)
			crossed = 1;
		simple := method == "GET" || method == "HEAD" || method == "POST";
		if(!same && r.mode == "no-cors" && !simple) {
			fail(r, "no-cors needs a simple method");
			return nil;
		}
		if(cors) {
			extra: list of string;
			for(l := headers; l != nil; l = tl l) {
				(n, v) := splitheader(hd l);
				n = lower(n);
				if(!safeheader(n, v))
					extra = n :: extra;
			}
			if(!simple || extra != nil) {
				pre := "Accept: */*" :: "Origin: " + org :: "Access-Control-Request-Method: " + method :: nil;
				if(extra != nil)
					pre = "Access-Control-Request-Headers: " + join(sort(extra), ",") :: pre;
				p := fetch(url, "OPTIONS", pre, 0, nil, nil);
				if(!preflightok(p, method, extra, creds, org)) {
					fail(r, "blocked by CORS: the preflight to " + url + " did not allow it");
					return nil;
				}
			}
		}
		hl := headers;
		if(cors || !(method == "GET" || method == "HEAD"))
			hl = "Origin: " + org :: hl;
		for(ol := r.own; ol != nil; ol = tl ol)
			hl = hd ol :: hl;
		resp = cached(url, method, hl, cookies, post, r, org);
		if(prefix(resp.status, "error:")) {
			r.status = resp.status;
			return nil;
		}
		resp.url = url;
		if(cors && !corsok(resp.header, creds, org)) {
			# an error page seldom carries the CORS headers: say
			# which it was, or a refusal reads as a policy
			why := "";
			if((c := statuscode(resp.status)) < 200 || c >= 300)
				why = sys->sprint(" (it answered %d)", c);
			fail(r, "blocked by CORS: " + url + " does not allow " + org + why);
			return nil;
		}
		c := statuscode(resp.status);
		next := ascii(headerval(resp.header, "location"));
		if(!(c == 301 || c == 302 || c == 303 || c == 307 || c == 308))
			break;
		case r.redirect {
		"error" =>
			fail(r, "redirected, which was refused");
			return nil;
		"manual" =>
			fail(r, "opaqueredirect");
			return nil;
		}
		if(next == "")
			break;
		s := lower(scheme(next));
		if(s != "http" && s != "https" || hop >= Maxhops || cors && userinfo(next)) {
			fail(r, "redirected to " + next);
			return nil;
		}
		if(origin(next) != origin(url)) {
			if(crossed)
				org = "null";
			headers = without(headers, "authorization" :: nil);
		}
		if(c == 303 && method != "GET" && method != "HEAD" || (c == 301 || c == 302) && method == "POST") {
			method = "GET";
			post = nil;
			headers = without(headers, "content-encoding" :: "content-language" :: "content-location" :: "content-type" :: "content-length" :: nil);
		}
		url = next;
	}
	if(crossed && r.mode == "no-cors" && resp.fd != nil) {
		# (its first bytes are what it is judged by)
		b := array[1024] of byte;
		if((k := sys->read(resp.fd, b, len b)) > 0)
			resp.body = b[0:k];
	}
	if(crossed)
		case r.mode {
		"no-cors" =>
			if(orbblocks(resp.ctype, resp.body)) {
				fail(r, "blocked: " + resp.url + " is another origin's " + essence(resp.ctype));
				return nil;
			}
			nosniff := lower(headerval(resp.header, "x-content-type-options"));
			resp.header = "Content-Type: " + resp.ctype + "\n";
			if(nosniff == "nosniff")
				resp.header += "X-Content-Type-Options: nosniff\n";
		"cors" =>
			resp.header = exposed(resp.header, creds);
		}
	r.status = resp.status;
	r.rurl = resp.url;
	r.ctype = resp.ctype;
	r.header = resp.header;
	r.body = resp.body;
	return resp.fd;
}

Maxhops: con 20;	# Fetch 4.4: redirects followed

# a Location's characters beyond ASCII as a URL has them
ascii(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		if(s[i] < 16r80)
			r[len r] = s[i];
		else {
			b := array of byte s[i:i+1];
			for(j := 0; j < len b; j++)
				r += sys->sprint("%%%.2X", int b[j]);
		}
	return r;
}

# whether a URL has a user or password in it
userinfo(u: string): int
{
	for(i := len scheme(u) + 3; i < len u; i++)
		case u[i] {
		'/' or '?' or '#' =>
			return 0;
		'@' =>
			return 1;
		}
	return 0;
}

# the headers but for those of names
without(l, names: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l) {
		(n, nil) := splitheader(hd l);
		if(!member(lower(n), names))
			r = hd l :: r;
	}
	return rev(r);
}

fail(r: ref Req, why: string)
{
	r.status = "error: " + why;
	r.rurl = r.url;
	r.ctype = "";
	r.header = "";
	r.body = nil;
}

# One request, answered from what has been kept where its cache mode and
# HTTP let it be (Fetch 4.6).  What is kept is this page's own, for as
# long as it is there.
cached(url, method: string, headers: list of string, cookies: int, post: array of byte, r: ref Req, org: string): ref Resp
{
	r.kept = nil;
	if(httpcache == nil || r.cache == "no-store")
		return fetch(url, method, headers, cookies, post, r);
	(key, nil) := splitat(url, '#');
	key = sys->sprint("%d %s %s", cookies, org, key);
	if(method != "GET") {
		if(method != "HEAD" && method != "OPTIONS")	# (it may be another now)
			httpcache->forget(key);
		return fetch(url, method, headers, cookies, post, r);
	}
	for(l := r.headers; l != nil; l = tl l)
		case lower(splitheader(hd l).t0) {
		"range" or "if-none-match" or "if-modified-since" or "if-match" or "if-unmodified-since" or "if-range" or "authorization" =>
			return fetch(url, method, headers, cookies, post, r);	# (the page's own business)
		}
	e: ref Httpcache->Entry;
	if(r.cache != "reload")
		e = httpcache->find(key, headers);
	ask := headers;
	if(e != nil) {
		if(r.cache == "force-cache" || r.cache == "only-if-cached" || r.cache == "default" && httpcache->fresh(e))
			return ref Resp(e.status, url, e.ctype, e.header, e.body, nil);
		for(v := httpcache->validators(e); v != nil; v = tl v)
			ask = hd v :: ask;
	} else if(r.cache == "only-if-cached")
		return ref Resp("error: it is not in the cache", url, "", "", nil, nil);
	resp := fetch(url, method, ask, cookies, post, r);
	c := statuscode(resp.status);
	if(e != nil && c == 304) {
		httpcache->renew(e, resp.header);
		return ref Resp(e.status, url, e.ctype, e.header, e.body, nil);
	}
	case c {
	200 or 203 or 404 or 410 =>
		if(resp.fd == nil)
			httpcache->keep(key, headers, resp.status, resp.ctype, resp.header, resp.body);
		else
			r.kept = ref Kept(key, headers, ref *resp);
	301 or 302 or 307 or 308 =>
		httpcache->keep(key, headers, resp.status, resp.ctype, resp.header, nil);
	* =>
		if(e != nil && c >= 200 && c < 500)
			httpcache->forget(key);
	}
	return resp;
}

splitat(s: string, c: int): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == c)
			return (s[0:i], s[i:]);
	return (s, nil);
}

# One request through webfs; for a live one (r's), its body is only opened
fetch(url, method: string, headers: list of string, cookies: int, post: array of byte, r: ref Req): ref Resp
{
	resp := ref Resp("", url, "", "", nil, nil);
	cfd := sys->open(webfs + "/clone", Sys->OREAD);
	if(cfd == nil) {
		resp.status = sys->sprint("error: no network: %r");
		return resp;
	}
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0) {
		resp.status = sys->sprint("error: webfs clone: %r");
		return resp;
	}
	d := webfs + "/" + trim(string buf[0:n]);
	ctl := sys->open(d + "/ctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "url %s", url) < 0) {
		resp.status = sys->sprint("error: webfs: %r");
		return resp;
	}
	if(method != "GET" && sys->fprint(ctl, "method %s", method) < 0) {
		resp.status = sys->sprint("error: webfs: method %s: %r", method);
		return resp;
	}
	if(sys->fprint(ctl, "redirects off") < 0) {
		resp.status = sys->sprint("error: webfs: redirects off: %r");
		return resp;
	}
	live := r != nil && r.live;
	if(live) {
		r.ctl = ctl;
		if(r.stop) {
			resp.status = "error: given up";
			return resp;
		}
		if(sys->fprint(ctl, "live on") < 0) {
			resp.status = sys->sprint("error: webfs: live on: %r");
			return resp;
		}
	}
	if(!cookies && sys->fprint(ctl, "cookies off") < 0) {
		resp.status = sys->sprint("error: webfs: cookies off: %r");
		return resp;
	}
	for(; headers != nil; headers = tl headers)
		if(sys->fprint(ctl, "header %s", hd headers) < 0) {
			resp.status = sys->sprint("error: webfs: header: %r");
			return resp;
		}
	if(post != nil) {
		pfd := sys->open(d + "/postbody", Sys->OWRITE);
		if(pfd == nil || sys->write(pfd, post, len post) != len post) {
			resp.status = sys->sprint("error: webfs postbody: %r");
			return resp;
		}
	}
	bfd := sys->open(d + "/body", Sys->OREAD);
	if(live)
		resp.fd = bfd;
	else if(bfd != nil)
		resp.body = readall(bfd);
	resp.status = readline(d + "/status");
	resp.url = readline(d + "/url");
	resp.ctype = readline(d + "/contenttype");
	if((hfd := sys->open(d + "/header", Sys->OREAD)) != nil)
		resp.header = string readall(hfd);
	return resp;
}

statuscode(s: string): int
{
	(nil, l) := sys->tokenize(s, " ");
	if(l == nil)
		return 0;
	return int hd l;
}

# ---- CORS ----

safeheader(n, v: string): int
{
	if(len v > 128)
		return 0;
	case n {
	"accept" =>
		return safebytes(v);
	"accept-language" or "content-language" =>
		for(i := 0; i < len v; i++)
			if(!(v[i] >= '0' && v[i] <= '9' || v[i] >= 'A' && v[i] <= 'Z' || v[i] >= 'a' && v[i] <= 'z' || contains(" *,-.;=", v[i])))
				return 0;
		return 1;
	"range" =>	# bytes=from-[to]
		if(!prefix(v, "bytes="))
			return 0;
		i := 6;
		while(i < len v && v[i] >= '0' && v[i] <= '9')
			i++;
		if(i == 6 || i == len v || v[i] != '-')
			return 0;
		for(i++; i < len v; i++)
			if(v[i] < '0' || v[i] > '9')
				return 0;
		return 1;
	"content-type" =>
		if(!safebytes(v))
			return 0;
		case essence(v) {
		"application/x-www-form-urlencoded" or "multipart/form-data" or "text/plain" =>
			return 1;
		}
	}
	return 0;
}

# none of a CORS-unsafe request-header byte (Fetch 2.2.2)
safebytes(v: string): int
{
	for(i := 0; i < len v; i++)
		if(v[i] < ' ' && v[i] != '\t' || v[i] == 16r7F || contains("\"():<>?@[\\]{}", v[i]))
			return 0;
	return 1;
}

corsok(header: string, creds: int, org: string): int
{
	acao := headerval(header, "access-control-allow-origin");
	if(acao == "*")
		return !creds;
	if(acao != org)
		return 0;
	return !creds || headerval(header, "access-control-allow-credentials") == "true";
}

preflightok(p: ref Resp, method: string, extra: list of string, creds: int, org: string): int
{
	c := statuscode(p.status);
	if(prefix(p.status, "error:") || c < 200 || c >= 300 || !corsok(p.header, creds, org))
		return 0;
	if(method != "GET" && method != "HEAD" && method != "POST") {
		ms := commalist(headerval(p.header, "access-control-allow-methods"));
		if(!member(method, ms) && !(member("*", ms) && !creds))
			return 0;
	}
	hs := commalist(lower(headerval(p.header, "access-control-allow-headers")));
	for(; extra != nil; extra = tl extra) {
		x := hd extra;
		if(!member(x, hs) && !(member("*", hs) && !creds && x != "authorization"))
			return 0;
	}
	return 1;
}

# the response headers a cross-origin script may read: the safelisted and
# those Access-Control-Expose-Headers names
exposed(header: string, creds: int): string
{
	ex := commalist(lower(headerval(header, "access-control-expose-headers")));
	s := "";
	(nil, lines) := sys->tokenize(header, "\n");
	for(; lines != nil; lines = tl lines) {
		(n, nil) := splitheader(hd lines);
		n = lower(n);
		case n {
		"cache-control" or "content-language" or "content-length" or "content-type" or
		"expires" or "last-modified" or "pragma" =>
			s += hd lines + "\n";
		* =>
			if(member(n, ex) || member("*", ex) && !creds && n != "set-cookie" && n != "set-cookie2")
				s += hd lines + "\n";
		}
	}
	return s;
}

# Opaque Response Blocking, simply: another origin's HTML, XML or JSON
# is not given to a no-cors request, by its type or by what it begins with
orbblocks(ctype: string, body: array of byte): int
{
	e := essence(ctype);
	if(e == "text/html" || e == "application/json" || e == "text/json" || e == "text/xml" ||
	   e == "application/xml" || suffix(e, "+json") || suffix(e, "+xml") && e != "image/svg+xml")
		return 1;
	case e {
	"" or "text/plain" or "application/octet-stream" =>
		i := 0;
		if(len body >= 3 && body[0] == byte 16rEF && body[1] == byte 16rBB && body[2] == byte 16rBF)
			i = 3;
		while(i < len body && (body[i] == byte ' ' || body[i] == byte '\t' || body[i] == byte '\n' || body[i] == byte '\r'))
			i++;
		head := lower(string body[i:min(i + 16, len body)]);
		return prefix(head, "<!doctype html") || prefix(head, "<html") || prefix(head, "<head") ||
			prefix(head, "<body") || prefix(head, "{\"") || prefix(head, ")]}'");
	}
	return 0;
}

# ---- cookies ----
#
# webfs's jar lines: domain path name=value expires secure httponly hostonly

pagehost(): string
{
	s := pageorigin;
	for(i := 0; i + 2 < len s; i++)
		if(s[i:i+3] == "://") {
			s = s[i+3:];
			break;
		}
	for(i = len s - 1; i >= 0; i--)
		if(s[i] == ':')
			return s[0:i];
		else if(s[i] < '0' || s[i] > '9')
			break;
	return s;
}

domainmatch(host, domain: string, hostonly: int): int
{
	if(host == domain)
		return 1;
	return !hostonly && len host > len domain + 1 && suffix(host, "." + domain);
}

# The origin's cookies as text, kept while webfs's jar says it has not
# changed (its file's version), and a version of our own that counts
# the changes to this text: a page reads document.cookie hundreds of
# times, and each read was the whole jar from webfs, filtered again.
# Our version, not webfs's, is what the realm sees: webfs's would tell
# a page when another site's cookies changed.
cookfd: ref Sys->FD;
cookwvers := -1;
cooktext: string;
cookvers := 0;

cookiesread(): string
{
	if(pageorigin == "null")
		return "";
	if(cookfd == nil)
		cookfd = sys->open(webfs + "/cookies", Sys->ORDWR);
	if(cookfd == nil)
		return "";
	(ok, st) := sys->fstat(cookfd);
	if(ok >= 0 && st.qid.vers == cookwvers)
		return cooktext;
	sys->seek(cookfd, big 0, Sys->SEEKSTART);
	host := pagehost();
	s := "";
	(nil, lines) := sys->tokenize(string readall(cookfd), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n < 7)
			continue;
		a := array[n] of string;
		for(i := 0; f != nil; f = tl f)
			a[i++] = hd f;
		if(a[5] != "0" || a[4] != "0" && !pagehttps || !domainmatch(host, a[0], a[6] != "0"))
			continue;
		s += hd lines + "\n";
	}
	if(s != cooktext || cookwvers < 0) {
		cooktext = s;
		cookvers++;
	}
	if(ok >= 0)
		cookwvers = st.qid.vers;
	else
		cookwvers = -1;
	return s;
}

cookieswrite(s: string): string
{
	if(pageorigin == "null")
		return "originfs: this page has no cookies";
	host := pagehost();
	(nil, lines) := sys->tokenize(s, "\n");
	out := "";
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n != 7)
			return "originfs: bad cookie line";
		a := array[n] of string;
		for(i := 0; f != nil; f = tl f)
			a[i++] = hd f;
		dom := lower(a[0]);
		if(prefix(dom, "."))
			dom = dom[1:];
		hostonly := a[6] != "0";
		# a domain above the host, not a top-level one
		if(!domainmatch(host, dom, hostonly) || !hostonly && dom != host && !contains(dom, '.'))
			return "originfs: not this origin's cookie";
		if(a[5] != "0")
			return "originfs: a script cannot set an HttpOnly cookie";
		if(a[4] != "0" && !pagehttps)
			return "originfs: a Secure cookie needs an https page";
		a[0] = dom;
		ln := a[0];
		for(i = 1; i < n; i++)
			ln += " " + a[i];
		out += ln + "\n";
	}
	if(cookfd == nil)
		cookfd = sys->open(webfs + "/cookies", Sys->ORDWR);
	if(cookfd == nil)
		return sys->sprint("originfs: cookies: %r");
	b := array of byte out;
	if(sys->write(cookfd, b, len b) != len b)
		return sys->sprint("originfs: cookies: %r");
	return nil;
}

# ---- origins ----

origin(url: string): string
{
	sch := lower(scheme(url));
	if(sch != "http" && sch != "https")
		return "null";
	s := url[len sch + 1:];
	if(!prefix(s, "//"))
		return "null";
	s = s[2:];
	for(i := 0; i < len s; i++)
		if(s[i] == '/' || s[i] == '?' || s[i] == '#' || s[i] == '\\')
			break;
	auth := s[0:i];
	for(i = len auth - 1; i >= 0; i--)
		if(auth[i] == '@') {
			auth = auth[i+1:];
			break;
		}
	auth = lower(auth);
	host := auth;
	port := "";
	if(!prefix(auth, "[") || contains(auth, ']')) {
		for(i = len auth - 1; i >= 0 && auth[i] != ']'; i--)
			if(auth[i] == ':') {
				host = auth[0:i];
				port = auth[i+1:];
				break;
			}
	}
	if(port == "" || sch == "http" && port == "80" || sch == "https" && port == "443")
		return sch + "://" + host;
	return sch + "://" + host + ":" + port;
}

# ---- text ----

scheme(url: string): string
{
	for(i := 0; i < len url; i++) {
		c := url[i];
		if(c == ':')
			return url[0:i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || i > 0 && (c >= '0' && c <= '9' || c == '+' || c == '-' || c == '.')))
			break;
	}
	return "";
}

essence(ctype: string): string
{
	for(i := 0; i < len ctype; i++)
		if(ctype[i] == ';')
			break;
	return lower(trim(ctype[0:i]));
}

headerval(header, name: string): string
{
	r := "";
	(nil, lines) := sys->tokenize(header, "\n");
	for(; lines != nil; lines = tl lines) {
		(n, v) := splitheader(hd lines);
		if(lower(n) == name) {	# (two of a name are one, their values listed)
			if(r != "")
				r += ", ";
			r += v;
		}
	}
	return r;
}

splitheader(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ':')
			return (trim(s[0:i]), trim(s[i+1:]));
	return (nil, nil);
}

splitword(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ')
			return (s[0:i], trim(s[i+1:]));
	return (s, "");
}

commalist(s: string): list of string
{
	r: list of string;
	(nil, l) := sys->tokenize(s, ",");
	for(; l != nil; l = tl l)
		if((t := trim(hd l)) != "")
			r = t :: r;
	return r;
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

join(l: list of string, sep: string): string
{
	s := "";
	for(; l != nil; l = tl l) {
		if(s != "")
			s += sep;
		s += hd l;
	}
	return s;
}

sort(l: list of string): list of string
{
	a := array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	for(i = 1; i < len a; i++)
		for(j := i; j > 0 && a[j] < a[j-1]; j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	r: list of string;
	for(i = len a - 1; i >= 0; i--)
		r = a[i] :: r;
	return r;
}

rev(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\r' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

upper(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'a' && s[i] <= 'z')
			s[i] -= 'a' - 'A';
	return s;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

suffix(s, p: string): int
{
	return len s >= len p && s[len s - len p:] == p;
}

contains(s: string, c: int): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == c)
			return 1;
	return 0;
}

min(a, b: int): int
{
	if(a < b)
		return a;
	return b;
}

readline(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	return trim(string readall(fd));
}

readall(fd: ref Sys->FD): array of byte
{
	buf := array[8192] of byte;
	n := 0;
	for(;;) {
		if(n == len buf) {
			nb := array[2 * len buf] of byte;
			nb[0:] = buf;
			buf = nb;
		}
		k := sys->read(fd, buf[n:], len buf - n);
		if(k <= 0)
			break;
		n += k;
	}
	return buf[0:n];
}
