implement Innertext;

#
# see innertext.m
#

include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/css.m";
include "web/style.m";
	St: import Style;
include "web/innertext.m";

xform: ref fn(s: string, t: int, first: int, lang: string): string;

Out: adt {
	s:	string;
	breaks:	int;	# line breaks due before what comes next, if anything does
	blank:	int;	# a collapsed space is due before what comes next on this line
	begun:	int;	# something is on this line: a space after it is kept
	word:	int;	# text-transform: capitalize's next letter begins a word
	d:	ref Doc;
	cs:	ref Style->Computed;

	flush:	fn(o: self ref Out);
	line:	fn(o: self ref Out, n: int);	# n breaks at least before what comes next
	mark:	fn(o: self ref Out, c: int);	# a tab or a line break
	say:	fn(o: self ref Out, t: string, st: ref St, lang: string);
};

Rows: adt {	# how many rows a table has had, or cells a row
	rows, cells:	int;
};

init(d: Dom, t: ref fn(s: string, t: int, first: int, lang: string): string)
{
	dom = d;
	xform = t;
}

text(d: ref Doc, cs: ref Style->Computed, n: int): string
{
	if(n <= 0 || n >= d.n || d.nodes[n].kind != Dom->Element)
		return nil;
	if(!shown(d, cs, n))
		return d.textof(n);
	o := ref Out("", 0, 0, 0, !midword(d, cs, n), d, cs);
	if(!replaced(d, n))
		kids(o, n, ref Rows(0, 0), within(d, n, "select"), 0);
	return o.s;
}

# whether n is inline and the text before it ends in the middle of a word
midword(d: ref Doc, cs: ref Style->Computed, n: int): int
{
	for(;;) {
		st := styleof(cs, n);
		if(st == nil || d.nodes[n].kind == Dom->Element && st.display != Style->Dinline)
			return 0;
		for(p := d.nodes[n].prev; p != 0; p = d.nodes[p].prev) {
			case d.nodes[p].kind {
			Dom->Text or Dom->Element =>
				t := d.textof(p);
				if(len t > 0)
					return !blank(t[len t-1:]);
				if(d.nodes[p].kind == Dom->Element)
					return 0;
			}
		}
		n = d.nodes[n].parent;
		if(n == 0 || d.nodes[n].kind != Dom->Element)
			return 0;
	}
}

styleof(cs: ref Style->Computed, n: int): ref St
{
	if(cs == nil || n >= len cs.st)
		return nil;
	return cs.st[n];
}

# whether n has a box, or what is in it can have: nothing it is in is
# left out, nor shows something else in place of what it holds
shown(d: ref Doc, cs: ref Style->Computed, n: int): int
{
	if((st := styleof(cs, n)) == nil || st.display == Style->Dnone)
		return 0;
	for(p := d.nodes[n].parent; p != 0 && d.nodes[p].kind == Dom->Element; p = d.nodes[p].parent)
		if((st = styleof(cs, p)) == nil || st.display == Style->Dnone || replaced(d, p))
			return 0;
	return p != 0;
}

within(d: ref Doc, n: int, name: string): int
{
	for(; n != 0; n = d.nodes[n].parent)
		if(ishtml(d, n, name))
			return 1;
	return 0;
}

ishtml(d: ref Doc, n: int, name: string): int
{
	nd := d.nodes[n];
	return nd.kind == Dom->Element && nd.ns == Dom->HTML && nd.name == name;
}

replaced(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
		return 0;
	case nd.name {
	"img" or "input" or "textarea" or "iframe" or "audio" or "video" or "canvas" or "object" or
	"embed" or "frame" or "meter" or "progress" =>
		return 1;
	}
	return 0;
}

# what is in p.  insel: in a select, whose options alone are shown
kids(o: ref Out, p: int, tab: ref Rows, insel, depth: int)
{
	d := o.d;
	if(depth > 2000)
		return;
	pst := styleof(o.cs, p);
	pnd := d.nodes[p];
	intable := 0;
	if(pst != nil)
		case pst.display {
		Style->Dtable or Style->Dinlinetable or Style->Dtablerowgroup or Style->Dtableheadergroup or
		Style->Dtablefootergroup or Style->Dtablerow =>
			intable = 1;
		}
	svg := pnd.ns == Dom->SVG;
	if(svg && pnd.name == "defs")
		return;
	mute := svg && pnd.name != "text" && pnd.name != "tspan" && pnd.name != "textPath" && pnd.name != "a" ||
		insel == 1 && !within(d, p, "option");
	only := 0;	# a details that is closed shows its summary alone
	if(ishtml(d, p, "details") && !d.hasattr(p, "open"))
		only = 1;
	for(n := pnd.first; n != 0; n = d.nodes[n].next) {
		nd := d.nodes[n];
		case nd.kind {
		Dom->Text =>
			if(mute || only || pst == nil || pst.visibility != Style->Vvisible || intable && blank(nd.text))
				continue;
			lg: string;
			if(pst.transform != 0)
				lg = lang(d, p);
			o.say(nd.text, pst, lg);
		Dom->Element =>
			if(only) {
				if(!ishtml(d, n, "summary"))
					continue;
				element(o, n, tab, insel, depth);
				return;
			}
			element(o, n, tab, insel, depth);
		}
	}
}

