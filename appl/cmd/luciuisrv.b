implement Luciuisrv;

#
# luciuisrv - Lucifer UI Styx Server
#
# Synthetic 9P filesystem serving /mnt/ui/ for the Lucifer GUI.
# Three-zone layout: conversation, presentation, context.
# All UI state lives here; renderers are just views into this namespace.
#
# Filesystem layout:
#   /mnt/ui/
#       ctl                          global control
#       event                        global events (blocking read; a queue per open)
#       notification                 write-once-read-once
#       toast                        write-once-read-once
#       activity/
#           current                  read: current id, write: switch
#           {id}/
#               label                read/write
#               status               read/write
#               urgency              read/write (0=normal, 1=attention, 2=urgent)
#               event                per-activity blocking read (a queue per open)
#               conversation/
#                   ctl              write new messages
#                   input            user text (blocking read)
#                   0, 1, 2...       numbered message files
#               presentation/
#                   ctl              create/remove artifacts
#                   current          currently centered artifact id
#                   {artifact-id}/
#                       type         artifact type
#                       label        display name
#                       data         structured content (rw; a write at offset 0
#                                    replaces it, one after adds to it)
#               context/
#                   ctl              update resources/gaps/bg tasks
#                   resources/
#                       0, 1...      resource entries
#                   gaps/
#                       0, 1...      gap entries
#                   background/
#                       0, 1...      background task entries
#
# A ctl file takes one request a write.  A request longer than one 9P
# message arrives as several, each but the last full: they are gathered
# on the fid and run as one request (see dowrite).
#
# Usage:
#   luciuisrv              mount at /mnt/ui
#   luciuisrv -m /mnt/ui   legacy mount point
#   luciuisrv -D           debug tracing
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;

include "draw.m";

include "arg.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg: import styxservers;

include "string.m";
	str: String;

Luciuisrv: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
};

# --- File types (low 8 bits of qid path) ---
Qroot:		con 0;
Qctl:		con 1;
Qevent:		con 2;
Qnotification:	con 3;
Qtoast:		con 4;
Qactdir:	con 5;	# /activity/
Qactcurrent:	con 6;	# /activity/current
Qact:		con 7;	# /activity/{id}/
Qactlabel:	con 8;
Qactstatus:	con 9;
Qactevent:	con 10;
Qconvdir:	con 11;	# conversation/
Qconvctl:	con 12;
Qconvinput:	con 13;
Qconvmsg:	con 14;	# numbered message
Qpresdir:	con 15;	# presentation/
Qpresctl:	con 16;
Qprescurrent:	con 17;
Qartdir:	con 18;	# {artifact-id}/
Qarttype:	con 19;
Qartlabel:	con 20;
Qartdata:	con 21;
Qctxdir:	con 22;	# context/
Qctxctl:	con 23;
Qresdir:	con 24;	# resources/
Qresentry:	con 25;
Qgapdir:	con 26;	# gaps/
Qgapentry:	con 27;
Qbgdir:		con 28;	# background/
Qbgentry:	con 29;
Qcatalogdir:	con 30;	# catalog/   (global, not per-activity)
Qcatalogentry:	con 31;
Qartdispath:	con 32;	# presentation/<id>/dispath  (app type only)
Qartappstatus:	con 33;	# presentation/<id>/appstatus (app type only)
Qacturgency:	con 34;	# /activity/{id}/urgency

# --- QID encoding ---
# 64-bit path: [activity_id:16][sub_id:16][unused:24][filetype:8]
# activity_id: 0 for global files
# sub_id: message number, artifact index, resource index, etc.

MKPATH(actid, subid, ft: int): big
{
	return (big actid << 32) | big (subid << 16) | big ft;
}

ACTID(path: big): int
{
	return int (path >> 32) & 16rFFFF;
}

SUBID(path: big): int
{
	return (int (path >> 16)) & 16rFFFF;
}

FTYPE(path: big): int
{
	return int path & 16rFF;
}

# --- Data types ---

ConvMsg: adt {
	role:	string;		# human | veltro
	text:	string;
	using:	string;		# comma-separated resource paths
	dtype:	string;		# "" (normal) | "dialogue" | "form"
	title:	string;		# dialogue tile title
	progress: string;	# "0"-"100" percentage, "" = no progress bar
	options: string;	# comma-separated options for form
};

Artifact: adt {
	id:	string;
	atype:	string;		# table | chart | map | doc | app | ...
	label:	string;
	data:	string;		# structured content
	idx:	int;		# index in artifacts array
	dispath:   string;	# "/dis/wm/clock.dis"  (type=app only)
	appstatus: string;	# "launching"|"running"|"dead"  (type=app only)
	written:   big;		# bytes written to data since a write at offset 0
	held:      array of byte;	# their tail not yet in data: a rune cut by
				# the message's end, a final newline
};

Resource: adt {
	path:	string;
	label:	string;
	rtype:	string;		# sensor | db | api | ...
	status:	string;		# streaming | stale | offline
	latency: string;
	via:	string;
	staleFor: string;
	lastused: int;		# sys->millisec() timestamp of last activity (0 = never)
};

Gap: adt {
	desc:	string;
	relevance: string;	# high | medium | low
};

BgTask: adt {
	label:	string;
	status:	string;		# live | done | error
	progress: string;	# percentage or empty
};

CatalogEntry: adt {
	name:	string;		# display label
	desc:	string;		# one-line description
	rtype:	string;		# compute | docs | service | data | tool
	mount:	string;		# dial address (e.g. tcp!host!port)
	mntpath: string;	# local mount path, "" = not mounted (runtime state)
};

Activity: adt {
	id:	int;
	label:	string;
	status:	string;		# active | working | idle
	urgency: int;		# 0=normal, 1=attention, 2=urgent

	# Conversation
	messages: array of ref ConvMsg;
	nmsg:	int;
	inputq:	list of string;

	# Presentation
	currentArtifact: string;
	artifacts: array of ref Artifact;
	nart:	int;

	# Context
	resources: array of ref Resource;
	nres:	int;
	gaps:	array of ref Gap;
	ngaps:	int;
	bgtasks: array of ref BgTask;
	nbg:	int;

	# Event buffering: queue of undelivered events (nil if empty).
	# Prevents events from being lost when nslistener is between
	# reads (processing the previous event).  List preserves order
	# so rapid sequences like "new X" / "X" / "current" all arrive.
	pendingevent: list of string;
};

# --- Pending read for blocking files ---
# A message being read from conversation/input: one message per fid, over as
# many reads as it takes (a read is at most msize, 8K), then end of file.
InputRead: adt {
	fid:	int;
	rest:	array of byte;
};
inputreads: list of ref InputRead;

# The longest message a writer may post to conversation/input.
MAXINPUT: con 1024*1024;

# Fids whose request (a ctl command, an input message) was refused part
# way through: what else is written on one is refused too, until it is
# clunked, so the tail of a refused request is never taken for a
# request of its own.
refusedfids: list of int;

PendingRead: adt {
	fid:	int;
	tag:	int;
	m:	ref Tmsg.Read;
	ft:	int;		# file type
	actid:	int;		# activity id
	next:	cyclic ref PendingRead;
};

# --- Globals ---
# Standard error as it is when a message is printed: the serve loop's new
# descriptor group frees a copy taken at start, and the next file opened
# takes its number (llmsrv_retry_fd_test.sh has the same fault in llmsrv).
stderr(): ref Sys->FD
{
	return sys->fildes(2);
}
user: string;
vers: int;

activities: array of ref Activity;
nact: int;
nextactid: int;
currentact: int;		# id of current activity

# Available resources catalog (loaded once at init from /lib/veltro/resources/)
catalog: array of ref CatalogEntry;
ncat: int;

# Blocking read queues
notifyq: list of string;
toastq: list of string;
pending: ref PendingRead;	# linked list of pending reads

# Per-fid event queues — each open of /mnt/ui/event gets its own buffer
# so that pushglobalevent reliably delivers to ALL subscribers.
EventSub: adt {
	fid:	int;
	events:	list of string;
	next:	cyclic ref EventSub;
};
eventsubs: ref EventSub;

# The same for each open of an activity's event file: every reader has
# its own queue, so two (Lucifer's, a task tool waiting on a task's
# reply) both hear each event rather than one taking it from the other.
# Events with no reader at all wait in the activity's pendingevent for
# the first to open it.
ActSub: adt {
	fid:	int;
	actid:	int;
	events:	list of string;
	n:	int;
};
actsubs: list of ref ActSub;
MAXACTQ: con 512;	# a reader that never reads keeps the newest

# --- Module loading ---

nomod(s: string)
{
	sys->fprint(stderr(), "luciuisrv: can't load %s: %r\n", s);
	raise "fail:load";
}

usage()
{
	sys->fprint(stderr(), "Usage: luciuisrv [-D] [-m mountpoint]\n");
	raise "fail:usage";
}

# --- Catalog loading ---

# Parse one .resource file (key=value, one per line) and append to catalog.
parseresource(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return;
	buf := array[4096] of byte;
	n := sys->read(fd, buf, len buf);
	fd = nil;
	if(n <= 0)
		return;
	content := string buf[0:n];

	name := ""; desc := ""; rtype := ""; mount := "";
	i := 0;
	while(i < len content) {
		j := i;
		while(j < len content && content[j] != '\n')
			j++;
		line := content[i:j];
		if(hasprefix(line, "name="))
			name = line[5:];
		else if(hasprefix(line, "desc="))
			desc = line[5:];
		else if(hasprefix(line, "type="))
			rtype = line[5:];
		else if(hasprefix(line, "mount="))
			mount = line[6:];
		i = j + 1;
	}

	if(name == "")
		return;
	if(ncat >= len catalog) {
		nc := array[len catalog * 2] of ref CatalogEntry;
		nc[0:] = catalog[0:ncat];
		catalog = nc;
	}
	catalog[ncat++] = ref CatalogEntry(name, desc, rtype, mount, "");
}

# Load catalog from /lib/veltro/resources/*.resource at startup.
# Non-fatal if directory doesn't exist (empty catalog).
loadcatalog()
{
	catalog = array[16] of ref CatalogEntry;
	ncat = 0;
	fd := sys->open("/lib/veltro/resources", Sys->OREAD);
	if(fd == nil)
		return;
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			nm := dirs[i].name;
			if(len nm < 9 || nm[len nm - 9:] != ".resource")
				continue;
			parseresource("/lib/veltro/resources/" + nm);
		}
	}
	fd = nil;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);

	styx = load Styx Styx->PATH;
	if(styx == nil)
		nomod(Styx->PATH);
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		nomod(Styxservers->PATH);
	styxservers->init(styx);

	str = load String String->PATH;
	if(str == nil)
		nomod(String->PATH);

	arg := load Arg Arg->PATH;
	if(arg == nil)
		nomod(Arg->PATH);
	arg->init(args);

	mountpt := "/mnt/ui";

	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mountpt = arg->earg();
		* =>	usage();
		}
	arg = nil;

	# Initialize state
	activities = array[16] of ref Activity;
	nact = 0;
	nextactid = 0;
	currentact = -1;
	vers = 0;

	# Load available resources catalog from /lib/veltro/resources/
	loadcatalog();

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr(), "luciuisrv: can't create pipe: %r\n");
		raise "fail:pipe";
	}

	navops := chan of ref Navop;
	spawn navigator(navops);

	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	fds[0] = nil;

	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, navops);
	<-pidc;

	ensuredir(mountpt);

	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(stderr(), "luciuisrv: mount failed: %r\n");
		raise "fail:mount";
	}
}

