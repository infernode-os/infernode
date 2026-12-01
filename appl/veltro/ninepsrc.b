implement Ninepsrc;

#
# ninepsrc - generic event-only MsgSrc bridging ANY 9P "events" file
#            into the /mnt/msg agent mailbox.
#
# This is the GENERIC, upstreamable source (lives in veltro alongside msg9p,
# not a one-off adapter). It bridges any 9P service that exposes a blocking
# "events" file (the standard Inferno park-and-wake event-file pattern) into
# the protocol-agnostic /mnt/msg mailbox. New services feed the
# agent by REGISTRATION/CONFIG ALONE — no per-service code:
#
#   echo 'register <name> /dis/veltro/ninepsrc.dis mount=tcp!host!port file=events name=<name>' > /mnt/msg/ctl
#
# It implements the MsgSrc interface (module/msgsrc.m) so msg9p loads it
# identically to every other source: load MsgSrc dispath; init(config);
# watch(updates, stop). Being event-only it declares CAP_WATCH only; the
# pull/send/reply/flag methods are safe no-ops.
#
# The inbound mapping is intentionally GENERIC: each newline-delimited line
# of the events file becomes one Message whose body is the raw line. The
# agent triages on body keywords downstream — this source does NOT parse any
# service-specific line grammar.
#
# Config schema (key=value tokens, whitespace-separated):
#   mount=    9P dial string to mount, e.g. tcp!127.0.0.1!6610 (required unless
#             the service is already mounted and you pass mounted=1)
#   mountpt=  where to mount it (default /n/<name>)
#   file=     path of the blocking events file under the mount (default "events")
#   name=     source name reported to msg9p / the agent (default "ninep")
#   urgent=   "1" to set FURGENT on every emitted message (default off)
#   mounted=  "1" if <mountpt> is already mounted by someone else; skip mount
#             and just open <mountpt>/<file> (default off — we mount it)
#   tsfield=  "unixnanos" or "unixsecs": derive the message timestamp from a
#             leading numeric token on each line instead of "now". Any other
#             value (or unset) uses the current time. (default unset)
#   urgentprefix=  single character; a line starting with it gets FURGENT
#             and the prefix stripped. Lets a service mark individual
#             events urgent (e.g. calendar9p's '!' for an imminent
#             meeting) without making the whole source urgent. (default unset)
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "daytime.m";
	daytime: Daytime;

include "msgsrc.m";

Ninepsrc: module {
	init:    fn(config: string): string;
	name:    fn(): string;
	capabilities: fn(): int;
	status:  fn(): string;
	close:   fn(): string;
	watch:   fn(updates: chan of ref MsgSrc->Notification, stop: chan of int): string;
	enumerate: fn(channel: string, count: int): (list of ref MsgSrc->Message, string);
	fetch:   fn(id: string): (ref MsgSrc->Message, string);
	search:  fn(query: string): (list of ref MsgSrc->Message, string);
	send:    fn(msg: ref MsgSrc->Message): string;
	reply:   fn(origid, body: string): string;
	setflag: fn(id: string, flag, add: int): string;
};

Message: import MsgSrc;
Notification: import MsgSrc;

# Configuration (parsed in init from the register config string).
srcname  := "ninep";
mountdial: string;	# 9P dial string (mount=)
mountpt:   string;	# mount point (mountpt=)
evfile    := "events";	# events file under the mount (file=)
urgent    := 0;		# set FURGENT on each message (urgent=1)
mounted   := 0;		# service already mounted; skip our mount (mounted=1)
tsfield:   string;	# unixnanos|unixsecs|"" — timestamp derivation
urgentprefix: string;	# per-line urgency marker character (urgentprefix=)

mountdone := 0;		# whether we have mounted (so close can clean up)
lasterr:   string;	# why nothing is being read now (nil: reading)
seq := 0;		# running counter for per-line unique ids

stderr: ref Sys->FD;

