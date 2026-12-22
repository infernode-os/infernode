implement Mailparse;

#
# Pure parsers extracted from mail9p so they can be exercised
# independently of a running IMAP server. No I/O, no state.
#

include "sys.m";
	sys: Sys;

include "string.m";
	str: String;

include "imap.m";

include "mailparse.m";

init()
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(str == nil)
		str = load String String->PATH;
}

ensureloaded()
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	if(str == nil)
		str = load String String->PATH;
}

parseflagswrite(s: string): (int, int, int, string)
{
	ensureloaded();
	(nil, toks) := sys->tokenize(s, " \t\r\n");
	if(toks == nil)
		return (0, 0, 0, "no flags");

	# Decide replace-vs-diff by the first token's leading sign.
	first := hd toks;
	diffmode := len first > 0 && (first[0] == '+' || first[0] == '-');

	add := 0;
	remove := 0;
	replace := 0;
	for(; toks != nil; toks = tl toks) {
		t := hd toks;
		if(len t == 0)
			continue;
		signed := t[0] == '+' || t[0] == '-';
		if(diffmode != signed)
			return (0, 0, 0, "mix of signed and bare flags");
		bits := 0;
		flagname := t;
		if(signed)
			flagname = t[1:];
		case flagname {
		"\\Seen" or "Seen" =>
			bits = Imap->FSEEN;
		"\\Answered" or "Answered" =>
			bits = Imap->FANSWERED;
		"\\Flagged" or "Flagged" =>
			bits = Imap->FFLAGGED;
		"\\Deleted" or "Deleted" =>
			bits = Imap->FDELETED;
		"\\Draft" or "Draft" =>
			bits = Imap->FDRAFT;
		* =>
			return (0, 0, 0, "unknown flag: " + flagname);
		}
		if(signed) {
			if(t[0] == '+')
				add |= bits;
			else
				remove |= bits;
		} else {
			replace |= bits;
		}
	}
	if(diffmode)
		return (add, remove, -1, nil);
	return (0, 0, replace, nil);
}

splitbody(raw: string): string
{
	for(i := 0; i + 1 < len raw; i++) {
		if(raw[i] == '\n' && raw[i+1] == '\n')
			return raw[i+2:];
		if(i + 3 < len raw && raw[i] == '\r' && raw[i+1] == '\n' &&
		   raw[i+2] == '\r' && raw[i+3] == '\n')
			return raw[i+4:];
	}
	return "";
}

hasheaderfield(body, field: string): int
{
	ensureloaded();
	fl := str->tolower(field);
	for(start := 0; start < len body; ) {
		i := start;
		while(i < len body && body[i] != '\n')
			i++;
		line := body[start:i];
		if(len line > 0 && line[len line - 1] == '\r')
			line = line[0:len line - 1];
		if(line == "")
			return 0;	# header section ended
		if(len line >= len field && str->tolower(line[0:len field]) == fl)
			return 1;
		start = i + 1;
	}
	return 0;
}

bodyhasblankline(body: string): int
{
	for(i := 0; i + 1 < len body; i++) {
		if(body[i] == '\n' && body[i+1] == '\n')
			return 1;
		if(i + 3 < len body && body[i] == '\r' && body[i+1] == '\n' &&
		   body[i+2] == '\r' && body[i+3] == '\n')
			return 1;
	}
	return 0;
}

extractheader(body, field: string): string
{
	ensureloaded();
	fl := str->tolower(field);
	for(start := 0; start < len body; ) {
		i := start;
		while(i < len body && body[i] != '\n')
			i++;
		line := body[start:i];
		if(len line > 0 && line[len line - 1] == '\r')
			line = line[0:len line - 1];
		if(line == "")
			return "";	# end of headers
		if(len line >= len field && str->tolower(line[0:len field]) == fl) {
			v := line[len field:];
			j := 0;
			while(j < len v && (v[j] == ' ' || v[j] == '\t'))
				j++;
			return v[j:];
		}
		start = i + 1;
	}
	return "";
}

