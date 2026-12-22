implement Speechmodel;

#
# speechmodel -- the recogniser's models, fetched: speechmodel(1).
#
#	speechmodel			list the catalogue: name, MB, here or not
#	speechmodel [-p file] name	fetch name into /lib/speech/models
#	speechmodel -d name		remove it
#
# InferNode ships no model.  One is fetched from the place the catalogue
# (/lib/speech/catalog) names, over https, a piece at a time (so no more
# than a piece is ever held), and kept only if its length and SHA-256
# are the catalogue's.  With -p, progress is written to file as
# "name got total" for whoever shows it (the Speech panel of Settings).
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "keyring.m";
	kr: Keyring;
include "webclient.m";
	web: Webclient;
	Header: import web;

include "legacy.m";

Speechmodel: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Catalog: con "/lib/speech/catalog";
Dir: con "/lib/speech/models";
Voicedir: con "/lib/speech/voices";
piece := 4*1024*1024;

Model: adt {
	kind:	string;		# model, voice, part (a file every voice needs), or with (a file one model needs)
	owner:	string;		# with: the model it is fetched with
	dir:	string;
	name:	string;
	size:	big;
	sha:	string;
	url:	string;
	what:	string;
};

stderr: ref Sys->FD;
progress: string;
verbose := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	legacybind();
	stderr = sys->fildes(2);
	arg := load Arg Arg->PATH;
	if(arg == nil)
		fail(sys->sprint("cannot load arg: %r"));
	del := 0;
	arg->init(args);
	arg->setusage("speechmodel [-dv] [-p progressfile] [name]");
	while((o := arg->opt()) != 0)
		case o {
		'd' =>	del = 1;
		'p' =>	progress = arg->earg();
		'v' =>	verbose = 1;
		's' =>	piece = int arg->earg();
		* =>	arg->usage();
		}
	args = arg->argv();
	models := catalog();
	if(args == nil){
		if(del)
			arg->usage();
		for(l := models; l != nil; l = tl l){
			m := hd l;
			here := "not fetched";
			(ok, d) := sys->stat(m.dir + "/" + m.name);
			if(ok >= 0 && d.length == m.size)
				here = "here";
			sys->print("%s\t%s\t%bd MB\t%s\t%s\n", m.kind, m.name, (m.size + big (512*1024)) / big (1024*1024), here, m.what);
		}
		return;
	}
	if(tl args != nil)
		arg->usage();
	m: ref Model;
	for(l := models; l != nil; l = tl l)
		if((hd l).name == hd args)
			m = hd l;
	if(m == nil)
		fail("no model " + hd args + " in " + Catalog);
	if(del){
		if(sys->remove(m.dir + "/" + m.name) < 0)
			fail(sys->sprint("%s: %r", m.name));
		# and the files that are of use only with it
		for(l = models; l != nil; l = tl l)
			if((hd l).kind == "with" && (hd l).owner == m.name)
				sys->remove((hd l).dir + "/" + (hd l).name);
		return;
	}
	# a voice is no use without the parts its kind shares: they come first
	if(m.kind == "voice")
		for(l = models; l != nil; l = tl l)
			if((hd l).kind == "part")
				fetch(hd l);
	# and a model in several files without the others: the small ones first
	for(l = models; l != nil; l = tl l)
		if((hd l).kind == "with" && (hd l).owner == m.name)
			fetch(hd l);
	fetch(m);
}

catalog(): list of ref Model
{
	fd := sys->open(Catalog, Sys->OREAD);
	if(fd == nil)
		fail(sys->sprint("%s: %r", Catalog));
	buf := array[64*1024] of byte;
	n := sys->readn(fd, buf, len buf);
	if(n < 0)
		fail(sys->sprint("%s: %r", Catalog));
	l: list of ref Model;
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines){
		s := hd lines;
		if(len s == 0 || s[0] == '#')
			continue;
		(k, f) := sys->tokenize(s, " \t");
		kind := "model";
		owner := "";
		if(k > 4 && (hd f == "model" || hd f == "voice" || hd f == "part")){
			kind = hd f;
			f = tl f;
			k--;
		}else if(k > 5 && hd f == "with"){
			# with model name bytes sha256 url what
			kind = hd f;
			owner = hd tl f;
			f = tl tl f;
			k -= 2;
		}
		if(k < 4)
			continue;
		dir := Dir;
		if(kind != "model" && kind != "with")
			dir = Voicedir;
		m := ref Model(kind, owner, dir, hd f, big hd tl f, hd tl tl f, hd tl tl tl f, "");
		for(f = tl tl tl tl f; f != nil; f = tl f){
			if(m.what != "")
				m.what += " ";
			m.what += hd f;
		}
		if(!safename(m.name) || len m.sha != 64 || m.size <= big 0 || len m.url < 9 || m.url[0:8] != "https://")
			continue;
		l = m :: l;
	}
	r: list of ref Model;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

