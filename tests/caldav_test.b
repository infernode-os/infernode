implement CaldavTest;

#
# caldav(2): Multi-Status reading, request bodies, hrefs and status
# lines.  The answers are shaped as Google's CalDAV server and the
# common open servers send them: prefixes of the server's choosing,
# calendar-data with CRs as &#13; or in CDATA, deleted members as a
# bare 404, a 404 propstat for a property the server does not have.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "caldav.m";
	caldav: Caldav;
	Resp: import Caldav;

include "testing.m";
	testing: Testing;
	T: import testing;

CaldavTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/caldav_test.b";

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

# A multiget answer as Google's server shapes it.
GOOGLE: con
	"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
	"<D:multistatus xmlns:D=\"DAV:\" xmlns:caldav=\"urn:ietf:params:xml:ns:caldav\">" +
	"<D:response><D:href>/caldav/v2/infernodetest%40gmail.com/events/abc123%40google.com.ics</D:href>" +
	"<D:propstat><D:status>HTTP/1.1 200 OK</D:status><D:prop>" +
	"<D:getetag>\"63889301234000\"</D:getetag>" +
	"<caldav:calendar-data>BEGIN:VCALENDAR&#13;\nVERSION:2.0&#13;\nBEGIN:VEVENT&#13;\n" +
	"UID:abc123@google.com&#13;\nSUMMARY:Lunch &amp; a  walk&#13;\nDTSTART:20261212T050000Z&#13;\n" +
	"END:VEVENT&#13;\nEND:VCALENDAR&#13;\n</caldav:calendar-data>" +
	"</D:prop></D:propstat></D:response>" +
	"<D:response><D:href>/caldav/v2/infernodetest%40gmail.com/events/gone.ics</D:href>" +
	"<D:status>HTTP/1.1 404 Not Found</D:status></D:response>" +
	"<D:sync-token>https://apidata.googleusercontent.com/caldav/v2/x/sync/abc?a=1&amp;b=2</D:sync-token>" +
	"</D:multistatus>\n";

# A PROPFIND of a collection, unprefixed default namespace, with a
# 404 propstat for the property the server lacks and a CDATA name.
PROPFIND: con
	"<?xml version='1.0'?>\n<!-- a comment -->\n" +
	"<multistatus xmlns=\"DAV:\">\n" +
	" <response>\n  <href>https://dav.example/cal/home/</href>\n" +
	"  <propstat>\n   <prop>\n" +
	"    <displayname><![CDATA[Home <& away>]]></displayname>\n" +
	"    <resourcetype><collection/><C:calendar xmlns:C=\"urn:ietf:params:xml:ns:caldav\"/></resourcetype>\n" +
	"    <sync-token>http://example/ns/sync/7</sync-token>\n" +
	"    <x:getctag xmlns:x=\"http://calendarserver.org/ns/\">ctag-7</x:getctag>\n" +
	"   </prop>\n   <status>HTTP/1.1 200 OK</status>\n  </propstat>\n" +
	"  <propstat><prop><getetag/></prop><status>HTTP/1.1 404 Not Found</status></propstat>\n" +
	" </response>\n</multistatus>\n";

testGoogleMultiget(t: ref T)
{
	(rl, token, err) := caldav->multistatus(GOOGLE);
	if(!t.assertnil(err, "a Google answer reads"))
		return;
	t.assertseq(token, "https://apidata.googleusercontent.com/caldav/v2/x/sync/abc?a=1&b=2", "sync-token, entity decoded");
	n := 0;
	for(l := rl; l != nil; l = tl l)
		n++;
	if(!t.asserteq(n, 2, "two responses"))
		return;
	r := hd rl;
	t.asserteq(r.status, 200, "first is 200");
	t.assertseq(r.etag, "\"63889301234000\"", "etag, quotes kept");
	t.assertseq(caldav->hrefname(r.href), "abc123@google.com.ics", "file name decoded");
	want := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\n" +
		"UID:abc123@google.com\r\nSUMMARY:Lunch & a  walk\r\nDTSTART:20261212T050000Z\r\n" +
		"END:VEVENT\r\nEND:VCALENDAR\r\n";
	t.assertseq(r.caldata, want, "calendar-data exact: CRLF, spaces kept, &amp; decoded");
	g := hd tl rl;
	t.asserteq(g.status, 404, "a deleted member is 404");
	t.assertnil(g.caldata, "and has no data");
}

testPropfind(t: ref T)
{
	(rl, token, err) := caldav->multistatus(PROPFIND);
	if(!t.assertnil(err, "an unprefixed answer reads"))
		return;
	t.assertnil(token, "no top-level sync-token");
	if(!t.assert(rl != nil, "a response"))
		return;
	r := hd rl;
	t.asserteq(r.status, 200, "the 200 propstat wins over the 404");
	t.assertseq(r.displayname, "Home <& away>", "CDATA kept as it is");
	t.assert(r.collection && r.calendar, "a calendar collection");
	t.assertseq(r.synctoken, "http://example/ns/sync/7", "sync-token property");
	t.assertseq(r.ctag, "ctag-7", "getctag under another prefix");
	t.assertnil(r.etag, "the 404 propstat's etag is not taken");
}

