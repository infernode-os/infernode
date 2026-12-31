implement Snapd;

#
# snapd - daily vac snapshots of /usr into the local venti store.
#
# The dump filesystem's role, recreated for InferNode (docs/
# PERSISTENCE.md): once a day (and on demand with -1) the whole
# durable /usr tree is archived into the snapshot venti as a vac
# tree; the resulting score is one line in /usr/inferno/snapshots/log,
# from which any past state can be mounted read-only with vacfs(4) or
# extracted with vacget(1). Identical content dedupes, so a snapshot
# costs only what changed. Durability of /usr itself does NOT depend
# on this — snapshots add history, not persistence.
#
# Capacity watch: before each snapshot the store's data file is
# checked against the configured maximum; past the warning threshold
# a warning lands in the status file (read by the Settings panel) and,
# when the install audits, in the audit log.
#
# The store must live OUTSIDE /usr (a snapshot must not contain its
# own store); the boot profile keeps it in ~/.infernode/venti and
# exports its in-namespace path as $ventistore.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;

include "draw.m";

include "arg.m";

include "daytime.m";
	daytime: Daytime;

include "audit.m";
	audit: Audit;

Snapd: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

VENTIADDR: con "tcp!127.0.0.1!17034";
SNAPDIR: con "/usr/inferno/snapshots";

# Default archive set: the durable /usr plus the ~/.infernode config
# overlays that live OUTSIDE /usr (captured as the namespace sees them
# — the union view, durable side first). The system tree stays out
# (reproducible from releases); the host home stays out (the host's
# own backup domain); the store stays out (outside these trees by
# construction).
DEFTREES: con "/usr /lib/lucifer/theme /lib/veltro";
# Not a file to archive: a read of it waits for the next change of
# theme (themefs), and the first snapshot waited there for good.
SKIP: con "/lib/lucifer/theme/event\n";
DAYMS: con 24 * 60 * 60 * 1000;
MAXDATA: con big 8589934592;	# keep in sync with the profile's ventisrv args
WARNPCT: con 80;

stderr: ref Sys->FD;
addr := VENTIADDR;
trees: list of string;
maxdata := MAXDATA;
class: string;	# -k: the snapshots are sealed under the ring's key for it

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	arg := load Arg Arg->PATH;
	if(arg == nil)
		fail(sprint("load arg: %r"));
	daytime = load Daytime Daytime->PATH;
	audit = load Audit Audit->PATH;
	if(audit != nil)
		audit->init();

	oneshot := 0;
	arg->init(args);
	arg->setusage("snapd [-1] [-a addr] [-k class] [-p tree]... [-m maxdatasize]");
	while((c := arg->opt()) != 0)
		case c {
		'1' =>	oneshot = 1;
		'a' =>	addr = arg->earg();
		'k' =>	class = arg->earg();
		'p' =>	trees = arg->earg() :: trees;
		'm' =>
			maxdata = big arg->earg();
			if(maxdata <= big 0)
				arg->usage();
		* =>	arg->usage();
		}
	if(arg->argv() != nil)
		arg->usage();
	if(trees == nil) {
		(nil, deftrees) := sys->tokenize(DEFTREES, " ");
		trees = deftrees;
	}

	sys->create(SNAPDIR, Sys->OREAD, Sys->DMDIR | 8r700);
	if((serr := restrictmode(SNAPDIR, Sys->DMDIR | 8r700)) != nil)
		fail(serr);

	if(oneshot) {
		err := snapshot();
		if(err != nil)
			fail(err);
		return;
	}

	# daemon: first snapshot shortly after boot (give ventisrv time to
	# come up), then daily. A failed attempt retries on a short fuse —
	# a boot race (the store still announcing) must not cost a day of
	# history; the status file reflects each failure meanwhile.
	sys->sleep(15000);
	for(;;) {
		err := snapshot();
		if(err != nil) {
			sys->fprint(stderr, "snapd: %s\n", err);
			sys->sleep(60000);
			continue;
		}
		sys->sleep(DAYMS);
	}
}

# The class the snapshots are sealed under: -k's, or the word in the
# class file, which Settings writes.  Read at each snapshot, so a
# running snapd seals from the next one on.  A class that cannot be
# used fails the snapshot: nothing is ever stored unsealed in its place.
sealclass(): (string, string)
{
	if(class != nil)
		return (class, nil);
	fd := sys->open(SNAPDIR + "/class", Sys->OREAD);
	if(fd == nil)
		return (nil, nil);
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return (nil, sprint("cannot read %s/class: %r", SNAPDIR));
	(nil, w) := sys->tokenize(string buf[:n], " \t\n");
	if(w == nil)
		return (nil, SNAPDIR + "/class names no class");
	return (hd w, nil);
}

snapshot(): string
{
	full := capacitycheck();
	(k, kerr) := sealclass();
	if(kerr != nil)
		return status("snapshot failed: " + kerr);
	(score, err) := vacput(k);
	if(err != nil)
		return status("snapshot failed: " + err);
	if(score == nil || score == "")
		return status("snapshot failed: vacput produced no score");

	line := sprint("%s %s\n", stamp(), score);
	if(k != nil)
		line = sprint("%s %s %s\n", stamp(), score, k);
	fd := sys->open(SNAPDIR + "/log", Sys->OWRITE);
	if(fd == nil)
		fd = sys->create(SNAPDIR + "/log", Sys->OWRITE, 8r600);
	if(fd == nil)
		return status(sprint("cannot write snapshot log: %r"));
	if((merr := restrictfd(fd, 8r600)) != nil)
		return status(merr);
	sys->seek(fd, big 0, Sys->SEEKEND);
	b := array of byte line;
	if(sys->write(fd, b, len b) != len b)
		return status(sprint("cannot append snapshot log: %r"));
	fd = nil;

	if(audit != nil)
	{
		sealed := "";
		if(k != nil)
			sealed = " class=" + audit->value(k);
		audit->log("snapd", "snapshot", "trees=" + jointrees(",") + " score=" + score + sealed);
	}
	if(full != nil)
		full = "; warning: " + full;
	if(k == nil)
		full += "; not encrypted";
	return status("ok " + stamp() + " " + score + full);
}

