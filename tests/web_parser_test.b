implement WebParserTest;

# The HTML parser taken up again where a script stands (html.m's resume):
# what a script writes, cut into pieces anywhere, makes the tree that the
# markup whole makes, and so does what follows the script.

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "rand.m";
	rand: Rand;
include "web/css.m";
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/html.m";
	html: Html;
include "testing.m";
	testing: Testing;
	T: import testing;

WebParserTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_parser_test.b";

passed := 0;
failed := 0;
skipped := 0;
rounds := 3000;
seed := 0;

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

dump(d: ref Doc, n: int): string
{
	nd := d.nodes[n];
	s := "";
	case nd.kind {
	Dom->Element =>
		s = "<" + string nd.ns + ":" + nd.name;
		for(l := nd.attrs; l != nil; l = tl l)
			if((hd l).t0[0] != 0)	# (which form it is of, by number)
				s += " " + (hd l).t0 + "=" + (hd l).t1;
		s += ">";
	Dom->Text =>
		s = "\"" + nd.text + "\"";
	Dom->Comment =>
		s = "<!--" + nd.name + "|" + nd.text + "-->";
	Dom->Doctype =>
		s = "<!" + nd.name + ">";
	}
	for(k := nd.first; k != 0; k = d.nodes[k].next)
		s += dump(d, k);
	if(nd.kind == Dom->Element)
		s += "</>";
	return s;
}

# the first script of d as it was parsed, which is not where it is: text
# and elements in a table go before it
script(d: ref Doc): int
{
	for(n := 2; n < d.n; n++)
		if(d.nodes[n].kind == Dom->Element && d.nodes[n].tag == Dom->Tscript) {
			for(a := n; a > 1; a = d.nodes[a].parent)
				;
			if(a == 1)
				return n;
			return 0;
		}
	return 0;
}

# what the script before after writes, in those pieces
live(before, after: string, pieces: list of string): string
{
	d := html->parse(array of byte (before + after), "utf-8", "test:");
	s := script(d);
	if(s == 0)
		return "no script";
	l := html->resume(d, s);
	if(l == 0)
		return "not resumed";
	for(n := s + 1; n < d.n; n++)
		if(d.nodes[n].parent != 0 && d.nodes[n].parent <= s)
			d.remove(n);
	for(; pieces != nil; pieces = tl pieces)
		for(r := html->write(l, s, hd pieces); r > 0; r = html->more(l))
			html->ended(l, r);
	html->ended(l, s);
	while((r = html->more(l)) > 0)
		html->ended(l, r);
	if(r == 0)
		return "not ended";
	return dump(d, 1);
}

whole(s: string): string
{
	return dump(html->parse(array of byte s, "utf-8", "test:"), 1);
}

check(t: ref T, before, after: string, pieces: list of string)
{
	w := "";
	said := "";
	for(l := pieces; l != nil; l = tl l) {
		w += hd l;
		said += "[" + hd l + "]";
	}
	got := live(before, after, pieces);
	want := whole(before + w + after);
	if(got == "no script")	# (a frameset after it took its body away)
		return;
	if(got != want)
		t.error(sprint("%s %s %s:\n\tgot  %s\n\twant %s", before, said, after, got, want));
}

testCut(t: ref T)
{
	B: con "<!DOCTYPE html><title>t</title><script></script>";
	check(t, B, "<p>after", "<i" :: ">text" :: nil);
	check(t, B, ">after</i>b", "<i" :: nil);
	check(t, B, "abc</span>", "<body><span>&not" :: nil);
	check(t, B, "in;abc</span>", "<body><span>&not" :: nil);
	check(t, B, "/b>x", "<b>y<" :: nil);
	check(t, B, "->z", "<!-- a -" :: nil);
	check(t, B, "x]]></svg>", "<svg><![CDATA[" :: nil);
	check(t, B, "area>x", "<textarea>a</text" :: nil);
	check(t, B, "<p>x", "<plaintext>" :: "a<b" :: nil);
	check(t, B, "TYPE x>y", "<!DOC" :: nil);
	check(t, B, "\ny", "a\r" :: "\nb\r" :: nil);
	check(t, B, "y", "<pre>" :: "\n" :: "z" :: nil);
	check(t, B, "</scr" + "ipt>y", "<script>var a = '<!-- <script>" :: "</scr" :: "ipt> -->" :: nil);
	check(t, B, "x", "<template><td>x</template>" :: "<br>" :: "a" :: nil);
	check(t, B, "x", "<template><td>x</template><br>a" :: nil);
	check(t, B, "q</table>", "<table><tr><td>a" :: "<b>c</td>x" :: nil);
}

