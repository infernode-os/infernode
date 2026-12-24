implement ToolLib;

#
# toollib - what the agent's tools and services share (toollib.m)
#

include "sys.m";
	sys: Sys;

include "toollib.m";

init()
{
	sys = load Sys Sys->PATH;
}

strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

stripcr(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

splitfirst(s: string): (string, string)
{
	s = strip(s);
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], strip(s[i:]));
	}
	return (s, "");
}

# Split on first character
spliton(s: string, c: int): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == c)
			return (s[0:i], s[i+1:]);
	}
	return (s, "");
}

findstr(s, sub: string): int
{
	if(len sub > len s)
		return -1;
	for(i := 0; i <= len s - len sub; i++) {
		match := 1;
		for(j := 0; j < len sub; j++) {
			if(s[i+j] != sub[j]) {
				match = 0;
				break;
			}
		}
		if(match)
			return i;
	}
	return -1;
}

# Strip surrounding quotes
stripquotes(s: string): string
{
	if(len s < 2)
		return s;
	if((s[0] == '"' && s[len s - 1] == '"') ||
	   (s[0] == '\'' && s[len s - 1] == '\''))
		return s[1:len s - 1];
	return s;
}

# Process escape sequences
unescape(s: string): string
{
	result := "";
	i := 0;
	while(i < len s) {
		if(s[i] == '\\' && i + 1 < len s) {
			case s[i+1] {
			'n' =>
				result[len result] = '\n';
			't' =>
				result[len result] = '\t';
			'r' =>
				result[len result] = '\r';
			'\\' =>
				result[len result] = '\\';
			'"' =>
				result[len result] = '"';
			'\'' =>
				result[len result] = '\'';
			* =>
				result[len result] = s[i+1];
			}
			i += 2;
		} else {
			result[len result] = s[i];
			i++;
		}
	}
	return result;
}

inlist(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# Text written into ctl attributes must stay inert display text. The ctl
# parser treats whitespace-delimited words ending in '=' as new attributes, so
# collapse controls and replace '=' before embedding model-supplied metadata.
safeattrtext(s: string): string
{
	out := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '=')
			out[len out] = ':';
		else if(c == '\n' || c == '\r' || c == '\t')
			out[len out] = ' ';
		else
			out[len out] = c;
	}
	return strip(out);
}

ctlfield(s: string): string
{
	out := "";
	lastspace := 1;
	for(i := 0; i < len s && len out < 120; i++) {
		c := s[i];
		if(c == '\n' || c == '\r' || c == '\t' || c < ' ') {
			if(!lastspace) {
				out[len out] = ' ';
				lastspace = 1;
			}
			continue;
		}
		out[len out] = c;
		lastspace = (c == ' ');
	}
	while(len out > 0 && out[len out - 1] == ' ')
		out = out[0:len out - 1];
	if(out == "")
		return "untitled";
	return out;
}

validaccount(s: string): int
{
	if(s == "" || s == "." || s == "..")
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.')
			continue;
		return 0;
	}
	return 1;
}

# Reject path forms whose lexical spelling can escape a namespace grant.
validatepath(path: string): string
{
	if(path == nil || len path == 0)
		return "empty path";
	if(path[0] != '/')
		return "path must be absolute";
	for(i := 0; i < len path; i++)
		if(path[i] == ' ' || path[i] == '\n' || path[i] == '\r' ||
		   path[i] == '\t' || path[i] == ',' || path[i] == '=')
			return "path contains control delimiter";
	start := 1;
	for(i = 1; i <= len path; i++) {
		if(i == len path || path[i] == '/') {
			comp := path[start:i];
			if(comp == "")
				return "empty path component";
			if(comp == "." || comp == "..")
				return "dot path component";
			start = i + 1;
		}
	}
	return nil;
}

# Permit the private workspace or the most-specific explicit rw grant.
checkreadonly(path: string): string
{
	perr := validatepath(path);
	if(perr != nil)
		return "error: invalid path: " + perr;

	tmp := "/tmp/veltro/scratch";
	if(len path >= len tmp && path[0:len tmp] == tmp &&
	   (len path == len tmp || path[len tmp] == '/'))
		return nil;

	(perm, err) := grantof(path);
	if(err != nil)
		return err;
	case perm {
	"rw" or "live" =>
		return nil;
	"ro" =>
		return sys->sprint("error: %s is read-only", path);
	}
	return sys->sprint("error: %s is not covered by an rw path grant", path);
}

