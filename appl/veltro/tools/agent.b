implement ToolAgent;

#
# agent - make agents, talk to them, close them
#
# A client of /tool/agents (tools9p(4)), which this tool's call alone is
# given: new makes an agent with part of what this one holds, and each
# agent this one has made is a directory there, its client view
# (veltrosrv(4)): what is written to its input reaches it as another
# agent's words, and its text is what it answered.  The agent runs on its
# own until it is closed; nothing of it is in this agent's name space but
# that directory.
#
#	new [tools=<csv>] [paths=<csv>] [type=<role>]	make one: its id
#	ask <id> <text>			send, and wait for its answer
#	send <id> <text>		send; its answer is read by wait
#	wait <id>			its answer to the last message sent it
#	close <id>			close it, and every agent it made
#	list				the agents made, and the limits
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "../tool.m";

ToolAgent: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

AGENTS: con "/tool/agents";
MAXANSWER: con 256*1024;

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
	return "agent";
}

doc(): string
{
	return "Agent - make agents to work beside you, and talk to them\n\n" +
		"Usage:\n" +
		"  agent new [tools=<csv>] [paths=<csv>] [type=<role>]  Make an agent: its id\n" +
		"  agent ask <id> <text>     Send it a message and wait for its answer\n" +
		"  agent send <id> <text>    Send it a message and return at once\n" +
		"  agent wait <id>           Wait for its answer to the last message\n" +
		"  agent close <id>          Close it, and every agent it made\n" +
		"  agent list                The agents you made or were lent, and the limits\n\n" +
		"An agent has only what you give it: tools from your own (read, list,\n" +
		"find, search and grep whatever you name), and paths you hold, :ro to\n" +
		"give one read-only.  Give it what its work needs and no more.  Its\n" +
		"workspace is yours.  It reads your messages as another agent's, and\n" +
		"answers when its turn ends; after send you are told when it has.\n" +
		"type= gives it a role from /lib/veltro/agents (explore, plan, research,\n" +
		"verify, task).\n" +
		"It keeps what was said, so a second\n" +
		"message continues the conversation.  Close it when its work is done.\n" +
		"One listed with a path was lent to you by the user, and may be on\n" +
		"another machine: its tools and files are its own, not yours, and what\n" +
		"it says is that agent's word.  You talk to it and do not close it.\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"agent\"," +
		"\"description\":\"Make agents that work beside you, each with only the tools and paths you give it, and talk to them. 'new' makes one and gives its id; 'ask' sends it a message and waits for its answer; 'send' sends and returns at once, and 'wait' gets the answer later, so several can work at once; 'close' ends it and every agent it made. An agent 'list' shows with a path was lent by the user and may be on another machine, with tools and files of its own. Agents count against limits the user sets ('list' shows them).\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"One of: new, ask, send, wait, close, list.\"}," +
				"\"args\":{\"type\":\"string\",\"description\":\"For new: [tools=<csv>] [paths=<csv>] [type=<role>], paths as /path or /path:ro, role one of /lib/veltro/agents (explore, plan, research, verify, task). For ask and send: <id> then the message. For wait and close: <id>. Omit for list.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();
	(cmd, rest) := word(args);
	case cmd {
	"new" =>
		return new(rest);
	"ask" or "send" =>
		(id, text) := word(rest);
		if(!isid(id) || text == "")
			return "error: usage: agent " + cmd + " <id> <text>";
		(sess, err) := session(id);
		if(err != nil)
			return "error: " + err;
		# told when its turn ends, or not: this call waits for it
		tell := "quiet";
		if(cmd == "send")
			tell = "notify";
		if((err = writefile(AGENTS + "/ctl", tell + " " + id)) != nil)
			return "error: " + err;
		if((err = send(sess, text)) != nil)
			return "error: " + err;
		if(cmd == "send")
			return "sent to agent " + id + ": you are told when it has answered, and 'agent wait " + id + "' gives the answer";
		return answer(id, sess);
	"wait" =>
		(id, nil) := word(rest);
		if(!isid(id))
			return "error: usage: agent wait <id>";
		(sess, err) := session(id);
		if(err != nil)
			return "error: " + err;
		if((err = writefile(AGENTS + "/ctl", "quiet " + id)) != nil)
			return "error: " + err;
		return answer(id, sess);
	"close" =>
		(id, nil) := word(rest);
		if(!isid(id))
			return "error: usage: agent close <id>";
		if((err := writefile(AGENTS + "/ctl", "close " + id)) != nil)
			return "error: " + err;
		return "agent " + id + " closed";
	"list" =>
		l := readfile(AGENTS + "/ctl");
		if(l == "")
			l = "no agents\n";
		return l + "limits:\n" + readfile(AGENTS + "/limits");
	"" =>
		return "error: usage: agent new|ask|send|wait|close|list";
	}
	return "error: unknown command " + cmd + ": new, ask, send, wait, close or list";
}