# --- Activity management ---

# The limit is on activities that are open.  Closed ones stay in the
# table (their ids are not used again, and their status says closed) and
# used to count against it for ever: sixty-four tasks made, whatever had
# become of them, and no more until a restart.
newactivity(label: string): ref Activity
{
	open := 0;
	for(i := 0; i < nact; i++)
		if(activities[i].status != "hidden")
			open++;
	if(open >= MAX_ACTIVITIES || nextactid > 16rFFFF)	# an id is 16 bits of a qid
		return nil;
	id := nextactid++;
	a := ref Activity(
		id, label, "active",
		0,					# urgency
		array[32] of ref ConvMsg, 0, nil,	# conversation
		"", array[16] of ref Artifact, 0,	# presentation
		array[16] of ref Resource, 0,		# resources
		array[8] of ref Gap, 0,			# gaps
		array[8] of ref BgTask, 0,		# bgtasks
		nil					# pendingevent
	);

	if(nact >= len activities) {
		na := array[len activities * 2] of ref Activity;
		na[0:] = activities[0:nact];
		activities = na;
	}
	activities[nact++] = a;

	if(currentact < 0)
		currentact = id;

	vers++;
	return a;
}

findactivity(id: int): ref Activity
{
	for(i := 0; i < nact; i++)
		if(activities[i].id == id)
			return activities[i];
	return nil;
}

findactidx(id: int): int
{
	for(i := 0; i < nact; i++)
		if(activities[i].id == id)
			return i;
	return -1;
}

# --- Conversation ---

# Upper bounds to prevent unbounded memory growth from malicious clients.
MAX_MESSAGES: con 10000;
MAX_ARTIFACTS: con 256;
MAX_RESOURCES: con 256;
MAX_GAPS: con 64;
MAX_BGTASKS: con 64;
MAX_ACTIVITIES: con 64;
MAX_DATA_SIZE: con 1048576;	# 1MB max per write to prevent memory exhaustion
MAX_QUEUE_DEPTH: con 256;	# max pending notifications/toasts

addmessage(a: ref Activity, role, text, using, dtype, title, progress, options: string): int
{
	if(a.nmsg >= MAX_MESSAGES)
		return -1;
	if(a.nmsg >= len a.messages) {
		# Double, but seed from empty when the array was cleared to nil
		# (conversation/ctl "clear", INFR-131) — otherwise len*2 stays 0
		# and the index below runs off a zero-length array. Skip the copy
		# when there is nothing to carry over (nil array can't be sliced).
		newcap := len a.messages * 2;
		if(newcap == 0)
			newcap = 32;	# initial capacity, matches activity creation
		nm := array[newcap] of ref ConvMsg;
		if(a.nmsg > 0)
			nm[0:] = a.messages[0:a.nmsg];
		a.messages = nm;
	}
	idx := a.nmsg;
	a.messages[a.nmsg++] = ref ConvMsg(role, text, using, dtype, title, progress, options);
	vers++;
	return idx;
}

# --- Artifact management ---

findartifact(a: ref Activity, id: string): ref Artifact
{
	for(i := 0; i < a.nart; i++)
		if(a.artifacts[i].id == id)
			return a.artifacts[i];
	return nil;
}

findartidx(a: ref Activity, id: string): int
{
	for(i := 0; i < a.nart; i++)
		if(a.artifacts[i].id == id)
			return i;
	return -1;
}

# autocenter: after deleting the artifact at oldidx, select the nearest
# remaining artifact as current.  Fires "presentation current" so that
# lucifer's handleprescurrent() restores the correct z-order.
autocenter(a: ref Activity, oldidx: int)
{
	if(a.nart <= 0)
		return;
	# Prefer the artifact that slid into the deleted position (i.e. the
	# next one), or the last one if we deleted the tail.
	newidx := oldidx;
	if(newidx >= a.nart)
		newidx = a.nart - 1;
	a.currentArtifact = a.artifacts[newidx].id;
	pushevent(a.id, "presentation current");
}

addartifact(a: ref Activity, id, atype, label: string): ref Artifact
{
	if(a.nart >= MAX_ARTIFACTS)
		return nil;
	if(a.nart >= len a.artifacts) {
		na := array[len a.artifacts * 2 + 8] of ref Artifact;
		na[0:] = a.artifacts[0:a.nart];
		a.artifacts = na;
	}
	art := ref Artifact(id, atype, label, "", a.nart, "", "", big 0, nil);
	a.artifacts[a.nart++] = art;
	vers++;
	return art;
}

# A write to an artifact's data file.  Content longer than one 9P
# message comes as several writes, each at the offset the last ended
# at: the first (offset 0) replaces the data, the rest add to it.  Each
# used to replace it, so a plumbed README showed only its last 8K, and
# only its last line once laid out.  A rune cut by a message's end is
# held until the next one completes it, as is a final newline (one
# write's trailing newline is not the data's, as for the other files;
# one between two writes is).
writeartdata(art: ref Artifact, off: big, b: array of byte): string
{
	base := "";
	if(off == big 0) {
		art.held = nil;
		art.written = big 0;
	} else if(off == art.written)
		base = art.data;
	else
		return "data written out of order";
	nb := array[len art.held + len b] of byte;
	nb[0:] = art.held;
	nb[len art.held:] = b;
	n := sys->utfbytes(nb, len nb);
	if(n > 0 && nb[n-1] == byte '\n')
		n--;
	if(len base + n > MAX_DATA_SIZE)
		return "artifact data too large";
	art.held = nb[n:];
	art.written += big len b;
	art.data = base + string nb[0:n];
	return nil;
}

# Append s to the end of list l (FIFO queue push).
#
# Stored in true FIFO order — oldest at head, newest at tail. Earlier
# revisions cons'd to the front O(1) and expected callers to qrev() on
# every drain. That only delivers the right element on the FIRST read:
# for [E3,E2,E1] (cons order) qrev gives [E1,E2,E3] -> take E1; on the
# next read qrev([E2,E3]) flips it back to [E3,E2] -> take E3 instead
# of E2. INFR-36.
#
# Walks the list to find the tail (O(n)); event queues here stay short
# and writes are far less frequent than the bug surface (rapid theme
# switches, batched activity events) is wide.
qpush(l: list of string, s: string): list of string
{
	if(l == nil)
		return s :: nil;
	return hd l :: qpush(tl l, s);
}

# --- Event dispatch ---

pushevent(actid: int, msg: string)
{
	# Wake pending readers on activity event file; queue it for every
	# other reader of it; with no reader, keep it for the first to open
	# it (prevents streaming update events from being dropped).
	delivered: list of int;
	prev: ref PendingRead;
	p := pending;
	while(p != nil) {
		next := p.next;
		if(p.ft == Qactevent && p.actid == actid) {
			data := array of byte (msg + "\n");
			srv_reply_read(p, data);
			delivered = p.fid :: delivered;
			# Remove from list
			if(prev == nil)
				pending = next;
			else
				prev.next = next;
			p = next;
			continue;
		}
		prev = p;
		p = next;
	}
	subs := 0;
	for(sl := actsubs; sl != nil; sl = tl sl) {
		sub := hd sl;
		if(sub.actid != actid)
			continue;
		subs++;
		if(inlist(sub.fid, delivered))
			continue;
		sub.events = qpush(sub.events, msg);
		if(++sub.n > MAXACTQ) {
			sub.events = tl sub.events;
			sub.n--;
		}
	}
	if(subs == 0 && delivered == nil) {
		a := findactivity(actid);
		if(a != nil) {
			a.pendingevent = qpush(a.pendingevent, msg);
			if(qlen(a.pendingevent) > MAXACTQ)	# no reader: keep the newest
				a.pendingevent = tl a.pendingevent;
		}
	}
}

# The first reader of an activity's event file takes what waited for one.
openactsub(fid, actid: int)
{
	q: list of string;
	n := 0;
	first := 1;
	for(sl := actsubs; sl != nil; sl = tl sl)
		if((hd sl).actid == actid)
			first = 0;
	a := findactivity(actid);
	if(first && a != nil) {
		q = a.pendingevent;
		a.pendingevent = nil;
		for(l := q; l != nil; l = tl l)
			n++;
	}
	actsubs = ref ActSub(fid, actid, q, n) :: actsubs;
}

findactsub(fid: int): ref ActSub
{
	for(sl := actsubs; sl != nil; sl = tl sl)
		if((hd sl).fid == fid)
			return hd sl;
	return nil;
}

# A reader gone: when it was the activity's last, what it had not read
# waits for the next to open the file, as it would had it never opened.
removeactsub(fid: int)
{
	gone: ref ActSub;
	keep: list of ref ActSub;
	for(sl := actsubs; sl != nil; sl = tl sl)
		if((hd sl).fid != fid)
			keep = hd sl :: keep;
		else
			gone = hd sl;
	actsubs = keep;
	if(gone == nil || gone.events == nil)
		return;
	for(sl = actsubs; sl != nil; sl = tl sl)
		if((hd sl).actid == gone.actid)
			return;
	a := findactivity(gone.actid);
	if(a == nil)
		return;
	q := gone.events;
	for(l := a.pendingevent; l != nil; l = tl l)
		q = qpush(q, hd l);
	a.pendingevent = q;
}

# Every reader of the activity's event file loses what it has not read.
clearactsubs(actid: int)
{
	for(sl := actsubs; sl != nil; sl = tl sl)
		if((hd sl).actid == actid) {
			(hd sl).events = nil;
			(hd sl).n = 0;
		}
}

pushglobalevent(msg: string)
{
	# Track which fids received the event directly via pending read.
	delivered: list of int;
	prev: ref PendingRead;
	p := pending;
	while(p != nil) {
		next := p.next;
		if(p.ft == Qevent) {
			data := array of byte (msg + "\n");
			srv_reply_read(p, data);
			delivered = p.fid :: delivered;
			if(prev == nil)
				pending = next;
			else
				prev.next = next;
			p = next;
			continue;
		}
		prev = p;
		p = next;
	}
	# Buffer the event for any subscriber that wasn't pending.
	s := eventsubs;
	while(s != nil) {
		if(!inlist(s.fid, delivered)) {
			s.events = appendstr(s.events, msg);
			if(qlen(s.events) > MAXACTQ)	# a reader that never reads keeps the newest
				s.events = tl s.events;
		}
		s = s.next;
	}
}

inlist(v: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == v)
			return 1;
	return 0;
}

srv_g: ref Styxserver;

srv_reply_read(p: ref PendingRead, data: array of byte)
{
	# Streaming queues (Qevent, Qnotification, Qtoast) — reply with the
	# raw bytes directly.  Going through styxservers->readbytes slices
	# data by p.m.offset, which advances past the end after the first
	# successful read and returns 0 bytes thereafter (EOF), breaking
	# every long-lived consumer's read loop.  See INFR-28.
	srv_g.reply(ref Rmsg.Read(p.m.tag, data));
}

addpending(fid, tag, ft, actid: int, m: ref Tmsg.Read)
{
	p := ref PendingRead(fid, tag, m, ft, actid, pending);
	pending = p;
}

