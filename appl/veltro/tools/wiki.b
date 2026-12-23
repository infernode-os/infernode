implement ToolWiki;

#
# wiki - LLM wiki knowledge base tool for Veltro agent
#
# Provides ingest, query, lint, and status operations against
# the wiki9p file server ("wikia" = wiki agent, mounted at
# /mnt/wikia).  This is the Phase 1 tool wrapper; eventually
# Veltro will use the /mnt/wikia filesystem directly.
#
# Usage:
#   wiki ingest                   # Ingest all sources at /mnt/wikia/raw
#   wiki ingest <path>            # Ingest a specific file or directory
#   wiki query <question>         # Ask a question, get synthesized answer
#   wiki lint                     # Run wiki health check
#   wiki status                   # Show wiki state and stats
#   wiki log                      # Show operation history
#
# Source binding (done before ingest):
#   Veltro or the user binds data into /mnt/wikia/raw before calling ingest.
#   Sources can be host paths, databases, remote mounts, or other wikis.
#
# Dependencies:
#   /mnt/wikia   wiki9p must be mounted
#   /mnt/wiki  wikifs must be mounted (wiki9p talks to it)
#   /mnt/llm     LLM service must be available (wiki9p talks to it)
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "../tool.m";

ToolWiki: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

WIKIA_CTL:    con "/mnt/wikia/ctl";
WIKIA_QUERY:  con "/mnt/wikia/query";
WIKIA_STATUS: con "/mnt/wikia/status";
WIKIA_LOG:    con "/mnt/wikia/log";
WIKIA_DOC:    con "/mnt/wikia/doc";

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	str = load String String->PATH;
	if(str == nil)
		return "cannot load String";
	return nil;
}

name(): string
{
	return "wiki";
}

doc(): string
{
	return "Wiki - LLM-maintained knowledge base\n\n" +
		"Usage:\n" +
		"  wiki ingest              Ingest all sources bound at /mnt/wikia/raw\n" +
		"  wiki ingest <path>       Ingest a specific file or path\n" +
		"  wiki query <question>    Ask a question, get answer from wiki\n" +
		"  wiki lint                Run health check on wiki pages\n" +
		"  wiki status              Show current state and statistics\n" +
		"  wiki log                 Show operation history\n\n" +
		"Before ingesting, bind source data:\n" +
		"  bind /n/local/docs /mnt/wikia/raw\n\n" +
		"To browse and edit the wiki on the web, mount wikifs at wiki/ in a\n" +
		"site and serve it: svc/httpd/httpd -w /wiki site (httpd(8)).\n" +
		"Requires /mnt/wikia (run wiki9p), /mnt/wiki (run wikifs), /mnt/llm.\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"wiki\"," +
		"\"description\":\"LLM-maintained knowledge base. Requires /mnt/wikia (wiki9p), /mnt/wiki (wikifs), and /mnt/llm.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"One of: ingest, query, lint, status, log.\"}," +
				"\"args\":{\"type\":\"string\",\"description\":\"For ingest: optional path to a specific file. For query: the question text. Omit for lint/status/log.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();

	args = strip(args);
	if(args == "")
		return "error: usage: wiki <ingest|query|lint|status|log> [args]";

	# Parse command
	(nil, argv) := sys->tokenize(args, " \t");
	if(argv == nil)
		return "error: empty command";

	verb := hd argv;
	argv = tl argv;

	# Rejoin remaining args
	rest := "";
	for(; argv != nil; argv = tl argv) {
		if(rest != "")
			rest += " ";
		rest += hd argv;
	}

	case verb {
	"ingest" =>
		if(rest != "" && !safeingestpath(rest))
			return "error: unsafe ingest path";
		if(!mounted())
			return "error: /mnt/wikia not mounted (run wiki9p first)";
		return doingest(rest);
	"query" =>
		if(!mounted())
			return "error: /mnt/wikia not mounted (run wiki9p first)";
		return doquery(rest);
	"lint" =>
		if(!mounted())
			return "error: /mnt/wikia not mounted (run wiki9p first)";
		return dolint();
	"status" =>
		if(!mounted())
			return "error: /mnt/wikia not mounted (run wiki9p first)";
		return dostatus();
	"log" =>
		if(!mounted())
			return "error: /mnt/wikia not mounted (run wiki9p first)";
		return dolog();
	* =>
		return "error: unknown command: " + verb +
			"\ncommands: ingest, query, lint, status, log";
	}
}

mounted(): int
{
	(ok, nil) := sys->stat(WIKIA_CTL);
	return ok >= 0;
}

# Send a command to wiki9p ctl and read the result
doingest(path: string): string
{
	cmd := "ingest";
	if(path != "") {
		if(!safeingestpath(path))
			return "error: unsafe ingest path";
		cmd += " " + path;
	}
	return ctlcmd(cmd);
}

dolint(): string
{
	return ctlcmd("lint");
}

# Write a ctl command, then read back the result
ctlcmd(cmd: string): string
{
	fd := sys->open(WIKIA_CTL, Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r", WIKIA_CTL);

	data := array of byte cmd;
	if(sys->write(fd, data, len data) < 0)
		return sys->sprint("error: write to ctl failed: %r");
	sys->seek(fd, big 0, Sys->SEEKSTART);

	# Read back result (may take a while for ingest/lint)
	return readall(fd);
}

# Write question to query, read answer
doquery(question: string): string
{
	if(question == "")
		return "error: usage: wiki query <question>";

	fd := sys->open(WIKIA_QUERY, Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r", WIKIA_QUERY);

	data := array of byte question;
	if(sys->write(fd, data, len data) < 0)
		return sys->sprint("error: write to query failed: %r");
	sys->seek(fd, big 0, Sys->SEEKSTART);

	return readall(fd);
}

# Read status
dostatus(): string
{
	return readfile(WIKIA_STATUS);
}

# Read log
dolog(): string
{
	return readfile(WIKIA_LOG);
}

# Read an entire file as a string
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r", path);
	return readall(fd);
}

# Read all available data from an fd
readall(fd: ref Sys->FD): string
{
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
	if(result == "")
		return "(no response)";
	return result;
}

safeingestpath(path: string): int
{
	rawroot := "/mnt/wikia/raw";
	if(path == rawroot)
		return 1;
	if(!hasprefix(path, rawroot + "/"))
		return 0;
	if(hascontrol(path))
		return 0;

	part := "";
	for(i := len rawroot + 1; i <= len path; i++) {
		if(i == len path || path[i] == '/') {
			if(part == "" || part == "." || part == "..")
				return 0;
			part = "";
			continue;
		}
		part[len part] = path[i];
	}
	return 1;
}

hascontrol(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] == '\n' || s[i] == '\r' ||
		   s[i] == '\t' || s[i] == ',' || s[i] == '=' || s[i] < ' ')
			return 1;
	return 0;
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

# Strip leading/trailing whitespace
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
