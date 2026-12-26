implement Charonsignin;

#
# charonsignin https-base http-base log: a headless Charon's signin
# (charonfs(2)), whose files are at /mnt/charon, gated, with factotum
# holding proto=pass service=web dom=127.0.0.1 user=alice
# !password=s3cret-word, against tests/host/charon_signin/site.py, which
# logs each form it is sent.  Prints PASS or FAIL lines, then DONE.
#
# Not a test itself: tests/host/charon_signin_test.sh runs it.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Tool: module {
	init: fn(): string;
	exec: fn(args: string): string;
	effect: fn(args: string): (string, string, string);
};

Charonsignin: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

D: con "/mnt/charon";
SECRET: con "s3cret-word";
base, plain, logf: string;
fails := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(len args == 3 && hd tl args == "-leave") {
		leave(hd tl tl args);
		done();
	}
	if(len args != 4) {
		sys->fprint(sys->fildes(2), "usage: charonsignin https-base http-base log | charonsignin -leave https-base\n");
		raise "fail:usage";
	}
	base = hd tl args;
	plain = hd tl tl args;
	logf = hd tl tl tl args;
	check(ctl("gate on") == nil, "gate on");

	# where a password is not put
	go(plain + "/login");
	e := ctl("signin 1");
	check(contains(e, "https"), "a page over http: not filled: " + e);
	go(base + "/loginget");
	e = ctl("signin 1");
	check(contains(e, "POST"), "a form sent by GET: not filled: " + e);
	go(base + "/other");
	e = ctl("signin 1");
	check(contains(e, "not to the page's host"), "a form sent to another host: not filled: " + e);
	go(base + "/otherport");
	e = ctl("signin 1");
	check(contains(e, "not to the page's own"), "a form sent to another port: not filled: " + e);
	# the same server by another name: its page's <base href> names the key's host
	away := replace(base, "127.0.0.1", "localhost");
	go(away + "/base");
	check(contains(readfile(D + "/forms"), " password pass"), "a page of another host with <base href> of the key's: loaded");
	e = ctl("signin 1");
	check(contains(e, "not to the page's host localhost"), "and not filled: " + e);
	f0 := readfile(D + "/forms");
	check(!contains(f0, "alice") && !contains(f0, "****"), "nothing put in");
	go(base + "/two");
	e = ctl("signin 1");
	check(contains(e, "two password fields"), "two password fields: not filled: " + e);
	go(base + "/login");
	e = ctl("signin 1 bob");
	check(contains(e, "no key"), "a user with no key: not filled: " + e);
	check(!contains(readfile(D + "/forms"), "alice"), "and nothing put in");

	# filled, and nowhere to be read
	e = ctl("signin 1");
	check(e == nil, "filled: " + e);
	f := readfile(D + "/forms");
	check(contains(f, " user alice") && contains(f, " pass ********"), "the user shown, the password masked: " + f);
	ctl("select all");
	pass := node("pass");
	for(l := "forms" :: "text" :: "url" :: "title" :: "selection" :: "console" :: "errors" ::
	    sys->sprint("dom/%d/attrs", pass) :: sys->sprint("dom/%d/text", pass) :: nil; l != nil; l = tl l)
		check(!contains(readfile(D + "/" + hd l), SECRET), "the password not in " + hd l);
	check(find(SECRET) == "", "nor found by find");
	r := request("submit 1");
	check(contains(r, "field user alice\n") && contains(r, "field pass ********\n") && !contains(r, SECRET),
		"the request the user is asked about masks it");
	# one bullet a character told its length
	check(!contains(readfile(D + "/text"), "•••"), "the page's text does not say how long it is: " + readfile(D + "/text"));
	e = ctl("submit 1 0 " + approval(r));
	waitdone();
	check(e == nil && contains(log(), "POST /post user=alice&pass=" + SECRET), "sent, approved, to its host: " + e);

	# the page's own show-password button makes the field a text field:
	# what signin filled is masked all the same
	check(ctl("scripts on") == nil, "scripts on");
	go(base + "/toggle");
	check(ctl("signin 1") == nil, "filled, on a page with a show-password button");
	pass = node("pass");
	e = ctl(sys->sprint("click %d", node("eye")));
	sys->sleep(500);
	f = readfile(D + "/forms");
	check(e == nil && contains(f, sys->sprint("1 %d text pass ", pass)), "the page's button makes it a text field: " + e + f);
	check(contains(f, " text pass ********\n"), "masked in forms all the same");
	ctl("select all");
	for(l = "forms" :: "text" :: "selection" :: "title" :: "console" :: "errors" ::
	    sys->sprint("dom/%d/attrs", pass) :: sys->sprint("dom/%d/text", pass) :: nil; l != nil; l = tl l)
		check(!contains(readfile(D + "/" + hd l), SECRET), "shown by its page, the password not in " + hd l);
	check(find(SECRET) == "", "nor found by find");
	check(contains(readfile(D + "/text"), "********") && !contains(readfile(D + "/text"), "•••"), "the text has a mask of one length");
	r = request("submit 1");
	check(contains(r, "field pass ********\n") && !contains(r, SECRET), "nor in the request the user is asked about: " + r);
	nposts := posts();
	e = ctl("submit 1 0 " + approval(r));
	waitdone();
	check(e == nil && posts() == nposts + 1 && contains(log(), "POST /post user=alice&pass=" + SECRET + "\n"), "and the site is still sent it: " + e);
	# a page whose button puts a new text field holding the value
	# beside the old one: that field is masked as the one filled is
	go(base + "/swap");
	check(ctl("signin 1") == nil, "filled, on a page whose button makes a new field");
	e = ctl(sys->sprint("click %d", node("eye")));
	sys->sleep(500);
	f = readfile(D + "/forms");
	shown := node("shown");
	check(e == nil && shown != 0 && contains(f, " text shown ********\n"), "the new field holds it, masked in forms: " + e + f);
	ctl("select all");
	for(l = "forms" :: "text" :: "selection" ::
	    sys->sprint("dom/%d/attrs", shown) :: sys->sprint("dom/%d/text", shown) :: nil; l != nil; l = tl l)
		check(!contains(readfile(D + "/" + hd l), SECRET), "in a field its page made, the password not in " + hd l);
	r = request("submit 1");
	check(contains(r, "field shown ********\n") && !contains(r, SECRET), "nor in the request: " + r);
	check(ctl("scripts off") == nil, "scripts off");

	# a form holding it goes only to its host, by POST over https
	go(base + "/buttons");
	check(ctl("signin 1") == nil, "filled again");
	nposts = posts();
	for(b := "get" :: "away" :: "plain" :: nil; b != nil; b = tl b) {
		n := node(hd b);
		a := approval(request(sys->sprint("submit 1 %d", n)));
		e = ctl(sys->sprint("submit 1 %d %s", n, a));
		check(contains(e, "goes only to it"), "a button sending it elsewhere (" + hd b + "): refused: " + e);
	}
	check(posts() == nposts && !contains(log(), "GET /find") && !contains(log(), "GET /post"), "nothing sent");
	n := node("ok");
	e = ctl(sys->sprint("submit 1 %d %s", n, approval(request(sys->sprint("submit 1 %d", n)))));
	waitdone();
	check(e == nil && posts() == nposts + 1, "its own button sends it: " + e);

	# the tool
	tool := load Tool "/dis/veltro/tools/charon.dis";
	if(tool == nil || tool->init() != nil) {
		fail("cannot load the charon tool");
		done();
	}
	go(base + "/login");
	r = tool->exec("signin 1");
	check(contains(r, "filled") && !contains(r, SECRET), "the tool fills it: " + r);
	r = tool->exec("read forms");
	check(!contains(r, SECRET), "and its read forms has it not");
	done();
}

