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
		(hop, herr) := nexthop();
		if(herr != nil)
			return "error: not sent: " + herr;
		# told when its turn ends, or not: this call waits for it
		tell := "quiet";
		late := midturn(id, sess);
		if(late)
			tell = "late";
		else if(cmd == "send")
			tell = "notify";
		if((err = writefile(AGENTS + "/ctl", tell + " " + id)) != nil)
			return "error: " + err;
		if((err = send(sess, hop + text)) != nil)
			return "error: " + err;
		if(late)
			return "sent to " + id + LATE;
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
		if(state(id) == "late")
			return "error: not waited for: agent " + id + LATE;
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

LATE: con ", which was in the middle of a turn: it has your message, but is not waited for, " +
	"as it may be waiting for you.  End your turn: you are told when it has answered.";

# Whether a message to an agent lent by the user would find it in a turn.
# A call does not wait for one that is: agents that can reach each other
# can wait for each other in a circle, on machines none of which sees the
# whole of it, and each held the rest until the call timed out.  Of such
# a circle the one whose turn began first was busy when it was asked, so
# if nobody waits for a busy one there is no circle.  An agent this one
# made cannot reach it, and is waited for.
midturn(id, sess: string): int
{
	(nil, lines) := sys->tokenize(readfile(AGENTS + "/ctl"), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n == 4 && hd f == id)
			return strip(readfile(sess + "/status")) != "idle";
	}
	return 0;
}

state(id: string): string
{
	(nil, lines) := sys->tokenize(readfile(AGENTS + "/ctl"), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n >= 2 && hd f == id)
			return hd tl f;
	}
	return "";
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
	# with one lent by the user a session has a conversation of its own,
	# opened for it, its line's last field: the others the agent's view
	# lists are not this one's
	if((err := writefile(AGENTS + "/ctl", "open " + id)) != nil)
		return (nil, err);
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

# The line a message begins with: how many agents' turns will have
# followed one another, each begun by another's message, with this
# message's, since a person last wrote, and the name of what they wrote; or
# why it is not to be sent: there is a limit, for agents that answer
# each other's messages with messages do not stop.
nexthop(): (string, string)
{
	hop := 0;
	max := -1;
	word := "";
	(nil, lines) := sys->tokenize(readfile(AGENTS + "/limits"), "\n");
	for(; lines != nil; lines = tl lines) {
		(n, f) := sys->tokenize(hd lines, " ");
		if(n < 2 || !isid(hd tl f))
			continue;
		case hd f {
		"hop" =>
			hop = int hd tl f;
			if(n == 3)
				word = hd tl tl f;
		"hops" =>
			max = int hd tl f;
		}
	}
	# Each message of a turn the user began is counted for itself: one
	# that asks the same agent a hundred things is no chain.
	if(hop == 0 && word != "")
		word += "." + string sys->pctl(0, nil);
	hop++;
	if(max >= 0 && hop > max)
		return (nil, sys->sprint("%d agents' turns have followed one another, each begun by " +
			"another's message, with no word from the user (limit hops %d).  " +
			"Say where the work stands, and end your turn.", max, max));
	if(word == "")
		return ("", nil);
	return (sys->sprint("hops %d %s\n", hop, word), nil);
}

send(sess, text: string): string
{
	return writefile(sess + "/input", text);
}

# What the agent answered to the last message it was sent.  Its text
# holds the whole conversation, which may be long and far away: what is
# there now is not read, but waited past (a read at the end of text
# waits while the agent works), and then only so much of the end is read
# as the last message to it is found in.
answer(id, sess: string): string
{
	fd := sys->open(sess + "/text", Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: agent %s: %r", id);
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return sys->sprint("error: agent %s: %r", id);
	end := d.length;
	buf := array[Sys->ATOMICIO] of byte;
	while((n := sys->pread(fd, buf, len buf, end)) > 0)
		end += big n;
	if(n < 0)
		return sys->sprint("error: agent %s has gone, or the link to it has, before it answered: %r", id);
	out := "";
	for(want := big Sys->ATOMICIO;; want *= big 8) {
		start := end - want;
		if(start < big 0)
			start = big 0;
		(t, err) := readpart(fd, start, end);
		if(err != nil)
			return "error: agent " + id + ": " + err;
		found: int;
		(found, out) = lastanswer(t, start == big 0);
		if(found || start == big 0)
			break;
	}
	if(strip(out) == "")
		return "agent " + id + " gave no answer";
	if(len out > MAXANSWER)
		out = out[0:MAXANSWER] + sys->sprint("\n(cut here: %d characters more; ask it for the rest in parts)\n", len out - MAXANSWER);
	return "agent " + id + " answered:\n" + out;
}

readpart(fd: ref Sys->FD, start, end: big): (string, string)
{
	b := array[int (end - start)] of byte;
	for(i := 0; i < len b;) {
		n := sys->pread(fd, b[i:], len b - i, start + big i);
		if(n < 0)
			return (nil, sys->sprint("%r"));
		if(n == 0)
			break;
		i += n;
	}
	return (string b[0:i], nil);
}

# The end of a session's text, from its beginning or from the middle of
# a line: whether the last message to the agent is in it, and what the
# agent said after that, under "== veltro".
lastanswer(t: string, whole: int): (int, string)
{
	found := 0;
	inanswer := 0;
	from := 0;	# of the answer's text not yet in out
	out := "";
	i := 0;
	if(!whole)
		while(i < len t && t[i++] != '\n')
			;
	j: int;
	for(; i < len t; i = j + 1) {
		for(j = i; j < len t && t[j] != '\n'; j++)
			;
		if(j - i < 3 || t[i:i+3] != "== ")
			continue;
		case t[i+3:j] {
		"user" or "agent" or "note" =>
			found = 1;
			inanswer = 0;
			out = "";
		"veltro" =>
			if(inanswer)
				out += t[from:i];
			inanswer = 1;
			from = j + 1;
		}
	}
	if(inanswer && from < len t)
		out += t[from:];
	return (found, out);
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
	part := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[part:], len buf - part)) > 0) {
		whole := sys->utfbytes(buf, part + n);
		t += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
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
