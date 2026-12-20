implement Oauthcmd;

#
# auth/oauth - sign in to a service with OAuth 2.0 and put its keys in
# factotum (oauth(8))
#
# The connector's manifest (/lib/connectors/name, or the user's
# $home/lib/connectors/name before it) says where to sign in and what
# keys to make.  The sign-in is the authorization code grant with PKCE
# and a redirect to a port on the loopback (RFC 8252), the page opened
# by the plumber (a browser here or on the host); with -d it is the
# device grant (RFC 8628), a code typed on another device.  Each key
# line of the manifest becomes a proto=oauth key in /mnt/factotum/ctl,
# with the refresh token, so factotum keeps the access token current.
#

include "sys.m";
	sys: Sys;

include "legacy.m";

include "draw.m";

include "arg.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "string.m";
	str: String;

include "env.m";
	env: Env;

include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;

include "oauth.m";
	oauth: OAuth;
	Client, Token: import oauth;

Oauthcmd: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Manifest: adt {
	name:	string;
	authorize:	string;
	tokenurl:	string;
	deviceurl:	string;
	scope:	string;
	clientid:	string;
	secret:	string;
	params:	list of (string, string);
	keys:	list of string;		# attributes of each key to make
	about:	string;		# what the manifest says to do when there is no client_id
};

stderr: ref Sys->FD;
verbose := 0;

