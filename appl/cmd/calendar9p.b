implement Calendar9p;

#
# calendar9p - calendars as a 9P filesystem at /mnt/cal
#
# Plan-9-style Styx server exposing one or more calendar accounts so an
# agent can read schedules and reminders using ordinary file
# operations. The namespace-composition model: binding the right paths
# is the capability. There is no permission system anywhere in this
# server — see the guard-rail note below.
#
# Backend: iCalendar stores in the name space. An account is a single
# .ics file or a directory, in which each .ics file is a calendar and
# each subdirectory is a calendar of one .ics file per event (the
# layout of a CalDAV collection, and of caldavfs(4), which imports one:
# connect an account to its mount point, /n/gcal say, and the server's
# calendars are the account's).  Other files in a directory are not
# read.  Parsing and recurrence expansion come from /dis/lib/ics.dis.
#
# Filesystem layout:
#
#   /mnt/cal/
#       ctl                    write: connect <name> <path>
#                                     disconnect <name>
#                                     sync <name>
#                                     remind <minutes>
#                                     add <name> <cal> <start> <end> <summary...>
#                              (trusted controller surface — never
#                               granted to agents)
#       today          (r)     today's occurrences, all accounts, sorted
#       upcoming       (r)     next 7 days, all accounts, sorted
#       alerts         (r)     blocking read: one reminder line per due
#                              event, park-and-wake; feed this to
#                              msg9p via ninepsrc for notifications
#       draft          (w)     an agent's proposal: the fields of add,
#                              then optional "location ..." and
#                              "note ..." lines.  Nothing is written
#                              to a calendar.
#       pending        (r)     proposals awaiting the user (trusted)
#       approve        (w)     approve <id>: the proposal is added,
#                              once (trusted)
#       deny           (w)     deny <id> (trusted)
#       accounts/
#           <name>/
#               ctl            read: status; write: sync
#               calendars/
#                   <cal>/
#                       events/
#                           <uid>/
#                               summary dtstart dtend location
#                               description status ics
#
# Agent-grantable surface: the root query files (today, upcoming) and
# draft — static names, so nsconstruct can shadow /mnt/cal down to
# exactly them.  A draft is a proposal: what reaches a calendar from
# it is decided by whoever holds approve, never by the agent. Everything under accounts/ is read-only by construction except
# the per-account ctl (sync only). Event creation and account
# management live on the root ctl, which stays with the trusted
# controller.
#
# Architectural guard-rail (binding): the namespace is the only
# enforcement primitive. No permission daemon, no policy engine, no
# per-account ACL. If a capability split cannot be expressed as a path
# split, it does not belong in calendar9p. See appl/veltro/SECURITY.md.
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

include "daytime.m";
	daytime: Daytime;

include "readdir.m";
	readdir: Readdir;

include "ics.m";
	ics: Ics;
	Event: import Ics;

Calendar9p: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

#
# Qid layout. 64 bits packed:
#   bits  0..7   filetype
#   bits  8..19  account index (4096 accounts)
#   bits 20..31  calendar index (4096 calendars per account)
#   bits 32..63  event slot (32 bits)
#
# Files that have no account / calendar / event (e.g. /ctl, /accounts)
# zero the higher bits.
#

Qroot:      con 0;	# /
Qrootctl:   con 1;	# /ctl
Qacctsdir:  con 2;	# /accounts
Qacctdir:   con 3;	# /accounts/<name>
Qacctctl:   con 4;	# /accounts/<name>/ctl
Qcalsdir:   con 5;	# /accounts/<name>/calendars
Qcaldir:    con 6;	# /accounts/<name>/calendars/<cal>
Qeventsdir: con 7;	# .../calendars/<cal>/events
Qeventdir:  con 8;	# .../events/<uid>
Qtoday:     con 9;	# /today
Qupcoming:  con 10;	# /upcoming
Qalerts:    con 11;	# /alerts
# per-event field files
Qevsummary: con 12;
Qevstart:   con 13;
Qevend:     con 14;
Qevloc:     con 15;
Qevdesc:    con 16;
Qevstatus:  con 17;
Qevics:     con 18;

Qdraft:     con 19;	# /draft    (w) an agent proposes an event
Qpending:   con 20;	# /pending  (r) proposals awaiting the user
Qapprove:   con 21;	# /approve  (w) approve <id>: the event is added
Qdeny:      con 22;	# /deny     (w) deny <id>: the proposal is dropped

# One calendar: a single backing .ics file. Event slots are
# append-only within a process lifetime — sync matches slots by UID so
# qid paths stay stable across reloads; vanished events nil their slot.
Cal: adt {
	name:    string;
	file:    string;	# the .ics file, or the directory of them
	mtime:   int;
	events:  array of ref Event;
	nevents: int;
	isdir:   int;	# a directory of .ics files, one per event
	sig:     string;	# what the directory held when read (isdir)
};

# Account state. Slot discipline identical to Cal (see the pool
# comment on `accounts` below).
Account: adt {
	name:  string;
	path:  string;	# .ics file or directory of .ics files
	isdir: int;
	cals:  array of ref Cal;
	ncals: int;
};

stderr: ref Sys->FD;
user:   string;
vers:   int;

# Account pool. Index into this array == the account index packed
# into qid paths. We grow on demand and never shrink within a process
# lifetime — qid paths must remain stable for the lifetime of a client
# fid, and reusing indices for new accounts would break long-lived
# walks. Disconnect just nils the slot.
accounts: array of ref Account;
naccounts: int;

# Reminder machinery. All state below is touched only from serveloop
# (the ticker proc just sends ticks), matching the navigator/serveloop
# state discipline.
remindlead := 15 * 60;		# seconds before start to alert
UPCOMINGDAYS: con 7;
SCANMS: con 30000;		# reminder scan period
IMMINENT: con 5 * 60;		# alert for an event this close is urgent
MAXALERTQ: con 64;

fired: list of (string, int);	# (uid, occurrence start) already alerted
alertq: list of string;		# pending alert lines (oldest last)
nalertq := 0;
parked: list of ref Tmsg.Read;	# blocked /alerts readers

# Proposals: an agent's drafts, awaiting the user's approve or deny.
# Each is checked when it is written, kept as it was checked, and
# consumed by the first approve or deny that names it.
Proposal: adt {
	id:      int;
	acct:    string;
	cal:     string;
	startstr: string;
	endstr:  string;
	start:   int;
	end:     int;
	allday:  int;
	summary: string;
	location: string;
	note:    string;
};
proposals: list of ref Proposal;	# newest first
nextpropid := 1;
MAXPROPOSALS: con 16;
MAXSUMMARY: con 200;
MAXLOCATION: con 200;
MAXNOTE: con 2000;

usage()
{
	sys->fprint(stderr, "Usage: calendar9p [-D] [-m mountpt] [-r minutes]\n");
	raise "fail:usage";
}

