implement Sendmail;

include "sys.m";
   	sys: Sys;
include "draw.m";
include "bufio.m";
include "daytime.m";
	daytime: Daytime;
	Tm: import daytime;
include "smtp.m";
include "env.m";
include "arg.m";
	arg: Arg;

include "factotum.m";
sprint, fprint : import sys;

DEBUG : con 0;
STRMAX : con 512;
username : string;
password : string;
aflag: int;		# do authentication

Sendmail : module
{
	PATH : con "/dis/sendmail.dis";

	# argv is list of persons to send mail to (or nil if To: lines present in message)
	# mail is read from standard input
	# scans mail for headers (From: , To: , Cc: , Subject: , Re: ) where case is not sensitive
	init: fn(ctxt : ref Draw->Context, argv : list of string);
};

init(nil : ref Draw->Context, args : list of string) {
	from : string;
	tos, cc : list of string = nil;
	hasfrom := 0;
	hasdate := 0;

  	sys = load Sys Sys->PATH;
	smtp := load Smtp Smtp->PATH;
  	if (smtp == nil)
    		error(sprint("cannot load %s", Smtp->PATH));
	daytime = load Daytime Daytime->PATH;
	if (daytime == nil)
		error(sprint("cannot load %s", Daytime->PATH));
	arg = load Arg Arg->PATH;
	
	arg->init(args);
	while((c := arg->opt()) != 0)
	case c {
		'a' => aflag = 1;
	}
	args = arg->argv();
	(hdrs, msgl) := readin();
	for (hl := hdrs; hl != nil; hl = tl hl) {
		(name, val) := header(hd hl);
		case name {
		"from" =>
			hasfrom = 1;
			if (from == nil && (al := addrs(val)) != nil)
				from = hd al;
		"to" =>
			tos = append(tos, addrs(val));
		"cc" =>
			cc = append(cc, addrs(val));
		"date" =>
			hasdate = 1;
		"bcc" =>
			# it would be sent to every recipient, and not to these
			error("Bcc: is not supported: nothing sent");
		}
	}
	if (tos != nil && args != nil)
		error("recipients specified on To: line and as args - aborted");
	if (from == nil)
		from = readfile("/dev/user");
	from = adddom(from);
	if (tos == nil)
		tos = args;

	if(aflag) {
		factotum := load Factotum Factotum->PATH;
		if(factotum != nil){
			factotum->init();
			(username, password) = factotum->getuserpasswd("proto=pass service=smtp");
		}
		# not sent in clear, with no password, instead
		if(username == nil)
			error("no smtp key in factotum: nothing sent");
	}
	if(username == nil)
		(ok, err) := smtp->open(nil);
	else
		(ok, err) = smtp->authopen(username, password, nil, Smtp->IMPLICIT_TLS);
  	if (ok < 0) {
		smtp->close();
    		error(sprint("smtp open failed: %s", err));
	}
	msgl = append(hdrs, "\n" :: msgl);
	if(!hasfrom)
		msgl = "From: " + from + "\n" :: msgl;
	if(!hasdate)
		msgl = "Date: " + datetxt() + "\n" :: msgl;
	dump(from, tos, cc, msgl);
	(ok, err) = smtp->sendmail(from, tos, cc, msgl);
	if (ok < 0) {
		smtp->close();
		error(sprint("send failed : %s", err));
	}
	smtp->close();
}

# The message's header, a field to a string with its continuation lines,
# and its text.  The header ends at an empty line, which is not kept, or
# at a line that is no field.
readin() : (list of string, list of string)
{
	m : string;
	ls, hdrs : list of string;
	nc : int;

	bufio := load Bufio Bufio->PATH;
	Iobuf : import bufio;
	b := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	s := b.gets('\n');
	if (len s >= 5 && s[0:5] == "From ")
		s = b.gets('\n');	# a mail box's line, not the message's
	for (; s != nil && s != "\n" && s != "\r\n"; s = b.gets('\n')) {
		if (s[len s - 1] != '\n')
			s += "\n";
		if ((s[0] == ' ' || s[0] == '\t') && hdrs != nil)
			hdrs = hd hdrs + s :: tl hdrs;
		else if (header(s).t0 != nil)
			hdrs = s :: hdrs;
		else
			break;
	}
	if (s == "\n" || s == "\r\n")
		s = nil;
	ls = nil;
	m = s;
	nc = len s;
	while ((s = b.gets('\n')) != nil) {
		if (nc > STRMAX) {
			ls = m :: ls;
			m = nil;
			nc = 0;
		}
		m += s;
		nc += len s;
	}
	if (b.flush() == Bufio->ERROR)
		error(sprint("read error, nothing sent: %r"));
	b.close();
	if (m != nil)
		ls = m :: ls;
	return (rev(hdrs), rev(ls));
}

