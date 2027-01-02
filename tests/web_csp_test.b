implement WebCspTest;

#
# Unit tests for a document's Content Security Policy as the browser
# keeps it (module/web/csp.m): which directive speaks for what, which
# addresses a source list takes (CSP3 6.7.2.7), when an inline style
# counts (6.7.3.3), and what is told of what was refused.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/csp.m";
	csp: Csp;

WebCspTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_csp_test.b";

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

OWN: con "http://www.example.com/dir/page";

doc(policy: string): ref Doc
{
	d := Doc.new(OWN);
	csp->add(d, policy, 0, 0, OWN);
	return d;
}

# a policy, what is asked for, its address, whether it was sent on there, whether it may be had
asked := array[] of {
	("img-src 'none'", "img-src", "http://www.example.com/a", 0, 0),
	("img-src", "img-src", "http://www.example.com/a", 0, 0),
	("img-src 'self'", "img-src", "http://www.example.com/a", 0, 1),
	("img-src 'self'", "img-src", "https://www.example.com/a", 0, 1),
	("img-src 'self'", "img-src", "http://www.example.com:8080/a", 0, 0),
	("img-src 'self'", "img-src", "http://example.com/a", 0, 0),
	("img-src 'self'", "font-src", "http://other.org/a", 0, 1),
	("default-src 'self'", "font-src", "http://other.org/a", 0, 0),
	("default-src 'self'; font-src *", "font-src", "http://other.org/a", 0, 1),
	("DEFAULT-SRC 'SELF'", "img-src", "http://other.org/a", 0, 0),
	("img-src *; img-src 'none'", "img-src", "http://other.org/a", 0, 1),
	("img-src *, img-src 'none'", "img-src", "http://other.org/a", 0, 0),
	("img-src *", "img-src", "data:image/png,x", 0, 0),
	("img-src * data:", "img-src", "data:image/png,x", 0, 1),
	("img-src https:", "img-src", "https://other.org/a", 0, 1),
	("img-src https:", "img-src", "http://other.org/a", 0, 0),
	("img-src http:", "img-src", "https://other.org/a", 0, 1),
	("img-src other.org", "img-src", "http://other.org/a", 0, 1),
	("img-src other.org", "img-src", "https://other.org/a", 0, 1),
	("img-src other.org", "img-src", "http://other.org:81/a", 0, 0),
	("img-src other.org:*", "img-src", "http://other.org:81/a", 0, 1),
	("img-src other.org:81", "img-src", "http://other.org:81/a", 0, 1),
	("img-src https://other.org", "img-src", "http://other.org/a", 0, 0),
	("img-src *.other.org", "img-src", "http://a.other.org/a", 0, 1),
	("img-src *.other.org", "img-src", "http://other.org/a", 0, 0),
	("img-src *.other.org", "img-src", "http://another.org/a", 0, 0),
	("img-src *.other.org", "img-src", "http://evilother.org/a", 0, 0),
	("img-src other.org", "img-src", "http://other.org.evil.net/a", 0, 0),
	("img-src other.org", "img-src", "http://other.org@evil.net/a", 0, 0),
	("img-src other.org/dir/", "img-src", "http://other.org/dir/a", 0, 1),
	("img-src other.org/dir/", "img-src", "http://other.org/a", 0, 0),
	("img-src other.org/dir", "img-src", "http://other.org/dir/a", 0, 0),
	("img-src other.org/a%20b", "img-src", "http://other.org/a b?q", 0, 1),
	("img-src other.org/dir/", "img-src", "http://other.org/a", 1, 1),
	("child-src 'none'", "frame-src", "http://other.org/a", 0, 0),
	("child-src 'none'; frame-src *", "frame-src", "http://other.org/a", 0, 1),
	("style-src 'none'", "style-src-elem", "http://other.org/a", 0, 0),
	("style-src-attr 'none'", "style-src-elem", "http://other.org/a", 0, 1),
	("base-uri 'none'", "base-uri", "http://www.example.com/a", 0, 0),
	("default-src 'none'", "base-uri", "http://www.example.com/a", 0, 1),
	("", "img-src", "http://other.org/a", 0, 1),
	(" ; ,; ", "img-src", "http://other.org/a", 0, 1),
	("img-src :", "img-src", "http://other.org/a", 0, 0),
	("img-src / // :// *. 'x", "img-src", "http://other.org/a", 0, 0),
	("img-src 'self'", "img-src", "", 0, 1),	# (no address: refused where every one is)
	("img-src 'none'", "img-src", "", 0, 0),
};

testUrl(t: ref T)
{
	for(i := 0; i < len asked; i++) {
		(p, what, u, sent, want) := asked[i];
		t.asserteq(csp->url(doc(p), what, 0, u, sent), want, sys->sprint("%s: %s %s", p, what, u));
	}
}

CSS: con "p { color: red }";
H256: con "ngewhhP73WDIbgwseeu52VAAJgKdGUsu1IUQQsAm8m4=";
H384: con "ZpslxsY6hfdNIsLGwaQZKfU02y2K0sdrZNXJHB4s9COv3KEMfNvwaUs/zHVcjxej";

