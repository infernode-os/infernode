implement ToolMemory;

#
# memory - Agent memory/persistence tool for Veltro agent
#
# Provides persistent key-value storage for agent context.
# Data persists across sessions in /tmp/veltro/memory/{agentid}/
#
# The agent is the activity the tool server serves (/tool/activity), and
# each has a memory of its own: the main agent's (activity 0) is kept
# from one session to the next; a task's lasts as long as the task. There
# was one memory, "default", for every agent and every boot, so a task
# that had read hostile text could leave it where the main agent would
# load it as its own, and could list, read and clear what any other
# agent had kept. Task ids begin again at each boot, so a task's memory
# is emptied when a new tool server first uses it: a task does not
# inherit what an earlier boot's task of its number left.
#
# Usage:
#   memory save <key> <value>     # Store a value
#   memory load <key>             # Retrieve a value
#   memory delete <key>           # Delete a key
#   memory list                   # Each key and its first line, newest first
#   memory find <pattern>         # Lines that match, of every value
#   memory clear                  # Clear all keys
#
# Examples:
#   memory save project_path /home/user/myproject
#   memory load project_path
#   memory save context "Working on authentication module"
#   memory list
#
# Keys are alphanumeric with underscores. Values are stored as-is, one
# file a key: list and find read those files each time, so there is no
# index beside them to go stale. The harness puts list's answer in a
# session's first prompt (agentlib's memorysection): with keys alone, or
# nothing said, an agent did not look (docs/AGENT-MEMORY.md).
#
# The store is /tmp/veltro/memory/<store> in every program's name space;
# the login profile binds the main agent's from /usr, where snapshots
# are taken and a board's card is.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "string.m";
	str: String;

include "regex.m";
	regex: Regex;

include "../tool.m";
include "../toollib.m";
	toollib: ToolLib;
	readtext, splitfirst, storedir, strip, stripquotes, toolstore: import toollib;

ToolMemory: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

# Memory storage base path
# Agent ID is determined from sandbox path or generated
MEMORY_BASE: con "/tmp/veltro/memory";
DEFAULT_AGENT: con "default";
MAIN_AGENT: con "0";	# the activity whose memory is kept across sessions
LINELEN: con 160;	# characters of a value's first line that list shows
FINDLEN: con 400;	# and of a line that find shows
MAXFOUND: con 100;	# lines find gives

# Current agent ID (set at each call: /tool is served to a call, not
# to the tool server that loads this module)
agentid: string;
fresh := 1;	# nothing has been stored or read by this tool server yet

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	toollib = load ToolLib ToolLib->PATH;
	if(toollib == nil)
		return "cannot load ToolLib";
	toollib->init();
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return "cannot load Bufio";
	str = load String String->PATH;
	if(str == nil)
		return "cannot load String";
	regex = load Regex Regex->PATH;
	if(regex == nil)
		return "cannot load Regex";

	agentid = getagentid();

	return nil;
}

name(): string
{
	return "memory";
}

doc(): string
{
	return "Memory - Persistent key-value storage\n\n" +
		"Usage:\n" +
		"  memory save <key> <value>  # Store a value\n" +
		"  memory load <key>          # Retrieve a value\n" +
		"  memory delete <key>        # Delete a key\n" +
		"  memory list                # Each key and its first line, newest first\n" +
		"  memory find <pattern>      # The lines that match, in every value\n" +
		"  memory clear               # Clear all keys\n" +
		"  memory append <key> <val>  # Append to existing value\n\n" +
		"Arguments:\n" +
		"  key   - letters, digits, _ and -, at most 64 characters\n" +
		"  value - Any string value\n\n" +
		"Examples:\n" +
		"  memory save project /home/user/myproject\n" +
		"  memory load project\n" +
		"  memory save notes \"Working on auth\"\n" +
		"  memory append notes \" - added login\"\n" +
		"  memory list\n" +
		"  memory find printer|scanner\n\n" +
		"find takes a regular expression (. * + ? | () [] ^ $), any case.\n" +
		"Begin a value with a line that says what it is: list, and the first\n" +
		"prompt of a later session, show that line.\n\n" +
		"Each agent has its own memory. The main agent's persists across\n" +
		"sessions; a task's lasts as long as the task.";
}

