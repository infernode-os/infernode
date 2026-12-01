implement Wallet9pStripeTest;

#
# wallet9p's Stripe payments, when the wallet cannot learn what Stripe did.
#
#   - a Stripe payment created a PaymentIntent and never confirmed it
#     (no customer, no payment method, no confirm): no money moved, and
#     history said "pay".  Now an account's payments charge its
#     customer's saved payment method (its secret is
#     sk_...:cus_...:pm_...), and an account with no one to charge,
#     or a secret of another shape, is refused up front.
#
#   - the Idempotency-Key was made afresh on every execution of a Stripe
#     payment.  A transport error after the request left the outcome
#     unknown ("Stripe outcome uncertain"), the proposal was closed as an
#     error, and the approver's only retry was a new proposal: a new key,
#     so a second PaymentIntent for one approved payment had Stripe taken
#     the first.  Now the key is the proposal's, made at its first
#     approval; an uncertain outcome leaves the proposal pending, and
#     approving it again sends the same request (the same key) and
#     reserves no more of the budget.  History names the key, and the
#     PaymentIntent of a payment that went through.
#
# No request reaches Stripe: the account's key is no key, and wallet9p
# runs where /net is an empty directory, so every request is a transport
# error -- the uncertain outcome, every time.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "testing.m";
	testing: Testing;
	T: import testing;

Wallet9pStripeTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/wallet9p_stripe_test.b";

W: con "/mnt/wallet";
ACCT: con "stripetest";
AMT: con "5000";
DESC: con "invoice-4471";
KEYONLY: con "keyonly";

passed := 0;
failed := 0;
skipped := 0;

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

find(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return i;
	return -1;
}

has(s, sub: string): int
{
	return find(s, sub) >= 0;
}

hex(s: string): string
{
	h := "";
	b := array of byte s;
	for(i := 0; i < len b; i++)
		h += sys->sprint("%02x", int b[i]);
	return h;
}

# "sk_test_nokey": wallet9p keeps a Stripe secret's text as given
FAKESECRET: con "sk_test_nokey:cus_test1:pm_test1";