usage()
{
	sys->fprint(stderr, "usage: auth/oauth [-dn] [-u user] [-c client_id] [-s client_secret] [-p port] [-f factotumctl] connector\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	legacybind();
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	env = load Env Env->PATH;
	oauth = load OAuth OAuth->PATH;
	if(bufio == nil || str == nil || env == nil || oauth == nil)
		fatal(sys->sprint("cannot load a module: %r"));
	if((e := oauth->init()) != nil)
		fatal(e);

	arg := load Arg Arg->PATH;
	arg->init(args);
	arg->setusage("auth/oauth [-dn] [-u user] [-c client_id] [-s client_secret] [-p port] [-f factotumctl] connector");
	device := 0;
	noplumb := 0;
	user, clientid, secret: string;
	port := "0";
	ctlfile := "/mnt/factotum/ctl";
	while((o := arg->opt()) != 0)
		case o {
		'd' =>	device = 1;
		'n' =>	noplumb = 1;
		'u' =>	user = arg->earg();
		'c' =>	clientid = arg->earg();
		's' =>	secret = arg->earg();
		'p' =>	port = arg->earg();
		'f' =>	ctlfile = arg->earg();
		'v' =>	verbose = 1;
		* =>	usage();
		}
	args = arg->argv();
	if(len args != 1)
		usage();

	(m, merr) := readmanifest(hd args);
	if(m == nil)
		fatal(merr);
	if(clientid != nil)
		m.clientid = clientid;
	if(secret != nil)
		m.secret = secret;
	if(m.clientid == nil) {
		s := "connector " + m.name + " has no client_id: give one with -c, or in $home/lib/connectors/" + m.name;
		if(m.about != nil)
			s += "\n" + m.about;
		fatal(s);
	}
	if(m.tokenurl == nil)
		fatal("connector " + m.name + " names no token URL");
	c := ref Client(m.clientid, m.secret, m.tokenurl);

	t: ref Token;
	err: string;
	if(device) {
		if(m.deviceurl == nil)
			fatal("connector " + m.name + " has no device sign-in (no device line)");
		(t, err) = devicesignin(c, m, noplumb);
	} else {
		if(m.authorize == nil)
			fatal("connector " + m.name + " names no authorize URL");
		(t, err) = codesignin(c, m, port, noplumb);
	}
	if(t == nil)
		fatal("sign-in: " + err);
	if(t.refresh == nil)
		sys->fprint(stderr, "auth/oauth: %s gave no refresh token: the key works until the access token expires\n", m.name);

	fd := sys->open(ctlfile, Sys->OWRITE);
	if(fd == nil)
		fatal(sys->sprint("open %s: %r", ctlfile));
	n := 0;
	for(kl := m.keys; kl != nil; kl = tl kl) {
		k := "key proto=oauth " + hd kl;
		if(user != nil)
			k += " user=" + q(user);
		k += " client_id=" + q(m.clientid) + " tokenurl=" + q(m.tokenurl);
		if(t.scope != nil)
			k += " scope=" + q(t.scope);
		if(t.expires != 0)
			k += " expires=" + string t.expires;
		if(m.secret != nil)
			k += " !client_secret=" + q(m.secret);
		if(t.refresh != nil)
			k += " !refresh_token=" + q(t.refresh);
		k += " !access_token=" + q(t.access);
		b := array of byte k;
		if(sys->write(fd, b, len b) != len b)
			fatal(sys->sprint("factotum refused the key for %s: %r", hd kl));
		n++;
	}
	sys->print("signed in to %s: %d key(s) in factotum\n", m.name, n);
}

q(s: string): string
{
	return str->quoted(s :: nil);
}

#
# The authorization code grant: a redirect to a port on the loopback
#

# How long a sign-in may take from the address being shown, how long
# one connection to the loopback port may take to send its request,
# and how much of a request is read.
SIGNINMS: con 10*60*1000;
HEADMS: con 10*1000;
MAXHEAD: con 16*1024;

codesignin(c: ref Client, m: ref Manifest, port: string, noplumb: int): (ref Token, string)
{
	(ok, conn) := sys->announce("tcp!127.0.0.1!" + port);
	if(ok < 0)
		return (nil, sys->sprint("announce on the loopback: %r"));
	local := readfile(conn.dir + "/local");
	(nil, lp) := splitc(trim(local), '!');
	if(lp == nil)
		return (nil, "no local port in " + conn.dir + "/local");
	redirect := "http://127.0.0.1:" + lp + "/";
	(verifier, challenge) := oauth->pkce();
	st := oauth->state();
	url := oauth->authurl(m.authorize, c, redirect, m.scope, st, challenge, m.params);
	tell(url, noplumb);

	# The port is one any program on this machine, and any page in the
	# user's browser, can send to.  Only the request that carries the
	# state sent is the redirect: every other is answered and passed
	# over, and none of them ends the sign-in or holds it up.
	resc := chan[1] of (string, string);
	pidc := chan of int;
	spawn redirects(conn, st, resc, pidc);
	lpid := <-pidc;
	tc := chan[1] of int;
	spawn timer(tc, SIGNINMS, pidc);
	tpid := <-pidc;
	code, err: string;
	alt {
	(code, err) = <-resc =>
		kill(tpid, "kill");
	<-tc =>
		err = sys->sprint("no redirect in %d minutes: given up", SIGNINMS / 60000);
	}
	kill(lpid, "killgrp");
	conn.dfd = nil;
	conn.cfd = nil;
	if(err != nil)
		return (nil, err);
	return oauth->exchange(c, code, verifier, redirect);
}

# The connections to the loopback port, one at a time, until one is
# the redirect: its code, or why the sign-in was refused.
redirects(conn: Sys->Connection, st: string, resc: chan of (string, string), pidc: chan of int)
{
	pidc <-= sys->pctl(Sys->NEWPGRP, nil);
	for(;;) {
		(lok, lc) := sys->listen(conn);
		if(lok < 0) {
			resc <-= (nil, sys->sprint("listen: %r"));
			return;
		}
		dfd := sys->open(lc.dir + "/data", Sys->ORDWR);
		lc.cfd = nil;
		if(dfd == nil)
			continue;
		(code, herr) := takeredirect(dfd, st);
		dfd = nil;
		if(herr == "not the redirect")
			continue;	# a browser's favicon.ico, a stranger, a wrong state
		resc <-= (code, herr);
		return;
	}
}

# One connection to the loopback port: the redirect's code, or why
# there is none.  Whoever it is is answered, if they sent a request.
takeredirect(dfd: ref Sys->FD, st: string): (string, string)
{
	line := readhead(dfd);
	if(line == nil)
		return (nil, "not the redirect");	# nothing sent in time, or too much
	(nil, words) := sys->tokenize(line, " \r\n");
	if(len words < 2 || hd words != "GET")
		return reply(dfd, nil, "not the redirect", 400, "Not the sign-in");
	target := hd tl words;
	(path, query) := splitc(target, '?');
	if(path != "/")
		return reply(dfd, nil, "not the redirect", 404, "Not the sign-in");
	f := oauth->formdecode(query);
	# The state first: a request without it is not from the server the
	# user was sent to, whatever else it says (an error= from anyone
	# ended the sign-in, and so did a wrong state).
	rst := oauth->formval(f, "state");
	if(rst == nil || rst != st)
		return reply(dfd, nil, "not the redirect", 400, "Not the sign-in");
	if((e := oauth->formval(f, "error")) != nil) {
		if((d := oauth->formval(f, "error_description")) != nil)
			e += ": " + d;
		e = clean(e);
		return reply(dfd, nil, "refused: " + e, 200, "The sign-in was refused: " + html(e));
	}
	code := oauth->formval(f, "code");
	if(code == nil)
		return reply(dfd, nil, "not the redirect", 400, "Not the sign-in");
	return reply(dfd, code, nil, 200, "Signed in. This window can be closed.");
}

# The first line of a request whose head (to its empty line) arrives
# within HEADMS and MAXHEAD bytes; nil for any other.
readhead(fd: ref Sys->FD): string
{
	c := chan[1] of string;
	pidc := chan of int;
	spawn headreader(fd, c, pidc);
	rpid := <-pidc;
	tc := chan[1] of int;
	spawn timer(tc, HEADMS, pidc);
	tpid := <-pidc;
	alt {
	line := <-c =>
		kill(tpid, "kill");
		return line;
	<-tc =>
		kill(rpid, "kill");
	}
	return nil;
}

headreader(fd: ref Sys->FD, c: chan of string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[MAXHEAD] of byte;
	n := 0;
	for(;;) {
		# the end of the head: an empty line
		for(i := 0; i < n; i++)
			if(buf[i] == byte '\n' && (i + 1 < n && buf[i+1] == byte '\n' ||
			   i + 2 < n && buf[i+1] == byte '\r' && buf[i+2] == byte '\n')) {
				for(j := 0; j < n && buf[j] != byte '\n'; j++)
					;
				c <-= string buf[0:j];
				return;
			}
		if(n >= len buf)
			break;
		r := sys->read(fd, buf[n:], len buf - n);
		if(r <= 0)
			break;
		n += r;
	}
	c <-= nil;
}

timer(c: chan of int, ms: int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int, how: string)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "%s", how);
}