nomod(s: string)
{
	sys->fprint(stderr, "calendar9p: can't load %s: %r\n", s);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	stderr = sys->fildes(2);

	styx = load Styx Styx->PATH;
	if(styx == nil) nomod(Styx->PATH);
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil) nomod(Styxservers->PATH);
	styxservers->init(styx);

	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);

	daytime = load Daytime Daytime->PATH;
	if(daytime == nil) nomod(Daytime->PATH);

	readdir = load Readdir Readdir->PATH;
	if(readdir == nil) nomod(Readdir->PATH);

	ics = load Ics Ics->PATH;
	if(ics == nil) nomod(Ics->PATH);
	if((ierr := ics->init()) != nil) {
		sys->fprint(stderr, "calendar9p: ics init: %s\n", ierr);
		raise "fail:ics";
	}

	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);
	arg->init(args);

	mountpt := "/mnt/cal";
	while((o := arg->opt()) != 0)
		case o {
		'D' => styxservers->traceset(1);
		'm' => mountpt = arg->earg();
		'r' =>
			mins := int arg->earg();
			if(mins > 0)
				remindlead = mins * 60;
		*   => usage();
		}
	arg = nil;

	accounts = array[8] of ref Account;
	naccounts = 0;
	vers = 0;

	sys->pctl(Sys->FORKFD, nil);

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr, "calendar9p: can't create pipe: %r\n");
		raise "fail:pipe";
	}

	navops := chan of ref Navop;
	spawn navigator(navops);

	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	srv.msize = 65536 + Styx->IOHDRSZ;
	fds[0] = nil;

	tickchan := chan of int;
	spawn ticker(tickchan);

	pidc := chan of int;
	spawn serveloop(tchan, srv, tickchan, pidc);
	<-pidc;

	ensuredir(mountpt);

	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(stderr, "calendar9p: mount %s: %r\n", mountpt);
		raise "fail:mount";
	}
}

ticker(tickchan: chan of int)
{
	for(;;) {
		sys->sleep(SCANMS);
		tickchan <-= 1;
	}
}

#
# QID encoding
#

MKPATH(ft, acct, cal: int, ev: big): big
{
	p := big ft & big 16rFF;
	p |= (big acct & big 16rFFF) << 8;
	p |= (big cal & big 16rFFF) << 20;
	p |= (ev & big 16rFFFFFFFF) << 32;
	return p;
}

FTYPE(path: big):  int { return int (path & big 16rFF); }
ACCT(path: big):   int { return int ((path >> 8) & big 16rFFF); }
CAL(path: big):    int { return int ((path >> 20) & big 16rFFF); }
EV(path: big):     int { return int ((path >> 32) & big 16rFFFFFFFF); }

PROOT:     con big Qroot;
PROOTCTL:  con big Qrootctl;
PACCTS:    con big Qacctsdir;
PTODAY:    con big Qtoday;
PUPCOMING: con big Qupcoming;
PALERTS:   con big Qalerts;
PDRAFT:    con big Qdraft;
PPENDING:  con big Qpending;
PAPPROVE:  con big Qapprove;
PDENY:     con big Qdeny;

mkacctdir(idx: int): big  { return MKPATH(Qacctdir, idx, 0, big 0); }
mkacctctl(idx: int): big  { return MKPATH(Qacctctl, idx, 0, big 0); }
mkcalsdir(idx: int): big  { return MKPATH(Qcalsdir, idx, 0, big 0); }
mkcaldir(a, c: int): big  { return MKPATH(Qcaldir, a, c, big 0); }
mkeventsdir(a, c: int): big { return MKPATH(Qeventsdir, a, c, big 0); }
mkeventdir(a, c, e: int): big { return MKPATH(Qeventdir, a, c, big e); }
mkevfield(ft, a, c, e: int): big { return MKPATH(ft, a, c, big e); }

#
# Account / calendar / event lookup
#

getaccount(idx: int): ref Account
{
	if(idx < 0 || idx >= naccounts)
		return nil;
	return accounts[idx];
}

getcal(a: ref Account, idx: int): ref Cal
{
	if(a == nil || idx < 0 || idx >= a.ncals)
		return nil;
	return a.cals[idx];
}

getevent(c: ref Cal, idx: int): ref Event
{
	if(c == nil || idx < 0 || idx >= c.nevents)
		return nil;
	return c.events[idx];
}

findaccountbyname(name: string): (int, ref Account)
{
	for(i := 0; i < naccounts; i++)
		if(accounts[i] != nil && accounts[i].name == name)
			return (i, accounts[i]);
	return (-1, nil);
}

findcalbyname(a: ref Account, name: string): (int, ref Cal)
{
	for(i := 0; i < a.ncals; i++)
		if(a.cals[i] != nil && a.cals[i].name == name)
			return (i, a.cals[i]);
	return (-1, nil);
}

findeventbyname(c: ref Cal, name: string): (int, ref Event)
{
	for(i := 0; i < c.nevents; i++)
		if(c.events[i] != nil && evname(c.events[i]) == name)
			return (i, c.events[i]);
	return (-1, nil);
}

# 9P-safe event directory name derived from the UID.
evname(e: ref Event): string
{
	s := e.uid;
	if(s == nil)
		s = "no-uid";
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '/' || c == ' ' || c == '\t' || c < 16r20)
			c = '_';
		r[len r] = c;
	}
	return r;
}

#
# Store loading
#

newaccount(name, path: string): (int, string)
{
	for(i := 0; i < naccounts; i++)
		if(accounts[i] != nil && accounts[i].name == name)
			return (-1, "account already exists");

	(rc, dir) := sys->stat(path);
	if(rc < 0)
		return (-1, sys->sprint("%s: %r", path));
	isdir := (dir.mode & Sys->DMDIR) != 0;

	idx := -1;
	for(i = 0; i < naccounts; i++) {
		if(accounts[i] == nil) {
			idx = i;
			break;
		}
	}
	if(idx < 0) {
		if(naccounts >= len accounts) {
			ns := array[len accounts * 2] of ref Account;
			ns[0:] = accounts[0:naccounts];
			accounts = ns;
		}
		idx = naccounts++;
	}

	a := ref Account(name, path, isdir, array[4] of ref Cal, 0);
	accounts[idx] = a;
	err := loadaccount(a);
	if(err != nil) {
		accounts[idx] = nil;
		return (-1, err);
	}
	vers++;
	return (idx, nil);
}

delaccount(name: string): int
{
	(idx, a) := findaccountbyname(name);
	if(idx < 0 || a == nil)
		return -1;
	accounts[idx] = nil;
	vers++;
	return 0;
}