testRefused(t: ref T)
{
	bad := array[] of {
		"",
		"<multistatus>",
		"<a:multistatus xmlns:a='DAV:'><a:response></a:multistatus>",
		"<html><body>Sign in</body></html>",
		"text <multistatus/>",
		"<multistatus/><multistatus/>",
		"<multistatus><response><href>x</href></response>",
	};
	for(i := 0; i < len bad; i++) {
		(nil, nil, err) := caldav->multistatus(bad[i]);
		t.assertnotnil(err, sys->sprint("refused: %q", bad[i]));
	}
	deep := "";
	for(i = 0; i < 100; i++)
		deep += "<a>";
	(nil, nil, derr) := caldav->multistatus("<multistatus>" + deep);
	t.assertnotnil(derr, "nesting is bounded");
	# entities that are not ones stay as they were
	(rl, nil, nerr) := caldav->multistatus("<multistatus><response><href>/a&b;&#xZZ;&#0;.ics</href></response></multistatus>");
	if(t.assertnil(nerr, "odd entities read") && rl != nil)
		t.assertseq((hd rl).href, "/a&b;&#xZZ;&#0;.ics", "and are kept");
}

testBodies(t: ref T)
{
	s := caldav->synccollection("tok<&>");
	t.assert(contains(s, "<d:sync-token>tok&lt;&amp;&gt;</d:sync-token>"), "token escaped in sync-collection");
	t.assert(contains(caldav->synccollection(nil), "<d:sync-token></d:sync-token>"), "initial sync has an empty token");
	m := caldav->multiget("/c/a.ics" :: "/c/b%40x.ics" :: nil);
	t.assert(contains(m, "<d:href>/c/a.ics</d:href>") && contains(m, "<d:href>/c/b%40x.ics</d:href>"), "multiget names each href");
	t.assert(contains(m, "<c:calendar-data/>"), "multiget asks for the data");
	t.assert(contains(caldav->propfindcoll(), "<d:sync-token/>"), "propfind asks for the sync-token");
	t.assert(contains(caldav->propfindmembers(), "<d:getetag/>"), "member propfind asks for etags");
}

testHrefs(t: ref T)
{
	t.asserteq(caldav->statuscode("HTTP/1.1 412 Precondition Failed"), 412, "status line");
	t.asserteq(caldav->statuscode("HTTP/1.1 OK"), 0, "no code");
	t.assertseq(caldav->urlpath("https://h.example:8443/a/b/?q=1"), "/a/b/", "url path");
	t.assertseq(caldav->urlpath("/a/b.ics"), "/a/b.ics", "a path is itself");
	t.assertseq(caldav->urlorigin("https://h.example:8443/a"), "https://h.example:8443", "origin");
	t.assertseq(caldav->urlhost("https://u@h.example:8443/a"), "h.example", "host");
	t.assertseq(caldav->urlhost("https://[::1]:8443/a"), "[::1]", "v6 host");
	t.assertseq(caldav->hrefname("/c/x/"), "x", "a collection's name");
	t.assertnil(caldav->hrefname("/c/a%2Fb.ics"), "an encoded slash makes no name");
	t.assertnil(caldav->hrefname("/c/%2E%2E"), "nor does ..");
	t.assertnil(caldav->hrefname("/c/a%0Ab"), "nor a control character");
	t.assertnil(caldav->hrefname("/c/%G1"), "nor a bad escape");
	t.assertseq(caldav->escape("a b/c@d.ics"), "a%20b%2Fc@d.ics", "escape");
	t.assertseq(caldav->unescape(caldav->escape("café à.ics")), "café à.ics", "escape round trip");
	coll := "https://apidata.googleusercontent.com/caldav/v2/infernodetest%40gmail.com/events/";
	t.assert(caldav->inside("/caldav/v2/infernodetest@gmail.com/events/e.ics", coll), "inside, escaped differently");
	t.assert(!caldav->inside("/caldav/v2/infernodetest%40gmail.com/events/", coll), "the collection is not in itself");
	t.assert(!caldav->inside("/caldav/v2/other/events/e.ics", coll), "another collection's member");
	t.assert(!caldav->inside("/caldav/v2/infernodetest%40gmail.com/events/a/b.ics", coll), "a member of a member");
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	caldav = load Caldav Caldav->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(caldav == nil) {
		sys->fprint(sys->fildes(2), "cannot load caldav module: %r\n");
		raise "fail:cannot load caldav";
	}

	testing->init();
	if((e := caldav->init()) != nil) {
		sys->fprint(sys->fildes(2), "caldav init: %s\n", e);
		raise "fail:caldav init";
	}

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("GoogleMultiget", testGoogleMultiget);
	run("Propfind", testPropfind);
	run("Refused", testRefused);
	run("Bodies", testBodies);
	run("Hrefs", testHrefs);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
