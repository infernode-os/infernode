implement ToolWrite;

#
# write - Write file contents tool for Veltro agent
#
# Creates or overwrites a file with specified content.
# For safety, creates parent directories as needed.
#
# Usage:
#   Write [-n] <path> <content>
#
# With -n the file must not be there: one of several that make it at once
# has it, and the others are told.  That is a claim, in a folder that
# agents share.
#
# The content can span multiple lines and should be quoted if it contains spaces.
# Use \n for explicit newlines within the content.
#
# Examples:
#   Write /tmp/veltro/scratch/test.txt "Hello World"
#   Write /tmp/veltro/scratch/script.sh "#!/bin/sh\necho hello"
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "../tool.m";
include "../toollib.m";
	toollib: ToolLib;
	checkreadonly, ensuredir, stagednote, unescape: import toollib;

ToolWrite: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	toollib = load ToolLib ToolLib->PATH;
	if(toollib == nil)
		return "cannot load ToolLib";
	toollib->init();
	return nil;
}

name(): string
{
	return "write";
}

doc(): string
{
	return "Write - Write file contents\n\n" +
		"Usage:\n" +
		"  Write [-n] <path> <content>\n\n" +
		"Arguments:\n" +
		"  -n      - Only if the file is not there; if it is, it is left as it is and that is an error\n" +
		"  path    - File path to write (use /tmp/veltro/scratch/ for temp files)\n" +
		"  content - Content to write (use quotes for spaces, \\n for newlines)\n\n" +
		"Examples:\n" +
		"  Write /tmp/veltro/scratch/test.txt \"Hello World\"\n" +
		"  Write /tmp/veltro/scratch/script.sh \"#!/bin/sh\\necho hello\"\n\n" +
		"Returns confirmation with bytes written, or error message.";
}

schema(): string
{
	return "{" +
		"\"name\":\"write\"," +
		"\"description\":\"Write content to a file, creating it if needed.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"path\":{\"type\":\"string\",\"description\":\"File path to create or overwrite (use /tmp/veltro/scratch/ for temporary files).\"}," +
				"\"content\":{\"type\":\"string\",\"description\":\"What the file is to hold, exactly: line breaks as line breaks, quotes as quotes. Nothing in it is unescaped.\"}," +
				"\"new\":{\"type\":\"boolean\",\"description\":\"true: only if the file is not there. If it is, it is left as it is and the call fails: of several agents making the same file at once, one succeeds.\"}" +
			"}," +
			"\"required\":[\"path\",\"content\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();

	# -r <path> <content>: the content is exactly what follows the path and
	# one separator, escapes and all.  A native call's content is already
	# what the file is to hold: unescaped again, "%d\\n" in a string in a
	# program became a line break, a leading quote cut it short, and its
	# leading blank lines were lost.
	# -n, before it: the file is made by this call or not at all.
	mode := Sys->OWRITE;
	if(len args > 3 && args[0:3] == "-n ") {
		mode |= Sys->OEXCL;
		args = args[3:];
	}
	raw := 0;
	path, content: string;
	if(len args > 3 && args[0:3] == "-r ") {
		raw = 1;
		(path, content) = rawargs(args[3:]);
	} else
		(path, content) = parseargs(args);
	if(path == "")
		return "error: usage: Write <path> <content>";
	if(content == "")
		return "error: no content specified";

	# Check if path is under a read-only bound namespace
	roerr := checkreadonly(path);
	if(roerr != nil)
		return roerr;

	# Process escape sequences in content
	if(!raw)
		content = unescape(content);

	# Ensure parent directory exists
	ensureparent(path);

	# Write file
	fd := sys->create(path, mode, 8r644);
	if(fd == nil && (mode & Sys->OEXCL) && sys->stat(path).t0 >= 0)
		return sys->sprint("error: %s is already there: left as it is, nothing written", path);
	if(fd == nil)
		return sys->sprint("error: cannot create %s: %r", path);

	# The file was emptied when it was created: a write that fails leaves
	# it without what it held, and that is said.
	data := array of byte content;
	n := sys->write(fd, data, len data);
	if(n < 0)
		return sys->sprint("error: write to %s failed (%r): the file is now empty; write it again", path);

	if(n != len data)
		return sys->sprint("error: write to %s stopped at %d of %d bytes: the file holds only that much; write it again", path, n, len data);

	return sys->sprint("wrote %d bytes to %s", n, path) + stagednote(path);
}

# Parse path and content from args
parseargs(s: string): (string, string)
{
	# Skip leading whitespace (including newlines from JSON-decoded args)
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;

	if(i >= len s)
		return ("", "");

	# Parse path (first argument)
	path := "";
	if(s[i] == '"' || s[i] == '\'') {
		# Quoted path
		quote := s[i];
		i++;
		start := i;
		while(i < len s && s[i] != quote)
			i++;
		path = s[start:i];
		if(i < len s)
			i++;
	} else {
		# Unquoted path — also stop at newline (LLM sends path\ncontent)
		start := i;
		while(i < len s && s[i] != ' ' && s[i] != '\t' && s[i] != '\n' && s[i] != '\r')
			i++;
		path = s[start:i];
	}

	# Skip whitespace between path and content (including separator newline)
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;

	if(i >= len s)
		return (path, "");

	# Rest is content
	content := "";
	if(s[i] == '"' || s[i] == '\'') {
		# Quoted content
		quote := s[i];
		i++;
		start := i;
		# Find matching quote, handling escaped quotes
		while(i < len s) {
			if(s[i] == '\\' && i + 1 < len s) {
				i += 2;
				continue;
			}
			if(s[i] == quote)
				break;
			i++;
		}
		content = s[start:i];
	} else {
		# Unquoted content (rest of string)
		content = s[i:];
	}

	return (path, content);
}

# <path><one blank or newline><content, verbatim>
rawargs(s: string): (string, string)
{
	i := 0;
	while(i < len s && s[i] != ' ' && s[i] != '\t' && s[i] != '\n')
		i++;
	if(i >= len s)
		return (s, "");
	return (s[0:i], s[i+1:]);
}

# Ensure parent directory exists
ensureparent(path: string)
{
	# Find last /
	last := -1;
	for(i := 0; i < len path; i++) {
		if(path[i] == '/')
			last = i;
	}

	if(last <= 0)
		return;

	parent := path[0:last];
	ensuredir(parent);
}