# (Re)load every calendar in the account from disk, preserving
# calendar and event slots by name/UID.
loadaccount(a: ref Account): string
{
	if(a.isdir) {
		(dirs, n) := readdir->init(a.path, Readdir->NAME);
		if(n < 0)
			return sys->sprint("%s: %r", a.path);
		for(i := 0; i < n; i++) {
			nm := dirs[i].name;
			if(dirs[i].mode & Sys->DMDIR) {
				if(safecalname(nm))
					loaddircal(a, nm, a.path + "/" + nm);
			} else if(len nm > 4 && nm[len nm - 4:] == ".ics")
				loadcal(a, nm[0:len nm - 4], a.path + "/" + nm);
		}
	} else {
		nm := basename(a.path);
		if(len nm > 4 && nm[len nm - 4:] == ".ics")
			nm = nm[0:len nm - 4];
		loadcal(a, nm, a.path);
	}
	return nil;
}

calslot(a: ref Account, name, file: string): ref Cal
{
	(nil, c) := findcalbyname(a, name);
	if(c == nil) {
		if(a.ncals >= len a.cals) {
			nc := array[len a.cals * 2] of ref Cal;
			nc[0:] = a.cals[0:a.ncals];
			a.cals = nc;
		}
		c = ref Cal(name, file, 0, array[16] of ref Event, 0, 0, nil);
		a.cals[a.ncals++] = c;
	}
	c.file = file;
	return c;
}

loadcal(a: ref Account, name, file: string)
{
	c := calslot(a, name, file);
	c.isdir = 0;

	(rc, dir) := sys->stat(file);
	mtime := 0;
	if(rc >= 0)
		mtime = dir.mtime;

	data := rf(file);
	if(data == nil) {
		sys->fprint(stderr, "calendar9p: %s: cannot read\n", file);
		return;
	}
	(evs, err) := ics->parse(data);
	if(err != nil) {
		sys->fprint(stderr, "calendar9p: %s: %s\n", file, err);
		return;
	}
	c.mtime = mtime;
	mergeevents(c, evs);
}

# A calendar that is a directory of .ics files, one event (with its
# exceptions) to a file: a CalDAV collection's layout.  A file that
# cannot be read or parsed is left out, and said so.
loaddircal(a: ref Account, name, dir: string)
{
	c := calslot(a, name, dir);
	c.isdir = 1;
	(sig, files) := dirsig(dir);
	if(sig == nil) {
		sys->fprint(stderr, "calendar9p: %s: cannot read\n", dir);
		return;
	}
	evs: list of ref Event;
	mtime := 0;
	for(; files != nil; files = tl files) {
		(file, mt) := hd files;
		if(mt > mtime)
			mtime = mt;
		data := rf(file);
		if(data == nil) {
			sys->fprint(stderr, "calendar9p: %s: cannot read\n", file);
			continue;
		}
		(fe, err) := ics->parse(data);
		if(err != nil) {
			sys->fprint(stderr, "calendar9p: %s: %s\n", file, err);
			continue;
		}
		for(; fe != nil; fe = tl fe)
			evs = hd fe :: evs;
	}
	c.sig = sig;
	c.mtime = mtime;
	mergeevents(c, evs);
}

# What a calendar directory holds, to tell when to read it again: its
# .ics files' count, names' total length, latest mtime and total size,
# and the files with their mtimes.
dirsig(dir: string): (string, list of (string, int))
{
	(dirs, n) := readdir->init(dir, Readdir->NAME);
	if(n < 0)
		return (nil, nil);
	files: list of (string, int);
	count := 0;
	names := 0;
	mtime := 0;
	size := big 0;
	for(i := n - 1; i >= 0; i--) {
		nm := dirs[i].name;
		if((dirs[i].mode & Sys->DMDIR) || !(len nm > 4 && nm[len nm - 4:] == ".ics"))
			continue;
		files = (dir + "/" + nm, dirs[i].mtime) :: files;
		count++;
		names += len nm;
		if(dirs[i].mtime > mtime)
			mtime = dirs[i].mtime;
		size += dirs[i].length;
	}
	return (sys->sprint("%d %d %d %bd", count, names, mtime, size), files);
}

# Merge into slots by UID: update in place, append new, nil vanished.
mergeevents(c: ref Cal, evs: list of ref Event)
{
	seen := array[c.nevents] of int;
	for(l := evs; l != nil; l = tl l) {
		e := hd l;
		if(e.status == "CANCELLED")
			continue;
		(idx2, nil) := findeventbyuid(c, e.uid);
		if(idx2 >= 0) {
			c.events[idx2] = e;
			if(idx2 < len seen)
				seen[idx2] = 1;
		} else {
			if(c.nevents >= len c.events) {
				ne := array[len c.events * 2] of ref Event;
				ne[0:] = c.events[0:c.nevents];
				c.events = ne;
			}
			c.events[c.nevents++] = e;
		}
	}
	for(i := 0; i < len seen; i++)
		if(!seen[i])
			c.events[i] = nil;
	vers++;
}

findeventbyuid(c: ref Cal, uid: string): (int, ref Event)
{
	for(i := 0; i < c.nevents; i++)
		if(c.events[i] != nil && c.events[i].uid == uid)
			return (i, c.events[i]);
	return (-1, nil);
}

# Reload any calendar whose backing file changed on disk.
checkreload()
{
	for(i := 0; i < naccounts; i++) {
		a := accounts[i];
		if(a == nil)
			continue;
		if(a.isdir) {
			# pick up newly-dropped .ics files too
			loadaccountquiet(a);
		} else
			reloadifstale(a);
	}
}

loadaccountquiet(a: ref Account)
{
	(dirs, n) := readdir->init(a.path, Readdir->NAME);
	if(n < 0)
		return;
	for(i := 0; i < n; i++) {
		nm := dirs[i].name;
		if(dirs[i].mode & Sys->DMDIR) {
			if(!safecalname(nm))
				continue;
			(nil, dc) := findcalbyname(a, nm);
			(sig, nil) := dirsig(a.path + "/" + nm);
			if(dc == nil || !dc.isdir || sig != dc.sig)
				loaddircal(a, nm, a.path + "/" + nm);
			continue;
		}
		if(!(len nm > 4 && nm[len nm - 4:] == ".ics"))
			continue;
		cname := nm[0:len nm - 4];
		file := a.path + "/" + nm;
		(nil, c) := findcalbyname(a, cname);
		if(c == nil) {
			loadcal(a, cname, file);
			continue;
		}
		(rc, dir) := sys->stat(file);
		if(rc >= 0 && dir.mtime != c.mtime)
			loadcal(a, cname, file);
	}
}

reloadifstale(a: ref Account)
{
	for(i := 0; i < a.ncals; i++) {
		c := a.cals[i];
		if(c == nil)
			continue;
		(rc, dir) := sys->stat(c.file);
		if(rc >= 0 && dir.mtime != c.mtime)
			loadcal(a, c.name, c.file);
	}
}

basename(p: string): string
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return p[i+1:];
	return p;
}

