implement MatrixSysmonTest;

#
# matrix_sysmon_test - sysmon composition integration tests
#
# Covers the two things INFR-133 asked for as the safety net:
#   1. Module-load typecheck of every sysmon module against the
#      MatrixDisplay/MatrixService interfaces (fast, no display).
#   2. End-to-end service lifecycle: run sysmon-svc against the
#      real emu namespace (/dev/memory, /prog, /net all exist
#      headless) for ~3 polls and verify every output file's shape,
#      including the INFR-133 additions proc/cpurates and the net
#      census.
#
# Display draw() paths are not exercised — headless emu has no
# Draw->Display; the load step is the typecheck guard.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image: import draw;

include "matrix.m";

include "testing.m";
	testing: Testing;
	T: import testing;

MatrixSysmonTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/matrix_sysmon_test.b";
OUTDIR: con "/tmp/sysmon-test-out";

passed := 0;
failed := 0;
skipped := 0;

svc: MatrixService;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

readfile(path: string): string
{
	# The service replaces a file by removing it and renaming its new
	# copy into place, and says so: for a moment there is no file.  One
	# open in some twenty thousand lands in that moment here, and more
	# on a slower machine: the test then read cpu/current as empty
	# (macOS ARM64 CI).  A file that is not there is asked for again,
	# for up to a second.
	fd := sys->open(path, Sys->OREAD);
	for(i := 0; fd == nil && i < 20; i++){
		sys->sleep(50);
		fd = sys->open(path, Sys->OREAD);
	}
	if(fd == nil)
		return "";
	out := "";
	buf := array[8192] of byte;
	for(;;) {
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		out += string buf[0:n];
	}
	return out;
}

lines(s: string): list of string
{
	l: list of string;
	start := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n') {
			if(i > start)
				l = s[start:i] :: l;
			start = i + 1;
		}
	rev: list of string;
	for(; l != nil; l = tl l)
		rev = hd l :: rev;
	return rev;
}

ntoks(s: string): int
{
	(n, nil) := sys->tokenize(s, " \t");
	return n;
}

isint(s: string): int
{
	if(len s == 0)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return 1;
}

# ── Typecheck loads ─────────────────────────────────────────

testLoadDisplays(t: ref T)
{
	for(l := "cpu-gauge" :: "mem-gauge" :: "net-gauge" :: "proc-list" :: nil; l != nil; l = tl l) {
		m := load MatrixDisplay "/dis/matrix/" + hd l + ".dis";
		t.assert(m != nil, hd l + " loads as MatrixDisplay");
	}
}

testLoadService(t: ref T)
{
	m := load MatrixService "/dis/matrix/sysmon-svc.dis";
	t.assert(m != nil, "sysmon-svc loads as MatrixService");
}

# ── Service lifecycle ───────────────────────────────────────

runsvc()
{
	svc->run();
}