# With a factotum that answers after four seconds (tests/slowfactotum.b),
# the page leaves while signin waits for its key: the key goes nowhere.
leave(base: string)
{
	go(base + "/leave");
	f := readfile(D + "/forms");
	pass := node("pass");
	check(pass != 0, "a sign-in page that leaves in two seconds: " + f);
	e := ctl("signin 1");
	waitdone();
	check(contains(readfile(D + "/title"), "select"), "the page left while the key was fetched: " + readfile(D + "/title"));
	check(node("pick") == pass, "the next page's node of that number is a select");
	check(!contains(e, SECRET), "signin's answer has no password in it: " + e);
	check(contains(e, "the page was left"), "and says the page was left");
	f = readfile(D + "/forms");
	check(!contains(f, "alice") && !contains(f, "****"), "nothing put into the next page: " + f);
}

find(what: string): string
{
	fd := sys->open(D + "/find", Sys->ORDWR);
	if(fd == nil)
		return "";
	b := array of byte what;
	sys->write(fd, b, len b);
	sys->seek(fd, big 0, Sys->SEEKSTART);
	return readfd(fd);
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

go(url: string)
{
	if((e := ctl("open " + url)) != nil)
		fail("open " + url + ": " + e);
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

replace(s, a, b: string): string
{
	for(i := 0; i + len a <= len s; i++)
		if(s[i:i+len a] == a)
			return s[0:i] + b + s[i+len a:];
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
