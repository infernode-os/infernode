implement ToolMail;

#
# mail - Veltro tool for reading email via /mnt/mail
#
# A thin READ client over the mail9p filesystem. It does ordinary file
# operations only: it holds no credentials and speaks no IMAP or SMTP
# itself — mail9p owns the protocol. The /mnt/mail this tool is given
# is mail9p's read-only view (attached "ro", mounted at /mnt/mailro and
# bound over /mnt/mail by nsconstruct): no root ctl, no compose, no
# draft-reply, so it cannot connect accounts or send mail.
#
# Sending is deliberately absent. Outbound mail goes through the
# message layer: a draft in /mnt/msg/draft, sent when the user approves
# it. See docs/MESSAGE-INTEGRATION.md.
#
# Usage:
#   mail accounts             List configured mail accounts
#   mail list [box]           List recent messages (default INBOX)
#   mail unread [box]         List only unread messages
#   mail read <uid> [box]     Show one message (headers + body)
#   mail flag <uid> <+/-flag>...   Mark seen or flagged (e.g. flag 4412 seen)
#
# The read-only view takes no more than this from anyone: a box's ctl
# only a search, a message's flags only +Seen, -Seen, +Flagged and
# -Flagged (no \Deleted: on a server that expunges that removes the
# message).  The tool checks the same before it writes, and that a uid
# is digits and a box one name, since both become parts of a path.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "../tool.m";

ToolMail: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

MAILROOT: con "/mnt/mail";
DEFBOX:   con "INBOX";
MAXLIST:  con 50;	# cap on messages scanned per list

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
	return "mail";
}

doc(): string
{
	return "mail - Read email via the /mnt/mail filesystem\n\n" +
		"Usage:\n" +
		"  mail accounts             List configured mail accounts\n" +
		"  mail list [box]           List recent messages (default INBOX)\n" +
		"  mail unread [box]         List only unread messages\n" +
		"  mail read <uid> [box]     Show one message (headers + body)\n" +
		"  mail flag <uid> <+/-flag>...   Mark seen or flagged (e.g. flag 4412 seen)\n\n" +
		"Notes:\n" +
		"  - Operates on the first configured account.\n" +
		"  - 'list'/'unread' show: <uid>  <from>  <subject>  [unread]\n" +
		"  - 'read' marks the message seen.\n" +
		"  - 'flag' takes seen and flagged only, each with + (the default) or -.\n" +
		"    It cannot delete, move or archive mail.\n" +
		"  - This tool cannot send. Draft replies through the message layer\n" +
		"    (/mnt/msg/draft) for user approval — never any other way.\n\n" +
		"Examples:\n" +
		"  mail unread\n" +
		"  mail read 4412\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"mail\"," +
		"\"description\":\"Read the user's email (/mnt/mail). Subcommands: accounts; list [box]; unread [box]; read <uid> [box] (shows one message, marks it seen); flag <uid> <+/-flag>... (seen or flagged only). Read-only: it cannot delete, move or archive, and sending is not possible with this tool — draft replies via the message layer for approval.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"Full subcommand line, e.g. 'unread', 'read 4412', or 'flag 4412 seen'.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil) {
		e := init();
		if(e != nil)
			return "error: " + e;
	}

	(n, argv) := sys->tokenize(args, " \t");
	if(n < 1)
		return "error: usage: mail accounts|list|unread|read|flag ...";

	verb := hd argv;
	rest := tl argv;

	case verb {
	"accounts" =>
		return cmdaccounts();
	"list" or "unread" =>
		box := boxarg(rest);
		if(!boxok(box))
			return "error: bad box name";
		return cmdlist(box, verb == "unread");
	"read" =>
		return cmdread(rest);
	"flag" =>
		return cmdflag(rest);
	* =>
		return "error: unknown subcommand '" + verb +
			"' (want: accounts|list|unread|read|flag)";
	}
}

# Optional [box] argument; defaults to INBOX.
boxarg(argv: list of string): string
{
	if(argv != nil && hd argv != "")
		return hd argv;
	return DEFBOX;
}