findeventsub(fid: int): ref EventSub
{
	s := eventsubs;
	while(s != nil) {
		if(s.fid == fid)
			return s;
		s = s.next;
	}
	return nil;
}

removeeventsub(fid: int)
{
	prev: ref EventSub;
	s := eventsubs;
	while(s != nil) {
		next := s.next;
		if(s.fid == fid) {
			if(prev == nil)
				eventsubs = next;
			else
				prev.next = next;
			return;
		}
		prev = s;
		s = next;
	}
}

# Send EOF (0-byte Rread) to any existing pending readers for the activity
# event file of the given actid: a write of the file (a flush) ends them.
kickpendingevent(actid: int)
{
	prev: ref PendingRead;
	p := pending;
	empty := array[0] of byte;
	while(p != nil) {
		next := p.next;
		if(p.ft == Qactevent && p.actid == actid) {
			srv_g.reply(styxservers->readbytes(p.m, empty));
			if(prev == nil)
				pending = next;
			else
				prev.next = next;
			p = next;
			continue;
		}
		prev = p;
		p = next;
	}
}

cancelpending(tag: int)
{
	prev: ref PendingRead;
	p := pending;
	while(p != nil) {
		if(p.tag == tag) {
			if(prev == nil)
				pending = p.next;
			else
				prev.next = p.next;
			return;
		}
		prev = p;
		p = p.next;
	}
}

# --- Serve loop ---

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver,
	pidc: chan of int, navops: chan of ref Navop)
{
	pidc <-= sys->pctl(Sys->FORKNS|Sys->NEWFD, 1::2::srv.fd.fd::nil);
	srv_g = srv;

Serve:
	while((gm := <-tchan) != nil) {
		pick m := gm {
		Readerror =>
			sys->fprint(stderr(), "luciuisrv: fatal read error: %s\n", m.error);
			break Serve;

		Flush =>
			cancelpending(m.oldtag);
			srv.reply(ref Rmsg.Flush(m.tag));

		Open =>
			c := srv.getfid(m.fid);
			if(c == nil) {
				srv.open(m);
				break;
			}
			mode := styxservers->openmode(m.mode);
			if(mode < 0) {
				srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
				break;
			}
			qid := Qid(c.path, 0, c.qtype);
			c.open(mode, qid);
			srv.reply(ref Rmsg.Open(m.tag, qid, srv.iounit()));
			# Register per-fid event subscription for reliable broadcast
			if(FTYPE(c.path) == Qevent)
				eventsubs = ref EventSub(m.fid, nil, eventsubs);
			if(FTYPE(c.path) == Qactevent)
				openactsub(m.fid, ACTID(c.path));

		Read =>
			(c, err) := srv.canread(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(c.qtype & Sys->QTDIR) {
				srv.read(m);
				break;
			}
			doread(srv, m, c);

		Write =>
			(c, merr) := srv.canwrite(m);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(m.tag, merr));
				break;
			}
			dowrite(srv, m, c);

		Clunk =>
			# A message written to conversation/input is whole now.
			cf := srv.getfid(m.fid);
			if(cf != nil && FTYPE(cf.path) == Qconvinput) {
				if(cf.data != nil)
					postinput(ACTID(cf.path), string cf.data);
				cf.data = nil;
				dropinputread(m.fid);
			}
			# So is a ctl request whose last piece was a full message.
			if(cf != nil && isctl(FTYPE(cf.path)) && cf.data != nil) {
				cerr := runctl(FTYPE(cf.path), ACTID(cf.path), cf.data);
				if(cerr != nil)
					sys->fprint(stderr(), "luciuisrv: ctl request refused at close: %s\n", cerr);
				cf.data = nil;
			}
			unrefuse(m.fid);
			# Remove pending reads for this fid
			prev: ref PendingRead;
			p := pending;
			while(p != nil) {
				next := p.next;
				if(p.fid == m.fid) {
					if(prev == nil)
						pending = next;
					else
						prev.next = next;
					p = next;
					continue;
				}
				prev = p;
				p = next;
			}
			# Remove event subscription for this fid
			removeeventsub(m.fid);
			removeactsub(m.fid);
			srv.clunk(m);

		Remove =>
			srv.remove(m);

		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

# --- Read handling ---

doread(srv: ref Styxserver, m: ref Tmsg.Read, c: ref Fid)
{
	ft := FTYPE(c.path);
	actid := ACTID(c.path);
	subid := SUBID(c.path);

	case ft {
	Qctl =>
		info := "";
		if(nact > 0) {
			info = "activities:";
			for(i := 0; i < nact; i++)
				info += " " + string activities[i].id;
			info += "\n";
		}
		info += "current: " + string currentact + "\n";
		srv.reply(styxservers->readbytes(m, array of byte info));

	Qevent =>
		# Return buffered event for this fid if available; otherwise block.
		# CRITICAL: Qevent / Qnotification / Qtoast are streaming queues —
		# each read returns the next queued message in full.  Must reply
		# with Rmsg.Read directly, NOT via styxservers->readbytes(m, data)
		# which slices `data` according to m.offset.  After the first
		# successful read the kernel-side fid offset is past the end of
		# the previous event's bytes, so the next read via readbytes
		# returns 0 bytes (EOF) — that broke every consumer's reader
		# loop after one event (INFR-28 root cause).
		s := findeventsub(m.fid);
		if(s != nil && s.events != nil) {
			# s.events is in FIFO order (head = oldest). INFR-36.
			data := array of byte (hd s.events + "\n");
			s.events = tl s.events;
			srv.reply(ref Rmsg.Read(m.tag, data));
		} else {
			addpending(m.fid, m.tag, Qevent, 0, m);
		}

	Qnotification =>
		if(notifyq == nil) {
			srv.reply(ref Rmsg.Read(m.tag, nil));
		} else {
			data := array of byte (hd notifyq + "\n");
			notifyq = tl notifyq;
			srv.reply(ref Rmsg.Read(m.tag, data));
		}

	Qtoast =>
		if(toastq == nil) {
			srv.reply(ref Rmsg.Read(m.tag, nil));
		} else {
			data := array of byte (hd toastq + "\n");
			toastq = tl toastq;
			srv.reply(ref Rmsg.Read(m.tag, data));
		}

	Qactcurrent =>
		srv.reply(styxservers->readbytes(m, array of byte (string currentact + "\n")));

	Qactlabel =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.label + "\n")));

	Qactstatus =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.status + "\n")));

	Qacturgency =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (string a.urgency + "\n")));

	Qactevent =>
		# This reader's next event, or wait for one.  A stream: the
		# reply ignores the offset (INFR-28).  Queues are FIFO (head =
		# oldest). INFR-36.
		sub := findactsub(m.fid);
		ea := findactivity(actid);
		if(sub != nil && sub.events != nil) {
			srv.reply(ref Rmsg.Read(m.tag, array of byte (hd sub.events + "\n")));
			sub.events = tl sub.events;
			sub.n--;
		} else if(ea == nil || ea.status == "hidden") {
			# Closed: there will be none.  (A read made after the
			# close waited for ever.)
			srv.reply(ref Rmsg.Read(m.tag, nil));
		} else
			addpending(m.fid, m.tag, Qactevent, actid, m);

	Qconvinput =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		if(findinputread(m.fid) != nil) {
			# The rest of this fid's message, then end of file.
			srv.reply(inputchunk(m));
		} else if(a.status == "hidden") {
			# Closed: nothing more will come.
			srv.reply(ref Rmsg.Read(m.tag, nil));
		} else if(a.inputq == nil) {
			# Blocking read
			addpending(m.fid, m.tag, Qconvinput, actid, m);
		} else {
			# inputq is in FIFO order (head = oldest). INFR-36.
			startinputread(m.fid, hd a.inputq);
			a.inputq = tl a.inputq;
			srv.reply(inputchunk(m));
		}

	Qconvmsg =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nmsg) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		msg := a.messages[subid];
		text := "role=" + msg.role;
		if(msg.using != nil && msg.using != "")
			text += " using=" + msg.using;
		if(msg.dtype != nil && msg.dtype != "")
			text += " dtype=" + msg.dtype;
		if(msg.title != nil && msg.title != "")
			text += " title=" + msg.title;
		if(msg.progress != nil && msg.progress != "")
			text += " progress=" + msg.progress;
		if(msg.options != nil && msg.options != "")
			text += " options=" + msg.options;
		text += " text=" + msg.text + "\n";
		srv.reply(styxservers->readbytes(m, array of byte text));

	Qprescurrent =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.currentArtifact + "\n")));

	Qarttype =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.artifacts[subid].atype + "\n")));

	Qartlabel =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.artifacts[subid].label + "\n")));

	Qartdata =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte a.artifacts[subid].data));

	Qartdispath =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.artifacts[subid].dispath + "\n")));

	Qartappstatus =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		srv.reply(styxservers->readbytes(m, array of byte (a.artifacts[subid].appstatus + "\n")));

	Qresentry =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nres) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		r := a.resources[subid];
		text := "path=" + r.path + " label=" + r.label + " type=" + r.rtype + " status=" + r.status;
		if(r.latency != "")
			text += " latency=" + r.latency;
		if(r.via != "")
			text += " via=" + r.via;
		if(r.staleFor != "")
			text += " staleFor=" + r.staleFor;
		if(r.lastused != 0)
			text += " lastused=" + string r.lastused;
		text += "\n";
		srv.reply(styxservers->readbytes(m, array of byte text));

	Qgapentry =>
		a := findactivity(actid);
		if(a == nil || subid >= a.ngaps) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		g := a.gaps[subid];
		text := "desc=" + g.desc + " relevance=" + g.relevance + "\n";
		srv.reply(styxservers->readbytes(m, array of byte text));

	Qbgentry =>
		a := findactivity(actid);
		if(a == nil || subid >= a.nbg) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		bg := a.bgtasks[subid];
		text := "label=" + bg.label + " status=" + bg.status;
		if(bg.progress != "")
			text += " progress=" + bg.progress;
		text += "\n";
		srv.reply(styxservers->readbytes(m, array of byte text));

	Qcatalogentry =>
		if(subid >= ncat) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		e := catalog[subid];
		text := "name=" + e.name + " desc=" + e.desc + " type=" + e.rtype;
		if(e.mntpath != "")
			text += " mntpath=" + e.mntpath;
		text += "\n";
		srv.reply(styxservers->readbytes(m, array of byte text));

	* =>
		srv.reply(ref Rmsg.Error(m.tag, Eperm));
	}
}

# --- Write handling ---

# Answer every read waiting on an activity with end of file.
endpending(actid: int)
{
	prev: ref PendingRead;
	for(p := pending; p != nil; p = p.next) {
		if(p.actid == actid) {
			if(prev == nil)
				pending = p.next;
			else
				prev.next = p.next;
			srv_g.reply(ref Rmsg.Read(p.m.tag, nil));
			continue;
		}
		prev = p;
	}
}