init(config: string): string
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	str = load String String->PATH;
	if(str == nil)
		return "ninepsrc: cannot load String";

	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return "ninepsrc: cannot load Daytime";

	srcname = "ninep";
	mountdial = nil;
	mountpt = nil;
	evfile = "events";
	urgent = 0;
	mounted = 0;
	tsfield = nil;
	mountdone = 0;
	lasterr = nil;
	seq = 0;

	# Parse key=value config.
	if((v := getcfg(config, "name")) != nil)
		srcname = v;
	mountdial = getcfg(config, "mount");
	mountpt = getcfg(config, "mountpt");
	if(mountpt == nil)
		mountpt = "/n/" + srcname;
	if((v = getcfg(config, "file")) != nil)
		evfile = v;
	if(getcfg(config, "urgent") == "1")
		urgent = 1;
	if(getcfg(config, "mounted") == "1")
		mounted = 1;
	tsfield = getcfg(config, "tsfield");
	urgentprefix = getcfg(config, "urgentprefix");

	if(!safesrcname(srcname))
		return "ninepsrc: config: unsafe source name";
	if(mountdial != nil && hascontrol(mountdial))
		return "ninepsrc: config: unsafe mount";
	if(!safemountpt(mountpt))
		return "ninepsrc: config: unsafe mountpt";
	if(!saferelfile(evfile))
		return "ninepsrc: config: unsafe file";
	if(tsfield != nil && tsfield != "" && tsfield != "unixnanos" && tsfield != "unixsecs")
		return "ninepsrc: config: unsafe tsfield";

	if(!mounted && mountdial == nil)
		return "ninepsrc: config: mount= required (or mounted=1 if pre-mounted)";

	return nil;
}

name(): string   { return srcname; }

# Event-only source: it pushes notifications (watch) and nothing else. It does
# not list history, fetch bodies, originate, reply, or track flags — so it
# declares CAP_WATCH only. msg9p / agents check the bit rather than calling a
# method that returns "not supported".
capabilities(): int { return MsgSrc->CAP_WATCH; }

status(): string {
	src := mountdial;
	if(mounted)
		src = "(pre-mounted)";
	st := sys->sprint("%s: 9P events %s/%s via %s", srcname, mountpt, evfile, src);
	if(lasterr != nil)
		st += " (not reading: " + lasterr + ")";
	return st;
}

# The mount is ours to drop when the source goes (it was left mounted,
# with its connection, for as long as msg9p ran).
close(): string
{
	dropmount();
	return nil;
}

dropmount()
{
	if(mountdone) {
		sys->unmount(nil, mountpt);
		mountdone = 0;
	}
}