fetch(m: ref Model)
{
	if(web == nil){
		kr = load Keyring Keyring->PATH;
		web = load Webclient Webclient->PATH;
		if(kr == nil || web == nil)
			fail(sys->sprint("cannot load: %r"));
		if((e := web->init()) != nil)
			fail(e);
	}
	path := m.dir + "/" + m.name;
	(ok, d) := sys->stat(path);
	if(ok >= 0 && d.length == m.size && filesha(path) == m.sha){
		told(m, m.size);
		sys->print("%s: already here\n", m.name);
		return;
	}
	mkdirs(m.dir);
	part := m.dir + "/." + m.name + ".part";
	fd := sys->create(part, Sys->OWRITE, 8r644);
	if(fd == nil)
		fail(sys->sprint("%s: %r", part));
	state: ref Keyring->DigestState;
	url := m.url;
	got := big 0;
	told(m, got);
	while(got < m.size){
		last := got + big piece - big 1;
		if(last >= m.size)
			last = m.size - big 1;
		hdrs := Header("Range", sys->sprint("bytes=%bd-%bd", got, last)) :: nil;
		r: ref Webclient->Response;
		err: string;
		for(try := 0; try < 4; try++){
			(r, err) = web->request("GET", url, hdrs, nil);
			if(err == nil && r != nil && r.statuscode == 206 && big len r.body == last - got + big 1)
				break;
			if(err == nil && r != nil)
				err = sys->sprint("status %d, %d bytes", r.statuscode, len r.body);
			if(verbose)
				sys->fprint(stderr, "speechmodel: %s bytes %bd-%bd try %d: %s\n", url, got, last, try, err);
			r = nil;
			# a server that takes none of the TLS offered refuses every
			# try alike (tls(2) names the alert): say so once
			if(has(err, "handshake_failure") || has(err, "protocol_version") || has(err, "insufficient_security")){
				sys->remove(part);
				fail(sys->sprint("%s (%s) comes from %s, which refused the TLS offered: %s", m.what, m.name, hostof(url), err));
			}
			sys->sleep(2000);
		}
		if(r == nil){
			sys->remove(part);
			fail(m.name + ": " + err);
		}
		# where it was sent on to answers the rest: the first place is
		# not asked again for every piece
		if(r.url != nil && len r.url > 8 && r.url[0:8] == "https://")
			url = r.url;
		if(sys->write(fd, r.body, len r.body) != len r.body){
			e := sys->sprint("%r");
			sys->remove(part);
			fail(part + ": " + e);
		}
		state = kr->sha256(r.body, len r.body, nil, state);
		got += big len r.body;
		told(m, got);
	}
	fd = nil;
	digest := array[Keyring->SHA256dlen] of byte;
	kr->sha256(nil, 0, digest, state);
	if(hex(digest) != m.sha){
		sys->remove(part);
		fail(sys->sprint("%s: SHA-256 %s, not %s: not kept", m.name, hex(digest), m.sha));
	}
	sys->remove(path);
	nd := sys->nulldir;
	nd.name = m.name;
	if(sys->wstat(part, nd) < 0){
		e := sys->sprint("%r");
		sys->remove(part);
		fail(sys->sprint("%s: %s", path, e));
	}
	sys->print("%s: fetched and checked\n", m.name);
}

has(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

# The host of an https URL, for a message.
hostof(url: string): string
{
	if(len url > 8 && url[0:8] == "https://")
		url = url[8:];
	for(i := 0; i < len url; i++)
		if(url[i] == '/' || url[i] == ':')
			return url[0:i];
	return url;
}

told(m: ref Model, got: big)
{
	if(progress == nil)
		return;
	fd := sys->create(progress, Sys->OWRITE, 8r644);
	if(fd != nil)
		sys->fprint(fd, "%s %bd %bd\n", m.name, got, m.size);
}

filesha(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[65536] of byte;
	state: ref Keyring->DigestState;
	while((n := sys->read(fd, buf, len buf)) > 0)
		state = kr->sha256(buf, n, nil, state);
	digest := array[Keyring->SHA256dlen] of byte;
	kr->sha256(nil, 0, digest, state);
	return hex(digest);
}

hex(b: array of byte): string
{
	s := "";
	for(i := 0; i < len b; i++)
		s += sys->sprint("%.2x", int b[i]);
	return s;
}

mkdirs(p: string)
{
	for(i := 1; i <= len p; i++)
		if((i == len p || p[i] == '/') && sys->stat(p[0:i]).t0 < 0)
			sys->create(p[0:i], Sys->OREAD, Sys->DMDIR | 8r755);
}

safename(s: string): int
{
	if(len s == 0 || len s > 63 || s[0] == '.')
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_'))
			return 0;
	}
	return 1;
}

fail(s: string)
{
	if(progress != nil){
		fd := sys->create(progress, Sys->OWRITE, 8r644);
		if(fd != nil)
			sys->fprint(fd, "error %s\n", s);
	}
	sys->fprint(stderr, "speechmodel: %s\n", s);
	raise "fail:" + s;
}

# speechmodel is an exception to the core (/lib/sh/core): model hosts speak the public web's TLS.  It binds the
# legacy pieces in a name space of its own (legacy(2)) before any
# protocol is loaded.
legacybind()
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil) {
		sys->fprint(sys->fildes(2), "speechmodel: cannot load %s: %r\n", Legacy->PATH);
		raise "fail:legacy";
	}
	if((e := legacy->bind()) != nil) {
		sys->fprint(sys->fildes(2), "speechmodel: %s\n", e);
		raise "fail:legacy";
	}
}
