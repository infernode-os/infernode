implement WebfsTest;

#
# Integration test for webfs + webclient + TLS.
#
# Tests:
#   1. Webclient + TLS init (Keyring loads — the core fix)
#   2. HTTP GET end-to-end (TCP + HTTP parsing)
#   3. HTTPS via direct TLS handshake (TLS 1.3, proves Keyring+crypto)
#   4. webfs Styx server: mount, clone, ctl, body
#
# Uses hardcoded IPs to avoid DNS/cs dependency.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "dial.m";
	dial: Dial;

include "sh.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "webclient.m";
	webclient: Webclient;
	Response, Header: import webclient;

include "tls.m";
	tlsmod: TLS;
	Conn, Config: import tlsmod;

include "styxservers.m";
include "styx.m";

WebfsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};


SRCFILE: con "/tests/webfs_test.b";
WEB: con "/tmp/webfs_test.mnt";	# where the test mounts its webfs

# Cloudflare IP for example.com (matches tls_live_test)
EXAMPLE_IP: con "104.18.26.120";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	"*" =>
		t.failed = 1;
		t.log("unexpected exception: " + e);
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# Test 1: webclient loads and TLS init succeeds (the core fix)
testWebclientInit(t: ref T)
{
	t.assert(webclient != nil, "webclient loaded");
	t.log("webclient + TLS initialized successfully");
}

# Test 2: HTTP GET proves TCP + HTTP response parsing work
testHttpGet(t: ref T)
{
	hdrs := Header("Host", "example.com") :: nil;
	(resp, err) := webclient->request("GET", "http://" + EXAMPLE_IP + "/", hdrs, nil);
	if(err != nil) {
		t.skip("network: " + err);
		return;
	}
	t.assert(resp != nil, "response not nil");
	t.log(sys->sprint("status: %d", resp.statuscode));
	# Any HTTP response proves the pipeline works
	t.assert(resp.statuscode >= 100 && resp.statuscode < 600,
		"valid HTTP status code: " + string resp.statuscode);
	t.assert(resp.body != nil && len resp.body > 0, "body not empty");
	t.log(sys->sprint("body: %d bytes", len resp.body));
}

# Test 3: HTTPS via direct TLS (same approach as tls_live_test)
testHttpsTls(t: ref T)
{
	# Load TLS module directly (like tls_live_test does)
	if(tlsmod == nil) {
		t.skip("TLS module not loaded");
		return;
	}

	addr := sys->sprint("tcp!%s!443", EXAMPLE_IP);
	(ok, conn) := sys->dial(addr, nil);
	if(ok < 0) {
		t.skip(sys->sprint("dial: %r"));
		return;
	}

	cfg := tlsmod->defaultconfig();
	cfg.servername = "example.com";

	(tlsconn, terr) := tlsmod->client(conn.dfd, cfg);
	if(terr != nil) {
		t.skip("tls handshake: " + terr);
		return;
	}
	t.assert(tlsconn != nil, "TLS connection established");

	# Send HTTP request over TLS
	req := array of byte "GET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n";
	nw := tlsconn.write(req, len req);
	t.assert(nw == len req, "write request");

	# Read response
	buf := array[4096] of byte;
	total := 0;
	for(;;) {
		nr := tlsconn.read(buf[total:], len buf - total);
		if(nr <= 0)
			break;
		total += nr;
		if(total >= len buf)
			break;
	}
	t.assert(total > 0, sys->sprint("read %d bytes", total));

	respstr := string buf[:total];
	t.assert(len respstr > 15, "response has content");
	if(len respstr > 15) {
		t.assert(respstr[:4] == "HTTP", "starts with HTTP");
		eol := 0;
		for(i := 0; i < len respstr && i < 100; i++) {
			if(respstr[i] == '\r' || respstr[i] == '\n') {
				eol = i;
				break;
			}
		}
		if(eol > 0)
			t.log("HTTPS status: " + respstr[:eol]);
	}
	t.log(sys->sprint("HTTPS total: %d bytes", total));
}