cmdaccounts(): string
{
	(names, err) := listaccounts();
	if(err != nil)
		return "error: " + err;
	if(names == nil)
		return "no mail accounts configured\n" +
			"(add one in the Keyring app, then connect it via /mnt/mail/ctl)";
	out := "";
	for(; names != nil; names = tl names) {
		nm := hd names;
		(status, serr) := readfile(MAILROOT + "/accounts/" + nm + "/ctl");
		if(serr != nil)
			status = "(status unavailable)";
		out += nm + "\t" + strip(status) + "\n";
	}
	return out;
}

cmdlist(box: string, unreadonly: int): string
{
	(acct, aerr) := firstaccount();
	if(aerr != nil)
		return "error: " + aerr;

	# Make sure the box is the selected one so its message dirs exist.
	selerr := selectbox(acct, box);
	if(selerr != nil)
		return "error: select " + box + ": " + selerr;

	boxpath := MAILROOT + "/accounts/" + acct + "/boxes/" + box;
	(uids, derr) := messageuids(boxpath);
	if(derr != nil)
		return "error: " + derr;
	if(uids == nil)
		return "no messages in " + box + "\n";

	out := "";
	count := 0;
	for(; uids != nil && count < MAXLIST; uids = tl uids) {
		uid := hd uids;
		mdir := boxpath + "/" + uid;
		(flags, nil) := readfile(mdir + "/flags");
		unread := strindex(flags, "Seen") < 0;
		if(unreadonly && !unread)
			continue;
		(from, nil) := readfile(mdir + "/from");
		(subj, nil) := readfile(mdir + "/subject");
		line := uid + "\t" + strip(from) + "\t" + strip(subj);
		if(unread)
			line += "\t[unread]";
		out += line + "\n";
		count++;
	}
	if(out == "") {
		if(unreadonly)
			return "no unread messages in " + box + "\n";
		return "no messages in " + box + "\n";
	}
	return out;
}

cmdread(argv: list of string): string
{
	if(argv == nil || hd argv == "")
		return "error: usage: mail read <uid> [box]";
	uid := hd argv;
	argv = tl argv;
	box := DEFBOX;
	if(argv != nil && hd argv != "")
		box = hd argv;
	if(!uidok(uid))
		return "error: bad uid (digits wanted)";
	if(!boxok(box))
		return "error: bad box name";

	(acct, aerr) := firstaccount();
	if(aerr != nil)
		return "error: " + aerr;
	selerr := selectbox(acct, box);
	if(selerr != nil)
		return "error: select " + box + ": " + selerr;

	mdir := MAILROOT + "/accounts/" + acct + "/boxes/" + box + "/" + uid;
	(from, ferr) := readfile(mdir + "/from");
	if(ferr != nil)
		return "error: no such message " + uid + " in " + box;
	(toaddr, nil) := readfile(mdir + "/to");
	(date, nil) := readfile(mdir + "/date");
	(subj, nil) := readfile(mdir + "/subject");
	(body, berr) := readfile(mdir + "/body");
	if(berr != nil)
		body = "(no body)";

	# Mark the message read now that we've fetched it.
	writeall(mdir + "/flags", "+Seen");

	return "From: " + strip(from) + "\n" +
		"To: " + strip(toaddr) + "\n" +
		"Date: " + strip(date) + "\n" +
		"Subject: " + strip(subj) + "\n\n" +
		body + "\n";
}