#
# Occurrence queries
#

# One expanded occurrence for query/report generation.
Occ: adt {
	start:  int;
	end:    int;
	e:      ref Event;
	acct:   string;
	cal:    string;
};

# All occurrences across all accounts within [t0, t1), sorted by start.
gather(t0, t1: int): list of ref Occ
{
	out: list of ref Occ;
	for(i := 0; i < naccounts; i++) {
		a := accounts[i];
		if(a == nil)
			continue;
		for(j := 0; j < a.ncals; j++) {
			c := a.cals[j];
			if(c == nil)
				continue;
			for(k := 0; k < c.nevents; k++) {
				e := c.events[k];
				if(e == nil)
					continue;
				dur := e.dtend - e.dtstart;
				for(ol := ics->occurrences(e, t0, t1); ol != nil; ol = tl ol) {
					s := hd ol;
					out = ref Occ(s, s + dur, e, a.name, c.name) :: out;
				}
			}
		}
	}
	return sortoccs(out);
}

# Insertion sort — query windows hold tens of events, not thousands.
sortoccs(l: list of ref Occ): list of ref Occ
{
	sorted: list of ref Occ;
	for(; l != nil; l = tl l)
		sorted = insertocc(sorted, hd l);
	return sorted;
}

insertocc(l: list of ref Occ, o: ref Occ): list of ref Occ
{
	if(l == nil || o.start <= (hd l).start)
		return o :: l;
	return hd l :: insertocc(tl l, o);
}

# Local midnight at the start of the day containing t.
daystart(t: int): int
{
	tm := daytime->local(t);
	tm.hour = 0;
	tm.min = 0;
	tm.sec = 0;
	return daytime->tm2epoch(tm);
}

fmthm(t: int): string
{
	tm := daytime->local(t);
	return sys->sprint("%02d:%02d", tm.hour, tm.min);
}

fmtdate(t: int): string
{
	tm := daytime->local(t);
	return sys->sprint("%04d-%02d-%02d", tm.year + 1900, tm.mon + 1, tm.mday);
}

fmtdatetime(t: int): string
{
	return fmtdate(t) + " " + fmthm(t);
}

occline(o: ref Occ, withdate: int): string
{
	s: string;
	if(o.e.allday) {
		if(withdate)
			s = fmtdate(o.start) + " (all day)";
		else
			s = "(all day)  ";
	} else {
		if(withdate)
			s = fmtdatetime(o.start) + "-" + fmthm(o.end);
		else
			s = fmthm(o.start) + "-" + fmthm(o.end);
	}
	s += "  " + o.e.summary;
	if(o.e.location != nil)
		s += " @ " + o.e.location;
	s += "  [" + o.acct + "/" + o.cal + "]";
	return s;
}

gentoday(): string
{
	now := daytime->now();
	t0 := daystart(now);
	occs := gather(t0, t0 + 86400);
	s := "# " + fmtdate(now) + " — today's calendar\n";
	n := 0;
	for(; occs != nil; occs = tl occs) {
		s += occline(hd occs, 0) + "\n";
		n++;
	}
	if(n == 0)
		s += "(no events)\n";
	return s;
}

genupcoming(): string
{
	now := daytime->now();
	t0 := daystart(now);
	occs := gather(t0, t0 + UPCOMINGDAYS * 86400);
	s := sys->sprint("# next %d days from %s\n", UPCOMINGDAYS, fmtdate(now));
	n := 0;
	for(; occs != nil; occs = tl occs) {
		s += occline(hd occs, 1) + "\n";
		n++;
	}
	if(n == 0)
		s += "(no events)\n";
	return s;
}

#
# Reminder scan: emit one alert line per occurrence entering its
# reminder window. Lines starting with '!' mark an imminent start —
# ninepsrc's urgentprefix config turns that into FURGENT so msg9p
# triages it as preempt.
#

scanreminders()
{
	now := daytime->now();
	occs := gather(now - 60, now + remindlead + 60);
	for(; occs != nil; occs = tl occs) {
		o := hd occs;
		if(o.start < now)
			continue;	# already started
		key := o.e.uid;
		if(alreadyfired(key, o.start))
			continue;
		fired = (key, o.start) :: fired;
		line := "";
		if(o.start - now <= IMMINENT)
			line = "!";
		mins := (o.start - now) / 60;
		line += sys->sprint("Reminder: %s at %s (in %d min)",
			o.e.summary, fmthm(o.start), mins);
		if(o.e.location != nil)
			line += " @ " + o.e.location;
		line += "  [" + o.acct + "/" + o.cal + "]";
		pushalert(line);
	}
	prunefired(now);
}

alreadyfired(uid: string, start: int): int
{
	for(l := fired; l != nil; l = tl l) {
		(u, s) := hd l;
		if(u == uid && s == start)
			return 1;
	}
	return 0;
}

prunefired(now: int)
{
	keep: list of (string, int);
	for(l := fired; l != nil; l = tl l) {
		(nil, s) := hd l;
		if(s > now - 86400)
			keep = hd l :: keep;
	}
	fired = keep;
}

#
# /alerts park-and-wake plumbing (pattern as in msg9p).
#

pushalert(line: string)
{
	if(parked != nil) {
		gm := hd parked;
		parked = tl parked;
		replyalert(gm, line);
		return;
	}
	if(nalertq >= MAXALERTQ) {
		# drop oldest
		if(alertq != nil) {
			alertq = tl alertq;
			nalertq--;
		}
	}
	alertq = appendstr(alertq, line);
	nalertq++;
}

appendstr(l: list of string, s: string): list of string
{
	if(l == nil)
		return s :: nil;
	return hd l :: appendstr(tl l, s);
}

pendingsrv: ref Styxserver;

replyalert(gm: ref Tmsg.Read, line: string)
{
	data := array of byte (line + "\n");
	if(len data > gm.count)
		data = data[0:gm.count];
	pendingsrv.reply(ref Rmsg.Read(gm.tag, data));
}