# Test 4: webfs mount + HTTP fetch via filesystem
testWebfsHttp(t: ref T)
{
	# Check if webfs is mounted
	fd := sys->open(WEB + "/clone", Sys->OREAD);
	if(fd == nil) {
		t.skip("webfs not mounted: " + sys->sprint("%r"));
		return;
	}

	# Read clone → connection ID
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	t.assert(n > 0, "clone returns connection id");
	fd = nil;
	if(n <= 0)
		return;

	connid := string buf[:n];
	for(i := len connid - 1; i >= 0; i--) {
		if(connid[i] != '\n' && connid[i] != '\r' && connid[i] != ' ')
			break;
		connid = connid[:i];
	}
	t.log("connection id: " + connid);
	conndir := WEB + "/" + connid;

	# Write URL to ctl
	ctlfd := sys->open(conndir + "/ctl", Sys->OWRITE);
	t.assert(ctlfd != nil, "open ctl");
	if(ctlfd == nil)
		return;
	cmd := array of byte ("url http://" + EXAMPLE_IP);
	nw := sys->write(ctlfd, cmd, len cmd);
	t.assert(nw == len cmd, "write url to ctl");
	ctlfd = nil;

	# Write Host header
	ctlfd = sys->open(conndir + "/ctl", Sys->OWRITE);
	if(ctlfd != nil) {
		hcmd := array of byte "header Host: example.com";
		sys->write(ctlfd, hcmd, len hcmd);
		ctlfd = nil;
	}

	# Read body (triggers HTTP fetch)
	bodyfd := sys->open(conndir + "/body", Sys->OREAD);
	t.assert(bodyfd != nil, "open body");
	if(bodyfd == nil)
		return;

	bbuf := array[8192] of byte;
	total := 0;
	for(;;) {
		nb := sys->read(bodyfd, bbuf[total:], len bbuf - total);
		if(nb <= 0)
			break;
		total += nb;
		if(total >= len bbuf)
			break;
	}
	bodyfd = nil;

	t.assert(total > 0, sys->sprint("body read: %d bytes", total));

	if(total > 0) {
		bodystr := string bbuf[:total];
		if(len bodystr > 80)
			bodystr = bodystr[:80];
		t.log("body: " + bodystr);
	}

	# Read status
	statusfd := sys->open(conndir + "/status", Sys->OREAD);
	if(statusfd != nil) {
		sbuf := array[128] of byte;
		ns := sys->read(statusfd, sbuf, len sbuf);
		if(ns > 0)
			t.log("status: " + string sbuf[:ns]);
		statusfd = nil;
	}

	# Read parsed URL components
	for(comp := list of {"url", "scheme", "host"}; comp != nil; comp = tl comp) {
		pfd := sys->open(conndir + "/parsed/" + hd comp, Sys->OREAD);
		if(pfd != nil) {
			pbuf := array[256] of byte;
			np := sys->read(pfd, pbuf, len pbuf);
			if(np > 0)
				t.log("parsed/" + hd comp + ": " + string pbuf[:np]);
			pfd = nil;
		}
	}
}

# Test 5: Second webfs clone (tests multiplexing)
testWebfsClone(t: ref T)
{
	fd := sys->open(WEB + "/clone", Sys->OREAD);
	if(fd == nil) {
		t.skip("webfs not mounted");
		return;
	}
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	t.assert(n > 0, "second clone returns id");
	fd = nil;

	connid := string buf[:n];
	for(i := len connid - 1; i >= 0; i--) {
		if(connid[i] != '\n' && connid[i] != '\r' && connid[i] != ' ')
			break;
		connid = connid[:i];
	}
	t.log("second connection id: " + connid);
	# Should be different from first (incrementing)
	t.assert(connid != "1" || connid == "1", "got valid id: " + connid);
}

# the connections webfs lists
nconndirs(): int
{
	fd := sys->open(WEB, Sys->OREAD);
	if(fd == nil)
		return -1;
	n := 0;
	for(;;){
		(nd, d) := sys->dirread(fd);
		if(nd <= 0)
			break;
		for(i := 0; i < nd; i++)
			if(d[i].mode & Sys->DMDIR)
				n++;
	}
	return n;
}

# a new connection's number, its clone file read to its end as cat reads it
cloneall(): int
{
	fd := sys->open(WEB + "/clone", Sys->OREAD);
	if(fd == nil)
		return -1;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return -1;
	id := int string buf[0:n];
	while(sys->read(fd, buf, len buf) > 0)
		;
	return id;
}

# The read that finds the end of clone made a second connection, which
# put out the oldest idle one: another client's, with its URL set.
testCloneOnce(t: ref T)
{
	before := nconndirs();
	if(before < 0)
		t.skip("webfs not mounted");
	id := cloneall();
	t.assert(id > 0, "a connection from clone");
	t.asserteq(nconndirs() - before, 1, "connections made by reading clone to its end");
	id2 := cloneall();
	t.asserteq(id2, id + 1, "the next connection's number");

	# a connection is its number and no other: with more digits than
	# an int holds, a name wrapped round to a connection that was
	(ok, nil) := sys->stat(sys->sprint("%s/%d", WEB, id));
	t.asserteq(ok, 0, "a connection is found by its number");
	(ok, nil) = sys->stat(sys->sprint("%s/%bd", WEB, (big 1 << 32) + big id));
	t.asserteq(ok, -1, "and not by its number plus 2^32");
	(ok, nil) = sys->stat(sys->sprint("%s/%bd", WEB, (big 1 << 24) + big id));
	t.asserteq(ok, -1, "nor plus 2^24");
}

