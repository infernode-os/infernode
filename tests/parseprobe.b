implement Parseprobe;

#
# What tools/cmdfuzz's parsers.py asks of the libraries that read what
# others wrote: the text on standard input is given to one of them and what
# it made of it is printed, a line to a thing, for a model to compare.
# Not a test: it says nothing of right or wrong, but of what the library
# itself can check (what it writes, it reads back as the same).
#
#	parseprobe json|xml|xmlpre|csv|sexprs|url|abs|mail|addrs|rfc822 < in
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "json.m";
	json: JSON;
	JValue: import json;

include "xml.m";
	xml: Xml;
	Parser, Item, Attributes: import xml;

include "csv.m";
	csv: CSV;

include "sexprs.m";
	sexprs: Sexprs;
	Sexp: import sexprs;

include "url.m";
	url: Url;
	ParsedUrl: import url;

include "imap.m";

include "mailparse.m";
	mailparse: Mailparse;

include "rfc822.m";
	rfc822: RFC822;
	Rfclex, Content: import rfc822;

Parseprobe: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

out: ref Iobuf;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	if(args == nil || tl args == nil)
		raise "fail:usage";
	out = bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	in := readall();
	case hd tl args {
	"json" =>	dojson(in);
	"xml" =>	doxml(in, nil);
	"xmlpre" =>	doxml(in, "pre");
	"csv" =>	docsv(in);
	"sexprs" =>	dosexprs(in);
	"url" =>	dourl(string in);
	"abs" =>	doabs(string in);
	"mail" =>	domail(string in);
	"addrs" =>	doaddrs(string in);
	"rfc822" =>	dorfc822(in);
	* =>	raise "fail:usage";
	}
	out.flush();
}

readall(): array of byte
{
	a := array[8192] of byte;
	n := 0;
	while((m := sys->read(sys->fildes(0), a[n:], len a - n)) > 0){
		n += m;
		if(n == len a){
			b := array[2*n] of byte;
			b[0:] = a;
			a = b;
		}
	}
	return a[0:n];
}


# a string as one word: letters and digits as they are, the rest \hex;
esc(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z')
			r[len r] = c;
		else
			r += sys->sprint("\\%x;", c);
	}
	return r;
}

p(s: string)
{
	out.puts(s + "\n");
}

#
# json
#
dojson(in: array of byte)
{
	json = load JSON JSON->PATH;
	json->init(bufio);
	fd := bufio->aopen(in);
	for(;;){
		(v, e) := json->readjson(fd);
		if(e != nil){
			p("error " + esc(e));
			return;
		}
		if(v == nil)
			break;
		jdump(v);
		again(v, v.text(), "text");
		fds := array[2] of ref Sys->FD;
		sys->pipe(fds);
		c := chan of array of byte;
		spawn drain(fds[1], c);
		w := bufio->fopen(fds[0], Bufio->OWRITE);
		fds[0] = fds[1] = nil;
		r := json->writejson(w, v);
		w.close();
		w = nil;
		b := <-c;
		if(r < 0){
			if(!inf(v))
				p("cannot write");
		}
		else
			again(v, string b, "write");
	}
	p("end");
}

drain(fd: ref Sys->FD, c: chan of array of byte)
{
	a := array[0] of byte;
	b := array[8192] of byte;
	while((n := sys->read(fd, b, len b)) > 0){
		na := array[len a + n] of byte;
		na[0:] = a;
		na[len a:] = b[0:n];
		a = na;
	}
	c <-= a;
}

again(v: ref JValue, s: string, how: string)
{
	(v2, e) := json->readjson(bufio->sopen(s));
	if(e != nil)
		p(how + " not read back: " + esc(e));
	else if(!v.eq(v2) && !inf(v))
		p(how + " read back as another: " + esc(s));
}

# a number too large is an infinity, which JSON cannot write
inf(v: ref JValue): int
{
	pick r := v {
	Real =>
		return r.value > 1.7e308 || r.value < -1.7e308;
	Array =>
		for(i := 0; i < len r.a; i++)
			if(inf(r.a[i]))
				return 1;
	Object =>
		for(l := r.mem; l != nil; l = tl l)
			if(inf((hd l).t1))
				return 1;
	}
	return 0;
}