PIECES := array[] of {
	"<p>", "</p>", "<b>", "</b>", "<i class=\"a b\">", "</i>", "<a href='x?a&amp;b&copy=1'>", "</a>", "<table>", "</table>",
	"<tr>", "<td>", "</td>", "</tr>", "<tbody>", "<caption>", "<select><option>o<option>", "</select>", "<svg><g/>", "</svg>",
	"<math><mi>x</mi>", "</math>", "<![CDATA[c<]]>", "<!-- c -- d -->", "<!-->", "<!--->", "<!--x--!>", "<!bogus>", "<?pi x?>", "</>", "</ x>",
	"<br/>", "<textarea>\na&lt;</b></textarea>", "<title>a&amp;b<b></title>", "<style>p{}</style>", "<script>a</script>",
	"<script><!-- <script>b</script> --></script>", "<svg><script>q</script></svg>", "<form>", "</form>", "<input name=a>", "<li>", "<ul>", "</ul>", "<h1>", "</h2>",
	"&amp;", "&notin;", "&notit", "&#x41;", "&#65", "&", "&x;", "<", ">", "text ", " \n", "\r\n", "\r", "a\u00e9\u4e2d", "<pre>\n", "</pre>",
	"<body id=z>", "<html lang=e>", "<head>", "</body>", "</html>", "<frameset>", "<div", "  a=b", " c='d\"", "'", "\"", "=", "/", "<button>", "</button>",
	"<nobr>", "<applet>", "<iframe><b></iframe>", "<noscript><p></noscript>", "<xmp><i></xmp>", "<template><td>x</template>", "<template>", "</template>",
	"<dd>", "<dt>", "<ruby><rt>", "<option>", "<hr>", "<image>", "<col>", "<colgroup>", "\u0000", "<plaintext>",
};

some(n: int): string
{
	s := "";
	while(n-- > 0)
		s += PIECES[rand->rand(len PIECES - (rand->rand(8) != 0))];	# (plaintext, which ends all, seldom)
	return s;
}

testRandom(t: ref T)
{
	for(i := 0; i < rounds && !t.failed; i++) {
		rand->init(seed + i);
		before := "<!DOCTYPE html>" + some(rand->rand(4)) + "<script></script>";
		if((w := whole(before)) != nil && !hasscript(before))
			continue;
		s := some(1 + rand->rand(8));
		pieces: list of string;
		for(e := len s; e > 0; ) {
			n := 1 + rand->rand(1 + rand->rand(12));
			if(n > e)
				n = e;
			pieces = s[e-n:e] :: pieces;
			e -= n;
		}
		check(t, before, some(rand->rand(5)), pieces);
		if(t.failed)
			t.log(sprint("seed %d", seed + i));
	}
	t.log(sprint("%d rounds from seed %d", i, seed));
}

# whether s's first script is the one it ends with
hasscript(s: string): int
{
	d := html->parse(array of byte (s + "<i id=end>"), "utf-8", "test:");
	n := script(d);
	if(n == 0 || d.nodes[n].first != 0 || (l := html->resume(d, n)) == 0)
		return 0;
	html->stop(l);
	return 1;
}

testRefused(t: ref T)
{
	d := html->parse(array of byte "<p>x<script>a</script><b>", "utf-8", "test:");
	s := script(d);
	t.asserteq(html->resume(d, 1), 0, "a node that is no script");
	t.asserteq(html->resume(d, 1000), 0, "a node that is not there");
	l := html->resume(d, s);
	t.assert(l > 0, "resumed");
	t.asserteq(html->write(l, s + 1, "x"), -2, "a write by a script the parse has nothing open for");
	html->stop(l);
	t.asserteq(html->write(l, s, "x"), -2, "a write to a parse stopped");
	t.asserteq(html->more(l), -1, "a parse stopped is over");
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
	rand = load Rand Rand->PATH;
	dom = load Dom Dom->PATH;
	html = load Html Html->PATH;
	html->init();
	html->scripting(1);
	seed = sys->millisec();
	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			if(tl a != nil)
				rounds = int hd (a = tl a);
		"-s" =>
			if(tl a != nil)
				seed = int hd (a = tl a);
		}
	run("Cut", testCut);
	run("Random", testRandom);
	run("Refused", testRefused);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
