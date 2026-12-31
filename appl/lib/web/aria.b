implement Aria;

#
# see aria.m
#

include "sys.m";
	sys: Sys;
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/css.m";
include "web/style.m";
include "web/aria.m";

as: ref fn(d: ref Doc, st: ref Style->St, n: int, s: string): string;

init(d: Dom, asshown: ref fn(d: ref Doc, st: ref Style->St, n: int, s: string): string)
{
	sys = load Sys Sys->PATH;
	dom = d;
	as = asshown;
}

ROLES: con " alert alertdialog application article banner blockquote button caption cell checkbox code columnheader " +
	"combobox comment complementary contentinfo definition deletion dialog directory document emphasis feed figure " +
	"form generic grid gridcell group heading image img insertion link list listbox listitem log main mark marquee " +
	"math menu menubar menuitem menuitemcheckbox menuitemradio meter navigation none note option paragraph " +
	"presentation progressbar radio radiogroup region row rowgroup rowheader scrollbar search searchbox sectionfooter " +
	"sectionheader separator slider spinbutton status strong subscript suggestion superscript switch tab table " +
	"tablist tabpanel term textbox time timer toolbar tooltip tree treegrid treeitem ";

# those named by what is in them
CONTENTNAMED: con " button cell checkbox columnheader comment gridcell heading link menuitem menuitemcheckbox " +
	"menuitemradio option radio row rowheader switch tab tooltip treeitem ";