# The permission of the narrowest grant that covers path ("" if none
# does): ro, rw (staged) or live, as /tool/paths has them.
grantof(path: string): (string, string)
{
	fd := sys->open("/tool/paths", Sys->OREAD);
	if(fd == nil)
		return (nil, "error: cannot verify writable path grants");
	buf := array[65536] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return (nil, "error: cannot read writable path grants");
	if(n == len buf)
		return (nil, "error: writable path grants exceed limit");
	raw := string buf[0:n];

	bestlen := -1;
	bestperm := "";
	i := 0;
	while(i < len raw) {
		j := i;
		while(j < len raw && raw[j] != '\n')
			j++;
		line := raw[i:j];
		i = j + 1;
		if(line == "")
			continue;

		sp := -1;
		for(k := len line - 1; k > 0; k--)
			if(line[k] == ' ') { sp = k; break; }
		if(sp < 0)
			continue;
		bpath := line[0:sp];
		perm := line[sp+1:];
		if((perm == "ro" || perm == "rw" || perm == "live") && len bpath > bestlen &&
		   len path >= len bpath && path[0:len bpath] == bpath &&
		   (len path == len bpath || path[len bpath] == '/')) {
			bestlen = len bpath;
			bestperm = perm;
		}
	}
	return (bestperm, nil);
}

# What a tool that has written path adds to its answer.  A call's writes
# go to the activity's overlay (nsconstruct's overlaywritepaths), but for
# its scratch, the services written directly and a folder given live: until the user applies
# them nobody else has them.  "wrote 3 bytes to /n/board/claims/3" was read
# as done, by agents on six machines, each with a claim no other could
# see (docs/AGENT-LAB.md).
stagednote(path: string): string
{
	if(underpath(path, "/tmp/veltro/scratch") || path == "/mnt/msg/draft" || path == "/mnt/msg/flag")
		return "";
	(ok, nil) := sys->stat("/tool/activity");
	if(ok < 0)
		return "";
	(perm, nil) := grantof(path);
	if(perm == "live")
		return "";
	return " (staged: nobody else sees it until the user applies it)";
}

underpath(path, dir: string): int
{
	return len path >= len dir && path[0:len dir] == dir &&
		(len path == len dir || path[len dir] == '/');
}

# Read entire file contents
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";

	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	return result;
}

readonce(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

# Read entire file contents
readtext(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return ("", sys->sprint("cannot open %s: %r", path));

	content := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[part:], len buf - part)) > 0) {
		whole := sys->utfbytes(buf, part + n);
		content += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}

	fd = nil;
	return (content, nil);
}

# Ensure directory exists (recursive)
ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;

	# Ensure parent
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			ensuredir(path[0:i]);
			break;
		}
	}

	sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
}

# Ensure directory exists (creates parents)
storedir(path: string): string
{
	# Check if exists
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return nil;

	# Create parent first
	parent := "";
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			parent = path[0:i];
			break;
		}
	}
	if(parent != "" && parent != "/") {
		err := storedir(parent);
		if(err != nil)
			return err;
	}

	# Create directory
	fd := sys->create(path, Sys->OREAD, 8r700 | Sys->DMDIR);
	if(fd == nil)
		return sys->sprint("cannot create %s: %r", path);
	fd = nil;
	return nil;
}

# /tool/store's key: whose state this call keeps (an activity's, or a
# session's of it: digits, or digits, a dot and digits).  "" if none.
toolstore(): string
{
	fd := sys->open("/tool/store", Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	k := string buf[0:n];
	while(len k > 0 && (k[len k - 1] == '\n' || k[len k - 1] == ' '))
		k = k[0:len k - 1];
	dot := -1;
	for(i := 0; i < len k; i++) {
		c := k[i];
		if(c == '.' && dot < 0 && i > 0)
			dot = i;
		else if(c < '0' || c > '9')
			return "";
	}
	if(k == "" || dot == len k - 1 || len k > 19)
		return "";
	return k;
}