blank(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] != ' ' && s[i] != '\n' && s[i] != '\t' && s[i] != '\r' && s[i] != '\f')
			return 0;
	return 1;
}

lang(d: ref Doc, n: int): string
{
	for(; n != 0 && d.nodes[n].kind == Dom->Element; n = d.nodes[n].parent)
		if((l := d.attr(n, "lang")) != nil) {
			for(i := 0; i < len l; i++)
				if(l[i] >= 'A' && l[i] <= 'Z')
					l[i] += 'a' - 'A';
			return l;
		}
	return nil;
}

element(o: ref Out, n: int, tab: ref Rows, insel, depth: int)
{
	d := o.d;
	nd := d.nodes[n];
	name := "";
	if(nd.ns == Dom->HTML)
		name = nd.name;
	st := styleof(o.cs, n);
	opt := name == "option" || name == "optgroup";
	if(name == "template" || name == "noscript" || !(opt && insel) && (st == nil || st.display == Style->Dnone))
		return;
	if(name == "br") {
		if(st.visibility == Style->Vvisible)
			o.mark('\n');
		return;
	}
	display := Style->Dblock;
	if(st != nil)
		display = st.display;
	block := opt || name == "p";
	inner := 0;	# a box of its own on the line
	case display {
	Style->Dblock or Style->Dflowroot or Style->Dlistitem or Style->Dflex or Style->Dgrid or Style->Dgridlanes or
	Style->Dtable or Style->Dtablecaption or Style->Dmath =>
		block = 1;
	Style->Dinlineblock or Style->Dinlineflex or Style->Dinlinegrid or Style->Dinlinegridlanes or Style->Dinlinetable =>
		inner = 1;
	Style->Dtablerow =>
		if(tab.rows++ > 0)
			o.mark('\n');
		tab.cells = 0;
	Style->Dtablecell =>
		if(tab.cells++ > 0)
			o.mark('\t');
	}
	if(st != nil && (st.float != 0 || st.position == Style->Pabsolute || st.position == Style->Pfixed) && display != Style->Dcontents)
		block = 1;
	lines := 1;
	if(name == "p" && (st == nil || st.visibility == Style->Vvisible))
		lines = 2;
	if(block)
		o.line(lines);
	else if(inner || replaced(d, n)) {
		if(o.blank)
			o.flush();
		o.begun = 0;
	}
	case display {
	Style->Dtable or Style->Dinlinetable =>
		tab = ref Rows(0, 0);
	}
	if(!replaced(d, n))
		kids(o, n, tab, insel || name == "select", depth + 1);
	if(block)
		o.line(lines);
	else if(inner || replaced(d, n)) {
		o.blank = 0;
		o.begun = 1;
		o.word = 1;
	}
}

Out.flush(o: self ref Out)
{
	if(o.s != nil)
		for(; o.breaks > 0; o.breaks--)
			o.s[len o.s] = '\n';
	o.breaks = 0;
	if(o.blank)
		o.s[len o.s] = ' ';
	o.blank = 0;
}

Out.line(o: self ref Out, n: int)
{
	if(n > o.breaks)
		o.breaks = n;
	(o.blank, o.begun, o.word) = (0, 0, 1);
}

Out.mark(o: self ref Out, c: int)
{
	o.blank = 0;
	o.flush();
	o.s[len o.s] = c;
	(o.begun, o.word) = (0, 1);
}

Out.say(o: self ref Out, t: string, st: ref St, lang: string)
{
	if(st.transform != 0 && xform != nil) {
		w := o.word || o.blank;
		o.word = len t == 0 && w || len t > 0 && blank(t[len t-1:]);
		t = xform(t, st.transform, w, lang);
	} else if(len t > 0)
		o.word = blank(t[len t-1:]);
	spaces := 0;	# spaces and tabs collapse
	lines := 0;	# and so do line breaks
	case st.whitespace {
	Style->Wnormal or Style->Wnowrap =>
		spaces = lines = 1;
	Style->Wpreline =>
		spaces = 1;
	}
	for(i := 0; i < len t; i++) {
		c := t[i];
		if(c == '\r')
			c = '\n';
		if(c == '\n' && !lines) {
			if(spaces)
				o.blank = 0;
			o.flush();
			o.s[len o.s] = '\n';
			o.begun = 0;
			continue;
		}
		if(spaces && (c == ' ' || c == '\t' || c == '\n')) {
			if(o.begun)
				o.blank = 1;
			continue;
		}
		if(o.breaks || o.blank)
			o.flush();
		o.s[len o.s] = c;
		o.begun = 1;
	}
}
