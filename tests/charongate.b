implement Charongate;

#
# charongate base log: the approval gate of a headless Charon whose
# files are at /mnt/charon (charonfs(2)'s request file, ctl's gate and
# approvals), and the Veltro charon tool's reading of a call (effect),
# against tests/host/charon_gate/site.py at base, which writes each
# form it is sent to log.  Prints PASS or FAIL lines, then DONE.
#
# Not a test itself (the runner takes *_test.dis): tests/host/
# charon_gate_test.sh runs it.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Tool: module {
	init: fn(): string;
	exec: fn(args: string): string;
	effect: fn(args: string): (string, string, string);
};

Charongate: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

D: con "/mnt/charon";
base, logf: string;
fails := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(len args != 3) {
		sys->fprint(sys->fildes(2), "usage: charongate base log\n");
		raise "fail:usage";
	}
	base = hd tl args;
	logf = hd tl tl args;

	check(ctl("gate off") != nil, "gate is not turned off");
	check(ctl("gate on") == nil, "gate on");

	# nothing posted unasked
	go("/form");
	gonode := node("go");
	usernode := node("user");
	check(gonode > 0 && usernode > 0, "the form's controls are found");
	e := ctl("submit 1");
	check(contains(e, "approval"), "a submit with no approval refused: " + e);
	e = ctl(sys->sprint("click %d", gonode));
	check(contains(e, "approval"), "a click on submit with no approval refused: " + e);
	check(posts() == 0, "nothing posted");

	# what would be sent, a password masked
	r := request("submit 1");
	check(contains(r, "POST " + base + "/post\n"), "the request's method and URL: " + r);
	check(contains(r, "field user alice\n"), "a field and its value");
	check(contains(r, "field pass ********\n") && !contains(r, "s3cret"), "a password masked");
	check(approval(r) != nil, "an approval given");
	check(request("submit 2") == "", "a GET form needs no approval");
	check(request(sys->sprint("click %d", usernode)) == "", "a click on a text field posts nothing");

	# a GET form is sent as before
	e = ctl("submit 2");
	waitdone();
	check(e == nil && contains(log(), "GET /find?q=cats"), "a GET form sent: " + e);

	# an approval is of the request exactly
	go("/form");
	a := approval(request(sys->sprint("submit 1 %d", gonode)));
	ctl(sys->sprint("set %d mallory", usernode));
	e = ctl(sys->sprint("submit 1 %d %s", gonode, a));
	check(contains(e, "not the request approved"), "a field changed after the approval: refused: " + e);
	e = ctl(sys->sprint("submit 1 %d 99.%s", gonode, zeros(64)));
	check(contains(e, "not the request approved"), "a forged approval refused: " + e);
	check(posts() == 0, "nothing posted");

	go("/form");
	a = approval(request(sys->sprint("submit 1 %d", gonode)));
	e = ctl(sys->sprint("submit 1 %d %s", gonode, a));
	waitdone();
	check(e == nil && contains(log(), "POST /post user=alice&pass=s3cret-word&go=Send"), "the approved request sent: " + e);
	check(posts() == 1, "once");
	go("/form");
	e = ctl(sys->sprint("submit 1 %d %s", gonode, a));
	check(contains(e, "not the request approved"), "an approval used again refused: " + e);
	check(posts() == 1, "nothing more posted");

	# a click on the submit button, by its own approval
	a = approval(request(sys->sprint("click %d", gonode)));
	check(a != nil, "a click on submit asked about");
	e = ctl(sys->sprint("click %d %s", gonode, a));
	waitdone();
	check(e == nil && posts() == 2, "the approved click sent: " + e);

	# the tool: a post asked about, its approval the browser's and not the caller's
	tool := load Tool "/dis/veltro/tools/charon.dis";
	if(tool == nil || tool->init() != nil) {
		fail("cannot load the charon tool");
		done();
	}
	go("/form");
	(cargs, ask, err) := tool->effect(sys->sprint("submit 1 %d approve 1.abc", gonode));
	check(err == nil && contains(ask, "POST " + base + "/post") && contains(ask, "field pass ********") && !contains(ask, "s3cret"),
		"the tool asks with the request: " + ask);
	check(!contains(cargs, "1.abc") && contains(cargs, " approve "), "the approval the tool carries is the browser's: " + cargs);
	(nil, ask, err) = tool->effect("submit 2");
	check(err == nil && ask == "", "a GET form not asked about");
	(nil, ask, err) = tool->effect("read body");
	check(err == nil && ask == "", "a read not asked about");
	r = tool->exec(sys->sprint("submit 1 %d", gonode));
	check(contains(r, "approval") && posts() == 2, "the tool's submit unapproved refused: " + r);
	r = tool->exec(cargs);
	check(!contains(r, "error") && posts() == 3, "the tool's submit as approved sent: " + r);

	# a page's script posts nothing on a gated session
	check(ctl("scripts on") == nil, "scripts on");
	go("/script");
	# (a session's first page with scripts makes the engine's image first)
	for(i := 0; i < 300 && !contains(readfile(D + "/console"), "a script's post is not sent"); i++)
		sys->sleep(100);
	sys->sleep(500);
	check(!contains(log(), "by=script"), "a script's post not sent");
	check(contains(readfile(D + "/console"), "a script's post is not sent"), "and the page's console says so");

	# nor does a script's own request that is not a GET or HEAD: a
	# click on a button whose handler sends posts nothing itself, so
	# nobody is asked about it
	go("/spa");
	for(b := "fetch" :: "put" :: "delete" :: "xhr" :: "xhrsync" :: "beacon" :: "request" :: "submit" :: "get" :: nil; b != nil; b = tl b) {
		n := node("b" + hd b);	# (a control's name is in scope in its form's handlers: one named fetch hides fetch)
		rq := request(sys->sprint("click %d", n));
		ce := ctl(sys->sprint("click %d", n));
		check(n != 0 && rq == "" && ce == nil, "a click on a button whose script sends (" + hd b + ") posts nothing itself: " + ce);
	}
	ctl(sys->sprint("submit 2 %d", node("own")));
	sys->sleep(1500);
	l := log();
	check(!contains(l, "/api/"), "none of the scripts' requests sent: " + apis(l));
	check(contains(l, "GET /find?by=spa-get"), "a script's GET still is");
	c := readfile(D + "/console");
	check(contains(c, "/api/fetch refused: a script's POST is not sent") && contains(c, "/api/put refused: a script's PUT") &&
		contains(c, "/api/beacon refused") && contains(c, "/api/onsubmit refused"), "and the page's console says so of each: " + c);
	done();
}

