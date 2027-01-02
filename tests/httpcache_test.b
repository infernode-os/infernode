implement HttpcacheTest;

#
# The cache of a page's own requests (appl/lib/web/httpcache.b): what is
# fresh and for how long, what is
# asked about again and with what, what is never kept, answers that
# differ by a request's headers, a 304's headers, and the room it takes.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "daytime.m";
	daytime: Daytime;
include "testing.m";
	testing: Testing;
	T: import testing;
include "web/httpcache.m";
	cache: Httpcache;

HttpcacheTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/httpcache_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

body: array of byte;

keep(key, header: string): int
{
	return cache->keep(key, nil, "200 OK", "text/plain", header, body);
}

join(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l)
		s += hd l + "|";
	return s;
}

testFresh(t: ref T)
{
	t.asserteq(keep("a", "Cache-Control: public, max-age=60\n"), 1, "max-age is kept");
	e := cache->find("a", nil);
	if(e == nil)
		t.fatal("it is not there");
	t.asserteq(cache->fresh(e), 1, "and is fresh");
	t.assertseq(string e.body, "hello", "its body");
	t.asserteq(cache->find("b", nil) == nil, 1, "another key has nothing");
	t.asserteq(keep("old", "Cache-Control: max-age=60\nAge: 61\nETag: \"x\"\n"), 1, "one that has aged elsewhere");
	t.asserteq(cache->fresh(cache->find("old", nil)), 0, "is not fresh");
	now := daytime->now();
	t.asserteq(keep("exp", "Expires: " + http(now + 100) + "\nDate: " + http(now) + "\n"), 1, "Expires is kept");
	t.asserteq(cache->fresh(cache->find("exp", nil)), 1, "and is fresh");
	t.asserteq(keep("past", "Expires: " + http(now - 100) + "\nLast-Modified: " + http(now - 200) + "\n"), 1, "one past it with a date");
	t.asserteq(cache->fresh(cache->find("past", nil)), 0, "is not");
	t.asserteq(keep("zero", "Expires: 0\nETag: \"y\"\n"), 1, "Expires: 0");
	t.asserteq(cache->fresh(cache->find("zero", nil)), 0, "is no date, and past");
	t.asserteq(keep("both", "Cache-Control: max-age=0\nExpires: " + http(now + 100) + "\nETag: \"z\"\n"), 1, "max-age and Expires");
	t.asserteq(cache->fresh(cache->find("both", nil)), 0, "max-age is what counts");
	t.asserteq(keep("huge", "Cache-Control: max-age=99999999999999999999\n"), 1, "an age past any number");
}

http(tim: int): string
{
	tm := daytime->gmt(tim);
	days := array[] of {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
	months := array[] of {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
	return sys->sprint("%s, %.2d %s %d %.2d:%.2d:%.2d GMT", days[tm.wday], tm.mday, months[tm.mon], tm.year + 1900, tm.hour, tm.min, tm.sec);
}

testNotKept(t: ref T)
{
	t.asserteq(keep("n1", "Cache-Control: no-store, max-age=60\n"), 0, "no-store");
	t.asserteq(keep("n2", "Content-Type: text/plain\n"), 0, "nothing to go by");
	t.asserteq(keep("n3", "Cache-Control: max-age=60\nVary: *\n"), 0, "Vary: *");
	t.asserteq(cache->find("n1", nil) == nil && cache->find("n2", nil) == nil && cache->find("n3", nil) == nil, 1, "none is there");
	t.asserteq(keep("n4", "Cache-Control: no-cache\nETag: \"q\"\n"), 1, "no-cache is kept");
	t.asserteq(cache->fresh(cache->find("n4", nil)), 0, "and always asked about");
}

testValidators(t: ref T)
{
	keep("v", "ETag: W/\"a\"\nLast-Modified: Thu, 01 Jan 1998 00:00:00 GMT\nX: 1\n");
	e := cache->find("v", nil);
	if(e == nil)
		t.fatal("it is not there");
	t.assertseq(join(cache->validators(e)), "If-Modified-Since: Thu, 01 Jan 1998 00:00:00 GMT|If-None-Match: W/\"a\"|", "what asks whether it is still so");
	cache->renew(e, "Cache-Control: max-age=60\nX: 2\nContent-Length: 0\n");
	t.asserteq(cache->fresh(e), 1, "fresh again once a 304 says so");
	t.asserteq(contains(e.header, "X: 2") && !contains(e.header, "X: 1") && !contains(e.header, "Content-Length"), 1, "with its headers: " + e.header);
}

contains(s, p: string): int
{
	for(i := 0; i + len p <= len s; i++)
		if(s[i:i+len p] == p)
			return 1;
	return 0;
}

testVary(t: ref T)
{
	h := "Cache-Control: max-age=60\nVary: Accept-Language, X-A\n";
	cache->keep("l", "Accept-Language: en" :: nil, "200 OK", "", h, array of byte "english");
	cache->keep("l", "accept-language: de" :: nil, "200 OK", "", h, array of byte "deutsch");
	t.assertseq(string cache->find("l", "Accept-Language: en" :: nil).body, "english", "one language's");
	t.assertseq(string cache->find("l", "Accept-Language: de" :: nil).body, "deutsch", "and another's");
	t.asserteq(cache->find("l", nil) == nil, 1, "none for a request that says none");
	t.asserteq(cache->find("l", "Accept-Language: en" :: "X-A: 1" :: nil) == nil, 1, "nor for one with another header it names");
	cache->forget("l");
	t.asserteq(cache->find("l", "Accept-Language: en" :: nil) == nil, 1, "forgotten");
}

testRoom(t: ref T)
{
	big1 := array[Httpcache->Mostone + 1] of byte;
	h := "Cache-Control: max-age=60\n";
	t.asserteq(cache->keep("big", nil, "200 OK", "", h, big1), 0, "one too large is not kept");
	a := array[Httpcache->Mostone] of byte;
	n := Httpcache->Most / Httpcache->Mostone;
	for(i := 0; i < n; i++) {
		cache->keep(sys->sprint("r%d", i), nil, "200 OK", "", h, a);
		cache->find("r0", nil);	# (in use all along)
	}
	t.asserteq(cache->find("r0", nil) != nil, 1, "what is used stays");
	t.asserteq(cache->find("r1", nil) == nil, 1, "the least lately used goes");
	t.asserteq(cache->find(sys->sprint("r%d", n - 1), nil) != nil, 1, "the last is there");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	daytime = load Daytime Daytime->PATH;
	cache = load Httpcache Httpcache->PATH;
	if(testing == nil || daytime == nil || cache == nil) {
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	if((e := cache->init()) != nil)
		raise "fail:" + e;
	testing->init();
	body = array of byte "hello";
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	run("Fresh", testFresh);
	run("NotKept", testNotKept);
	run("Validators", testValidators);
	run("Vary", testVary);
	run("Room", testRoom);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