cmdflag(argv: list of string): string
{
	if(argv == nil || hd argv == "")
		return "error: usage: mail flag <uid> <+/-flag>...";
	uid := hd argv;
	argv = tl argv;
	if(argv == nil)
		return "error: usage: mail flag <uid> <+/-flag>... " +
			"(e.g. mail flag 4412 seen)";
	if(!uidok(uid))
		return "error: bad uid (digits wanted)";
	# Build a diff-mode spec; bare flag names are made additive so
	# 'flag <uid> seen' adds \Seen without clearing other flags.
	spec := "";
	for(; argv != nil; argv = tl argv) {
		t := hd argv;
		if(t == "")
			continue;
		sign := "+";
		if(t[0] == '+' || t[0] == '-') {
			sign = t[0:1];
			t = t[1:];
		}
		f := flagname(t);
		if(f == nil)
			return "error: flag takes seen and flagged only " +
				"(this tool cannot delete, move or archive mail)";
		if(spec != "")
			spec += " ";
		spec += sign + f;
	}
	if(spec == "")
		return "error: usage: mail flag <uid> <+/-flag>...";

	(acct, aerr) := firstaccount();
	if(aerr != nil)
		return "error: " + aerr;
	selerr := selectbox(acct, DEFBOX);
	if(selerr != nil)
		return "error: select " + DEFBOX + ": " + selerr;
	path := MAILROOT + "/accounts/" + acct + "/boxes/" + DEFBOX +
		"/" + uid + "/flags";
	werr := writeall(path, spec);
	if(werr != nil)
		return "error: flag failed: " + werr;
	return "flagged " + uid + " " + spec + "\n";
}

# The flags the read-only view takes, as mail9p spells them; nil for
# any other (Deleted, Draft, Answered, and what is no flag).
flagname(t: string): string
{
	if(len t > 0 && t[0] == '\\')
		t = t[1:];
	case str->tolower(t) {
	"seen" =>
		return "Seen";
	"flagged" =>
		return "Flagged";
	}
	return nil;
}

# A uid is a decimal number: it is a directory's name under the box.
uidok(s: string): int
{
	if(len s == 0 || len s > 10)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

# A box is one name of boxes/ (mail9p shows the server's '/' as ':'):
# no slash, not . or .., no control character, of a length a name has.
boxok(s: string): int
{
	if(len s == 0 || len s > 255 || s == "." || s == "..")
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '/' || s[i] < ' ' || s[i] == 16r7f)
			return 0;
	return 1;
}

# Ensure `box` is the account's currently-selected mailbox.
selectbox(acct, box: string): string
{
	return writeall(MAILROOT + "/accounts/" + acct + "/ctl",
		"select " + box);
}

# UID directory names under a box (everything but the ctl file).
messageuids(boxpath: string): (list of string, string)
{
	(names, err) := listdir(boxpath);
	if(err != nil)
		return (nil, err);
	uids: list of string;
	for(; names != nil; names = tl names) {
		nm := hd names;
		if(nm == "ctl" || nm == "")
			continue;
		uids = nm :: uids;	# dirread order; reversed below
	}
	return (uids, nil);
}

# Account names under /mnt/mail/accounts.
listaccounts(): (list of string, string)
{
	return listdir(MAILROOT + "/accounts");
}

# The single configured account (or the first one).
firstaccount(): (string, string)
{
	(names, err) := listaccounts();
	if(err != nil)
		return ("", "cannot read mail accounts: " + err);
	if(names == nil)
		return ("", "no mail accounts configured " +
			"(add one in Keyring, then connect via /mnt/mail/ctl)");
	return (hd names, nil);
}

# ── small filesystem helpers ───────────────────────────────────

readfile(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return ("", sys->sprint("cannot open %s: %r", path));
	data := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		nb := sys->read(fd, buf[part:], len buf - part);
		if(nb < 0)
			return ("", sys->sprint("read %s: %r", path));
		if(nb == 0)
			break;
		whole := sys->utfbytes(buf, part + nb);
		data += string buf[0:whole];
		buf[0:] = buf[whole:part + nb];
		part += nb - whole;
	}
	return (data, nil);
}

writeall(path, data: string): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", path);
	b := array of byte data;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("write %s: %r", path);
	return nil;
}

listdir(path: string): (list of string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	names: list of string;
	for(;;) {
		(nd, dirs) := sys->dirread(fd);
		if(nd <= 0)
			break;
		for(i := 0; i < nd; i++)
			names = dirs[i].name :: names;
	}
	return (names, nil);
}

# ── string helpers ─────────────────────────────────────────────

# Trim leading/trailing whitespace (incl. the trailing newline file
# reads usually carry).
strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' ||
	    s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' ||
	    s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

strindex(s, sub: string): int
{
	n := len sub;
	if(n == 0)
		return 0;
	for(i := 0; i + n <= len s; i++)
		if(s[i:i+n] == sub)
			return i;
	return -1;
}