# Mount the configured 9P service (no-auth) if we own the mount. Mirrors the
# `mount -A net!addr mountpt` path: dial, then sys->mount the dialled fd with
# no authentication (the target is an anon/localhost service). Idempotent.
domount(): string
{
	if(mounted || mountdone)
		return nil;

	dest := netmkaddr(mountdial, "net", "styx");
	(ok, c) := sys->dial(dest, nil);
	if(ok < 0)
		return sys->sprint("ninepsrc: cannot dial %s: %r", dest);

	ensuredir(mountpt);
	if(sys->mount(c.dfd, nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
		return sys->sprint("ninepsrc: mount %s at %s: %r", dest, mountpt);

	mountdone = 1;
	return nil;
}

# What the reader has for the watcher: a batch of the events file's
# lines, or what stopped it reading.
Ev: adt {
	data:	string;
	err:	string;
};

# Push interface. The events file is park-and-wake: a read returns the next
# event batch, and may wait for ever. So a process of its own reads
# (evreader), and watch waits for it and for `stop` together: told to stop,
# it kills the reader and returns. It used to read here and look at `stop`
# only between reads, so an unregistered source stayed in its read, with its
# descriptor and its mount, and whoever sent the stop waited with it.
watch(updates: chan of ref Notification, stop: chan of int): string
{
	rc := chan of ref Ev;
	pidc := chan of int;
	spawn evreader(rc, pidc);
	rpid := <-pidc;

	for(;;) alt {
	<-stop =>
		kill(rpid);
		return nil;
	e := <-rc =>
		if(e.err != nil) {
			if(!deliver(updates, stop, ref Notification("error", nil, e.err))) {
				kill(rpid);
				return nil;
			}
			continue;
		}
		# Split the batch into lines; emit one Message per non-empty line.
		(nil, lines) := sys->tokenize(e.data, "\n");
		for(; lines != nil; lines = tl lines) {
			line := strip(hd lines);
			if(line == "")
				continue;
			if(!deliver(updates, stop, ref Notification("new", mkmsg(line), ""))) {
				kill(rpid);
				return nil;
			}
		}
	}
}

# Hand a notification on, unless told to stop first (whoever takes them
# may have gone). Returns 0 if stopped.
deliver(updates: chan of ref Notification, stop: chan of int, n: ref Notification): int
{
	alt {
	updates <-= n =>
		return 1;
	<-stop =>
		return 0;
	}
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

# Mount the service, open <mountpt>/<file> once (long-lived fd: we do NOT
# open/close per event) and read it for ever. When the mount, the open or
# two reads in a row fail, the reason is kept for status() and given to the
# watcher once (it was repeated every second, or only printed), a mount of
# our own is dropped so that the service is dialled again (a peer that had
# hung up left the dead mount there for good, with status saying nothing of
# it), and the next try is after a wait that grows to five seconds.
evreader(rc: chan of ref Ev, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);

	evpath := mountpt + "/" + evfile;
	sys->fprint(stderr, "ninepsrc: watch start; reading %s (name=%s urgent=%d)\n",
		evpath, srcname, urgent);

	buf := array[16384] of byte;
	fd: ref Sys->FD;
	fails := 0;
	wait := 500;

	for(;;) {
		if(mountdone == 0 && mounted == 0) {
			if((e := domount()) != nil) {
				wait = trouble(rc, e, wait);
				continue;
			}
		}

		if(fd == nil) {
			fd = sys->open(evpath, Sys->OREAD);
			if(fd == nil) {
				e := sys->sprint("ninepsrc: cannot open %s: %r", evpath);
				dropmount();
				wait = trouble(rc, e, wait);
				continue;
			}
		}

		n := sys->read(fd, buf, len buf);	# blocks until next event(s)
		if(n <= 0) {
			fd = nil;	# reopen next iteration
			if(++fails >= 2) {
				# Two consecutive failures: say so and start again.
				fails = 0;
				dropmount();
				wait = trouble(rc, sys->sprint("%s: read %s failed", srcname, evpath), wait);
			} else
				sys->sleep(200);
			continue;
		}
		fails = 0;
		wait = 500;
		lasterr = nil;
		rc <-= ref Ev(string buf[0:n], nil);
	}
}

# Keep the reason, tell the watcher if it is news, wait; returns the next wait.
trouble(rc: chan of ref Ev, e: string, wait: int): int
{
	if(e != lasterr) {
		lasterr = e;
		sys->fprint(stderr, "%s\n", e);
		rc <-= ref Ev(nil, e);
	}
	sys->sleep(wait);
	if(wait < 5000)
		wait *= 2;
	return wait;
}

# Generic line -> Message mapping. The body is the RAW line. The subject is a
# short generic summary (the line truncated). The id is a per-line unique
# running counter prefixed with the source name. The timestamp is RFC 3339
# now, unless tsfield is configured and a leading numeric token is present.
mkmsg(line: string): ref Message
{
	flags := MsgSrc->FUNREAD;
	if(urgent)
		flags |= MsgSrc->FURGENT;
	if(urgentprefix != nil && len line > 1 && line[0] == urgentprefix[0]) {
		flags |= MsgSrc->FURGENT;
		line = strip(line[1:]);
	}

	ts := derivetime(line);

	subj := line;
	if(len subj > 80)
		subj = subj[:80] + "...";

	id := sys->sprint("%s-%d", srcname, seq++);

	return ref Message(
		id,		# id (per-line unique)
		srcname,	# source
		srcname,	# channel
		srcname,	# sender (the service)
		"",		# recipient
		subj,		# subject (generic summary)
		line,		# body (raw line)
		ts,		# timestamp (RFC 3339)
		"",		# threadid
		"",		# replyto
		flags,		# flags
		"");		# headers
}

# Derive an RFC 3339 timestamp. If tsfield requests it and the line begins with
# a numeric token, interpret it as unix seconds/nanoseconds. Otherwise use now.
derivetime(line: string): string
{
	if(tsfield == "unixnanos" || tsfield == "unixsecs") {
		(tok, nil) := splitword(strip(line));
		secs := parseunixsecs(tok, tsfield);
		if(secs > 0)
			return isotime(secs);
	}
	return isotime(daytime->now());
}

# Parse a leading numeric token into unix seconds. For unixnanos, divide by 1e9.
# Returns 0 if the token is not a plausible numeric timestamp.
parseunixsecs(tok, mode: string): int
{
	if(tok == "")
		return 0;
	for(i := 0; i < len tok; i++)
		if(tok[i] < '0' || tok[i] > '9')
			return 0;
	# big to tolerate nanosecond magnitudes.
	v := big tok;
	if(mode == "unixnanos")
		v /= big 1000000000;
	return int v;
}

# --- pull/send/reply/flag: event-only source, safe no-ops ---
enumerate(nil: string, nil: int): (list of ref Message, string) { return (nil, nil); }
fetch(nil: string): (ref Message, string) { return (nil, "ninepsrc: fetch not supported"); }
search(nil: string): (list of ref Message, string) { return (nil, nil); }
send(nil: ref Message): string { return "ninepsrc: send not supported (event-only)"; }
reply(nil, nil: string): string { return "ninepsrc: reply not supported (event-only)"; }
setflag(nil: string, nil, nil: int): string { return nil; }

# --- helpers ---

isotime(unixsecs: int): string
{
	tm := daytime->gmt(unixsecs);
	return sys->sprint("%04d-%02d-%02dT%02d:%02d:%02d.000Z",
		tm.year + 1900, tm.mon + 1, tm.mday, tm.hour, tm.min, tm.sec);
}

# getcfg: extract the value of key= from a whitespace-separated config string.
# Same shape as the email source's parser.
getcfg(config, key: string): string
{
	target := key + "=";
	tlen := len target;
	i := 0;
	for(;;) {
		while(i < len config && (config[i] == ' ' || config[i] == '\t'))
			i++;
		if(i >= len config)
			return nil;
		if(i + tlen <= len config && config[i:i+tlen] == target) {
			start := i + tlen;
			end := start;
			while(end < len config && config[end] != ' ' && config[end] != '\t')
				end++;
			return config[start:end];
		}
		while(i < len config && config[i] != ' ' && config[i] != '\t')
			i++;
	}
}

safesrcname(s: string): int
{
	if(s == nil || s == "" || s == "." || s == "..")
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.')
			continue;
		return 0;
	}
	return 1;
}

safemountpt(path: string): int
{
	return safepath(path, 1, 1);
}

saferelfile(path: string): int
{
	return safepath(path, 0, 0);
}

safepath(path: string, absolute, require_n: int): int
{
	if(path == nil || path == "" || hascontrol(path))
		return 0;
	if(absolute) {
		if(path[0] != '/')
			return 0;
		if(require_n && !(path == "/n" || hasprefix(path, "/n/")))
			return 0;
	} else if(path[0] == '/')
		return 0;

	part := "";
	start := 0;
	if(absolute)
		start = 1;
	for(i := start; i <= len path; i++) {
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
		if(s[i] <= ' ' || s[i] == 16r7f)
			return 1;
	return 0;
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[:len prefix] == prefix;
}

netmkaddr(addr, net, svc: string): string
{
	if(net == nil)
		net = "net";
	(n, nil) := sys->tokenize(addr, "!");
	if(n <= 1){
		if(svc == nil)
			return sys->sprint("%s!%s", net, addr);
		return sys->sprint("%s!%s!%s", net, addr, svc);
	}
	if(svc == nil || n > 2)
		return addr;
	return sys->sprint("%s!%s", addr, svc);
}

ensuredir(path: string)
{
	fd := sys->create(path, Sys->OREAD, Sys->DMDIR | 8r777);
	if(fd != nil)
		fd = nil;
}

strip(s: string): string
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

splitword(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], s[i+1:]);
	return (s, "");
}