# Post a message written to an activity's conversation/input: to the first
# reader waiting for one, or to the queue.
postinput(actid: int, data: string)
{
	a := findactivity(actid);
	if(a == nil)
		return;
	if(len data > 0 && data[len data - 1] == '\n')
		data = data[0:len data - 1];
	delivered := 0;
	prev: ref PendingRead;
	for(p := pending; p != nil; p = p.next) {
		if(p.ft == Qconvinput && p.actid == actid) {
			if(prev == nil)
				pending = p.next;
			else
				prev.next = p.next;
			startinputread(p.fid, data);
			srv_g.reply(inputchunk(p.m));
			delivered = 1;
			break;	# deliver to first waiter only
		}
		prev = p;
	}
	if(!delivered)
		a.inputq = appendstr(a.inputq, data);
	pushevent(actid, "input");
}

findinputread(fid: int): ref InputRead
{
	for(l := inputreads; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

startinputread(fid: int, msg: string)
{
	dropinputread(fid);
	inputreads = ref InputRead(fid, array of byte (msg + "\n")) :: inputreads;
}

dropinputread(fid: int)
{
	kept: list of ref InputRead;
	for(l := inputreads; l != nil; l = tl l)
		if((hd l).fid != fid)
			kept = hd l :: kept;
	inputreads = kept;
}

# The next piece of the message a fid is reading; nothing once it is all read.
inputchunk(m: ref Tmsg.Read): ref Rmsg.Read
{
	r := findinputread(m.fid);
	if(r == nil || len r.rest == 0)
		return ref Rmsg.Read(m.tag, nil);
	n := len r.rest;
	if(n > m.count)
		n = m.count;
	d := r.rest[0:n];
	r.rest = r.rest[n:];
	return ref Rmsg.Read(m.tag, d);
}

dowrite(srv: ref Styxserver, m: ref Tmsg.Write, c: ref Fid)
{
	ft := FTYPE(c.path);
	actid := ACTID(c.path);

	# A closed activity takes no more writes: its arrays are freed, and
	# its agent, still working when it was closed, kept writing to them
	# (resources, artifacts), which crashed the server and with it the UI.
	if(actid > 0 && (ca := findactivity(actid)) != nil && ca.status == "hidden") {
		srv.reply(ref Rmsg.Error(m.tag, "activity closed"));
		return;
	}

	if(len m.data > MAX_DATA_SIZE) {
		srv.reply(ref Rmsg.Error(m.tag, "write too large"));
		return;
	}

	if(inlist(m.fid, refusedfids)) {
		srv.reply(ref Rmsg.Error(m.tag, "request refused"));
		return;
	}

	# One request to a ctl file is one write, which the mount driver
	# sends as several messages when it is longer than one, each but the
	# last full.  They are gathered on the fid and run as one request at
	# the first that is not full (at the clunk, if the last was).  Each
	# message used to be run as a command of its own: a long request was
	# cut short, and its tail, which is the writer's text (a model's
	# reply, an artifact's content), was run as a second command.
	if(isctl(ft)) {
		if(len c.data + len m.data > MAX_DATA_SIZE) {
			c.data = nil;
			refusedfids = m.fid :: refusedfids;
			srv.reply(ref Rmsg.Error(m.tag, "ctl request too long"));
			return;
		}
		whole := m.data;
		if(len c.data > 0) {
			whole = array[len c.data + len m.data] of byte;
			whole[0:] = c.data;
			whole[len c.data:] = m.data;
		}
		if(len m.data >= srv.iounit()) {
			c.data = whole;
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
			return;
		}
		c.data = nil;
		err := runctl(ft, actid, whole);
		if(err != nil)
			srv.reply(ref Rmsg.Error(m.tag, err));
		else
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
		return;
	}

	data := string m.data;
	# Strip trailing newline
	if(len data > 0 && data[len data - 1] == '\n')
		data = data[0:len data - 1];

	case ft {
	Qnotification =>
		data = safeeventtext(data);
		if(qlen(notifyq) >= MAX_QUEUE_DEPTH) {
			srv.reply(ref Rmsg.Error(m.tag, "notification queue full"));
			return;
		}
		notifyq = appendstr(notifyq, data);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qtoast =>
		data = safeeventtext(data);
		if(qlen(toastq) >= MAX_QUEUE_DEPTH) {
			srv.reply(ref Rmsg.Error(m.tag, "toast queue full"));
			return;
		}
		toastq = appendstr(toastq, data);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qactcurrent =>
		id := strtoint(data);
		na := findactivity(id);
		if(id < 0 || na == nil || na.status == "hidden") {
			srv.reply(ref Rmsg.Error(m.tag, "unknown activity"));
			break;
		}
		currentact = id;
		vers++;
		pushglobalevent("activity " + data);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qactevent =>
		# Write to the event file = flush: discard buffered events and kick
		# any pending readers so they exit.  Used by tests to ensure a clean
		# event queue before triggering a specific event they want to observe.
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		a.pendingevent = nil;
		clearactsubs(actid);
		kickpendingevent(actid);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qactlabel =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		a.label = safeattrtext(data);
		vers++;
		pushevent(actid, "label");
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qactstatus =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		# Closed is final: the agent of a task closed while it worked kept
		# writing its status ("working", a tool's name), which undid the
		# close, so it was never stopped and its tab came back.
		if(a.status == "hidden") {
			srv.reply(ref Rmsg.Error(m.tag, "activity closed"));
			break;
		}
		# "hidden" is how a closed activity is marked, and closing one is
		# "activity delete" on the global ctl, which also ends its readers
		# and frees what it held.  Written here it was taken: an agent's
		# status is a tool's name while the tool runs, so a model that
		# called a tool named "hidden" closed its own conversation.
		st := safeattrtext(data);
		if(st == "hidden") {
			srv.reply(ref Rmsg.Error(m.tag, "hidden is not a status: close an activity with activity delete"));
			break;
		}
		a.status = st;
		vers++;
		pushevent(actid, "status");
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qacturgency =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		a.urgency = strtoint(data);
		if(a.urgency < 0) a.urgency = 0;
		if(a.urgency > 2) a.urgency = 2;
		vers++;
		pushevent(actid, "urgency");
		pushglobalevent("activity urgency " + string actid);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qconvinput =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		# A write larger than msize arrives in pieces: gather them on the
		# fid, and post the message when it is clunked (postinput).  Each
		# piece used to be a message of its own, so a long paste became
		# several turns, each a fragment.
		if(len c.data + len m.data > MAXINPUT) {
			# Refused whole: the pieces taken so far used to be posted
			# when the file was closed, as the human's message.
			c.data = nil;
			refusedfids = m.fid :: refusedfids;
			srv.reply(ref Rmsg.Error(m.tag, "message too long"));
			break;
		}
		if(qlen(a.inputq) >= MAX_QUEUE_DEPTH) {
			c.data = nil;
			refusedfids = m.fid :: refusedfids;
			srv.reply(ref Rmsg.Error(m.tag, "input queue full"));
			break;
		}
		nd := array[len c.data + len m.data] of byte;
		nd[0:] = c.data;
		nd[len c.data:] = m.data;
		c.data = nd;
		srv.reply(ref Rmsg.Write(m.tag, len m.data));
		# A piece shorter than a full message is the write's last: post it
		# now, not at the clunk, which is not always prompt.
		if(len m.data < srv.iounit()) {
			msg := string c.data;
			c.data = nil;
			postinput(actid, msg);
		}

	Qprescurrent =>
		a := findactivity(actid);
		if(a == nil) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		if(!validid(data) || findartifact(a, data) == nil) {
			srv.reply(ref Rmsg.Error(m.tag, "unknown artifact"));
			break;
		}
		a.currentArtifact = data;
		vers++;
		pushevent(actid, "presentation current");
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qartdata =>
		a := findactivity(actid);
		subid := SUBID(c.path);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		err := writeartdata(a.artifacts[subid], m.offset, m.data);
		if(err != nil) {
			srv.reply(ref Rmsg.Error(m.tag, err));
			break;
		}
		vers++;
		pushevent(actid, "presentation " + a.artifacts[subid].id);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	Qartappstatus =>
		a := findactivity(actid);
		subid := SUBID(c.path);
		if(a == nil || subid >= a.nart) {
			srv.reply(ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		a.artifacts[subid].appstatus = safeattrtext(data);
		vers++;
		pushevent(actid, "presentation app " + a.artifacts[subid].id + " status=" + a.artifacts[subid].appstatus);
		srv.reply(ref Rmsg.Write(m.tag, len m.data));

	* =>
		srv.reply(ref Rmsg.Error(m.tag, Eperm));
	}
}

isctl(ft: int): int
{
	return ft == Qctl || ft == Qconvctl || ft == Qpresctl || ft == Qctxctl;
}

unrefuse(fid: int)
{
	kept: list of int;
	for(l := refusedfids; l != nil; l = tl l)
		if(hd l != fid)
			kept = hd l :: kept;
	refusedfids = kept;
}

# Run one whole request to a ctl file: nil, or why it is refused.
runctl(ft, actid: int, raw: array of byte): string
{
	data := string raw;
	if(len data > 0 && data[len data - 1] == '\n')
		data = data[0:len data - 1];
	if(ft == Qctl)
		return globalctl(data);
	a := findactivity(actid);
	if(a == nil)
		return Enotfound;
	# closed since the request's first piece was taken
	if(a.status == "hidden")
		return "activity closed";
	err: string;
	case ft {
	Qconvctl =>
		err = convctl(a, data);
		if(err != nil) {
			# Log rejected ctl writes: a 9P write error here is otherwise
			# easy to miss because sh's `> ` redirect swallows it, so a bad
			# write parses as a no-op and the caller assumes success
			# (INFR-131). The operator at least sees the cause in the log.
			shown := data;
			if(len shown > 200)
				shown = shown[0:200] + "...";
			sys->fprint(stderr(), "luciuisrv: convctl rejected %q: %s\n", shown, err);
		}
	Qpresctl =>
		err = presctl(a, data);
	Qctxctl =>
		err = ctxctl(a, data);
	}
	return err;
}

# --- Ctl command handlers ---

globalctl(data: string): string
{
	if(hasprefix(data, "catalog mounted ")) {
		rest := data[len "catalog mounted ":];
		attrs := parseattrs(rest);
		mname := getattr(attrs, "name");
		mpath := getattr(attrs, "path");
		if(mname != nil && mname != "") {
			for(i := 0; i < ncat; i++) {
				if(catalog[i].name == mname) {
					catalog[i].mntpath = mpath;
					break;
				}
			}
			if(nact > 0)
				pushevent(activities[0].id, "catalog");
		}
		return nil;
	}
	if(hasprefix(data, "catalog unmounted ")) {
		mname := data[len "catalog unmounted ":];
		for(i := 0; i < ncat; i++) {
			if(catalog[i].name == mname) {
				catalog[i].mntpath = "";
				break;
			}
		}
		if(nact > 0)
			pushevent(activities[0].id, "catalog");
		return nil;
	}
	if(data == "newtask") {
		a := newactivity("New task");
		if(a == nil)
			return "too many activities";
		pushglobalevent("newtask " + string a.id);
		return nil;
	}
	if(hasprefix(data, "activity create ")) {
		label := safeattrtext(data[len "activity create ":]);
		a := newactivity(label);
		if(a == nil)
			return "too many activities";
		pushglobalevent("activity new " + string a.id);
		return nil;
	}
	if(hasprefix(data, "activity delete ")) {
		idstr := data[len "activity delete ":];
		id := strtoint(idstr);
		if(id < 0)
			return "bad activity id";
		idx := findactidx(id);
		if(idx < 0)
			return "unknown activity: " + idstr;
		# Activity 0 is the session's own conversation: everything else is
		# made from it and reports to it, and nothing can make another.
		if(id == 0)
			return "activity 0 cannot be closed";
		if(activities[idx].status == "hidden")
			return nil;	# closed already
		# Mark as hidden and free heavy data to prevent memory leak.
		activities[idx].status = "hidden";
		activities[idx].messages = nil;
		activities[idx].nmsg = 0;
		activities[idx].artifacts = nil;
		activities[idx].nart = 0;
		activities[idx].resources = nil;
		activities[idx].nres = 0;
		activities[idx].gaps = nil;
		activities[idx].ngaps = 0;
		activities[idx].bgtasks = nil;
		activities[idx].nbg = 0;
		activities[idx].pendingevent = nil;
		clearactsubs(id);
		activities[idx].inputq = nil;
		# Its readers are told it is gone (end of file): a task's agent
		# blocked reading its input used to wait for ever, and every closed
		# task kept its agent, tool server and model session running.
		endpending(id);
		# The current activity is never a closed one.
		if(currentact == id)
			currentact = 0;
		vers++;
		pushglobalevent("activity delete " + idstr);
		return nil;
	}
	return "unknown ctl command: " + data;
}

convctl(a: ref Activity, data: string): string
{
	# Non-destructive reset: clear an activity's accumulated conversation
	# messages without deleting the activity itself. Needed so the meta-agent
	# (A0, which can't be deleted) can be reset between scenarios — e.g. the
	# eval harness's cross-scenario state isolation (INFR-131). Mirrors the
	# `activity delete` reset (messages = nil; nmsg = 0), minus the deletion.
	# The "conversation clear" event lets watchers (lucibridge, taskboard)
	# reset their message indices.
	if(data == "clear") {
		a.messages = nil;
		a.nmsg = 0;
		vers++;
		pushevent(a.id, "conversation clear");
		return nil;
	}

	# In-place update of an existing message (for streaming token updates
	# and dialogue tile field changes like progress or clearing options).
	# Format: "update idx=N text=..." or "update idx=N progress=50"
	if(hasprefix(data, "update ")) {
		attrs := parseattrs(data[len "update ":]);
		idx := strtoint(getattr(attrs, "idx"));
		if(idx < 0 || idx >= a.nmsg)
			return "bad idx";
		# In Limbo, nil == "" for strings, so getattr returning ""
		# is indistinguishable from "key not found". We need hasattr
		# to check whether a key was actually present in the update.
		if(hasattr(attrs, "text"))
			a.messages[idx].text = getattr(attrs, "text");
		if(hasattr(attrs, "progress"))
			a.messages[idx].progress = safeattrtext(getattr(attrs, "progress"));
		if(hasattr(attrs, "title"))
			a.messages[idx].title = safeattrtext(getattr(attrs, "title"));
		if(hasattr(attrs, "options"))
			a.messages[idx].options = safeattrtext(getattr(attrs, "options"));
		if(hasattr(attrs, "dtype")) {
			dt := safeattrtext(getattr(attrs, "dtype"));
			if(dt != "" && !validdtype(dt))
				return "invalid dtype";
			a.messages[idx].dtype = dt;
		}
		vers++;
		pushevent(a.id, "conversation update " + string idx);
		return nil;
	}

	# Parse key=value pairs
	attrs := parseattrs(data);
	role := getattr(attrs, "role");
	text := getattr(attrs, "text");
	using := getattr(attrs, "using");
	dtype := getattr(attrs, "dtype");
	title := getattr(attrs, "title");
	progress := getattr(attrs, "progress");
	options := getattr(attrs, "options");

	if(role == nil || role == "")
		return "missing role";
	role = safeattrtext(role);
	if(!validrole(role))
		return "invalid role";
	if(text == nil)
		text = "";
	using = safeattrtext(using);
	dtype = safeattrtext(dtype);
	title = safeattrtext(title);
	progress = safeattrtext(progress);
	options = safeattrtext(options);
	if(dtype != nil && dtype != "" && !validdtype(dtype))
		return "invalid dtype";

	idx := addmessage(a, role, text, using, dtype, title, progress, options);
	if(idx < 0)
		return "message limit exceeded";
	pushevent(a.id, "conversation " + string idx);
	return nil;
}

presctl(a: ref Activity, data: string): string
{
	if(hasprefix(data, "create ")) {
		rest := data[len "create ":];
		attrs := parseattrs(rest);
		id := getattr(attrs, "id");
		if(id != nil && !validid(id))
			return "invalid artifact id: " + id;
		atype := getattr(attrs, "type");
		label := getattr(attrs, "label");
		dispath := getattr(attrs, "dis");
		if(id == nil || id == "")
			return "missing id";
		# the directory's own files: an artifact so named is never reached
		if(id == "ctl" || id == "current")
			return "invalid artifact id: " + id;
		if(atype == nil || atype == "")
			atype = "text";
		atype = safeattrtext(atype);
		if(!validleaf(atype))
			return "invalid artifact type";
		if(label == nil)
			label = id;
		label = safeattrtext(label);
		dispath = safeattrtext(dispath);
		# Lucifer loads an app's path only from where GUI apps are kept
		# (its validdispath); one from anywhere else is refused here too,
		# before it is stored and announced.
		if(dispath != nil && dispath != "" && !validapppath(dispath))
			return "invalid app path: " + dispath;
		if(findartifact(a, id) != nil)
			return "artifact already exists: " + id;
		art := addartifact(a, id, atype, label);
		if(art == nil)
			return "too many artifacts";
		if(dispath != nil && dispath != "")
			art.dispath = dispath;
		# data= is a terminal attribute (value extends to end of string).
		# Used to pass launch args to GUI apps (e.g. "-c 1 -E" for xenith).
		d := getattr(attrs, "data");
		if(d != nil && d != "")
			art.data = d;
		if(atype == "app") {
			art.appstatus = "launching";
			# Global event carries the activity ID so lucifer can
			# launch the app in the correct activity regardless of
			# which activity the user is currently viewing.
			pushglobalevent("applaunch " + string a.id + " " + id);
		}
		pushevent(a.id, "presentation new " + id);
		return nil;
	}
	if(hasprefix(data, "update ")) {
		rest := data[len "update ":];
		attrs := parseattrs(rest);
		id := getattr(attrs, "id");
		if(id == nil || id == "")
			return "missing id";
		art := findartifact(a, id);
		if(art == nil)
			return "unknown artifact: " + id;
		d := getattr(attrs, "data");
		if(d != nil) {
			art.data = d;
			art.held = nil;
			art.written = big 0;
		}
		l := getattr(attrs, "label");
		if(l != nil)
			art.label = safeattrtext(l);
		t := getattr(attrs, "type");
		if(t != nil) {
			t = safeattrtext(t);
			if(!validleaf(t))
				return "invalid artifact type";
			art.atype = t;
		}
		vers++;
		pushevent(a.id, "presentation " + id);
		return nil;
	}
	if(hasprefix(data, "append ")) {
		attrs := parseattrs(data[len "append ":]);
		id := getattr(attrs, "id");
		chunk := getattr(attrs, "data");
		if(id == nil || id == "")
			return "missing id";
		art := findartifact(a, id);
		if(art == nil)
			return "unknown artifact: " + id;
		if(chunk != nil) {
			if(len art.data + len chunk > MAX_DATA_SIZE)
				return "artifact data too large";
			art.data += chunk;
		}
		vers++;
		pushevent(a.id, "presentation " + id);
		return nil;
	}
	if(hasprefix(data, "center ")) {
		rest := data[len "center ":];
		attrs := parseattrs(rest);
		id := getattr(attrs, "id");
		if(id == nil || id == "")
			id = rest;	# plain "center foo"
		if(findartifact(a, id) == nil)
			return "unknown artifact: " + id;
		a.currentArtifact = id;
		vers++;
		pushevent(a.id, "presentation current");
		return nil;
	}
	if(hasprefix(data, "delete ")) {
		attrs := parseattrs(data[len "delete ":]);
		id := getattr(attrs, "id");
		if(id == nil || id == "")
			return "missing id";
		idx := findartidx(a, id);
		if(idx < 0)
			return "unknown artifact: " + id;
		# Shift remaining artifacts left (same pattern as gap resolve).
		# NOTE: open fids holding stale SUBID values will reference wrong
		# artifacts after this shift.  Safe in practice: all tools close
		# fids immediately after writing.
		a.artifacts[idx:] = a.artifacts[idx+1:a.nart];
		a.nart--;
		a.artifacts[a.nart] = nil;
		if(a.currentArtifact == id) {
			a.currentArtifact = "";
			# Auto-center the nearest remaining artifact so the
			# presentation zone doesn't go blank with a hidden app.
			autocenter(a, idx);
		}
		vers++;
		pushevent(a.id, "presentation delete " + id);
		return nil;
	}
	if(hasprefix(data, "close ")) {
		# asks the app, which may have changes not saved: the artifact
		# goes when the app has (lucifer's appreaper)
		id := getattr(parseattrs(data[len "close ":]), "id");
		if(id == nil || id == "")
			return "missing id";
		if(findartifact(a, id) == nil)
			return "unknown artifact: " + id;
		pushevent(a.id, "presentation close " + id);
		return nil;
	}
	if(hasprefix(data, "kill ")) {
		attrs := parseattrs(data[len "kill ":]);
		id := getattr(attrs, "id");
		if(id == nil || id == "")
			return "missing id";
		if(findartifact(a, id) == nil)
			return "unknown artifact: " + id;
		# Emit kill event first so lucifer can terminate the process
		pushevent(a.id, "presentation kill " + id);
		# Then delete the artifact slot
		idx := findartidx(a, id);
		if(idx >= 0) {
			a.artifacts[idx:] = a.artifacts[idx+1:a.nart];
			a.nart--;
			a.artifacts[a.nart] = nil;
			if(a.currentArtifact == id) {
				a.currentArtifact = "";
				autocenter(a, idx);
			}
			vers++;
			pushevent(a.id, "presentation delete " + id);
		}
		return nil;
	}
	if(hasprefix(data, "appstatus ")) {
		attrs := parseattrs(data[len "appstatus ":]);
		id := getattr(attrs, "id");
		status := getattr(attrs, "status");
		if(id == nil || id == "")
			return "missing id";
		art := findartifact(a, id);
		if(art == nil)
			return "unknown artifact: " + id;
		if(status != nil)
			art.appstatus = safeattrtext(status);
		vers++;
		pushevent(a.id, "presentation app " + id + " status=" + art.appstatus);
		return nil;
	}
	return "unknown presentation command: " + data;
}

sortresources(a: ref Activity)
{
	# Insertion sort resources by lastused descending (most recently used first).
	for(i := 1; i < a.nres; i++) {
		r := a.resources[i];
		j := i - 1;
		while(j >= 0 && a.resources[j].lastused < r.lastused) {
			a.resources[j + 1] = a.resources[j];
			j--;
		}
		a.resources[j + 1] = r;
	}
}

ctxctl(a: ref Activity, data: string): string
{
	if(hasprefix(data, "resource add ")) {
		rest := data[len "resource add ":];
		attrs := parseattrs(rest);
		path := getattr(attrs, "path");
		label := getattr(attrs, "label");
		rtype := getattr(attrs, "type");
		status := getattr(attrs, "status");
		latency := getattr(attrs, "latency");
		via := getattr(attrs, "via");
		if(path == nil || path == "")
			return "missing path";
		if(!validctxpath(path))
			return "invalid resource path";
		if(label == nil)
			label = path;
		if(rtype == nil)
			rtype = "unknown";
		if(status == nil)
			status = "idle";
		label = safeattrtext(label);
		rtype = safeattrtext(rtype);
		status = safeattrtext(status);
		latency = safeattrtext(latency);
		via = safeattrtext(via);
		if(a.nres >= MAX_RESOURCES)
			return "too many resources";
		if(a.nres >= len a.resources) {
			nr := array[len a.resources * 2 + 8] of ref Resource;
			nr[0:] = a.resources[0:a.nres];
			a.resources = nr;
		}
		a.resources[a.nres++] = ref Resource(path, label, rtype, status, latency, via, "", 0);
		vers++;
		pushevent(a.id, "context resources");
		return nil;
	}
	if(hasprefix(data, "resource update ")) {
		rest := data[len "resource update ":];
		attrs := parseattrs(rest);
		path := getattr(attrs, "path");
		if(path == nil || path == "")
			return "missing path";
		if(!validctxpath(path))
			return "invalid resource path";
		found := 0;
		for(i := 0; i < a.nres; i++) {
			if(a.resources[i].path == path) {
				s := getattr(attrs, "status");
				if(s != nil)
					a.resources[i].status = safeattrtext(s);
				sf := getattr(attrs, "staleFor");
				if(sf != nil)
					a.resources[i].staleFor = safeattrtext(sf);
				l := getattr(attrs, "latency");
				if(l != nil)
					a.resources[i].latency = safeattrtext(l);
				v := getattr(attrs, "via");
				if(v != nil)
					a.resources[i].via = safeattrtext(v);
				found = 1;
				break;
			}
		}
		if(!found)
			return "unknown resource: " + path;
		vers++;
		pushevent(a.id, "context resources");
		return nil;
	}
	if(hasprefix(data, "resource upsert ")) {
		rest := data[len "resource upsert ":];
		attrs := parseattrs(rest);
		path := getattr(attrs, "path");
		if(path == nil || path == "")
			return "missing path";
		if(!validctxpath(path))
			return "invalid resource path";
		found := -1;
		for(i := 0; i < a.nres; i++) {
			if(a.resources[i].path == path) {
				found = i;
				break;
			}
		}
		if(found >= 0) {
			l := getattr(attrs, "label");
			if(l != nil)
				a.resources[found].label = safeattrtext(l);
			t := getattr(attrs, "type");
			if(t != nil)
				a.resources[found].rtype = safeattrtext(t);
			s := getattr(attrs, "status");
			if(s != nil)
				a.resources[found].status = safeattrtext(s);
			v := getattr(attrs, "via");
			if(v != nil)
				a.resources[found].via = safeattrtext(v);
		} else {
			label := getattr(attrs, "label");
			rtype := getattr(attrs, "type");
			status := getattr(attrs, "status");
			via := getattr(attrs, "via");
			if(label == nil) label = path;
			if(rtype == nil) rtype = "unknown";
			if(status == nil) status = "idle";
			label = safeattrtext(label);
			rtype = safeattrtext(rtype);
			status = safeattrtext(status);
			via = safeattrtext(via);
			if(a.nres >= MAX_RESOURCES)
				return "too many resources";
			if(a.nres >= len a.resources) {
				nr := array[len a.resources * 2 + 8] of ref Resource;
				nr[0:] = a.resources[0:a.nres];
				a.resources = nr;
			}
			a.resources[a.nres++] = ref Resource(path, label, rtype, status, nil, via, "", 0);
		}
		# Always update lastused + resort — upsert implies activity
		for(j := 0; j < a.nres; j++) {
			if(a.resources[j].path == path) {
				a.resources[j].lastused = sys->millisec();
				break;
			}
		}
		sortresources(a);
		vers++;
		pushevent(a.id, "context resources");
		return nil;
	}
	if(hasprefix(data, "resource remove ")) {
		rest := data[len "resource remove ":];
		path := rest;
		found := 0;
		for(i := 0; i < a.nres; i++) {
			if(a.resources[i].path == path) {
				a.resources[i:] = a.resources[i+1:a.nres];
				a.nres--;
				a.resources[a.nres] = nil;
				found = 1;
				break;
			}
		}
		if(!found)
			return "unknown resource: " + path;
		vers++;
		pushevent(a.id, "context resources");
		return nil;
	}
	if(hasprefix(data, "resource activity ")) {
		path := data[len "resource activity ":];
		if(!validctxpath(path))
			return "invalid resource path";
		found := 0;
		for(i := 0; i < a.nres; i++) {
			if(a.resources[i].path == path) {
				a.resources[i].lastused = sys->millisec();
				sortresources(a);
				found = 1;
				break;
			}
		}
		if(!found)
			return "unknown resource: " + path;
		vers++;
		pushevent(a.id, "context resources");
		return nil;
	}
	if(hasprefix(data, "gap add ")) {
		rest := data[len "gap add ":];
		attrs := parseattrs(rest);
		desc := getattr(attrs, "desc");
		relevance := getattr(attrs, "relevance");
		if(desc == nil || desc == "")
			return "missing desc";
		if(relevance == nil)
			relevance = "medium";
		desc = safeattrtext(desc);
		relevance = safeattrtext(relevance);
		if(a.ngaps >= MAX_GAPS)
			return "too many gaps";
		if(a.ngaps >= len a.gaps) {
			ng := array[len a.gaps * 2 + 8] of ref Gap;
			ng[0:] = a.gaps[0:a.ngaps];
			a.gaps = ng;
		}
		a.gaps[a.ngaps++] = ref Gap(desc, relevance);
		vers++;
		pushevent(a.id, "context gaps");
		return nil;
	}
	if(hasprefix(data, "gap remove ")) {
		rest := data[len "gap remove ":];
		idx := strtoint(rest);
		if(idx < 0 || idx >= a.ngaps)
			return "bad gap index";
		a.gaps[idx:] = a.gaps[idx+1:a.ngaps];
		a.ngaps--;
		a.gaps[a.ngaps] = nil;
		vers++;
		pushevent(a.id, "context gaps");
		return nil;
	}
	if(hasprefix(data, "gap upsert ")) {
		rest := data[len "gap upsert ":];
		attrs := parseattrs(rest);
		desc := getattr(attrs, "desc");
		relevance := getattr(attrs, "relevance");
		if(desc == nil || desc == "")
			return "missing desc";
		if(relevance == nil || relevance == "")
			relevance = "medium";
		desc = safeattrtext(desc);
		relevance = safeattrtext(relevance);
		# Find existing gap with same desc
		found := -1;
		for(i := 0; i < a.ngaps; i++) {
			if(a.gaps[i].desc == desc) {
				found = i;
				break;
			}
		}
		if(found >= 0) {
			# Update relevance in-place
			a.gaps[found].relevance = relevance;
		} else {
			# Append new gap
			if(a.ngaps >= MAX_GAPS)
				return "too many gaps";
			if(a.ngaps >= len a.gaps) {
				ng := array[len a.gaps * 2 + 8] of ref Gap;
				ng[0:] = a.gaps[0:a.ngaps];
				a.gaps = ng;
			}
			a.gaps[a.ngaps++] = ref Gap(desc, relevance);
		}
		vers++;
		pushevent(a.id, "context gaps");
		return nil;
	}
	if(hasprefix(data, "gap resolve ")) {
		rest := data[len "gap resolve ":];
		attrs := parseattrs(rest);
		desc := getattr(attrs, "desc");
		if(desc == nil || desc == "")
			return "missing desc";
		desc = safeattrtext(desc);
		found := -1;
		for(i := 0; i < a.ngaps; i++) {
			if(a.gaps[i].desc == desc) {
				found = i;
				break;
			}
		}
		if(found < 0)
			return "gap not found: " + desc;
		a.gaps[found:] = a.gaps[found+1:a.ngaps];
		a.ngaps--;
		a.gaps[a.ngaps] = nil;
		vers++;
		pushevent(a.id, "context gaps");
		return nil;
	}
	if(hasprefix(data, "bg add ")) {
		rest := data[len "bg add ":];
		attrs := parseattrs(rest);
		label := getattr(attrs, "label");
		status := getattr(attrs, "status");
		if(label == nil || label == "")
			return "missing label";
		if(status == nil)
			status = "idle";
		label = safeattrtext(label);
		status = safeattrtext(status);
		if(a.nbg >= MAX_BGTASKS)
			return "too many background tasks";
		if(a.nbg >= len a.bgtasks) {
			nb := array[len a.bgtasks * 2 + 8] of ref BgTask;
			nb[0:] = a.bgtasks[0:a.nbg];
			a.bgtasks = nb;
		}
		a.bgtasks[a.nbg++] = ref BgTask(label, status, "");
		vers++;
		pushevent(a.id, "context background");
		return nil;
	}
	if(hasprefix(data, "bg update ")) {
		rest := data[len "bg update ":];
		# "bg update 0 progress=67"
		(ntok, toks) := sys->tokenize(rest, " \t");
		if(ntok < 2)
			return "usage: bg update <idx> key=value...";
		idx := strtoint(hd toks);
		if(idx < 0 || idx >= a.nbg)
			return "bad bg task index";
		# Parse remaining as attrs
		rem := "";
		for(t := tl toks; t != nil; t = tl t) {
			if(rem != "")
				rem += " ";
			rem += hd t;
		}
		attrs := parseattrs(rem);
		s := getattr(attrs, "status");
		if(s != nil)
			a.bgtasks[idx].status = safeattrtext(s);
		p := getattr(attrs, "progress");
		if(p != nil)
			a.bgtasks[idx].progress = safeattrtext(p);
		l := getattr(attrs, "label");
		if(l != nil)
			a.bgtasks[idx].label = safeattrtext(l);
		vers++;
		pushevent(a.id, "context background");
		return nil;
	}
	if(hasprefix(data, "bg remove ")) {
		rest := data[len "bg remove ":];
		idx := strtoint(rest);
		if(idx < 0 || idx >= a.nbg)
			return "bad bg task index";
		a.bgtasks[idx:] = a.bgtasks[idx+1:a.nbg];
		a.nbg--;
		a.bgtasks[a.nbg] = nil;
		vers++;
		pushevent(a.id, "context background");
		return nil;
	}
	return "unknown context command: " + data;
}

# --- Directory generation ---

dir(qid: Sys->Qid, name: string, length: big, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.length = length;
	return d;
}

dirgen(p: big): (ref Sys->Dir, string)
{
	ft := FTYPE(p);
	actid := ACTID(p);
	subid := SUBID(p);

	case ft {
	Qroot =>
		return (dir(Qid(p, vers, Sys->QTDIR), "/", big 0, 8r755), nil);
	Qctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);
	Qevent =>
		return (dir(Qid(p, vers, Sys->QTFILE), "event", big 0, 8r444), nil);
	Qnotification =>
		return (dir(Qid(p, vers, Sys->QTFILE), "notification", big 0, 8r666), nil);
	Qtoast =>
		return (dir(Qid(p, vers, Sys->QTFILE), "toast", big 0, 8r666), nil);
	Qactdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "activity", big 0, 8r755), nil);
	Qactcurrent =>
		return (dir(Qid(p, vers, Sys->QTFILE), "current", big 0, 8r644), nil);
	Qact =>
		return (dir(Qid(p, vers, Sys->QTDIR), string actid, big 0, 8r755), nil);
	Qactlabel =>
		return (dir(Qid(p, vers, Sys->QTFILE), "label", big 0, 8r644), nil);
	Qactstatus =>
		return (dir(Qid(p, vers, Sys->QTFILE), "status", big 0, 8r644), nil);
	Qacturgency =>
		return (dir(Qid(p, vers, Sys->QTFILE), "urgency", big 0, 8r644), nil);
	Qactevent =>
		return (dir(Qid(p, vers, Sys->QTFILE), "event", big 0, 8r644), nil);
	Qconvdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "conversation", big 0, 8r755), nil);
	Qconvctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);
	Qconvinput =>
		return (dir(Qid(p, vers, Sys->QTFILE), "input", big 0, 8r666), nil);
	Qconvmsg =>
		return (dir(Qid(p, vers, Sys->QTFILE), string subid, big 0, 8r444), nil);
	Qpresdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "presentation", big 0, 8r755), nil);
	Qpresctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);
	Qprescurrent =>
		return (dir(Qid(p, vers, Sys->QTFILE), "current", big 0, 8r644), nil);
	Qartdir =>
		a := findactivity(actid);
		if(a != nil && subid < a.nart)
			return (dir(Qid(p, vers, Sys->QTDIR), a.artifacts[subid].id, big 0, 8r755), nil);
		return (dir(Qid(p, vers, Sys->QTDIR), string subid, big 0, 8r755), nil);
	Qarttype =>
		return (dir(Qid(p, vers, Sys->QTFILE), "type", big 0, 8r444), nil);
	Qartlabel =>
		return (dir(Qid(p, vers, Sys->QTFILE), "label", big 0, 8r444), nil);
	Qartdata =>
		return (dir(Qid(p, vers, Sys->QTFILE), "data", big 0, 8r666), nil);
	Qartdispath =>
		return (dir(Qid(p, vers, Sys->QTFILE), "dispath", big 0, 8r444), nil);
	Qartappstatus =>
		return (dir(Qid(p, vers, Sys->QTFILE), "appstatus", big 0, 8r644), nil);
	Qctxdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "context", big 0, 8r755), nil);
	Qctxctl =>
		return (dir(Qid(p, vers, Sys->QTFILE), "ctl", big 0, 8r644), nil);
	Qresdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "resources", big 0, 8r755), nil);
	Qresentry =>
		return (dir(Qid(p, vers, Sys->QTFILE), string subid, big 0, 8r444), nil);
	Qgapdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "gaps", big 0, 8r755), nil);
	Qgapentry =>
		return (dir(Qid(p, vers, Sys->QTFILE), string subid, big 0, 8r444), nil);
	Qbgdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "background", big 0, 8r755), nil);
	Qbgentry =>
		return (dir(Qid(p, vers, Sys->QTFILE), string subid, big 0, 8r444), nil);
	Qcatalogdir =>
		return (dir(Qid(p, vers, Sys->QTDIR), "catalog", big 0, 8r755), nil);
	Qcatalogentry =>
		if(subid >= ncat)
			return (nil, Enotfound);
		return (dir(Qid(p, vers, Sys->QTFILE), string subid, big 0, 8r444), nil);
	}

	return (nil, Enotfound);
}