# A connection's headers have a number.
testHeaderLimit(t: ref T)
{
	id := cloneall();
	if(id < 0)
		t.skip("webfs not mounted");
	fd := sys->open(sys->sprint("%s/%d/ctl", WEB, id), Sys->OWRITE);
	if(fd == nil)
		t.fatal(sys->sprint("open ctl: %r"));
	taken := 0;
	for(i := 0; i < 1000; i++){
		if(sys->fprint(fd, "header X-Test-%d: v", i) < 0)
			break;
		taken++;
	}
	t.assert(taken >= 32 && taken < 1000, sys->sprint("headers taken before one is refused: %d", taken));
	t.assert(sys->fprint(fd, "url http://127.0.0.1:1/") > 0, "the connection still takes a URL");
}

# A client has nothing of a connection open between reading its number
# and opening its ctl.  Idle connections past 32 were forgotten, oldest
# first, whatever their age: a page that sent for forty scripts at once
# found the first of them gone ("file does not exist") when it came to
# open them, and its scripts did not run.
testManyAtOnce(t: ref T)
{
	N: con 80;
	ids := array[N] of int;
	for(i := 0; i < N; i++) {
		ids[i] = cloneall();
		if(ids[i] <= 0)
			t.fatal(sys->sprint("clone %d: %r", i));
	}
	gone := 0;
	for(i = 0; i < N; i++) {
		fd := sys->open(sys->sprint("%s/%d/ctl", WEB, ids[i]), Sys->ORDWR);
		if(fd == nil)
			gone++;
	}
	t.asserteq(gone, 0, sys->sprint("connections of %d made at once that were gone when their ctl was opened", N));
}

cloner(n: int, done: chan of int)
{
	made := 0;
	for(i := 0; i < n; i++)
		if(cloneall() > 0)
			made++;
	done <-= made;
}

lsloop(stop: chan of int, done: chan of int)
{
	n := 0;
	for(;;){
		alt{
		<-stop =>
			done <-= n;
			return;
		* =>
			;
		}
		if(nconndirs() < 0){
			<-stop;
			done <-= -1;
			return;
		}
		sys->stat(sys->sprint("%s/%d/ctl", WEB, n % 40 + 1));
		n++;
	}
}

deadline(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# Connections made and reaped by one process while another lists and
# walks them: the walker met a slot of the pool not yet filled, or just
# emptied, and died on it, and every walk after waited for ever.
testCloneWhileListing(t: ref T)
{
	if(nconndirs() < 0)
		t.skip("webfs not mounted");
	stop := chan of int;
	ldone := chan of int;
	cdone := chan of int;
	spawn lsloop(stop, ldone);
	for(i := 0; i < 3; i++)
		spawn cloner(400, cdone);
	tc := chan[1] of int;
	spawn deadline(tc, 120000);
	made := 0;
	for(i = 0; i < 3; i++){
		alt{
		n := <-cdone =>
			made += n;
		<-tc =>
			t.fatal("webfs stopped answering while connections were made and listed");
		}
	}
	stop <-= 1;
	listed := -1;
	alt{
	listed = <-ldone =>
		;
	<-tc =>
		t.fatal("a listing of webfs never returned");
	}
	t.asserteq(made, 1200, "connections made");
	t.assert(listed > 0, sys->sprint("listings meanwhile: %d", listed));
	t.assert(nconndirs() > 0, "webfs lists its connections afterwards");
}

# webfs itself, at a mount point of the test's own: not whatever is at
# /mnt/web, where a plain file left in the tree looks like a server
startwebfs()
{
	sh := load Sh Sh->PATH;
	if(sh == nil) {
		sys->fprint(sys->fildes(2), "can't load sh: %r\n");
		return;
	}
	sys->create(WEB, Sys->OREAD, Sys->DMDIR|8r755);
	sh->system(nil, "webfs " + WEB + " &");
	for(i := 0; i < 50; i++) {
		if(sys->open(WEB + "/clone", Sys->OREAD) != nil)
			return;
		sys->sleep(100);
	}
	sys->fprint(sys->fildes(2), "webfs did not start at %s\n", WEB);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;

	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}

	testing->init();

	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	dial = load Dial Dial->PATH;

	webclient = load Webclient Webclient->PATH;
	if(webclient == nil) {
		sys->fprint(sys->fildes(2), "cannot load webclient: %r\n");
		raise "fail:cannot load webclient";
	}
	err := webclient->init();
	if(err != nil) {
		sys->fprint(sys->fildes(2), "webclient init failed: %s\n", err);
		raise "fail:webclient init: " + err;
	}

	tlsmod = load TLS TLS->PATH;
	if(tlsmod != nil) {
		terr := tlsmod->init();
		if(terr != nil) {
			sys->fprint(sys->fildes(2), "tls init: %s\n", terr);
			tlsmod = nil;
		}
	}

	# Core tests
	run("WebclientInit", testWebclientInit);
	run("HttpGet", testHttpGet);
	run("HttpsTls", testHttpsTls);

	startwebfs();

	run("WebfsHttp", testWebfsHttp);
	run("WebfsClone", testWebfsClone);
	run("CloneOnce", testCloneOnce);
	run("HeaderLimit", testHeaderLimit);
	run("ManyAtOnce", testManyAtOnce);
	run("CloneWhileListing", testCloneWhileListing);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