jdump(v: ref JValue)
{
	pick r := v {
	Object =>
		p("{");
		for(l := r.mem; l != nil; l = tl l){
			p("k " + esc((hd l).t0));
			jdump((hd l).t1);
		}
		p("}");
	Array =>
		p("[");
		for(i := 0; i < len r.a; i++)
			jdump(r.a[i]);
		p("]");
	String =>	p("s " + esc(r.s));
	Int =>	p("i " + string r.value);
	Real =>	p(sys->sprint("r %.17g", r.value));
	True =>	p("true");
	False =>	p("false");
	Null =>	p("null");
	}
}

#
# xml
#
doxml(in: array of byte, pre: string)
{
	xml = load Xml Xml->PATH;
	if((e := xml->init()) != nil)
		raise "fail:" + e;
	(x, err) := xml->fopen(bufio->aopen(in), "in", nil, pre);
	if(x == nil){
		p("error " + esc(err));
		return;
	}
	d := 0;
	for(n := 0; n < 1000000; n++){
		it := x.next();
		if(it == nil){
			if(d == 0){
				p("end");
				return;
			}
			p(">");
			x.up();
			d--;
			continue;
		}
		pick i := it {
		Tag =>
			p("< " + esc(i.name));
			attrs(i.attrs);
			x.down();
			d++;
		Text =>
			p(sys->sprint("t %d %d %s", i.ws1, i.ws2, esc(i.ch)));
		Process =>
			p("? " + esc(i.target) + " " + esc(i.data));
		Doctype =>
			s := "! " + esc(i.name) + " " + string i.public;
			for(l := i.params; l != nil; l = tl l)
				s += " " + esc(hd l);
			p(s);
		Stylesheet =>
			p("stylesheet");
			attrs(i.attrs);
		Error =>
			p("error " + esc(i.msg));
			return;
		}
	}
	p("no end");
}

attrs(a: Attributes)
{
	for(l := a.all(); l != nil; l = tl l)
		p("a " + esc((hd l).name) + " " + esc((hd l).value));
}

#
# csv
#
docsv(in: array of byte)
{
	csv = load CSV CSV->PATH;
	csv->init(bufio);
	fd := bufio->aopen(in);
	while((l := csv->getline(fd)) != nil){
		s := "l";
		w := "";
		for(f := l; f != nil; f = tl f){
			s += " =" + esc(hd f);
			if(f != l)
				w += ",";
			w += csv->quote(hd f);
		}
		p(s);
		m := csv->getline(bufio->sopen(w + "\n"));
		for(f = l; f != nil && m != nil && hd f == hd m; f = tl f)
			m = tl m;
		if(f != nil || m != nil)
			p("quoted, read back as another: " + esc(w));
	}
}

#
# sexprs: each expression of the input
#
dosexprs(in: array of byte)
{
	sexprs = load Sexprs Sexprs->PATH;
	sexprs->init();
	s := string in;
	(nil, nil, nil) = Sexp.parse(s);	# the text form, for its own sake
	while(len in > 0){
		(e, rest, err) := Sexp.unpack(in);
		if(err != nil){
			p("error " + esc(err));
			return;
		}
		if(e == nil)
			break;
		sdump(e);
		b := e.pack();
		(e1, nil, err1) := Sexp.unpack(b);
		if(err1 != nil || !e.eq(e1))
			p("packed, read back as another " + esc(err1));
		t := e.text();
		(e2, r2, err2) := Sexp.parse(t);
		if(err2 != nil || !e.eq(e2) || r2 != nil)
			p("text, read back as another " + esc(err2) + " " + esc(t));
		(e3, nil, err3) := Sexp.parse(e.b64text());
		if(err3 != nil || !e.eq(e3))
			p("b64text, read back as another " + esc(err3));
		if(!e.eq(e.copy()))
			p("the copy is another");
		if(len rest >= len in){
			p("no progress");
			return;
		}
		in = rest;
	}
	p("end");
}