# the log's lines of a script's requests
apis(l: string): string
{
	r := "";
	(nil, ll) := sys->tokenize(l, "\n");
	for(; ll != nil; ll = tl ll)
		if(contains(hd ll, "/api/"))
			r += hd ll + "; ";
	return r;
}

done()
{
	if(fails)
		sys->print("FAILED %d\n", fails);
	sys->print("DONE\n");
	exit;
}

check(ok: int, what: string)
{
	if(ok)
		sys->print("PASS: %s\n", what);
	else
		fail(what);
}

fail(what: string)
{
	fails++;
	sys->print("FAIL: %s\n", what);
}

ctl(cmd: string): string
{
	fd := sys->open(D + "/ctl", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open ctl: %r");
	b := array of byte cmd;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("%r");
	return nil;
}

go(path: string)
{
	if((e := ctl("open " + base + path)) != nil)
		fail("open " + path + ": " + e);
	waitdone();
}

waitdone()
{
	sys->sleep(100);
	for(i := 0; i < 300; i++) {
		st := readfile(D + "/status");
		if(!prefix(st, "loading"))
			return;
		sys->sleep(50);
	}
}

request(cmd: string): string
{
	fd := sys->open(D + "/request", Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("open request: %r");
	b := array of byte cmd;
	sys->write(fd, b, len b);
	sys->seek(fd, big 0, Sys->SEEKSTART);
	return readfd(fd);
}

approval(r: string): string
{
	(nil, l) := sys->tokenize(r, "\n");
	for(; l != nil; l = tl l)
		if(prefix(hd l, "approval "))
			return (hd l)[len "approval ":];
	return nil;
}

# a control's node by its name, from the forms file
node(name: string): int
{
	(nil, l) := sys->tokenize(readfile(D + "/forms"), "\n");
	for(; l != nil; l = tl l) {
		(n, w) := sys->tokenize(hd l, " ");
		if(n >= 4 && hd tl tl tl w == name)
			return int hd tl w;
	}
	return 0;
}

log(): string
{
	return readfile(logf);
}

posts(): int
{
	n := 0;
	(nil, l) := sys->tokenize(log(), "\n");
	for(; l != nil; l = tl l)
		if(prefix(hd l, "POST "))
			n++;
	return n;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	return readfd(fd);
}

readfd(fd: ref Sys->FD): string
{
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

zeros(n: int): string
{
	s := "";
	while(n-- > 0)
		s += "0";
	return s;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

contains(s, t: string): int
{
	if(len t > len s)
		return 0;
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}
