#
# html.m - the HTML parser.
#
# parse() turns a byte stream into a document tree, following the
# WHATWG HTML tokenizer and tree-construction algorithms (HTML §13.2):
# implied and misnested tags, the adoption agency, foster parenting,
# tables, templates and SVG/MathML foreign content all come out as a
# browser would build them.  Scripts are kept in the tree, not run.
#
# Departures from the standard are listed at the top of html.b.
#
Html: module
{
	PATH:	con "/dis/lib/web/html.dis";

	init:	fn();

	# charset is from the transport (Content-Type) and may be nil;
	# otherwise the byte-order mark and <meta charset> decide, and
	# UTF-8 is the default.
	parse:	fn(data: array of byte, charset, url: string): ref Dom->Doc;
	parsestring:	fn(s, url: string): ref Dom->Doc;
	parsescriptless:	fn(s, url: string): ref Dom->Doc;	# as where no script runs, whatever scripting says
	# Markup as the content of an element there is (§13.4): one called
	# name, of namespace ns; what it is comes under the html element.
	# enc is its encoding attribute, if it is an annotation-xml.
	Fscriptless, Finform, Fquirks:	con 1 << iota;	# no script runs there; it is in a form; its document is in quirks mode
	parsefragment:	fn(s, url, name: string, ns, flags: int, enc: string): ref Dom->Doc;
	# An XML document (application/xhtml+xml, image/svg+xml): no
	# HTML parsing rules, CDATA sections, <x/> closes, namespaces map
	# XHTML, SVG and MathML elements to theirs.  Not validating, and
	# lenient where browsers would show an error page.
	parsexml:	fn(data: array of byte, charset, url: string): ref Dom->Doc;

	# whether the documents parsed from now are a browser's with scripts
	# running (the scripting flag): noscript's content is then its text
	scripting:	fn(on: int);

	# A document's parse taken up again where a script of it stands, for
	# what the script writes (document.write, HTML 13.2.3.3, 8.4.3).  d is
	# as parse made it but for what scripts have done, d.src its markup;
	# resume gives a number for the parse, 0 if it cannot be taken up, and
	# the caller then takes out of d the nodes the parser made after the
	# script (those numbered after it), which are to be parsed again.  What a call answers is the script whose end was
	# reached, parsed no further till ended says it has run; 0 when more
	# markup is wanted; -1 at the document's end, and the parse is over;
	# -2 for a script that the parse has nothing open for.
	resume:	fn(d: ref Dom->Doc, script: int): int;
	write:	fn(live, script: int, s: string): int;	# script, which is running, writes s
	ended:	fn(live, script: int);	# script has run: what follows it goes on
	more:	fn(live: int): int;	# parsed on
	isopen:	fn(live, n: int): int;	# n's end has not been parsed
	stop:	fn(live: int);

	charset:	fn(data: array of byte, transport: string): string;	# the sniffing used by parse
	declared:	fn(data: array of byte, transport: string): string;	# the same, nil when nothing says
	enctable:	fn(cs: string): array of int;	# Doc.enc for an encoding
	encode:	fn(s, cs: string): array of byte;	# s in it, what it has not as &#n; (HTML's form submission)
	xmlcharset:	fn(data: array of byte, transport: string): string;	# and by parsexml
	decode:	fn(data: array of byte, cs: string): string;	# from one of those (its byte order mark dropped)

	# A stylesheet's text (CSS Syntax 3 §3.2): from its byte order mark,
	# else the transport's charset, else its @charset rule, else the
	# referring element's charset attribute (hint), else the document's
	# encoding (docs), else UTF-8.
	cssdecode:	fn(data: array of byte, transport, hint, docs: string): string;
};