# --- Navigator ---

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);

		Walk =>
			ft := FTYPE(n.path);
			actid := ACTID(n.path);
			subid := SUBID(n.path);

			case ft {
			Qroot =>
				case n.name {
				".." =>
					;
				"ctl" =>
					n.path = MKPATH(0, 0, Qctl);
				"event" =>
					n.path = MKPATH(0, 0, Qevent);
				"notification" =>
					n.path = MKPATH(0, 0, Qnotification);
				"toast" =>
					n.path = MKPATH(0, 0, Qtoast);
				"activity" =>
					n.path = MKPATH(0, 0, Qactdir);
				"catalog" =>
					n.path = MKPATH(0, 0, Qcatalogdir);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qactdir =>
				case n.name {
				".." =>
					n.path = big Qroot;
				"current" =>
					n.path = MKPATH(0, 0, Qactcurrent);
				* =>
					id := strtoint(n.name);
					if(id < 0 || findactivity(id) == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(id, 0, Qact);
				}
				n.reply <-= dirgen(n.path);

			Qact =>
				case n.name {
				".." =>
					n.path = MKPATH(0, 0, Qactdir);
				"label" =>
					n.path = MKPATH(actid, 0, Qactlabel);
				"status" =>
					n.path = MKPATH(actid, 0, Qactstatus);
				"urgency" =>
					n.path = MKPATH(actid, 0, Qacturgency);
				"event" =>
					n.path = MKPATH(actid, 0, Qactevent);
				"conversation" =>
					n.path = MKPATH(actid, 0, Qconvdir);
				"presentation" =>
					n.path = MKPATH(actid, 0, Qpresdir);
				"context" =>
					n.path = MKPATH(actid, 0, Qctxdir);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qconvdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qact);
				"ctl" =>
					n.path = MKPATH(actid, 0, Qconvctl);
				"input" =>
					n.path = MKPATH(actid, 0, Qconvinput);
				* =>
					# Numbered message file
					idx := strtoint(n.name);
					a := findactivity(actid);
					if(idx < 0 || a == nil || idx >= a.nmsg) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(actid, idx, Qconvmsg);
				}
				n.reply <-= dirgen(n.path);

			Qpresdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qact);
				"ctl" =>
					n.path = MKPATH(actid, 0, Qpresctl);
				"current" =>
					n.path = MKPATH(actid, 0, Qprescurrent);
				* =>
					# Artifact by id
					a := findactivity(actid);
					if(a == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					aidx := findartidx(a, n.name);
					if(aidx < 0) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(actid, aidx, Qartdir);
				}
				n.reply <-= dirgen(n.path);

			Qartdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qpresdir);
				"type" =>
					n.path = MKPATH(actid, subid, Qarttype);
				"label" =>
					n.path = MKPATH(actid, subid, Qartlabel);
				"data" =>
					n.path = MKPATH(actid, subid, Qartdata);
				"dispath" =>
					n.path = MKPATH(actid, subid, Qartdispath);
				"appstatus" =>
					n.path = MKPATH(actid, subid, Qartappstatus);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qctxdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qact);
				"ctl" =>
					n.path = MKPATH(actid, 0, Qctxctl);
				"resources" =>
					n.path = MKPATH(actid, 0, Qresdir);
				"gaps" =>
					n.path = MKPATH(actid, 0, Qgapdir);
				"background" =>
					n.path = MKPATH(actid, 0, Qbgdir);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qresdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qctxdir);
				* =>
					idx := strtoint(n.name);
					a := findactivity(actid);
					if(idx < 0 || a == nil || idx >= a.nres) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(actid, idx, Qresentry);
				}
				n.reply <-= dirgen(n.path);

			Qgapdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qctxdir);
				* =>
					idx := strtoint(n.name);
					a := findactivity(actid);
					if(idx < 0 || a == nil || idx >= a.ngaps) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(actid, idx, Qgapentry);
				}
				n.reply <-= dirgen(n.path);

			Qbgdir =>
				case n.name {
				".." =>
					n.path = MKPATH(actid, 0, Qctxdir);
				* =>
					idx := strtoint(n.name);
					a := findactivity(actid);
					if(idx < 0 || a == nil || idx >= a.nbg) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(actid, idx, Qbgentry);
				}
				n.reply <-= dirgen(n.path);

			Qcatalogdir =>
				case n.name {
				".." =>
					n.path = big Qroot;
				* =>
					idx := strtoint(n.name);
					if(idx < 0 || idx >= ncat) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(0, idx, Qcatalogentry);
				}
				n.reply <-= dirgen(n.path);

			* =>
				# Non-directory files
				case n.name {
				".." =>
					# Navigate up based on file type
					case ft {
					Qctl or Qevent or Qnotification or Qtoast =>
						n.path = big Qroot;
					Qactcurrent =>
						n.path = MKPATH(0, 0, Qactdir);
					Qactlabel or Qactstatus or Qacturgency or Qactevent =>
						n.path = MKPATH(actid, 0, Qact);
					Qconvctl or Qconvinput or Qconvmsg =>
						n.path = MKPATH(actid, 0, Qconvdir);
					Qpresctl or Qprescurrent =>
						n.path = MKPATH(actid, 0, Qpresdir);
					Qarttype or Qartlabel or Qartdata or Qartdispath or Qartappstatus =>
						n.path = MKPATH(actid, subid, Qartdir);
					Qctxctl =>
						n.path = MKPATH(actid, 0, Qctxdir);
					Qresentry =>
						n.path = MKPATH(actid, 0, Qresdir);
					Qgapentry =>
						n.path = MKPATH(actid, 0, Qgapdir);
					Qbgentry =>
						n.path = MKPATH(actid, 0, Qbgdir);
					Qcatalogentry =>
						n.path = MKPATH(0, 0, Qcatalogdir);
					* =>
						n.path = big Qroot;
					}
					n.reply <-= dirgen(n.path);
				* =>
					n.reply <-= (nil, "not a directory");
				}
			}

		Readdir =>
			ft := FTYPE(m.path);
			actid := ACTID(m.path);

			case ft {
			Qroot =>
				entries := array[] of {
					MKPATH(0, 0, Qctl),
					MKPATH(0, 0, Qevent),
					MKPATH(0, 0, Qnotification),
					MKPATH(0, 0, Qtoast),
					MKPATH(0, 0, Qactdir),
					MKPATH(0, 0, Qcatalogdir),
				};
				i := n.offset;
				for(; i < len entries && n.count > 0; i++) {
					n.reply <-= dirgen(entries[i]);
					n.count--;
				}
				n.reply <-= (nil, nil);

			Qactdir =>
				# current + activity directories
				total := 1 + nact;
				i := n.offset;
				cnt := n.count;
				if(i == 0 && cnt > 0) {
					n.reply <-= dirgen(MKPATH(0, 0, Qactcurrent));
					cnt--;
					i++;
				}
				for(; i < total && cnt > 0; i++) {
					aidx := i - 1;
					n.reply <-= dirgen(MKPATH(activities[aidx].id, 0, Qact));
					cnt--;
				}
				n.reply <-= (nil, nil);

			Qact =>
				entries := array[] of {
					MKPATH(actid, 0, Qactlabel),
					MKPATH(actid, 0, Qactstatus),
					MKPATH(actid, 0, Qacturgency),
					MKPATH(actid, 0, Qactevent),
					MKPATH(actid, 0, Qconvdir),
					MKPATH(actid, 0, Qpresdir),
					MKPATH(actid, 0, Qctxdir),
				};
				i := n.offset;
				for(; i < len entries && n.count > 0; i++) {
					n.reply <-= dirgen(entries[i]);
					n.count--;
				}
				n.reply <-= (nil, nil);

			Qconvdir =>
				a := findactivity(actid);
				# ctl + input + message files
				total := 2;
				if(a != nil)
					total += a.nmsg;
				i := n.offset;
				cnt := n.count;
				if(i == 0 && cnt > 0) {
					n.reply <-= dirgen(MKPATH(actid, 0, Qconvctl));
					cnt--;
					i++;
				}
				if(i == 1 && cnt > 0) {
					n.reply <-= dirgen(MKPATH(actid, 0, Qconvinput));
					cnt--;
					i++;
				}
				if(a != nil) {
					for(; i < total && cnt > 0; i++) {
						midx := i - 2;
						n.reply <-= dirgen(MKPATH(actid, midx, Qconvmsg));
						cnt--;
					}
				}
				n.reply <-= (nil, nil);

			Qpresdir =>
				a := findactivity(actid);
				# ctl + current + artifact dirs
				total := 2;
				if(a != nil)
					total += a.nart;
				i := n.offset;
				cnt := n.count;
				if(i == 0 && cnt > 0) {
					n.reply <-= dirgen(MKPATH(actid, 0, Qpresctl));
					cnt--;
					i++;
				}
				if(i == 1 && cnt > 0) {
					n.reply <-= dirgen(MKPATH(actid, 0, Qprescurrent));
					cnt--;
					i++;
				}
				if(a != nil) {
					for(; i < total && cnt > 0; i++) {
						aidx := i - 2;
						n.reply <-= dirgen(MKPATH(actid, aidx, Qartdir));
						cnt--;
					}
				}
				n.reply <-= (nil, nil);

			Qartdir =>
				entries := array[] of {
					MKPATH(actid, SUBID(m.path), Qarttype),
					MKPATH(actid, SUBID(m.path), Qartlabel),
					MKPATH(actid, SUBID(m.path), Qartdata),
					MKPATH(actid, SUBID(m.path), Qartdispath),
					MKPATH(actid, SUBID(m.path), Qartappstatus),
				};
				i := n.offset;
				for(; i < len entries && n.count > 0; i++) {
					n.reply <-= dirgen(entries[i]);
					n.count--;
				}
				n.reply <-= (nil, nil);

			Qctxdir =>
				entries := array[] of {
					MKPATH(actid, 0, Qctxctl),
					MKPATH(actid, 0, Qresdir),
					MKPATH(actid, 0, Qgapdir),
					MKPATH(actid, 0, Qbgdir),
				};
				i := n.offset;
				for(; i < len entries && n.count > 0; i++) {
					n.reply <-= dirgen(entries[i]);
					n.count--;
				}
				n.reply <-= (nil, nil);

			Qresdir =>
				a := findactivity(actid);
				cnt := 0;
				if(a != nil)
					cnt = a.nres;
				i := n.offset;
				ncnt := n.count;
				for(; i < cnt && ncnt > 0; i++) {
					n.reply <-= dirgen(MKPATH(actid, i, Qresentry));
					ncnt--;
				}
				n.reply <-= (nil, nil);

			Qgapdir =>
				a := findactivity(actid);
				cnt := 0;
				if(a != nil)
					cnt = a.ngaps;
				i := n.offset;
				ncnt := n.count;
				for(; i < cnt && ncnt > 0; i++) {
					n.reply <-= dirgen(MKPATH(actid, i, Qgapentry));
					ncnt--;
				}
				n.reply <-= (nil, nil);

			Qbgdir =>
				a := findactivity(actid);
				cnt := 0;
				if(a != nil)
					cnt = a.nbg;
				i := n.offset;
				ncnt := n.count;
				for(; i < cnt && ncnt > 0; i++) {
					n.reply <-= dirgen(MKPATH(actid, i, Qbgentry));
					ncnt--;
				}
				n.reply <-= (nil, nil);

			Qcatalogdir =>
				i := n.offset;
				ncnt := n.count;
				for(; i < ncat && ncnt > 0; i++) {
					n.reply <-= dirgen(MKPATH(0, i, Qcatalogentry));
					ncnt--;
				}
				n.reply <-= (nil, nil);

			* =>
				n.reply <-= (nil, "not a directory");
			}
		}
	}
}