hex(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2x", int a[i]);
	return s;
}

sdump(e: ref Sexp)
{
	pick r := e {
	List =>
		p("(");
		for(l := r.l; l != nil; l = tl l)
			sdump(hd l);
		p(")");
	String =>
		p("s " + hex(array of byte r.hint) + "/" + hex(e.asdata()));
	Binary =>
		p("s " + hex(array of byte r.hint) + "/" + hex(r.data));
	}
}

#
# url: each line; abs: a base and references
#
udump(u: ref ParsedUrl): string
{
	return sys->sprint("%s u=%s p=%s h=%s o=%s s=%s f=%s q=%s x=%s", url->schemes[u.scheme], esc(u.user), esc(u.passwd),
		esc(u.host), esc(u.port), esc(u.pstart), esc(u.path), esc(u.query), esc(u.frag));
}

lines(s: string): list of string
{
	l: list of string;
	j := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == '\n'){
			if(i > j)
				l = s[j:i] :: l;
			j = i+1;
		}
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

written(u: ref ParsedUrl)
{
	s := u.tostring();
	if(s != nil && s[len s - 1] == ':' && u.pstart == nil)
		return;		# a scheme and nothing else is taken for a path
	v := url->makeurl(s);
	if(v == nil)
		p("written " + esc(s) + " refused");
	else if(udump(u) != udump(v))
		p("written " + esc(s) + " read back as " + udump(v));
}

dourl(s: string)
{
	url = load Url Url->PATH;
	url->init();
	for(l := lines(s); l != nil; l = tl l){
		u := url->makeurl(hd l);
		if(u == nil){
			p("none");
			continue;
		}
		p(udump(u));
		written(u);
	}
}

doabs(s: string)
{
	url = load Url Url->PATH;
	url->init();
	l := lines(s);
	if(l == nil)
		return;
	b := url->makeurl(hd l);
	if(b == nil){
		p("none");
		return;
	}
	for(l = tl l; l != nil; l = tl l){
		u := url->makeurl(hd l);
		if(u == nil){
			p("none");
			continue;
		}
		u.makeabsolute(b);
		p("abs " + esc(u.tostring()));
		written(u);
	}
}

#
# mail
#
domail(s: string)
{
	mailparse = load Mailparse Mailparse->PATH;
	mailparse->init();
	p("body " + esc(mailparse->splitbody(s)));
	fl := "Subject:" :: "From:" :: "Bcc:" :: "To:" :: nil;
	for(; fl != nil; fl = tl fl){
		f := hd fl;
		p(sys->sprint("%s %d =%s =%s", esc(f), mailparse->hasheaderfield(s, f), esc(mailparse->extractheader(s, f)), esc(mailparse->headerall(s, f))));
	}
	d := mailparse->dropheader(s, "Bcc:");
	p("drop " + esc(d));
	if(mailparse->hasheaderfield(d, "Bcc:"))
		p("still there");
	mailparse->bodyhasblankline(s);
	mailparse->parseflagswrite(s);
}

doaddrs(s: string)
{
	mailparse = load Mailparse Mailparse->PATH;
	mailparse->init();
	for(l := mailparse->parseaddrlist(s); l != nil; l = tl l)
		p("=" + esc(hd l));
}

dorfc822(in: array of byte)
{
	rfc822 = load RFC822 RFC822->PATH;
	rfc822->init(bufio);
	h := rfc822->readheaders(bufio->aopen(in), 65536);
	for(i := 0; i < len h; i++){
		(n, v) := h[i];
		p("h " + esc(n) + " " + esc(string v));
		rfc822->parseparams(Rfclex.mk(v));
		rfc822->mimefields(Rfclex.mk(v));
		for(l := rfc822->parsecontent(Rfclex.mk(v), 1, nil); l != nil; l = tl l)
			(hd l).text();
		Rfclex.mk(v).line();
		rfc822->date2sec(string v);
	}
	rfc822->dataclass(in);
}