# The header lines of body, each with its continuation lines, as
# (start, end) offsets: end is past the line's newline.
headerlines(body: string): list of (int, int)
{
	out: list of (int, int);
	start := 0;
	while(start < len body) {
		i := start;
		while(i < len body && body[i] != '\n')
			i++;
		line := body[start:i];
		if(len line > 0 && line[len line - 1] == '\r')
			line = line[0:len line - 1];
		if(line == "")
			break;	# the header section has ended
		if(i < len body)
			i++;
		# continuation lines begin with a blank
		while(i < len body && (body[i] == ' ' || body[i] == '\t')) {
			while(i < len body && body[i] != '\n')
				i++;
			if(i < len body)
				i++;
		}
		out = (start, i) :: out;
		start = i;
	}
	rev: list of (int, int);
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

isfield(h, field: string): int
{
	return len h >= len field && str->tolower(h[0:len field]) == str->tolower(field);
}

headerall(body, field: string): string
{
	ensureloaded();
	all := "";
	for(l := headerlines(body); l != nil; l = tl l) {
		(s, e) := hd l;
		h := body[s:e];
		if(!isfield(h, field))
			continue;
		v := "";
		for(i := len field; i < len h; i++)
			if(h[i] != '\r' && h[i] != '\n')
				v[len v] = h[i];
		if(all != "")
			all += ", ";
		all += v;
	}
	return all;
}

dropheader(body, field: string): string
{
	ensureloaded();
	out := "";
	last := 0;
	for(l := headerlines(body); l != nil; l = tl l) {
		(s, e) := hd l;
		if(isfield(body[s:e], field)) {
			out += body[last:s];
			last = e;
		}
	}
	return out + body[last:];
}

# An address list is split at its commas, but not at one inside a
# quoted name ("Doe, John" <j@x>), angle brackets or a comment: split
# at every comma, a name with one was two recipients, neither the
# address.
parseaddrlist(s: string): list of string
{
	out: list of string;
	i := 0;
	while(i < len s) {
		a: string;
		(a, i) = oneaddr(s, i, ',');
		if(a != "")
			out = a :: out;
	}
	# Reverse
	rev: list of string;
	for(; out != nil; out = tl out)
		rev = hd out :: rev;
	return rev;
}

# The address that begins at s[i], up to sep, and where the next does.
# It is what is between < and >, or else all of it but the comments.  A <
# inside a comment or a quoted name is neither: Ann <a@x> (was <b@y>) went
# to b@y.
oneaddr(s: string, i, sep: int): (string, int)
{
	all := "";	# without its comments
	route := "";	# between < and >
	hasroute := 0;
	inq := 0;
	depth := 0;	# of ( )
	lt := -1;	# where < is in all
Scan:
	for(; i < len s; i++) {
		c := s[i];
		if(c == '\\' && (inq || depth > 0) && i + 1 < len s) {
			i++;
			if(depth == 0) {
				all[len all] = c;
				all[len all] = s[i];
			}
			continue;
		}
		if(inq) {
			if(c == '"')
				inq = 0;
			all[len all] = c;
			continue;
		}
		if(depth > 0) {
			if(c == '(')
				depth++;
			else if(c == ')')
				depth--;
			continue;
		}
		case c {
		'(' =>
			depth++;
			continue;
		'"' =>
			inq = 1;
		'<' =>
			lt = len all;
		'>' =>
			if(lt >= 0) {
				route = all[lt+1:];
				hasroute = 1;
				lt = -1;
			}
		* =>
			if(c == sep && lt < 0) {
				i++;
				break Scan;
			}
		}
		all[len all] = c;
	}
	if(hasroute)
		return (trim(route), i);
	return (trim(all), i);
}

smtpkeys(imaphost, smtphost: string, named: int): list of string
{
	keys: list of string;
	if(named || smtphost == imaphost)
		keys = "proto=pass service=imap dom=" + imaphost :: nil;
	return "proto=pass service=smtp dom=" + smtphost :: keys;
}

trimaddr(s: string): string
{
	(a, nil) := oneaddr(s, 0, -1);
	return a;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t'))
		j--;
	return s[i:j];
}

strtobig(s: string): big
{
	if(len s == 0)
		return big -1;
	v := big 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return big -1;
		v = v * big 10 + big (c - '0');
	}
	return v;
}
