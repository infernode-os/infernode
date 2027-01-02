#
# csp.m - Content Security Policy (the W3C's level 3), as much of it as
# is the browser's and not a script's: what a document's policies let it
# load and which of its style sheets and attributes apply.  What its
# scripts may do is lib/js/csp.js's.
#
# The policies are the document's (Dom->Doc.policies): those its server
# sent, those of <meta> elements in its head, and for a document made of
# another's text (srcdoc, about:blank) that one's.  What is refused is
# told on Doc.csptold, for the page's scripts to be told (securitypolicyviolation).
#
# Include dom.m first.
#
Csp: module
{
	PATH:	con "/dis/lib/web/csp.dis";

	init:	fn(d: Dom);

	# a policy list as a header or a <meta> has it, of a document at
	# url own; from: the meta's node, 0 a header's
	add:	fn(d: ref Dom->Doc, text: string, report, from: int, own: string);
	# the <meta> n, if it is one that says a policy and is new
	meta:	fn(d: ref Dom->Doc, n: int, own: string);
	metas:	fn(d: ref Dom->Doc, own: string);	# all of a parsed document's
	# what d, made of no server's answer, has of from's, the page it is
	# in (HTML 7.1.4); top: from is a window's own page and no frame
	give:	fn(d, from: ref Dom->Doc, top: int);
	allgiven:	fn(d: ref Dom->Doc): int;	# whether it has none but those
	# the nonces of a document that came with a policy put where no
	# style sheet or script reads them as an attribute (HTML 3.2.6.4)
	hide:	fn(d: ref Dom->Doc);

	# whether what (a directive: "img-src") may be had from url, asked
	# for by element n (0: none known); sent: it was a redirection's
	url:	fn(d: ref Dom->Doc, what: string, n: int, url: string, sent: int): int;
	# the same, of where the redirections of what was asked for at url
	# led: a page is told of no more than what it asked for
	led:	fn(d: ref Dom->Doc, what: string, n: int, url, final: string): int;
	# whether text, inline in element n (or its attribute), counts
	inline:	fn(d: ref Dom->Doc, what: string, n: int, text: string): int;
};