# a header field's name, in small letters, and what it says; or no name
header(s : string) : (string, string)
{
	name := "";
	for (i := 0; i < len s && s[i] > ' ' && s[i] < 16r7f && s[i] != ':'; i++) {
		c := s[i];
		if (c >= 'A' && c <= 'Z')
			c += 'a'-'A';
		name[i] = c;
	}
	while (i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	if (name == "" || i >= len s || s[i] != ':')
		return (nil, nil);
	return (name, s[i+1:]);
}

# The addresses of a field: names, with commas or blanks between them, or
# Name <address>, with a comma after each.  A comma in quotes or in a
# (comment) is not one between addresses.
addrs(s : string) : list of string
{
	l : list of string;
	item, angle : string;
	depth := quote := inangle := 0;

	s += ",";
	for (i := 0; i < len s; i++) {
		c := s[i];
		if (i == len s - 1 && (quote || depth > 0 || inangle))
			error("a list of addresses ends inside one: nothing sent");
		if (c == '\\' && (quote || depth > 0))
			i++;
		else if (c == '"' && depth == 0)
			quote = !quote;
		else if (quote)
			;
		else if (c == '(')
			depth++;
		else if (c == ')' && depth > 0)
			depth--;
		else if (depth > 0)
			;
		else if (c == '<')
			(inangle, angle) = (1, "");
		else if (c == '>')
			inangle = 0;
		else if (inangle) {
			if (c > ' ')
				angle[len angle] = c;
		} else if (c == ',') {
			if (angle != nil)
				l = angle :: l;
			else {
				(nil, w) := sys->tokenize(item, " \t\r\n");
				for (; w != nil; w = tl w)
					l = hd w :: l;
			}
			item = angle = nil;
		} else
			item[len item] = c;
	}
	return rev(l);
}

append(l1, l2 : list of string) : list of string
{
	for (l1 = rev(l1); l1 != nil; l1 = tl l1)
		l2 = hd l1 :: l2;
	return l2;
}

adddom(s : string) : string
{
	if (s == nil)
		return nil;
	for (i := 0; i < len s; i++)
		if (s[i] == '@')
			return s;
	# better to get it from environment if possible
	env := load Env Env->PATH;
	if (env != nil && (dom := env->getenv("DOMAIN")) != nil) {
		ldom := len dom;
		if (dom[ldom - 1] == '\n')
			dom = dom[0:ldom - 1];
		return s + "@" + dom;
	}
	d := readfile("/usr/" + s + "/mail/domain");
	if (d != nil) {
		ld := len d;
		if (d[ld - 1] == '\n')
			d = d[0:ld - 1];
		return s + "@" + d;
	}
	return s;
}
	
readfile(f : string) : string
{
  	fd := sys->open(f, sys->OREAD);
  	if(fd == nil)
    		return nil;
  	buf := array[128] of byte;
  	n := sys->read(fd, buf, len buf);
  	if(n < 0)
    		return nil;
  	return string buf[0:n];	
}

rev(l1 : list of string) : list of string
{
	l2 : list of string = nil;

	for ( ; l1 != nil; l1 = tl l1)
		l2 = hd l1 :: l2;
	return l2;
}

lprint(fd : ref Sys->FD, ls : list of string)
{
	for ( ; ls != nil; ls = tl ls)
		fprint(fd, "%s ", hd ls);
	fprint(fd, "\n");
}

cfd : ref Sys->FD;

opencons()
{
	if (cfd == nil)
		cfd = sys->open("/dev/cons", Sys->OWRITE);
}

dump(from : string, tos : list of string, cc : list of string, msgl : list of string)
{
	if (DEBUG) {
		opencons();
		fprint(cfd, "from\n");
		fprint(cfd, "%s\n", from);
		fprint(cfd, "to\n");
		lprint(cfd, tos);
		fprint(cfd, "cc\n");
		lprint(cfd, cc);
		fprint(cfd, "message\n");
		for ( ; msgl != nil; msgl = tl msgl) {
			fprint(cfd, "%s", hd msgl);
			fprint(cfd, "xxxx\n");
		}
	}
}

error(s : string)
{
	if (DEBUG) {
		opencons();
		fprint(cfd, "sendmail: %s\n", s);
	}
	fprint(sys->fildes(2), "sendmail: %s\n", s);
	raise "fail:error";
}

wkday := array[] of {
	"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"
};

month := array[] of {
	"Jan", "Feb", "Mar", "Apr", "May", "Jun",
	"Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
};

datetxt(): string
{
	now := daytime->now();
	t := daytime->local(now);
	year := 1900+t.year;

	return sys->sprint("%s, %d %s %d %.2d:%.2d:%.2d %s",
		wkday[t.wday],
		t.mday,
		month[t.mon],
		year,
		t.hour,
		t.min,
		t.sec,
		t.zone);
}