count(s, sub: string): int
{
	c := 0;
	for(i := 0; (k := find(s[i:], sub)) >= 0; i += k + len sub)
		c++;
	return c;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

strip(s: string): string
{
	while(len s > 0 && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	return s;
}

rd(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[16384] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

# the write's count, or its error
wr(path, data: string): (int, string)
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return (-1, sys->sprint("open %s: %r", path));
	b := array of byte data;
	n := sys->write(fd, b, len b);
	if(n <= 0)
		return (n, sys->sprint("%r"));
	return (n, nil);
}

waitfile(p: string, ms: int): int
{
	for(n := 0; n < ms; n += 10){
		(ok, nil) := sys->stat(p);
		if(ok >= 0)
			return 1;
		sys->sleep(10);
	}
	return 0;
}

# factotum, then wallet9p with no network
startserver(): string
{
	sh := load Sh Sh->PATH;
	if(sh == nil)
		return sys->sprint("cannot load sh: %r");
	(ok, nil) := sys->stat("/mnt/factotum/rpc");
	if(ok < 0){
		err := sh->system(nil, "/dis/auth/factotum.dis -s factotum.p" + string sys->pctl(0, nil));
		if(err != nil)
			return "factotum: " + err;
	}
	if(!waitfile("/mnt/factotum/ctl", 15000))
		return "factotum ctl never appeared";
	nonet := "/tmp/wallet9p_stripe_test.nonet." + string sys->pctl(0, nil);
	sys->create(nonet, Sys->OREAD, Sys->DMDIR|8r700);
	if(sys->bind(nonet, "/net", Sys->MREPL) < 0)
		return sys->sprint("can't hide /net: %r");
	if((err := sh->system(nil, "/dis/veltro/wallet9p.dis")) != nil)
		return "wallet9p: " + err;
	if(!waitfile(W + "/accounts", 20000))
		return "wallet mount never appeared";
	return nil;
}

# a payment on a fid of its own, kept open (its outcome is read there)
submit(t: ref T): (ref Sys->FD, string)
{
	fd := sys->open(W + "/" + ACCT + "/pay", Sys->ORDWR);
	if(fd == nil)
		t.fatal(sys->sprint("open pay: %r"));
	b := array of byte (AMT + " " + DESC);
	if(sys->write(fd, b, len b) <= 0)
		t.fatal(sys->sprint("write pay: %r"));
	sys->seek(fd, big 0, Sys->SEEKSTART);
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		t.fatal("no pending text");
	p := strip(string buf[0:n]);
	if(!prefix(p, "pending:"))
		t.fatal("not queued: " + p);
	return (fd, p[len "pending:":]);
}

# the Idempotency-Keys history names, in order
keys(hist: string): list of string
{
	l: list of string;
	for(i := 0; (k := find(hist[i:], " key ")) >= 0; ){
		i += k + len " key ";
		e := i;
		while(e < len hist && hist[e] != '\n' && hist[e] != ' ')
			e++;
		l = hist[i:e] :: l;
		i = e;
	}
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

testUncertainRetry(t: ref T)
{
	(n, err) := wr(W + "/new", "import stripe base " + ACCT + " " + hex(FAKESECRET));
	if(n <= 0)
		t.fatal("import: " + err);
	# room for two such payments: the cap is not what stops a second
	(n, err) = wr(W + "/" + ACCT + "/ctl", "budget 5000 10000 USD");
	if(n <= 0)
		t.fatal("budget: " + err);

	(fd, id) := submit(t);

	# the first approval: the request is a transport error
	(n, err) = wr(W + "/ctl", "approve " + id);
	t.assert(n <= 0 && has(err, "outcome uncertain"), "an approval whose outcome is unknown says so: " + err);
	t.assert(has(err, "stays pending") && has(err, "approve it again"), "and says the retry is the same proposal approved again: " + err);
	t.assert(has(rd(W + "/pending"), id + " "), "the proposal is still pending: " + rd(W + "/pending"));
	ctl := rd(W + "/" + ACCT + "/ctl");
	t.assert(has(ctl, "spent 5000"), "its amount is reserved: " + ctl);
	hist := rd(W + "/" + ACCT + "/history");
	k1 := keys(hist);
	t.assert(len k1 == 1 && prefix(hd k1, "infernode-"), "history names the request's Idempotency-Key: " + hist);

	# approved again: the same request, the budget reserved once
	(n, err) = wr(W + "/ctl", "approve " + id);
	t.assert(n <= 0 && has(err, "outcome uncertain"), "the retry's outcome is unknown too: " + err);
	ctl = rd(W + "/" + ACCT + "/ctl");
	t.assert(has(ctl, "spent 5000") && !has(ctl, "spent 10000"), "and reserves nothing more: " + ctl);
	hist = rd(W + "/" + ACCT + "/history");
	k2 := keys(hist);
	t.assert(len k2 == 2, sys->sprint("two attempts in history (%d): %s", len k2, hist));
	if(len k1 == 1 && len k2 == 2)
		t.assert(hd k2 == hd k1 && hd tl k2 == hd k1, "both with the one Idempotency-Key: " + hist);

	# denied: closed, and the requester learns it
	(n, err) = wr(W + "/ctl", "deny " + id);
	t.assert(n > 0, "the uncertain proposal can be denied: " + err);
	sys->seek(fd, big 0, Sys->SEEKSTART);
	buf := array[1024] of byte;
	r := sys->read(fd, buf, len buf);
	res := "";
	if(r > 0)
		res = strip(string buf[0:r]);
	t.assert(has(res, "denied"), "and its requester reads the denial: " + res);

	# a proposal of its own has a key of its own
	(nil, id2) := submit(t);
	t.assert(id2 != id, "a new proposal is a new payment: " + id2);
	wr(W + "/ctl", "approve " + id2);
	k3 := keys(rd(W + "/" + ACCT + "/history"));
	other := 0;
	for(l := k3; l != nil && len k1 == 1; l = tl l)
		if(hd l != hd k1)
			other++;
	t.assert(len k3 == 3 && other == 1, "with a key of its own: " + rd(W + "/" + ACCT + "/history"));
	wr(W + "/ctl", "deny " + id2);
}

# a secret of another shape is refused; a key with no one to charge
# can be kept (for its balance) but cannot pay
testSecretShape(t: ref T)
{
	bad := array[] of {
		"sk_test_x:cus_1",		# two parts
		"sk_test_x:pm_1:cus_1",		# out of order
		"sk_test_x:cus_1:pm_1 user=x",	# a factotum attribute
		"pk_test_x",			# a publishable key
		"sk_test_x::pm_1",
	};
	for(i := 0; i < len bad; i++) {
		(n, err) := wr(W + "/new", "import stripe base bad" + string i + " " + hex(bad[i]));
		t.assert(n <= 0 && has(err, "Stripe secret"), "refused: " + bad[i] + ": " + err);
		t.assert(!has(rd(W + "/accounts"), "bad" + string i), "and not made: " + bad[i]);
	}

	(n, err) := wr(W + "/new", "import stripe base " + KEYONLY + " " + hex("sk_test_nokey"));
	if(n <= 0)
		t.fatal("a key alone: " + err);
	fd := sys->open(W + "/" + KEYONLY + "/pay", Sys->ORDWR);
	if(fd == nil)
		t.fatal(sys->sprint("open pay: %r"));
	b := array of byte (AMT + " " + DESC);
	r := sys->write(fd, b, len b);
	err = sys->sprint("%r");
	t.assert(r <= 0 && has(err, "no customer and payment method"), "a key alone cannot pay: " + err);
	t.assert(!has(rd(W + "/pending"), KEYONLY), "and queues nothing: " + rd(W + "/pending"));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	sys->pctl(Sys->FORKNS, nil);
	if((err := startserver()) != nil){
		sys->fprint(sys->fildes(2), "wallet9p_stripe_test: %s\n", err);
		raise "fail:" + err;
	}

	run("SecretShape", testSecretShape);
	run("UncertainRetry", testUncertainRetry);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