# --- Attribute parsing ---
# Parses "key1=value1 key2=value2" into list of (key, value) tuples.
# Values can be quoted or unquoted. Unquoted values end at next space-before-equals.

Attr: adt {
	key:	string;
	val:	string;
};

parseattrs(s: string): list of ref Attr
{
	# Find all key= positions. Each key= starts at the beginning of
	# the string or after whitespace, and a key is a non-whitespace
	# word followed by =.

	# Step 1: collect (keystart, eqpos) pairs as parallel arrays
	kstarts := array[32] of int;
	eqposs := array[32] of int;
	nkp := 0;

	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;

	j := i;
	while(j < len s) {
		# A quote opens a quoted value only as the value's first
		# character, and only if another closes it; what is between them
		# holds no keys.  Every quote used to switch quoting on or off, so
		# one inside a value (a title with a " in it) hid every key after
		# it: the options and the text were lost into the title.
		if(s[j] == '"' && nkp > 0 && eqposs[nkp - 1] == j - 1) {
			q := j + 1;
			while(q < len s && s[q] != '"')
				q++;
			if(q < len s) {
				j = q + 1;
				continue;
			}
		}
		if(s[j] == '=') {
			kstart := j - 1;
			while(kstart > i && s[kstart - 1] != ' ' && s[kstart - 1] != '\t')
				kstart--;
			if(kstart >= 0 && kstart < j) {
				# Make sure this key starts at string start or after whitespace
				if(kstart == 0 || kstart == i || s[kstart - 1] == ' ' || s[kstart - 1] == '\t') {
					if(nkp >= len kstarts) {
						nks := array[len kstarts * 2] of int;
						nks[0:] = kstarts[0:nkp];
						kstarts = nks;
						neq := array[len eqposs * 2] of int;
						neq[0:] = eqposs[0:nkp];
						eqposs = neq;
					}
					kstarts[nkp] = kstart;
					eqposs[nkp] = j;
					nkp++;
				}
			}
		}
		j++;
	}

	# Step 2: extract key=value pairs
	attrs: list of ref Attr;
	for(k := 0; k < nkp; k++) {
		key := s[kstarts[k]:eqposs[k]];
		vstart := eqposs[k] + 1;
		vend: int;
		# "text" and "data" are terminal attributes: their values always
		# extend to end-of-string.  Without this, LLM responses containing
		# patterns like "word=value" inside the text are incorrectly split,
		# causing the stored/displayed message to be truncated mid-sentence.
		if(key != "text" && key != "data" && k + 1 < nkp) {
			# Value ends before the whitespace preceding next key
			vend = kstarts[k + 1];
			while(vend > vstart && (s[vend - 1] == ' ' || s[vend - 1] == '\t'))
				vend--;
		} else
			vend = len s;
		val := "";
		if(vstart < vend) {
			val = s[vstart:vend];
			# Strip surrounding double-quotes (LLM often quotes values with spaces)
			if(len val >= 2 && val[0] == '"' && val[len val - 1] == '"')
				val = val[1:len val - 1];
		}
		attrs = ref Attr(key, val) :: attrs;
		if(key == "text" || key == "data")
			break;
	}

	# Reverse to preserve original order
	rev: list of ref Attr;
	for(; attrs != nil; attrs = tl attrs)
		rev = hd attrs :: rev;
	return rev;
}