schema(): string
{
	return "{" +
		"\"name\":\"memory\"," +
		"\"description\":\"Key-value storage of this agent's own: the main agent's survives across sessions, a task's lasts as long as the task. list gives each key and its first line; find gives the lines of every value that match a regular expression, in any case (printer|scanner). Keys are letters, digits, underscore and hyphen; begin a value with a line that says what it is.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"One of: save, load, delete, list, find, clear, append.\"}," +
				"\"args\":{\"type\":\"string\",\"description\":\"For save/append: key followed by value. For load/delete: the key. For find: the pattern. Omit for list/clear.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();
	agentid = getagentid();
	if(fresh) {
		fresh = 0;
		# a task's memory starts empty (see the header)
		if(agentid != MAIN_AGENT && agentid != DEFAULT_AGENT)
			clearall();
	}

	args = strip(args);
	if(args == "")
		return "error: usage: memory <save|load|delete|list|find|clear|append> [args...]";

	# Parse command
	(cmd, rest) := splitfirst(args);
	cmd = str->tolower(cmd);

	case cmd {
	"save" =>
		return dosave(rest);
	"load" =>
		return doload(rest);
	"delete" =>
		return dodelete(rest);
	"list" =>
		return dolist();
	"find" =>
		return dofind(rest);
	"clear" =>
		return doclear();
	"append" =>
		return doappend(rest);
	* =>
		return "error: unknown command: " + cmd;
	}
}

# Save a key-value pair
dosave(args: string): string
{
	(key, value) := splitfirst(args);
	if(key == "")
		return "error: usage: memory save <key> <value>";

	if(!validkey(key))
		return "error: invalid key (use alphanumeric and underscore only)";

	value = stripquotes(strip(value));

	# Ensure memory directory exists
	err := storedir(memorypath());
	if(err != nil)
		return "error: " + err;

	# Write value to file
	path := keypath(key);
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("error: cannot create %s: %r", path);

	data := array of byte value;
	if(sys->write(fd, data, len data) != len data) {
		fd = nil;
		return sys->sprint("error: write failed: %r");
	}
	fd = nil;

	return sys->sprint("saved '%s' (%d bytes)", key, len data);
}

# Load a value by key
doload(args: string): string
{
	key := strip(args);
	if(key == "")
		return "error: usage: memory load <key>";

	if(!validkey(key))
		return "error: invalid key";

	path := keypath(key);
	(value, err) := readtext(path);
	if(err != nil)
		return "error: key not found: " + key;

	return value;
}

# Delete a key
dodelete(args: string): string
{
	key := strip(args);
	if(key == "")
		return "error: usage: memory delete <key>";

	if(!validkey(key))
		return "error: invalid key";

	path := keypath(key);
	if(sys->remove(path) < 0)
		return "error: key not found: " + key;

	return "deleted '" + key + "'";
}

# What is kept, the newest first: only what this tool could have stored
# is a key, and a name put there some other way is not echoed to the model.
entries(): array of Sys->Dir
{
	fd := sys->open(memorypath(), Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of Sys->Dir;
	n := 0;
	for(;;) {
		(nd, dirs) := sys->dirread(fd);
		if(nd <= 0)
			break;
		for(i := 0; i < nd; i++)
			if(validkey(dirs[i].name)) {
				l = dirs[i] :: l;
				n++;
			}
	}
	a := array[n] of Sys->Dir;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	sort(a, array[n] of Sys->Dir);
	return a;
}

# newest first; those of one second by name
before(a, b: Sys->Dir): int
{
	if(a.mtime != b.mtime)
		return a.mtime > b.mtime;
	return a.name < b.name;
}

sort(a, tmp: array of Sys->Dir)
{
	n := len a;
	if(n < 2)
		return;
	m := n / 2;
	sort(a[0:m], tmp[0:m]);
	sort(a[m:], tmp[m:]);
	tmp[0:] = a;
	i := 0;
	j := m;
	for(k := 0; k < n; k++)
		if(j >= n || (i < m && !before(tmp[j], tmp[i])))
			a[k] = tmp[i++];
		else
			a[k] = tmp[j++];
}

# Each key and the first line of what it holds.
dolist(): string
{
	a := entries();
	if(len a == 0)
		return "(no stored keys)";
	result := sys->sprint("%d keys:", len a);
	for(i := 0; i < len a; i++)
		result += "\n" + a[i].name + ": " + firstline(keypath(a[i].name));
	return result;
}

# The first line with anything in it, at most LINELEN characters.
firstline(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[4*LINELEN] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	(nil, lines) := sys->tokenize(string buf[0:n], "\r\n");
	for(; lines != nil; lines = tl lines)
		if((l := strip(hd lines)) != "")
			return oneline(l, LINELEN);
	return "";
}

# s on one line, with no control characters, cut at max characters.
oneline(s: string, max: int): string
{
	cut := len s > max;
	if(cut)
		s = s[0:max];
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			s[i] = ' ';
	if(cut)
		s += "...";
	return s;
}

# The lines of every value that match, and the keys that do, newest first.
dofind(args: string): string
{
	pattern := stripquotes(strip(args));
	if(pattern == "")
		return "error: usage: memory find <pattern>";
	(re, err) := regex->compile(str->tolower(pattern), 0);
	if(re == nil)
		return "error: invalid pattern '" + pattern + "': " + err;
	a := entries();
	result := "";
	n := 0;
	for(i := 0; i < len a; i++) {
		(text, rerr) := readtext(keypath(a[i].name));
		if(rerr != nil) {
			result += sys->sprint("\n%s: (cannot be read: %s)", a[i].name, rerr);
			continue;
		}
		(nil, lines) := sys->tokenize(text, "\r\n");
		all := lines != nil && tl lines == nil;
		named := regex->execute(re, str->tolower(a[i].name)) != nil;
		for(; lines != nil; lines = tl lines) {
			line := hd lines;
			if(!named) {
				at := regex->execute(re, str->tolower(line));
				if(at == nil)
					continue;
				# a match far along a long line is what is shown
				(st, nil) := at[0];
				if(st > FINDLEN - 40)
					line = "..." + line[st - 60:];
			}
			if(n == MAXFOUND)
				return sys->sprint("%d lines:%s\n... (stopped at %d lines: there are more; use a narrower pattern)", n, result, n);
			more := "";
			if(!all)
				more = " (load has more)";
			result += "\n" + a[i].name + ": " + oneline(line, FINDLEN) + more;
			n++;
			if(named)
				break;
		}
	}
	if(result == "")
		return sys->sprint("nothing matches in %d keys", len a);
	return sys->sprint("%d lines:%s", n, result);
}

# Clear all keys
doclear(): string
{
	(ok, nil) := sys->stat(memorypath());
	if(ok < 0)
		return "(memory already empty)";
	(count, left) := clearall();
	# what is still there is said: it counted every name as cleared,
	# removed or not
	if(left > 0)
		return sys->sprint("error: cleared %d keys, %d could not be removed: %r", count, left);
	return sys->sprint("cleared %d keys", count);
}

# Remove every key of this agent's; returns how many went and how many stayed.
clearall(): (int, int)
{
	path := memorypath();
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (0, 0);

	names: list of string;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			name := dirs[i].name;
			if(name == "." || name == "..")
				continue;
			names = name :: names;
		}
	}
	fd = nil;

	count := 0;
	left := 0;
	for(; names != nil; names = tl names) {
		if(sys->remove(path + "/" + hd names) < 0)
			left++;
		else
			count++;
	}
	return (count, left);
}