# s for the terminal or a page: its control characters blanks
clean(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			s[i] = ' ';
	return s;
}

reply(fd: ref Sys->FD, code, err: string, status: int, msg: string): (string, string)
{
	body := "<!doctype html><title>InferNode</title><p>" + msg + "</p>\n";
	b := array of byte body;
	h := sys->sprint("HTTP/1.1 %d %s\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: %d\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
		status, statustext(status), len b);
	sys->write(fd, array of byte h, len array of byte h);
	sys->write(fd, b, len b);
	return (code, err);
}

statustext(n: int): string
{
	case n {
	200 =>	return "OK";
	404 =>	return "Not Found";
	}
	return "Bad Request";
}

html(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'<' =>	r += "&lt;";
		'>' =>	r += "&gt;";
		'&' =>	r += "&amp;";
		'"' =>	r += "&quot;";
		* =>	r[len r] = s[i];
		}
	return r;
}

#
# The device grant
#

devicesignin(c: ref Client, m: ref Manifest, noplumb: int): (ref Token, string)
{
	(d, err) := oauth->devicestart(c, m.deviceurl, m.scope);
	if(d == nil)
		return (nil, err);
	# The address and the code are the server's words, shown to the
	# user and given to the plumber: https:// addresses (oauth(2)
	# refuses the answer otherwise, and one with a control character
	# in it), and nothing that moves the terminal.
	if(oauth->urlok(d.uri) != nil || d.uricomplete != nil && oauth->urlok(d.uricomplete) != nil)
		return (nil, "device authorization: the address to open is not an https URL");
	d.uri = clean(d.uri);
	d.uricomplete = clean(d.uricomplete);
	d.usercode = clean(d.usercode);
	sys->print("on any device, open %s and enter the code %s\n", d.uri, d.usercode);
	if(d.uricomplete != nil)
		tell(d.uricomplete, noplumb);
	else if(!noplumb)
		plumb(d.uri);
	return oauth->devicepoll(c, d);
}