validctxpath(p: string): int
{
	if(p == nil || p == "")
		return 0;
	for(i := 0; i < len p; i++) {
		c := p[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r' ||
		   c == ',' || c == '=')
			return 0;
	}
	return 1;
}

safeattrtext(s: string): string
{
	if(s == nil)
		return nil;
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
	return trimspaces(out);
}

safeeventtext(s: string): string
{
	if(s == nil)
		return nil;
	out := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\n' || c == '\r' || c == '\t')
			out[len out] = ' ';
		else
			out[len out] = c;
	}
	return trimspaces(out);
}

validrole(role: string): int
{
	return role == "human" || role == "veltro" || role == "system" || role == "tool";
}

validdtype(dtype: string): int
{
	return dtype == "dialogue" || dtype == "form";
}

# An app's Dis file: under /dis/wm/ or /dis/xenith/, a .dis, with no
# blank, control character or dot component (as lucifer.b's validdispath).
validapppath(p: string): int
{
	if(!hasprefix(p, "/dis/wm/") && !hasprefix(p, "/dis/xenith/"))
		return 0;
	if(len p < 4 || p[len p - 4:] != ".dis")
		return 0;
	for(i := 0; i < len p; i++) {
		c := p[i];
		if(c <= ' ' || c == 16r7F)
			return 0;
		if(c == '/' && i + 1 < len p && (p[i+1] == '/' || p[i+1] == '.'))
			return 0;
		if(c == '.' && i + 1 < len p && p[i+1] == '.')
			return 0;
	}
	return 1;
}