#
# Navigator goroutine: handles Stat, Walk, Readdir over qid paths.
#

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);

		Walk =>
			ft := FTYPE(n.path);

			case ft {
			Qroot =>
				case n.name {
				".." =>
					;	# stay at root
				"ctl" =>
					n.path = PROOTCTL;
				"accounts" =>
					n.path = PACCTS;
				"today" =>
					n.path = PTODAY;
				"upcoming" =>
					n.path = PUPCOMING;
				"alerts" =>
					n.path = PALERTS;
				"draft" =>
					n.path = PDRAFT;
				"pending" =>
					n.path = PPENDING;
				"approve" =>
					n.path = PAPPROVE;
				"deny" =>
					n.path = PDENY;
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qacctsdir =>
				case n.name {
				".." =>
					n.path = PROOT;
				* =>
					(idx, a) := findaccountbyname(n.name);
					if(a == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = mkacctdir(idx);
				}
				n.reply <-= dirgen(n.path);

			Qacctdir =>
				idx := ACCT(n.path);
				case n.name {
				".." =>
					n.path = PACCTS;
				"ctl" =>
					n.path = mkacctctl(idx);
				"calendars" =>
					n.path = mkcalsdir(idx);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qcalsdir =>
				aidx := ACCT(n.path);
				case n.name {
				".." =>
					n.path = mkacctdir(aidx);
					n.reply <-= dirgen(n.path);
				* =>
					a := getaccount(aidx);
					if(a == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					(cidx, c) := findcalbyname(a, n.name);
					if(c == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = mkcaldir(aidx, cidx);
					n.reply <-= dirgen(n.path);
				}

			Qcaldir =>
				aidx := ACCT(n.path);
				cidx := CAL(n.path);
				case n.name {
				".." =>
					n.path = mkcalsdir(aidx);
				"events" =>
					n.path = mkeventsdir(aidx, cidx);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			Qeventsdir =>
				aidx := ACCT(n.path);
				cidx := CAL(n.path);
				case n.name {
				".." =>
					n.path = mkcaldir(aidx, cidx);
					n.reply <-= dirgen(n.path);
				* =>
					c := getcal(getaccount(aidx), cidx);
					if(c == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					(eidx, e) := findeventbyname(c, n.name);
					if(e == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = mkeventdir(aidx, cidx, eidx);
					n.reply <-= dirgen(n.path);
				}

			Qeventdir =>
				aidx := ACCT(n.path);
				cidx := CAL(n.path);
				eidx := EV(n.path);
				case n.name {
				".." =>
					n.path = mkeventsdir(aidx, cidx);
				"summary" =>
					n.path = mkevfield(Qevsummary, aidx, cidx, eidx);
				"dtstart" =>
					n.path = mkevfield(Qevstart, aidx, cidx, eidx);
				"dtend" =>
					n.path = mkevfield(Qevend, aidx, cidx, eidx);
				"location" =>
					n.path = mkevfield(Qevloc, aidx, cidx, eidx);
				"description" =>
					n.path = mkevfield(Qevdesc, aidx, cidx, eidx);
				"status" =>
					n.path = mkevfield(Qevstatus, aidx, cidx, eidx);
				"ics" =>
					n.path = mkevfield(Qevics, aidx, cidx, eidx);
				* =>
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.reply <-= dirgen(n.path);

			* =>
				# Files are not directories. Only ".." is meaningful.
				case n.name {
				".." =>
					case ft {
					Qrootctl or Qtoday or Qupcoming or Qalerts or
					Qdraft or Qpending or Qapprove or Qdeny =>
						n.path = PROOT;
					Qacctctl =>
						n.path = mkacctdir(ACCT(n.path));
					Qevsummary or Qevstart or Qevend or Qevloc
					or Qevdesc or Qevstatus or Qevics =>
						n.path = mkeventdir(ACCT(n.path), CAL(n.path), EV(n.path));
					* =>
						n.path = PROOT;
					}
					n.reply <-= dirgen(n.path);
				* =>
					n.reply <-= (nil, "not a directory");
				}
			}

		Readdir =>
			ft := FTYPE(m.path);

			entries: list of big;
			case ft {
			Qroot =>
				entries = PROOTCTL :: PTODAY :: PUPCOMING :: PALERTS ::
					PDRAFT :: PPENDING :: PAPPROVE :: PDENY :: PACCTS :: nil;

			Qacctsdir =>
				for(i := naccounts - 1; i >= 0; i--)
					if(accounts[i] != nil)
						entries = mkacctdir(i) :: entries;

			Qacctdir =>
				idx := ACCT(m.path);
				entries = mkacctctl(idx) :: mkcalsdir(idx) :: nil;

			Qcalsdir =>
				aidx := ACCT(m.path);
				a := getaccount(aidx);
				if(a != nil)
					for(i := a.ncals - 1; i >= 0; i--)
						if(a.cals[i] != nil)
							entries = mkcaldir(aidx, i) :: entries;

			Qcaldir =>
				entries = mkeventsdir(ACCT(m.path), CAL(m.path)) :: nil;

			Qeventsdir =>
				aidx := ACCT(m.path);
				cidx := CAL(m.path);
				c := getcal(getaccount(aidx), cidx);
				if(c != nil)
					for(i := c.nevents - 1; i >= 0; i--)
						if(c.events[i] != nil)
							entries = mkeventdir(aidx, cidx, i) :: entries;

			Qeventdir =>
				aidx := ACCT(m.path);
				cidx := CAL(m.path);
				eidx := EV(m.path);
				entries = mkevfield(Qevsummary, aidx, cidx, eidx) ::
					mkevfield(Qevstart, aidx, cidx, eidx) ::
					mkevfield(Qevend, aidx, cidx, eidx) ::
					mkevfield(Qevloc, aidx, cidx, eidx) ::
					mkevfield(Qevdesc, aidx, cidx, eidx) ::
					mkevfield(Qevstatus, aidx, cidx, eidx) ::
					mkevfield(Qevics, aidx, cidx, eidx) :: nil;

			* =>
				entries = nil;
			}

			i := 0;
			for(e := entries; e != nil && n.count > 0; e = tl e) {
				if(i >= n.offset) {
					(d, derr) := dirgen(hd e);
					if(d != nil) {
						n.reply <-= (d, nil);
						n.count--;
					} else if(derr != nil) {
						# Skip; loop continues.
					}
				}
				i++;
			}
			n.reply <-= (nil, nil);
		}
	}
}

#
# dirgen — produce a Sys->Dir for a given qid path.
#

mkdir(qid: Sys->Qid, name: string, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.length = big 0;
	return d;
}

qdir(path: big, name: string): (ref Sys->Dir, string)
{
	return (mkdir(Sys->Qid(path, vers, Sys->QTDIR), name, 8r555), nil);
}

qfile(path: big, name: string, perm: int): (ref Sys->Dir, string)
{
	return (mkdir(Sys->Qid(path, vers, Sys->QTFILE), name, perm), nil);
}

dirgen(path: big): (ref Sys->Dir, string)
{
	ft := FTYPE(path);

	case ft {
	Qroot =>
		return qdir(path, "/");
	Qrootctl =>
		return qfile(path, "ctl", 8r666);
	Qtoday =>
		return qfile(path, "today", 8r444);
	Qupcoming =>
		return qfile(path, "upcoming", 8r444);
	Qalerts =>
		return qfile(path, "alerts", 8r444);
	Qdraft =>
		return qfile(path, "draft", 8r222);
	Qpending =>
		return qfile(path, "pending", 8r444);
	Qapprove =>
		return qfile(path, "approve", 8r222);
	Qdeny =>
		return qfile(path, "deny", 8r222);
	Qacctsdir =>
		return qdir(path, "accounts");
	Qacctdir =>
		a := getaccount(ACCT(path));
		if(a == nil)
			return (nil, Enotfound);
		return qdir(path, a.name);
	Qacctctl =>
		if(getaccount(ACCT(path)) == nil)
			return (nil, Enotfound);
		return qfile(path, "ctl", 8r666);
	Qcalsdir =>
		if(getaccount(ACCT(path)) == nil)
			return (nil, Enotfound);
		return qdir(path, "calendars");
	Qcaldir =>
		c := getcal(getaccount(ACCT(path)), CAL(path));
		if(c == nil)
			return (nil, Enotfound);
		return qdir(path, c.name);
	Qeventsdir =>
		if(getcal(getaccount(ACCT(path)), CAL(path)) == nil)
			return (nil, Enotfound);
		return qdir(path, "events");
	Qeventdir =>
		e := getevent(getcal(getaccount(ACCT(path)), CAL(path)), EV(path));
		if(e == nil)
			return (nil, Enotfound);
		return qdir(path, evname(e));
	Qevsummary or Qevstart or Qevend or Qevloc or Qevdesc or Qevstatus or Qevics =>
		e := getevent(getcal(getaccount(ACCT(path)), CAL(path)), EV(path));
		if(e == nil)
			return (nil, Enotfound);
		return qfile(path, fieldname(ft), 8r444);
	* =>
		return (nil, Enotfound);
	}
}

fieldname(ft: int): string
{
	case ft {
	Qevsummary => return "summary";
	Qevstart =>   return "dtstart";
	Qevend =>     return "dtend";
	Qevloc =>     return "location";
	Qevdesc =>    return "description";
	Qevstatus =>  return "status";
	Qevics =>     return "ics";
	}
	return "?";
}

fieldtext(e: ref Event, ft: int): string
{
	case ft {
	Qevsummary =>
		return e.summary + "\n";
	Qevstart =>
		return fmtdatetime(e.dtstart) + "\n";
	Qevend =>
		return fmtdatetime(e.dtend) + "\n";
	Qevloc =>
		if(e.location == nil)
			return "\n";
		return e.location + "\n";
	Qevdesc =>
		if(e.description == nil)
			return "\n";
		return e.description + "\n";
	Qevstatus =>
		if(e.status == nil)
			return "CONFIRMED\n";
		return e.status + "\n";
	Qevics =>
		return ics->mkvevent(e.uid, e.summary, e.location, e.description,
			e.dtstart, e.dtend, e.allday);
	}
	return "";
}

#
# Server loop: dispatches Tmsg, reminder ticks, and alert delivery.
#

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, tickchan: chan of int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	pendingsrv = srv;

	for(;;) alt {
	<-tickchan =>
		checkreload();
		scanreminders();

	m := <-tchan =>
		if(m == nil)
			return;
		pick gm := m {
		Readerror =>
			return;

		Attach =>
			srv.attach(gm);

		Walk =>
			srv.walk(gm);

		Open =>
			# Open is handled manually to mirror llmsrv / mail9p: the
			# framework's srv.open() default applies a permission
			# check that rejects writable ctl files in this server's
			# setup. Walk has already authenticated the fid; trust
			# the mode the client requested.
			c := srv.getfid(gm.fid);
			if(c == nil) {
				srv.open(gm);
				continue;
			}
			omode := styxservers->openmode(gm.mode);
			if(omode < 0) {
				srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
				continue;
			}
			qid := Sys->Qid(c.path, 0, c.qtype);
			c.open(omode, qid);
			srv.reply(ref Rmsg.Open(gm.tag, qid, srv.iounit()));

		Clunk =>
			unpark(gm.fid);
			srv.clunk(gm);

		Stat =>
			srv.stat(gm);

		Read =>
			(c, err) := srv.canread(gm);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(gm.tag, err));
				continue;
			}

			if(c.qtype & Sys->QTDIR) {
				srv.read(gm);
				continue;
			}

			ft := FTYPE(c.path);
			case ft {
			Qrootctl =>
				srv.reply(styxservers->readbytes(gm, nil));

			Qtoday =>
				srv.reply(styxservers->readbytes(gm, array of byte gentoday()));

			Qupcoming =>
				srv.reply(styxservers->readbytes(gm, array of byte genupcoming()));

			Qpending =>
				srv.reply(styxservers->readbytes(gm, array of byte genpending()));

			Qdraft or Qapprove or Qdeny =>
				srv.reply(styxservers->readbytes(gm, nil));

			Qalerts =>
				if(alertq != nil) {
					line := hd alertq;
					alertq = tl alertq;
					nalertq--;
					replyalert(gm, line);
				} else
					parked = appendread(parked, gm);

			Qacctctl =>
				a := getaccount(ACCT(c.path));
				if(a == nil) {
					srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
					continue;
				}
				nev := 0;
				for(i := 0; i < a.ncals; i++)
					if(a.cals[i] != nil)
						for(j := 0; j < a.cals[i].nevents; j++)
							if(a.cals[i].events[j] != nil)
								nev++;
				status := sys->sprint("connected %s calendars %d events %d\n",
					a.path, a.ncals, nev);
				srv.reply(styxservers->readbytes(gm, array of byte status));

			Qevsummary or Qevstart or Qevend or Qevloc
			or Qevdesc or Qevstatus or Qevics =>
				e := getevent(getcal(getaccount(ACCT(c.path)), CAL(c.path)), EV(c.path));
				if(e == nil) {
					srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
					continue;
				}
				srv.reply(styxservers->readbytes(gm, array of byte fieldtext(e, ft)));

			* =>
				srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
			}

		Write =>
			(c, err) := srv.canwrite(gm);
			if(c == nil) {
				srv.reply(ref Rmsg.Error(gm.tag, err));
				continue;
			}

			ft := FTYPE(c.path);
			case ft {
			Qrootctl =>
				err = handlerootctl(string gm.data);
				if(err != nil) {
					srv.reply(ref Rmsg.Error(gm.tag, err));
					continue;
				}
				srv.reply(ref Rmsg.Write(gm.tag, len gm.data));

			Qdraft =>
				err = dodraft(string gm.data);
				if(err != nil) {
					srv.reply(ref Rmsg.Error(gm.tag, err));
					continue;
				}
				srv.reply(ref Rmsg.Write(gm.tag, len gm.data));

			Qapprove or Qdeny =>
				verb := "approve";
				if(ft == Qdeny)
					verb = "deny";
				err = doverdict(verb, string gm.data);
				if(err != nil) {
					srv.reply(ref Rmsg.Error(gm.tag, err));
					continue;
				}
				srv.reply(ref Rmsg.Write(gm.tag, len gm.data));

			Qacctctl =>
				a := getaccount(ACCT(c.path));
				if(a == nil) {
					srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
					continue;
				}
				err = handleacctctl(a, string gm.data);
				if(err != nil) {
					srv.reply(ref Rmsg.Error(gm.tag, err));
					continue;
				}
				srv.reply(ref Rmsg.Write(gm.tag, len gm.data));

			* =>
				srv.reply(ref Rmsg.Error(gm.tag, Eperm));
			}

		Remove =>
			srv.reply(ref Rmsg.Error(gm.tag, Eperm));

		* =>
			srv.default(gm);
		}
	}
}

appendread(l: list of ref Tmsg.Read, gm: ref Tmsg.Read): list of ref Tmsg.Read
{
	if(l == nil)
		return gm :: nil;
	return hd l :: appendread(tl l, gm);
}

# Drop any parked alert read whose fid is being clunked.
unpark(fid: int)
{
	keep: list of ref Tmsg.Read;
	for(l := parked; l != nil; l = tl l)
		if((hd l).fid != fid)
			keep = hd l :: keep;
	parked = keep;
}

#
# /ctl write commands.
#
#   connect <name> <path>
#   disconnect <name>
#   sync <name>
#   remind <minutes>
#   add <name> <cal> <YYYYMMDDTHHMMSS> <YYYYMMDDTHHMMSS> <summary...>
#

handlerootctl(cmd: string): string
{
	cmd = stripnl(cmd);
	(verb, rest) := splitfield(cmd);

	case verb {
	"connect" =>
		(name, after) := splitfield(rest);
		if(name == "")
			return "connect: name required";
		path := stripnl(after);
		if(path == "")
			return "connect: path required";
		(nil, err) := newaccount(name, path);
		if(err != nil)
			return "connect: " + err;
		scanreminders();
		return nil;

	"disconnect" =>
		name := stripnl(rest);
		if(name == "")
			return "disconnect: name required";
		if(delaccount(name) < 0)
			return "disconnect: no such account";
		return nil;

	"sync" =>
		name := stripnl(rest);
		if(name == "")
			return "sync: name required";
		(nil, a) := findaccountbyname(name);
		if(a == nil)
			return "sync: no such account";
		err := loadaccount(a);
		if(err != nil)
			return "sync: " + err;
		return nil;

	"remind" =>
		mins := int stripnl(rest);
		if(mins <= 0)
			return "remind: minutes required";
		remindlead = mins * 60;
		return nil;

	"add" =>
		return doadd(rest);

	* =>
		return "unknown ctl verb (want: connect|disconnect|sync|remind|add)";
	}
}

# add <name> <cal> <start> <end> <summary...> — creates a new .ics
# file in a directory-backed account's store.
doadd(rest: string): string
{
	(p, err) := checkevent("add", rest);
	if(err != nil)
		return err;
	return addevent(p);
}

# The fields of add, checked: the account is a directory store, the
# calendar a name in it (it becomes <cal>.ics there: no path), the
# times iCalendar times in order, the summary one line.
checkevent(verb, rest: string): (ref Proposal, string)
{
	(name, r1) := splitfield(rest);
	(calname, r2) := splitfield(r1);
	(startstr, r3) := splitfield(r2);
	(endstr, summary) := splitfield(r3);
	summary = stripnl(summary);
	if(name == "" || calname == "" || startstr == "" || endstr == "" || summary == "")
		return (nil, verb + ": usage: " + verb + " <account> <cal> <start> <end> <summary>");

	(nil, a) := findaccountbyname(name);
	if(a == nil)
		return (nil, verb + ": no such account: " + name);
	if(!a.isdir)
		return (nil, verb + ": account store is a single read-only file");
	if(!safecalname(calname))
		return (nil, verb + ": bad calendar name (a name, not a path): " + calname);
	if(hascontrol(summary))
		return (nil, verb + ": summary has a control character");
	if(len summary > MAXSUMMARY)
		return (nil, sys->sprint("%s: summary longer than %d characters", verb, MAXSUMMARY));

	(start, sallday, serr) := ics->parsedatetime(startstr);
	if(serr != nil)
		return (nil, verb + ": start: " + serr);
	(end, nil, eerr) := ics->parsedatetime(endstr);
	if(eerr != nil)
		return (nil, verb + ": end: " + eerr);
	# Times are seconds in a 32-bit int: past 2038-01-19 they wrap
	# (2099 came back as 1963), so they are refused, not misfiled.
	if(!inrange(startstr) || !inrange(endstr) || start < 0 || end < 0)
		return (nil, verb + ": time outside 1970 to 2037");
	if(end < start)
		return (nil, verb + ": end before start");
	return (ref Proposal(0, name, calname, startstr, endstr, start, end, sallday,
		summary, nil, nil), nil);
}

# An iCalendar time's year, from its first four digits, is one a
# 32-bit time can hold.
inrange(t: string): int
{
	if(len t < 4)
		return 0;
	(y, nil) := str->toint(t[0:4], 10);
	return y >= 1970 && y <= 2037;
}

safecalname(s: string): int
{
	if(s == "" || s[0] == '.' || len s > 64)
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '/' || c == '\\' || c < ' ' || c == 16r7f)
			return 0;
	}
	return 1;
}

hascontrol(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			return 1;
	return 0;
}

addevent(p: ref Proposal): string
{
	(nil, a) := findaccountbyname(p.acct);
	if(a == nil)
		return "add: no such account: " + p.acct;
	if(!a.isdir)
		return "add: account store is a single read-only file";

	uid := sys->sprint("%d.%d@infernode", daytime->now(), p.start);
	ve := ics->mkvevent(uid, p.summary, p.location, p.note, p.start, p.end, p.allday);
	data := ics->mkvcalendar(ve);

	dir := a.path + "/" + p.cal;
	(drc, d) := sys->stat(dir);
	if(drc >= 0 && (d.mode & Sys->DMDIR))
		return addfile(a, p.cal, dir, uid, data);

	file := a.path + "/" + p.cal + ".ics";
	(rc, nil) := sys->stat(file);
	if(rc >= 0) {
		# calendar file exists: append the event inside the envelope
		old := rf(file);
		if(old == nil)
			return "add: cannot read " + file;
		idx := strfind(old, "END:VCALENDAR");
		if(idx < 0)
			return "add: malformed calendar file";
		data = old[0:idx] + ve + old[idx:];
	}
	fd := sys->create(file, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("add: create %s: %r", file);
	b := array of byte data;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("add: write %s: %r", file);
	fd = nil;

	loadcal(a, p.cal, file);
	scanreminders();
	return nil;
}

# An event in a calendar that is a directory: a file of its own, made
# new.  The store may be a server's (caldavfs(4)): a read after the
# writes waits for it to take the event, and fails with its reason if
# it does not; a disk's file gives end of file there.
addfile(a: ref Account, cal, dir, uid, data: string): string
{
	file := dir + "/" + uid + ".ics";
	(rc, nil) := sys->stat(file);
	if(rc >= 0)
		return "add: " + file + " exists";
	fd := sys->create(file, Sys->ORDWR, 8r644);
	if(fd == nil)
		return sys->sprint("add: create %s: %r", file);
	b := array of byte data;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("add: write %s: %r", file);
	buf := array[256] of byte;
	if(sys->pread(fd, buf, len buf, big len b) < 0)
		return sys->sprint("add: %s: %r", file);
	fd = nil;

	loaddircal(a, cal, dir);
	scanreminders();
	return nil;
}

#
# Proposals.  /draft takes, in one write:
#
#	<account> <cal> <start> <end> <summary...>
#	location <text>		(optional)
#	note <text>		(optional)
#
# checked as add checks its fields, and queues it.  Nothing reaches a
# calendar until approve names it.  The same proposal twice is queued
# once.
#
DRAFTHOW: con " (a draft is one proposed event: <account> <cal> <start> <end> <summary> on its first line, as add takes them, then optional lines 'location <text>' and 'note <text>'; the account and calendar are those shown in brackets in today and upcoming)";

dodraft(data: string): string
{
	(first, rest) := splitline(data);
	(p, err) := checkevent("draft", first);
	if(err != nil)
		return err + DRAFTHOW;
	while(rest != "") {
		line: string;
		(line, rest) = splitline(rest);
		if(line == "")
			continue;
		(key, val) := splitfield(line);
		if(hascontrol(val))
			return "draft: " + key + " has a control character";
		case key {
		"location" =>
			if(p.location != nil)
				return "draft: location given twice";
			if(len val > MAXLOCATION)
				return sys->sprint("draft: location longer than %d characters", MAXLOCATION);
			p.location = val;
		"note" =>
			if(p.note != nil)
				return "draft: note given twice";
			if(len val > MAXNOTE)
				return sys->sprint("draft: note longer than %d characters", MAXNOTE);
			p.note = val;
		* =>
			return "draft: unknown line '" + key + "'" + DRAFTHOW;
		}
	}
	if(p.location == "")
		p.location = nil;
	if(p.note == "")
		p.note = nil;

	n := 0;
	for(l := proposals; l != nil; l = tl l) {
		n++;
		if(sameproposal(hd l, p))
			return nil;
	}
	if(n >= MAXPROPOSALS)
		return sys->sprint("draft: %d proposals already await the user", n);
	p.id = nextpropid++;
	proposals = p :: proposals;
	return nil;
}

sameproposal(a, b: ref Proposal): int
{
	return a.acct == b.acct && a.cal == b.cal && a.start == b.start &&
		a.end == b.end && a.allday == b.allday && a.summary == b.summary &&
		a.location == b.location && a.note == b.note;
}

# approve <id> or deny <id>: the proposal is taken off the queue
# whatever happens next, so an id is acted on once.
doverdict(verb, data: string): string
{
	(nil, toks) := sys->tokenize(data, " \t\r\n");
	if(toks != nil && hd toks == verb)
		toks = tl toks;
	if(toks == nil || tl toks != nil)
		return verb + ": want " + verb + " <id>";
	(id, r) := str->toint(hd toks, 10);
	if(id <= 0 || r != "")
		return verb + ": bad id: " + hd toks;
	p := takeproposal(id);
	if(p == nil)
		return sys->sprint("%s: no proposal %d", verb, id);
	if(verb == "deny")
		return nil;
	err := addevent(p);
	if(err != nil)
		return "approve: not added: " + err;
	return nil;
}

takeproposal(id: int): ref Proposal
{
	found: ref Proposal;
	keep: list of ref Proposal;
	for(l := proposals; l != nil; l = tl l)
		if((hd l).id == id)
			found = hd l;
		else
			keep = hd l :: keep;
	# keep is reversed: put it back newest first
	proposals = nil;
	for(; keep != nil; keep = tl keep)
		proposals = hd keep :: proposals;
	return found;
}

# One proposal a line, oldest first: its id and the fields as draft
# took them, then the time as the calendar will show it and, where
# given, the location and note, each on a line begun with a tab.
genpending(): string
{
	rev: list of ref Proposal;
	for(l := proposals; l != nil; l = tl l)
		rev = hd l :: rev;
	s := "";
	for(; rev != nil; rev = tl rev) {
		p := hd rev;
		s += sys->sprint("%d %s %s %s %s %s\n", p.id, p.acct, p.cal,
			p.startstr, p.endstr, p.summary);
		if(p.allday)
			s += "\tWhen: " + fmtdate(p.start) + " (all day)\n";
		else
			s += "\tWhen: " + fmtdatetime(p.start) + " to " + fmtdatetime(p.end) + "\n";
		if(p.location != nil)
			s += "\tLocation: " + p.location + "\n";
		if(p.note != nil)
			s += "\tNote: " + p.note + "\n";
	}
	return s;
}

splitline(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n') {
			line := s[0:i];
			if(len line > 0 && line[len line - 1] == '\r')
				line = line[0:len line - 1];
			return (line, s[i+1:]);
		}
	return (stripnl(s), "");
}

strfind(s, sub: string): int
{
	n := len sub;
	for(i := 0; i + n <= len s; i++)
		if(s[i:i+n] == sub)
			return i;
	return -1;
}

#
# /accounts/<name>/ctl write commands.
#

handleacctctl(a: ref Account, cmd: string): string
{
	cmd = stripnl(cmd);
	(verb, nil) := splitfield(cmd);

	case verb {
	"sync" =>
		return loadaccount(a);
	* =>
		return "unknown account-ctl verb (want: sync)";
	}
}

#
# Helpers
#

ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil)
		return;
	fd = sys->create(path, Sys->OREAD, 8r777 | Sys->DMDIR);
	if(fd == nil) {
		sys->fprint(stderr, "calendar9p: can't ensuredir %s: %r\n", path);
		raise "fail:ensuredir";
	}
}

rf(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(rc, dir) := sys->fstat(fd);
	size := 65536;
	if(rc >= 0 && int dir.length > 0)
		size = int dir.length;
	buf := array[size] of byte;
	n := 0;
	while(n < size) {
		r := sys->read(fd, buf[n:], size - n);
		if(r <= 0)
			break;
		n += r;
	}
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

stripnl(s: string): string
{
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == '\r'))
		s = s[0:len s - 1];
	return s;
}

# Split into (first whitespace-delimited field, rest with leading
# whitespace trimmed). If no field, returns ("", "").
splitfield(s: string): (string, string)
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	if(i >= len s)
		return ("", "");
	j := i;
	while(j < len s && s[j] != ' ' && s[j] != '\t')
		j++;
	field := s[i:j];
	while(j < len s && (s[j] == ' ' || s[j] == '\t'))
		j++;
	return (field, s[j:]);
}