among(w, l: string): int
{
	w = " " + w + " ";
	for(i := 0; i + len w <= len l; i++)
		if(l[i] == ' ' && l[i:i + len w] == w)
			return 1;
	return 0;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

squash(s: string): string
{
	(nil, l) := sys->tokenize(s, " \t\r\n\f");	# (a no-break space is one of the name's)
	r := "";
	for(; l != nil; l = tl l) {
		if(r != "")
			r += " ";
		r += hd l;
	}
	return r;
}

ishtml(d: ref Doc, n: int, name: string): int
{
	nd := d.nodes[n];
	return nd.kind == Dom->Element && nd.ns == Dom->HTML && nd.name == name;
}

hasname(d: ref Doc, n: int): int
{
	return squash(said(d, n, "aria-label")) != "" || squash(said(d, n, "aria-labelledby")) != "" || squash(d.attr(n, "title")) != "";
}

# the parent as the page is shown: a shadow root's is its host
up(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	if(p != 0 && d.nodes[p].kind != Dom->Element)
		for(l := d.shadows; l != nil; l = tl l)
			if((hd l).t1 == p)
				return (hd l).t0;
	return p;
}

styled(cs: ref Style->Computed, n: int): ref Style->St
{
	if(cs == nil || n >= len cs.st)
		return nil;
	return cs.st[n];
}

# whether n is not shown to anyone, by its styles
unshown(d: ref Doc, cs: ref Style->Computed, n: int): int
{
	st := styled(cs, n);
	if(st != nil && st.visibility != Style->Vvisible)
		return 1;
	for(; n != 0 && d.nodes[n].kind == Dom->Element; n = up(d, n))
		if((st = styled(cs, n)) == nil || st.display == Style->Dnone)
			return 1;
	return 0;
}

# whether n is left out of what is said of the page
hidden(d: ref Doc, cs: ref Style->Computed, n: int): int
{
	for(p := n; p != 0 && d.nodes[p].kind == Dom->Element; p = up(d, p))
		if(lower(d.attr(p, "aria-hidden")) == "true")
			return 1;
	return unshown(d, cs, n);
}

focusable(d: ref Doc, n: int): int
{
	if(d.hasattr(n, "tabindex"))
		return 1;
	nd := d.nodes[n];
	if(nd.ns != Dom->HTML)
		return 0;
	case nd.name {
	"a" or "area" =>
		return d.hasattr(n, "href");
	"button" or "input" or "select" or "textarea" =>
		return !d.hasattr(n, "disabled");
	"summary" or "iframe" =>
		return 1;
	}
	return d.hasattr(n, "contenteditable");
}

# the role the page gives n, "" for none it can have
explicit(d: ref Doc, n: int): string
{
	(nil, l) := sys->tokenize(lower(said(d, n, "role")), " \t\r\n\f");
	for(; l != nil; l = tl l) {
		r := hd l;
		if(!among(r, ROLES))
			continue;
		if(r == "none" || r == "presentation") {
			# (what can be focused, or says something of itself, is something)
			if(focusable(d, n) || squash(d.attr(n, "aria-label")) != "" || squash(d.attr(n, "aria-labelledby")) != "")
				return "";
			return "none";
		}
		if(r == "img")
			return "image";
		if((r == "form" || r == "region") && !hasname(d, n))
			continue;
		return r;
	}
	return "";
}

role(d: ref Doc, cs: ref Style->Computed, n: int): string
{
	if(n <= 0 || n >= d.n || d.nodes[n].kind != Dom->Element || hidden(d, cs, n))
		return "none";
	return roleof(d, n);
}

roleof(d: ref Doc, n: int): string
{
	if((r := explicit(d, n)) != "")
		return r;
	r = implicit(d, n);
	if(r == "generic" || r == "button") {
		if((g := grouped(d, n, r)) != "")
			return g;
		if(r == "generic" && d.hasattr(n, "popover"))
			return "group";
	}
	return r;
}

# focusgroup's first word, "" if n begins no group
groupkind(d: ref Doc, n: int): string
{
	(nil, l) := sys->tokenize(lower(d.attr(n, "focusgroup")), " \t\r\n\f");
	if(l == nil)
		return "";
	return hd l;
}

grouprole(k: string): string
{
	if(among(k, " toolbar tablist radiogroup listbox menu menubar feed "))
		return k;
	return "";
}

# the role n (which has none but r of its own) has by a focusgroup: the
# group's owner that of the group, what the focus goes to in it an item's
grouped(d: ref Doc, n: int, r: string): string
{
	if(r == "generic" && (g := grouprole(groupkind(d, n))) != "")
		return g;
	if(!focusable(d, n) || groupkind(d, n) != "")
		return "";
	for(p := n; p != 0 && d.nodes[p].kind == Dom->Element; p = up(d, p)) {
		if(d.hasattr(p, Dom->POPOPEN) || d.hasattr(p, "\u0000modal"))
			return "";	# (what is in the top layer is of no group outside it)
		if(p == n || (k := groupkind(d, p)) == "")
			continue;
		if((g = grouprole(k)) == "" || roleof(d, p) != g)
			return "";
		case g {
		"tablist" =>	return "tab";
		"radiogroup" =>	return "radio";
		"listbox" =>	return "option";
		"menu" or "menubar" =>	return "menuitem";
		"feed" =>
			if(r == "generic")
				return "article";
		}
		return "";
	}
	return "";
}

# whether n is in an element that makes a header or footer its own
sectioned(d: ref Doc, n: int): int
{
	for(p := up(d, n); p != 0 && d.nodes[p].kind == Dom->Element; p = up(d, p))
		if(d.nodes[p].ns == Dom->HTML && among(d.nodes[p].name, " article aside main nav section "))
			return 1;
	return 0;
}

# the role of the table n is in: "table", "grid", "treegrid", or ""
tablerole(d: ref Doc, n: int): string
{
	for(p := up(d, n); p != 0 && d.nodes[p].kind == Dom->Element; p = up(d, p))
		if(ishtml(d, p, "table"))
			return roleof(d, p);
	return "";
}

implicit(d: ref Doc, n: int): string
{
	nd := d.nodes[n];
	if(nd.ns == Dom->SVG) {
		case nd.name {
		"svg" =>	return "image";
		"a" =>	return "link";
		"g" or "image" or "text" or "circle" or "ellipse" or "line" or "path" or "polygon" or "polyline" or "rect" or "use" =>
			said := hasname(d, n);
			for(c := nd.first; c != 0 && !said; c = d.nodes[c].next)
				said = d.nodes[c].kind == Dom->Element && (d.nodes[c].name == "title" || d.nodes[c].name == "desc");
			if(nd.name == "g" && said)
				return "group";
			if(nd.name == "image" || said && nd.name != "text")
				return "image";
		}
		return "generic";
	}
	if(nd.ns != Dom->HTML) {
		if(nd.name == "math")
			return "math";
		return "generic";
	}
	case nd.name {
	"a" or "area" =>
		if(d.hasattr(n, "href"))
			return "link";
	"address" or "details" or "fieldset" or "optgroup" or "hgroup" =>	return "group";
	"article" =>	return "article";
	"aside" =>
		if(sectioned(d, n) && !hasname(d, n))
			return "generic";
		return "complementary";
	"blockquote" =>	return "blockquote";
	"button" or "summary" or "geolocation" or "usermedia" or "install" or "login" or "permission" =>	return "button";
	"caption" =>	return "caption";
	"code" =>	return "code";
	"datalist" =>	return "listbox";
	"dd" =>	return "definition";
	"del" or "s" =>	return "deletion";
	"dfn" or "dt" =>	return "term";
	"dialog" =>	return "dialog";
	"em" =>	return "emphasis";
	"figure" =>	return "figure";
	"footer" =>
		if(sectioned(d, n))
			return "sectionfooter";
		return "contentinfo";
	"form" =>
		return "form";
	"h1" or "h2" or "h3" or "h4" or "h5" or "h6" =>	return "heading";
	"header" =>
		if(sectioned(d, n))
			return "sectionheader";
		return "banner";
	"hr" =>	return "separator";
	"html" =>	return "document";
	"iframe" =>	return "Iframe";
	"img" =>
		if(d.hasattr(n, "alt") && d.attr(n, "alt") == "" && !hasname(d, n) && !focusable(d, n))
			return "none";
		return "image";
	"input" =>
		combo := d.hasattr(n, "list");
		case lower(d.attr(n, "type")) {
		"button" or "submit" or "reset" or "image" or "file" or "color" =>	return "button";
		"checkbox" =>
			if(d.hasattr(n, "switch"))
				return "switch";
			return "checkbox";
		"radio" =>	return "radio";
		"range" =>	return "slider";
		"number" =>	return "spinbutton";
		"hidden" =>	return "none";
		"search" =>
			if(!combo)
				return "searchbox";
		}
		if(combo)
			return "combobox";
		return "textbox";
	"ins" =>	return "insertion";
	"li" =>
		p := up(d, n);
		if(p != 0 && d.nodes[p].ns == Dom->HTML && among(d.nodes[p].name, " ul ol menu ")) {
			r := roleof(d, p);
			if(r == "list" || r == "directory")
				return "listitem";
		}
	"main" =>	return "main";
	"mark" =>	return "mark";
	"menu" or "ol" or "ul" =>	return "list";
	"meter" =>	return "meter";
	"nav" =>	return "navigation";
	"option" =>	return "option";
	"output" =>	return "status";
	"p" =>	return "paragraph";
	"progress" =>	return "progressbar";
	"search" =>	return "search";
	"section" =>
		if(hasname(d, n))
			return "region";
	"select" =>
		size := int d.attr(n, "size");
		if(d.hasattr(n, "multiple") || size > 1)
			return "listbox";
		return "combobox";
	"strong" =>	return "strong";
	"sub" =>	return "subscript";
	"sup" =>	return "superscript";
	"table" =>	return "table";
	"tbody" or "tfoot" or "thead" or "tr" or "td" or "th" =>
		t := tablerole(d, n);
		if(!among(t, " table grid treegrid "))
			return "generic";
		case nd.name {
		"tr" =>	return "row";
		"td" =>
			if(t != "table")
				return "gridcell";
			return "cell";
		"th" =>
			case lower(d.attr(n, "scope")) {
			"row" or "rowgroup" =>	return "rowheader";
			"col" or "colgroup" =>	return "columnheader";
			}
			# (with cells beside it that are no headers, its row's)
			for(c := d.nodes[nd.parent].first; c != 0; c = d.nodes[c].next)
				if(ishtml(d, c, "td"))
					return "rowheader";
			return "columnheader";
		}
		return "rowgroup";
	"textarea" =>	return "textbox";
	"time" =>	return "time";
	}
	return "generic";
}

# ---- names ----

Naming: adt {
	d:	ref Doc;
	cs:	ref Style->Computed;
	seen:	list of int;	# those whose text has been taken already
	owned:	list of (int, int);	# aria-owns: an element, whose it is
};

name(d: ref Doc, cs: ref Style->Computed, n: int): string
{
	if(n <= 0 || n >= d.n || d.nodes[n].kind != Dom->Element || hidden(d, cs, n))
		return "";
	return squash(alternative(ref Naming(d, cs, nil, owns(d, cs)), n, 0, 0, 0));
}

# what aria-owns says is an element's though it is elsewhere, the last
# first; not of or to what nobody is shown
owns(d: ref Doc, cs: ref Style->Computed): list of (int, int)
{
	r: list of (int, int);
	for(n := 1; n < d.n; n++) {
		if(d.nodes[n].kind != Dom->Element || (v := d.attr(n, "aria-owns")) == "" || top(d, n) != 1 || hidden(d, cs, n))
			continue;
		for((nil, l) := sys->tokenize(v, " \t\r\n\f"); l != nil; l = tl l)
			if((t := byid(d, hd l, n)) != 0 && !unshown(d, cs, t) && ownerof(r, t) == 0) {
				for(p := n; p != 0 && p != t; p = up(d, p))
					;
				if(p == 0)
					r = (t, n) :: r;
			}
	}
	return r;
}

ownerof(l: list of (int, int), n: int): int
{
	for(; l != nil; l = tl l)
		if((hd l).t0 == n)
			return (hd l).t1;
	return 0;
}

# the top of the tree n is in
top(d: ref Doc, n: int): int
{
	while(d.nodes[n].parent != 0)
		n = d.nodes[n].parent;
	return n;
}

# attribute a of n, or what its component says of it (ElementInternals)
said(d: ref Doc, n: int, a: string): string
{
	if(d.hasattr(n, a))
		return d.attr(n, a);
	return d.attr(n, "\u0000" + a);
}

byid(d: ref Doc, id: string, like: int): int
{
	root := top(d, like);
	for(n := 1; n < d.n; n++) {
		if(d.nodes[n].kind != Dom->Element || d.attr(n, "id") != id)
			continue;
		for(r := n; d.nodes[r].parent != 0; r = d.nodes[r].parent)
			;
		if(r == root)
			return n;
	}
	return 0;
}

# the element that naming n names: its shadow root may say one in it
# (the WICG's reference target)
target(d: ref Doc, n: int): int
{
	for(k := 0; n != 0 && k < 100; k++) {
		root := 0;
		for(l := d.shadows; l != nil; l = tl l)
			if((hd l).t0 == n)
				root = (hd l).t1;
		if(root == 0 || !d.hasattr(root, "\u0000reftarget"))
			break;
		id := d.attr(root, "\u0000reftarget");
		if(id == "")
			return 0;
		n = byid(d, id, root);
	}
	return n;
}

labelable(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	return nd.ns == Dom->HTML && among(nd.name, " button input meter output progress select textarea ") &&
		!(nd.name == "input" && lower(d.attr(n, "type")) == "hidden");
}

# the text n is to be said as.  inside: it is part of another's name;
# refd: it was named by aria-labelledby, so may not be shown
alternative(nm: ref Naming, n, inside, refd, depth: int): string
{
	d := nm.d;
	if(depth > 200)
		return "";
	for(l := nm.seen; l != nil; l = tl l)
		if(hd l == n)
			return "";
	nm.seen = n :: nm.seen;
	if(!refd) {
		if(lower(d.attr(n, "aria-hidden")) == "true" || (st := styled(nm.cs, n)) == nil || st.display == Style->Dnone)
			return "";
		if(st.visibility != Style->Vvisible) {	# (what is in it may show)
			r := "";
			for(c := d.nodes[n].first; inside && c != 0; c = d.nodes[c].next)
				if(d.nodes[c].kind == Dom->Element)
					r += piece(nm, c, 0, depth);
			return r;
		}
	}
	els := d.hasattr(n, "\u0000els aria-labelledby");	# (elements a script gave: lib/js/popover.js)
	ids := said(d, n, "aria-labelledby");
	if(els)
		ids = d.attr(n, "\u0000els aria-labelledby");
	if(!refd && ids != "") {
		r := "";
		for((nil, il) := sys->tokenize(ids, " \t\r\n\f"); il != nil; il = tl il) {
			t := 0;
			if(!els)
				t = target(d, byid(d, hd il, n));
			else if((t = int hd il) <= 0 || t >= d.n || top(d, t) != top(d, n))
				t = 0;
			else
				t = target(d, t);
			if(t != 0) {
				was := nm.seen;
				if(t == n)
					nm.seen = tl nm.seen;
				r += " " + alternative(nm, t, 1, 1, depth + 1);
				if(!inside)	# (what was said of it for a part is not said again)
					nm.seen = was;
			}
		}
		if(squash(r) != "")
			return r;
	}
	r := roleof(d, n);
	nd := d.nodes[n];
	if(inside) {	# a control in what names another is said as what it holds
		case r {
		"textbox" or "searchbox" =>
			if(ishtml(d, n, "input")) {
				if(lower(d.attr(n, "type")) == "password")
					return "";
				return d.attr(n, "value");
			}
			return d.textof(n);
		"combobox" or "listbox" =>
			if(ishtml(d, n, "select"))
				return chosen(d, n);
			if(ishtml(d, n, "input"))
				return d.attr(n, "value");
			if((v := picked(d, n)) != "" || r == "listbox")
				return v;
			return d.textof(n);
		"slider" or "spinbutton" or "progressbar" or "meter" or "scrollbar" =>
			for(al := "aria-valuetext" :: "aria-valuenow" :: "value" :: nil; al != nil; al = tl al)
				if((v := d.attr(n, hd al)) != "")
					return v;
		}
	}
	if(ishtml(d, n, "slot"))	# (it is what is in it, whatever it is called)
		return content(nm, n, refd, depth);
	if(squash(v := said(d, n, "aria-label")) != "")
		return v;
	if((v = native(nm, n, depth)) != "")
		return v;
	if(ishtml(d, n, "img") && d.hasattr(n, "alt"))
		return "";	# (it says that it says nothing)
	if(inside || among(r, CONTENTNAMED)) {
		if(!(nd.ns == Dom->SVG && nd.name == "svg") && squash(v = content(nm, n, refd, depth)) != "")
			return v;
	}
	blank := inside && v != "";	# (white space alone: it still parts words)
	if(squash(v = d.attr(n, "title")) != "")
		return v;
	if(blank)
		return " ";
	if(among(r, " textbox searchbox combobox spinbutton ") && (v = d.attr(n, "placeholder")) != "")
		return v;
	return "";
}

# the options said to be selected in a list a page made
picked(d: ref Doc, n: int): string
{
	r := "";
	for(c := d.nodes[n].first; c != 0; c = d.nodes[c].next)
		if(d.nodes[c].kind == Dom->Element)
			if(lower(d.attr(c, "aria-selected")) == "true")
				r += " " + d.textof(c);
			else
				r += picked(d, c);
	return r;
}

chosen(d: ref Doc, sel: int): string
{
	first := 0;
	r := "";
	for(n := sel + 1; n < d.n; n++) {
		if(!ishtml(d, n, "option"))
			continue;
		for(p := d.nodes[n].parent; p != 0 && p != sel; p = d.nodes[p].parent)
			;
		if(p == 0)
			continue;
		if(first == 0)
			first = n;
		if(d.hasattr(n, "selected"))
			r += " " + d.textof(n);
	}
	if(r == "" && first != 0 && !d.hasattr(sel, "multiple"))
		r = d.textof(first);
	return r;
}

# the child element of n of that name, or 0
child(d: ref Doc, n: int, name: string): int
{
	for(c := d.nodes[n].first; c != 0; c = d.nodes[c].next)
		if(d.nodes[c].kind == Dom->Element && d.nodes[c].name == name)
			return c;
	return 0;
}

# what the language itself names n by
native(nm: ref Naming, n, depth: int): string
{
	d := nm.d;
	nd := d.nodes[n];
	if(nd.ns == Dom->SVG) {
		if((c := child(d, n, "title")) != 0)
			return d.textof(c);
		return "";
	}
	if(nd.ns != Dom->HTML)
		return "";
	if(labelable(d, n)) {
		r := "";
		id := d.attr(n, "id");
		refs := 0;	# some host is named for what is in it
		for(sl := d.shadows; sl != nil && !refs; sl = tl sl)
			refs = d.hasattr((hd sl).t1, "\u0000reftarget");
		for(l := 1; l < d.n; l++) {
			if(!ishtml(d, l, "label"))
				continue;
			f := d.attr(l, "for");
			mine := f != "" && f == id && byid(d, id, l) == n;
			if(refs && f != "")
				mine = target(d, byid(d, f, l)) == n;
			if(!d.hasattr(l, "for"))
				mine = firstcontrol(d, l) == n;
			if(mine)
				r += " " + alternative(nm, l, 1, 1, depth + 1);
		}
		if(squash(r) != "")
			return r;
	}
	c := 0;
	case nd.name {
	"input" =>
		case lower(d.attr(n, "type")) {
		"button" =>	return d.attr(n, "value");
		"submit" =>
			if(d.hasattr(n, "value"))
				return d.attr(n, "value");
			return "Submit";
		"reset" =>
			if(d.hasattr(n, "value"))
				return d.attr(n, "value");
			return "Reset";
		"image" =>
			if((v := d.attr(n, "alt")) != "" || (v = d.attr(n, "title")) != "")
				return v;
			return "Submit Query";
		}
	"img" or "area" =>	return d.attr(n, "alt");
	"fieldset" =>	c = child(d, n, "legend");
	"table" =>	c = child(d, n, "caption");
	"figure" =>	c = child(d, n, "figcaption");
	"optgroup" =>	return d.attr(n, "label");
	"option" =>	return d.attr(n, "label");
	}
	if(c != 0)
		return alternative(nm, c, 1, 0, depth + 1);
	return "";
}

firstcontrol(d: ref Doc, l: int): int
{
	n := l;
	for(;;) {
		if(d.nodes[n].first != 0)
			n = d.nodes[n].first;
		else {
			while(n != l && d.nodes[n].next == 0)
				n = d.nodes[n].parent;
			if(n == l)
				return 0;
			n = d.nodes[n].next;
		}
		if(d.nodes[n].kind == Dom->Element && labelable(d, n))
			return n;
	}
}

content(nm: ref Naming, n, refd, depth: int): string
{
	d := nm.d;
	if(d.nodes[n].kind == Dom->Element && d.nodes[n].ns == Dom->HTML && among(d.nodes[n].name, " script style template "))
		return "";
	r := "";
	first := d.nodes[n].first;
	for(l := d.shadows; l != nil; l = tl l)
		if((hd l).t0 == n)
			first = d.nodes[(hd l).t1].first;
	if(ishtml(d, n, "slot"))
		return slotted(nm, n, depth);
	r += generated(nm, n, 0);
	for(c := first; c != 0; c = d.nodes[c].next)
		if(ownerof(nm.owned, c) == 0)
			r += piece(nm, c, refd, depth);
	o: list of int;
	for(ol := nm.owned; ol != nil; ol = tl ol)
		if((hd ol).t1 == n)
			o = (hd ol).t0 :: o;
	for(; o != nil; o = tl o)
		r += " " + piece(nm, hd o, refd, depth) + " ";
	return r + generated(nm, n, 1);
}

# what n's ::before (0) or ::after (1) is said as
generated(nm: ref Naming, n, k: int): string
{
	cs := nm.cs;
	if(cs == nil || 2*n + k >= len cs.said || (s := cs.said[2*n + k]) == nil || n >= len cs.before)
		return "";
	st := cs.before[n];
	if(k)
		st = cs.after[n];
	if(st == nil || st.content == nil || st.display == Style->Dnone || st.visibility != Style->Vvisible)
		return "";
	if(as != nil)
		s = as(nm.d, st, n, s);
	apart := 0;	# (said otherwise than it is drawn: no part of the word beside it)
	for(i := 0; i < len st.content; i++)
		if(st.content[i].kind == Css->Kdelim && st.content[i].s == "/")
			apart = 1;
	if(apart || st.display != Style->Dinline && st.display != Style->Dcontents)
		return " " + s + " ";
	return s;
}

piece(nm: ref Naming, c, refd, depth: int): string
{
	d := nm.d;
	case d.nodes[c].kind {
	Dom->Text =>
		if(as != nil && (st := styled(nm.cs, d.nodes[c].parent)) != nil && (st.transform & ~Style->TTkana) != 0)	# (small kana made large are other words)
			return as(d, st, d.nodes[c].parent, d.nodes[c].text);
		return d.nodes[c].text;
	Dom->Element =>
		# (what a hidden element that is referred to holds is said, but not what is hidden in one that shows)
		how := refd && ((st := styled(nm.cs, d.nodes[c].parent)) == nil || st.display == Style->Dnone || st.visibility != Style->Vvisible);
		if(ishtml(d, c, "br"))
			return " ";
		t := alternative(nm, c, 1, how, depth + 1);
		if((st = styled(nm.cs, c)) != nil && st.display != Style->Dinline && st.display != Style->Dcontents)
			t = " " + t + " ";
		return t;
	}
	return "";
}

# what the host of slot n's tree has for it, or what it holds itself
slotted(nm: ref Naming, n, depth: int): string
{
	d := nm.d;
	root := n;
	while(d.nodes[root].parent != 0)
		root = d.nodes[root].parent;
	r := "";
	any := 0;
	want := d.attr(n, "name");
	if(d.hasattr(root, "\u0000manual")) {	# (slot.assign()'s)
		(nil, gl) := sys->tokenize(d.attr(n, "\u0000assigned"), " ");
		for(; gl != nil; gl = tl gl)
			if((g := int hd gl) > 0 && g < d.n) {
				any = 1;
				r += piece(nm, g, 0, depth);
			}
	}
	for(l := d.shadows; l != nil && !any; l = tl l)
		if((hd l).t1 == root)
			for(c := d.nodes[(hd l).t0].first; c != 0; c = d.nodes[c].next)
				if(d.nodes[c].kind == Dom->Element && d.attr(c, "slot") == want || d.nodes[c].kind == Dom->Text && want == "") {
					any = 1;
					r += piece(nm, c, 0, depth);
				}
	if(!any)
		for(c = d.nodes[n].first; c != 0; c = d.nodes[c].next)
			r += piece(nm, c, 0, depth);
	return r;
}