# run vacput with stdout captured to a scratch file; returns
# "vac:<score>" and why it failed, if it did. Completion is signalled on a channel — no
# reliance on pipe-EOF across fd groups (which proved leak-prone).
vacput(k: string): (string, string)
{
	cmd := load Command "/dis/vacput.dis";
	if(cmd == nil)
		return (nil, sprint("cannot load vacput: %r"));
	outpath := SNAPDIR + "/.vacput.out";
	ofd := sys->create(outpath, Sys->OWRITE, 8r600);
	if(ofd == nil)
		return (nil, sprint("cannot create %s: %r", outpath));
	if(restrictfd(ofd, 8r600) != nil) {
		ofd = nil;
		sys->remove(outpath);
		return (nil, "cannot restrict vacput output file");
	}
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return (nil, sprint("cannot make a pipe: %r"));
	skip := array of byte SKIP;
	sys->write(p[1], skip, len skip);
	p[1] = nil;
	donec := chan of string;
	spawn vacputproc(cmd, k, p[0], ofd, donec);
	p[0] = nil;
	ofd = nil;
	err := <-donec;

	out := "";
	rfd := sys->open(outpath, Sys->OREAD);
	if(rfd != nil) {
		buf := array[512] of byte;
		for(;;) {
			n := sys->read(rfd, buf, len buf);
			if(n <= 0)
				break;
			out += string buf[:n];
		}
	}
	sys->remove(outpath);
	if(err != nil)
		return (nil, err);
	# vacput prints "vac:<96 hex>" (a SHA-384 score) on its last line
	(nil, lines) := sys->tokenize(out, "\n");
	for(; lines != nil; lines = tl lines)
		if(len hd lines > 4 && (hd lines)[0:4] == "vac:")
			return (hd lines, nil);
	return (nil, nil);
}

vacputproc(cmd: Command, k: string, ifd, ofd: ref Sys->FD, donec: chan of string)
{
	sys->pctl(Sys->NEWFD, ifd.fd :: ofd.fd :: 2 :: nil);
	sys->dup(ofd.fd, 1);
	ofd = nil;
	sys->dup(ifd.fd, 0);
	ifd = nil;
	err: string;
	{
		argv := revtrees();
		if(k != nil)
			argv = "-k" :: k :: argv;
		cmd->init(nil, "vacput" :: "-x" :: "-a" :: addr :: argv);
	} exception e {
	"fail:*" =>
		err = e[len "fail:":];
	"*" =>
		err = "vacput: " + e;
	* =>
		err = "vacput: exception";
	}
	donec <-= err;
}

# a warning if the store is nearly full
capacitycheck(): string
{
	store := getenv("ventistore");
	if(store == "")
		return nil;
	(ok, d) := sys->stat(store + "/data");
	if(ok < 0)
		return nil;
	pct := int (d.length * big 100 / maxdata);
	if(pct >= WARNPCT) {
		msg := sprint("store at %d%% of capacity (%bd of %bd bytes)", pct, d.length, maxdata);
		if(audit != nil)
			audit->log("snapd", "capacity", sprint("pct=%d bytes=%bd max=%bd", pct, d.length, maxdata));
		sys->fprint(stderr, "snapd: %s\n", msg);
		return msg;
	}
	return nil;
}

status(s: string): string
{
	fd := sys->create(SNAPDIR + "/status", Sys->OWRITE, 8r600);
	if(fd != nil) {
		if(restrictfd(fd, 8r600) != nil)
			return "cannot restrict snapshot status file";
		b := array of byte (s + "\n");
		if(sys->write(fd, b, len b) != len b)
			return sprint("cannot write snapshot status: %r");
	}
	if(len s >= 2 && s[0:2] == "ok")
		return nil;
	return s;
}

restrictmode(path: string, mode: int): string
{
	d := sys->nulldir;
	d.mode = mode;
	if(sys->wstat(path, d) < 0)
		return sprint("cannot restrict %s: %r", path);
	return nil;
}

restrictfd(fd: ref Sys->FD, mode: int): string
{
	d := sys->nulldir;
	d.mode = mode;
	if(sys->fwstat(fd, d) < 0)
		return sprint("cannot restrict snapshot file: %r");
	return nil;
}

stamp(): string
{
	if(daytime == nil)
		return "-";
	t := daytime->local(daytime->now());
	return sprint("%04d-%02d%02d %02d:%02d", t.year + 1900, t.mon + 1, t.mday, t.hour, t.min);
}

getenv(name: string): string
{
	fd := sys->open("/env/" + name, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	s := string buf[:n];
	while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == 0))
		s = s[:len s - 1];
	return s;
}

# trees was built by prepending -p args; restore command-line order
revtrees(): list of string
{
	r: list of string;
	for(l := trees; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

jointrees(sep: string): string
{
	s := "";
	for(l := revtrees(); l != nil; l = tl l) {
		if(s != "")
			s += sep;
		s += hd l;
	}
	return s;
}

fail(s: string)
{
	sys->fprint(stderr, "snapd: %s\n", s);
	raise "fail:" + s;
}