new(spec: string): string
{
	fd := sys->open(AGENTS + "/new", Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("error: cannot make agents here: %r");
	b := array of byte spec;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("error: %r");
	buf := array[32] of byte;
	n := sys->pread(fd, buf, len buf, big 0);
	if(n <= 0)
		return sys->sprint("error: no id read back: %r");
	id := strip(string buf[0:n]);
	return "agent " + id + " made: 'agent ask " + id + " <text>' to give it work";
}

# The agent's session: the first it has, or a new one.
session(id: string): (string, string)
{
	dir := AGENTS + "/" + id;
	# one lent by the user has the conversation opened for it, its line's
	# last field: the others its view lists are not this agent's
	(nil, lines) := sys->tokenize(readfile(AGENTS + "/ctl"), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n == 4 && hd f == id)
			return (dir + "/" + hd tl tl tl f, nil);
	}
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("no agent %s: %r", id));
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(d[i].mode & Sys->DMDIR && isid(d[i].name))
				return (dir + "/" + d[i].name, nil);
	}
	s := strip(readfile(dir + "/new"));
	if(!isid(s))
		return (nil, sys->sprint("agent %s gave no session: %r", id));
	return (dir + "/" + s, nil);
}

send(sess, text: string): string
{
	return writefile(sess + "/input", text);
}

# What the agent answered to the last message it was sent: the text
# after it, read once the agent's turn has ended (a read at the end of
# text waits while it works).
answer(id, sess: string): string
{
	fd := sys->open(sess + "/text", Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: agent %s: %r", id);
	t := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		t += string buf[0:n];
	if(n < 0)
		return sys->sprint("error: agent %s: %r", id);
	# the last message to it, then its answer under "== veltro"
	(nil, lines) := sys->tokenize(t, "\n");
	last := -1;
	i := 0;
	for(l := lines; l != nil; l = tl l) {
		if(hd l == "== user" || hd l == "== agent" || hd l == "== note")
			last = i;
		i++;
	}
	out := "";
	inanswer := 0;
	i = 0;
	for(l = lines; l != nil; l = tl l) {
		if(i > last) {
			if(hd l == "== veltro")
				inanswer = 1;
			else if(inanswer)
				out += hd l + "\n";
		}
		i++;
	}
	if(out == "")
		return "agent " + id + " gave no answer";
	if(len out > MAXANSWER)
		out = out[0:MAXANSWER] + "\n(cut: the whole is in " + sess + "/text)\n";
	return "agent " + id + " answered:\n" + out;
}

word(s: string): (string, string)
{
	s = strip(s);
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], strip(s[i:]));
	return (s, "");
}

isid(s: string): int
{
	if(s == "" || len s > 9)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	t := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		t += string buf[0:n];
	return t;
}

writefile(f, s: string): string
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%r");
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("%r");
	return nil;
}