testServiceEndToEnd(t: ref T)
{
	svc = load MatrixService "/dis/matrix/sysmon-svc.dis";
	if(svc == nil)
		t.fatal(sys->sprint("cannot load sysmon-svc: %r"));
	err := svc->init("/", OUTDIR);
	t.assertnil(err, "init ok");
	spawn runsvc();
	sys->sleep(3500);	# ~3 polls at 1 Hz

	# mem/current: verbatim /dev/memory — pool lines of 8 fields.
	mem := readfile(OUTDIR + "/mem/current");
	t.assert(mem != "", "mem/current non-empty");
	t.assert(ntoks(hd lines(mem)) >= 8, "mem/current pool line shape");

	# cpu/current: "pct busy total", pct in range.
	cpu := readfile(OUTDIR + "/cpu/current");
	t.asserteq(ntoks(cpu), 3, "cpu/current is three fields");
	(nil, ctoks) := sys->tokenize(cpu, " \t\n");
	pct := int hd ctoks;
	t.assert(pct >= 0 && pct <= 100, "cpu pct in range");

	# Histories grow one line per poll.
	ch := lines(readfile(OUTDIR + "/cpu/history"));
	nch := 0;
	for(cl := ch; cl != nil; cl = tl cl) {
		t.asserteq(ntoks(hd cl), 2, "cpu/history line is ts pct");
		nch++;
	}
	t.assert(nch >= 2, sys->sprint("cpu/history has samples (%d)", nch));
	mh := lines(readfile(OUTDIR + "/mem/history"));
	if(mh != nil)
		t.asserteq(ntoks(hd mh), 7, "mem/history line shape");

	# proc/list: at least this test's procs, >= 7 fields per row.
	pl := lines(readfile(OUTDIR + "/proc/list"));
	npl := 0;
	for(pll := pl; pll != nil; pll = tl pll) {
		t.assert(ntoks(hd pll) >= 7, "proc/list row shape");
		npl++;
	}
	t.assert(npl >= 1, "proc/list non-empty");

	# proc/cpurates: "pid pct" per row, pids a subset of proc/list,
	# pct clamped 0..100.
	cr := lines(readfile(OUTDIR + "/proc/cpurates"));
	ncr := 0;
	for(crl := cr; crl != nil; crl = tl crl) {
		(nil, rt) := sys->tokenize(hd crl, " \t");
		t.asserteq(len rt, 2, "cpurates row is pid pct");
		pid := hd rt;
		rpct := int hd tl rt;
		t.assert(isint(pid), "cpurates pid numeric");
		t.assert(rpct >= 0 && rpct <= 100, "cpurates pct in range");
		found := 0;
		for(pl2 := pl; pl2 != nil; pl2 = tl pl2) {
			(nil, ft) := sys->tokenize(hd pl2, " \t");
			if(ft != nil && hd ft == pid) {
				found = 1;
				break;
			}
		}
		t.assert(found, "cpurates pid " + pid + " present in proc/list");
		ncr++;
	}
	t.assert(ncr >= 1, "cpurates non-empty");

	# net/current: census lines "tcp t c a" and "udp t c a".
	net := readfile(OUTDIR + "/net/current");
	nl := lines(net);
	t.asserteq(len nl, 2, "net/current has tcp and udp lines");
	for(nll := nl; nll != nil; nll = tl nll) {
		(nil, nt) := sys->tokenize(hd nll, " \t");
		t.asserteq(len nt, 4, "census line is proto t c a");
		proto := hd nt;
		t.assert(proto == "tcp" || proto == "udp", "census proto label");
		tot := int hd tl nt;
		conn := int hd tl tl nt;
		ann := int hd tl tl tl nt;
		t.assert(tot >= 0 && conn >= 0 && ann >= 0, "census counts non-negative");
		t.assert(conn + ann <= tot, "census states bounded by total");
	}

	# net/history mirrors the poll count.
	nh := lines(readfile(OUTDIR + "/net/history"));
	nnh := 0;
	for(nhl := nh; nhl != nil; nhl = tl nhl) {
		t.asserteq(ntoks(hd nhl), 4, "net/history line shape");
		nnh++;
	}
	t.assert(nnh >= 2, "net/history has samples");

	# Shutdown is observed within a poll.
	svc->shutdown();
	sys->sleep(1500);
	t.log("service shut down");
}

# The cpu figures, from a /prog of the test's own: a process that takes
# half of the time, one that waits and has taken an hour, and one in a
# system call.  Time is minutes:seconds.tenths (prog(3)); it was read as
# a number, which is the minutes, so every figure was 0, and every
# process was counted busy.
PROGDIR: con "/tmp/sysmon-test-prog";
CPUOUT: con "/tmp/sysmon-test-cpu";

progstat(pid, tenths: int, state: string)
{
	mkdir(PROGDIR + "/" + string pid);
	path := PROGDIR + "/" + string pid + "/status";
	# The line is as long each time: written over the last, the file is
	# never empty.  Made again, it was, and the service that read it then
	# had the process gone, and come with all its time at the next poll.
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		fd = sys->create(path, Sys->OWRITE, 8r666);
	sys->fprint(fd, "%8d %8d %10s %4d:%2.2d.%d %10s %5dK %s", pid, pid, "inferno",
		tenths/600, tenths/10%60, tenths%10, state, 10, "Mod");
}