# Append to existing value
doappend(args: string): string
{
	(key, value) := splitfirst(args);
	if(key == "")
		return "error: usage: memory append <key> <value>";

	if(!validkey(key))
		return "error: invalid key";

	value = stripquotes(strip(value));

	# Load existing value. One that is there and cannot be read is an
	# error: read as nothing, the append replaced it.
	path := keypath(key);
	(existing, rerr) := readtext(path);
	if(rerr != nil) {
		(xok, nil) := sys->stat(path);
		if(xok >= 0)
			return "error: " + rerr;
	}

	# Append new value
	newvalue := existing + value;

	# Ensure directory exists
	err := storedir(memorypath());
	if(err != nil)
		return "error: " + err;

	# Write combined value
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("error: cannot create %s: %r", path);

	data := array of byte newvalue;
	if(sys->write(fd, data, len data) != len data) {
		fd = nil;
		return sys->sprint("error: write failed: %r");
	}
	fd = nil;

	return sys->sprint("appended to '%s' (now %d bytes)", key, len data);
}

# The agent is the activity whose tool server this is: tools9p serves
# its number to every call as /tool/activity. Loaded with no tool server
# (a test, a command), the store is "default", which is no activity's.
getagentid(): string
{
	if((k := toolstore()) != "")
		return k;
	fd := sys->open("/tool/activity", Sys->OREAD);
	if(fd == nil)
		return DEFAULT_AGENT;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return DEFAULT_AGENT;
	id := strip(string buf[0:n]);
	if(id == "" || len id > 9)
		return DEFAULT_AGENT;
	for(i := 0; i < len id; i++)
		if(id[i] < '0' || id[i] > '9')
			return DEFAULT_AGENT;
	return string int id;
}

# Get memory directory path for current agent
memorypath(): string
{
	return MEMORY_BASE + "/" + agentid;
}

# Get path for a specific key
keypath(key: string): string
{
	return memorypath() + "/" + key;
}

# Validate key (alphanumeric + underscore)
validkey(key: string): int
{
	if(key == "")
		return 0;
	if(len key > 64)
		return 0;

	for(i := 0; i < len key; i++) {
		c := key[i];
		if(!((c >= 'a' && c <= 'z') ||
		     (c >= 'A' && c <= 'Z') ||
		     (c >= '0' && c <= '9') ||
		     c == '_' || c == '-'))
			return 0;
	}

	# Don't allow special names
	if(key == "." || key == "..")
		return 0;

	return 1;
}