validleaf(s: string): int
{
	if(s == nil || s == "" || s == "." || s == "..")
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

trimspaces(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j - 1] == ' ' || s[j - 1] == '\t' || s[j - 1] == '\n' || s[j - 1] == '\r'))
		j--;
	return s[i:j];
}

getattr(attrs: list of ref Attr, key: string): string
{
	for(; attrs != nil; attrs = tl attrs)
		if((hd attrs).key == key)
			return (hd attrs).val;
	return nil;
}

# Check whether a key exists in the attr list.
# Needed because Limbo's nil == "" for strings, making getattr
# unable to distinguish "key absent" from "key present with empty value".
hasattr(attrs: list of ref Attr, key: string): int
{
	for(; attrs != nil; attrs = tl attrs)
		if((hd attrs).key == key)
			return 1;
	return 0;
}

# --- Helpers ---

ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;
	for(i := len path - 1; i > 0; i--) {
		if(path[i] == '/') {
			ensuredir(path[0:i]);
			break;
		}
	}
	fd = sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd == nil)
		sys->fprint(stderr(), "luciuisrv: cannot create directory %s: %r\n", path);
}

rf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[Sys->NAMEMAX] of byte;
	n := sys->read(fd, b, len b);
	if(n < 0)
		return nil;
	return string b[0:n];
}

strtoint(s: string): int
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	if(i >= len s)
		return -1;
	n := 0;
	for(; i < len s; i++) {
		c := s[i];
		if(c < '0' || c > '9')
			return -1;
		if(n > 214748364 || (n == 214748364 && (c - '0') > 7))
			return -1;
		n = n * 10 + (c - '0');
	}
	return n;
}

hasprefix(s, prefix: string): int
{
	return len s >= len prefix && s[0:len prefix] == prefix;
}

# Validate artifact/activity IDs: only alphanumeric, hyphens, underscores.
# Rejects empty strings, path separators, dots, and control characters.
validid(id: string): int
{
	if(id == nil || len id == 0 || len id > 128)
		return 0;
	for(i := 0; i < len id; i++) {
		c := id[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '-' || c == '_')
			continue;
		return 0;
	}
	return 1;
}

appendstr(l: list of string, s: string): list of string
{
	# True FIFO append — see qpush() for the rationale (INFR-36).
	if(l == nil)
		return s :: nil;
	return hd l :: appendstr(tl l, s);
}

qlen(l: list of string): int
{
	n := 0;
	for(; l != nil; l = tl l)
		n++;
	return n;
}