# a policy, the directive asked of, the element's nonce, whether the style counts
styled := array[] of {
	("style-src 'self'", "style-src-elem", "", 0),
	("style-src 'unsafe-inline'", "style-src-elem", "", 1),
	("style-src 'UNSAFE-INLINE'", "style-src-attr", "", 1),
	("default-src 'unsafe-inline'", "style-src-elem", "", 1),
	("script-src 'none'", "style-src-elem", "", 1),
	("style-src 'unsafe-inline' 'nonce-abc'", "style-src-elem", "", 0),
	("style-src 'unsafe-inline' 'nonce-abc'", "style-src-elem", "abc", 1),
	("style-src 'nonce-abc'", "style-src-elem", "ABC", 0),
	("style-src 'nonce-abc'", "style-src-attr", "abc", 0),
	("style-src 'nonce-'", "style-src-elem", "", 0),
	("style-src 'sha256-" + H256 + "'", "style-src-elem", "", 1),
	("style-src 'SHA384-" + H384 + "'", "style-src-elem", "", 1),
	("style-src 'sha384-" + H256 + "'", "style-src-elem", "", 0),
	("style-src 'sha256-" + H256 + "'", "style-src-attr", "", 0),
	("style-src 'unsafe-hashes' 'sha256-" + H256 + "'", "style-src-attr", "", 1),
	("style-src 'unsafe-inline' 'strict-dynamic'", "style-src-elem", "", 1),
	("style-src-elem 'none'; style-src 'unsafe-inline'", "style-src-attr", "", 1),
	("style-src-elem 'none'; style-src 'unsafe-inline'", "style-src-elem", "", 0),
};

testInline(t: ref T)
{
	for(i := 0; i < len styled; i++) {
		(p, what, nonce, want) := styled[i];
		d := doc(p);
		n := d.create(Dom->Element, "style", Dom->HTML);
		if(nonce != "")
			d.setattr(n, "nonce", nonce);
		t.asserteq(csp->inline(d, what, n, CSS), want, sys->sprint("%s: %s, nonce '%s'", p, what, nonce));
	}
}

# a <meta>'s counts for what comes after it, in a head alone, and once
testMeta(t: ref T)
{
	d := Doc.new(OWN);
	html := d.create(Dom->Element, "html", Dom->HTML);
	head := d.create(Dom->Element, "head", Dom->HTML);
	before := d.create(Dom->Element, "style", Dom->HTML);
	meta := d.create(Dom->Element, "meta", Dom->HTML);
	after := d.create(Dom->Element, "style", Dom->HTML);
	body := d.create(Dom->Element, "body", Dom->HTML);
	late := d.create(Dom->Element, "meta", Dom->HTML);
	d.append(1, html);
	d.append(html, head);
	d.append(html, body);
	d.append(head, before);
	d.append(head, meta);
	d.append(head, after);
	d.append(body, late);
	for(l := meta :: late :: nil; l != nil; l = tl l) {
		d.setattr(hd l, "http-equiv", "Content-Security-Policy");
		d.setattr(hd l, "content", "style-src 'none'");
	}
	csp->metas(d, OWN);
	csp->metas(d, OWN);
	csp->meta(d, late, OWN);
	t.asserteq(len d.policies, 1, "one policy");
	t.asserteq(csp->inline(d, "style-src-elem", before, CSS), 1, "a style before the meta");
	t.asserteq(csp->inline(d, "style-src-elem", after, CSS), 0, "one after it");
}

# what is refused is told once; one that only reports refuses nothing
testTold(t: ref T)
{
	d := Doc.new(OWN);
	csp->add(d, "img-src 'none'; style-src 'report-sample'", 1, 0, OWN);
	n := d.create(Dom->Element, "style", Dom->HTML);
	t.asserteq(csp->url(d, "img-src", 0, "http://other.org/a?b#c", 0), 1, "only told of");
	csp->url(d, "img-src", 0, "http://other.org/a?b#c", 0);
	csp->url(d, "img-src", 0, "data:,x", 0);
	csp->inline(d, "style-src-elem", n, CSS + CSS + CSS);
	t.asserteq(len d.csptold, 3, "three things told");
	s := hd d.csptold;
	t.assertseq(s.blocked, "inline", "an inline one");
	t.assertseq(s.sample, (CSS + CSS + CSS)[0:40], "how it begins");
	t.assertseq((hd tl d.csptold).blocked, "data", "an address with no host");
	t.assertseq((hd tl tl d.csptold).blocked, "http://other.org/a?b", "an address, less its fragment");
	for(i := 0; i < 5000; i++)
		csp->url(d, "img-src", 0, "http://other.org/" + string i, 0);
	t.assert(len d.csptold <= 201, "no more kept than so many");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	dom = load Dom Dom->PATH;
	csp = load Csp Csp->PATH;
	if(dom == nil || csp == nil) {
		sys->fprint(sys->fildes(2), "cannot load %s or %s: %r\n", Dom->PATH, Csp->PATH);
		raise "fail:load";
	}
	csp->init(dom);
	run("Url", testUrl);
	run("Inline", testInline);
	run("Meta", testMeta);
	run("Told", testTold);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