mkdir(path: string)
{
	sys->create(path, Sys->OREAD, Sys->DMDIR|8r777);
}

cpusvc(m: MatrixService, ready: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	if(sys->bind(PROGDIR, "/prog", Sys->MREPL) < 0) {
		ready <-= sys->sprint("bind: %r");
		return;
	}
	ready <-= m->init("/", CPUOUT);
	m->run();
	ready <-= nil;
}

testCpu(t: ref T)
{
	mkdir(PROGDIR);
	mkdir(CPUOUT);
	progstat(11, 595, "ready");	# to 0:59.5: it passes a minute below
	progstat(12, 36000, "recv");
	progstat(13, 7, "release");
	m := load MatrixService "/dis/matrix/sysmon-svc.dis";
	if(m == nil)
		t.fatal(sys->sprint("cannot load sysmon-svc: %r"));
	ready := chan[1] of string;
	spawn cpusvc(m, ready);
	if((e := <-ready) != nil)
		t.fatal(e);
	t0 := sys->millisec();
	for(i := 0; i < 40; i++) {
		sys->sleep(100);
		progstat(11, 595 + (sys->millisec()-t0)/200, "ready");
	}
	(nil, toks) := sys->tokenize(readfile(CPUOUT + "/cpu/current"), " \t\n");
	if(len toks != 3)
		t.fatal("cpu/current is not three fields");
	pct := int hd toks;
	t.assert(pct >= 25 && pct <= 75, sys->sprint("a process taking half the time: %d%%", pct));
	t.assertseq(hd tl toks, "1", "one process runs");
	t.assertseq(hd tl tl toks, "3", "of three");
	for(l := lines(readfile(CPUOUT + "/proc/cpurates")); l != nil; l = tl l) {
		(nil, f) := sys->tokenize(hd l, " ");
		p := int hd tl f;
		if(hd f == "11")
			t.assert(p >= 25 && p <= 75, sys->sprint("its own rate: %d%%", p));
		else
			t.asserteq(p, 0, "the rate of one that waits");
	}
	m->shutdown();
	<-ready;
}

# A plot shows its file's newest samples however long the file is: it
# read the first 16K, and stopped moving when the file passed that.
testPlots(t: ref T)
{
	display := Display.allocate(nil);
	if(display == nil)
		t.skip(sys->sprint("no display: %r"));
	font := Font.open(display, "*default*");
	file := OUTDIR + "/longlog";
	for(l := "line-plot" :: "sparkline" :: nil; l != nil; l = tl l) {
		fd := sys->create(file, Sys->OWRITE, 8r666);
		for(i := 0; i < 3000; i++)
			sys->fprint(fd, "%d %d\n", 1000000+i, i%7);
		m := load MatrixDisplay "/dis/matrix/" + hd l + ".dis";
		if(m == nil)
			t.fatal(sys->sprint("cannot load %s: %r", hd l));
		t.assertnil(m->init(display, font, file), hd l + " init");
		m->resize(((0, 0), (200, 100)));
		m->update();
		t.asserteq(m->update(), 0, hd l + ": nothing new, nothing to draw");
		before := picture(display, m);
		sys->fprint(fd, "2000000 5000\n");
		t.asserteq(m->update(), 1, hd l + ": a sample added to a long file");
		t.assert(differ(before, picture(display, m)), hd l + ": is drawn");
		m->shutdown();
	}
	sys->remove(file);
}

picture(display: ref Display, m: MatrixDisplay): array of byte
{
	img := display.newimage(((0, 0), (200, 100)), Draw->RGB24, 0, Draw->Black);
	m->draw(img);
	b := array[200*100*3] of byte;
	img.readpixels(img.r, b);
	return b;
}

differ(a, b: array of byte): int
{
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 1;
	return 0;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("LoadDisplays", testLoadDisplays);
	run("LoadService", testLoadService);
	run("ServiceEndToEnd", testServiceEndToEnd);
	run("Cpu", testCpu);
	run("Plots", testPlots);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