#
# Telling the user where to sign in
#

tell(url: string, noplumb: int)
{
	sys->print("sign in at:\n%s\n", url);
	if(!noplumb)
		plumb(url);
}

plumb(url: string)
{
	plumbmsg = load Plumbmsg Plumbmsg->PATH;
	if(plumbmsg == nil || plumbmsg->init(0, nil, 0) < 0) {
		if(verbose)
			sys->fprint(stderr, "auth/oauth: no plumber: open the address yourself\n");
		return;
	}
	m := ref Msg("auth/oauth", nil, "/", "text", nil, array of byte url);
	if(m.send() < 0 && verbose)
		sys->fprint(stderr, "auth/oauth: plumb: %r\n");
	plumbmsg->shutdown();
}

#
# Manifests
#

readmanifest(name: string): (ref Manifest, string)
{
	if(name == nil || name == "." || name == ".." || hasc(name, '/'))
		return (nil, "not a connector's name: " + name);
	path := "/lib/connectors/" + name;
	home := env->getenv("home");
	if(home != nil) {
		(ok, nil) := sys->stat(home + "/lib/connectors/" + name);
		if(ok >= 0)
			path = home + "/lib/connectors/" + name;
	}
	b := bufio->open(path, Bufio->OREAD);
	if(b == nil)
		return (nil, sys->sprint("no connector %s: %r", name));
	m := ref Manifest;
	m.name = name;
	params: list of (string, string);
	keys: list of string;
	lineno := 0;
	while((l := b.gets('\n')) != nil) {
		lineno++;
		l = trim(l);
		if(l == nil || l[0] == '#')
			continue;
		(w, rest) := splitc(l, ' ');
		rest = trim(rest);
		case w {
		"authorize" =>	m.authorize = rest;
		"token" =>	m.tokenurl = rest;
		"device" =>	m.deviceurl = rest;
		"scope" =>	m.scope = rest;
		"client_id" =>	m.clientid = rest;
		"client_secret" =>	m.secret = rest;
		"about" =>
			if(m.about != nil)
				m.about += "\n";
			m.about += rest;
		"param" =>
			(pn, pv) := splitc(rest, ' ');
			params = (pn, trim(pv)) :: params;
		"key" =>
			if(hasc(rest, '!') || contains(rest, "proto="))
				return (nil, sys->sprint("%s:%d: a key line names its service and domain, not a protocol or a secret", path, lineno));
			keys = rest :: keys;
		* =>
			return (nil, sys->sprint("%s:%d: unknown word %q", path, lineno, w));
		}
	}
	for(; params != nil; params = tl params)
		m.params = hd params :: m.params;
	for(; keys != nil; keys = tl keys)
		m.keys = hd keys :: m.keys;
	if(m.keys == nil)
		return (nil, path + ": no key line: nothing to put in factotum");
	return (m, nil);
}

#
# Small things
#

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

splitc(s: string, c: int): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == c)
			return (s[0:i], s[i+1:]);
	return (s, nil);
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

hasc(s: string, c: int): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == c)
			return 1;
	return 0;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

fatal(s: string)
{
	sys->fprint(stderr, "auth/oauth: %s\n", s);
	raise "fail:error";
}

# auth/oauth is an exception to the core (/lib/sh/core): identity providers speak the public web's TLS.  It binds the
# legacy pieces in a name space of its own (legacy(2)) before any
# protocol is loaded.
legacybind()
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil) {
		sys->fprint(sys->fildes(2), "auth/oauth: cannot load %s: %r\n", Legacy->PATH);
		raise "fail:legacy";
	}
	if((e := legacy->bind()) != nil) {
		sys->fprint(sys->fildes(2), "auth/oauth: %s\n", e);
		raise "fail:legacy";
	}
}
