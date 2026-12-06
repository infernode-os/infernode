implement StripeTest;

#
# What a Stripe charge's answer means (Stripe->chargeresult), and the
# budget a refused charge gives back (Wallet->release).
#
#   - wallet9p created a PaymentIntent and never confirmed it, and took
#     its id for a payment made.  A charge is now confirmed in its one
#     request, and is a payment only when Stripe says "succeeded" (or
#     "processing": accepted, settling).  An answer that does not say
#     what Stripe did is uncertain (the same request is safe to send
#     again); a refusal is not a payment, and its budget is given back.
#
# No request is made: chargeresult reads the answers it is handed.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;
include "stripe.m";
	stripe: Stripe;
include "wallet.m";
	wallet: Wallet;
include "ethcrypto.m";
	ethcrypto: Ethcrypto;

StripeTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/stripe_test.b";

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

has(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

Case: adt {
	what:	string;
	code:	int;
	body:	string;
	id:	string;	# the intent named ("" none)
	status:	string;
	paid:	int;	# no error
	unsure:	int;
	errhas:	string;
};

testChargeResult(t: ref T)
{
	cases := array[] of {
		Case("succeeded", 200, "{\"id\":\"pi_1\",\"object\":\"payment_intent\",\"status\":\"succeeded\"}",
			"pi_1", "succeeded", 1, 0, nil),
		Case("processing", 200, "{\"id\":\"pi_2\",\"status\":\"processing\"}",
			"pi_2", "processing", 1, 0, nil),
		Case("the unconfirmed intent of before", 200, "{\"id\":\"pi_3\",\"status\":\"requires_payment_method\"}",
			"pi_3", "requires_payment_method", 0, 0, "not paid"),
		Case("needs the cardholder", 200, "{\"id\":\"pi_4\",\"status\":\"requires_action\"}",
			"pi_4", "requires_action", 0, 0, "not paid"),
		Case("declined", 402, "{\"error\":{\"type\":\"card_error\",\"code\":\"card_declined\",\"decline_code\":\"insufficient_funds\",\"payment_intent\":{\"id\":\"pi_5\",\"status\":\"requires_payment_method\"}}}",
			"pi_5", "requires_payment_method", 0, 0, "card_declined (insufficient_funds)"),
		Case("off-session authentication", 402, "{\"error\":{\"type\":\"card_error\",\"code\":\"authentication_required\",\"payment_intent\":{\"id\":\"pi_6\",\"status\":\"requires_payment_method\"}}}",
			"pi_6", "requires_payment_method", 0, 0, "authentication_required"),
		Case("a bad request", 400, "{\"error\":{\"type\":\"invalid_request_error\",\"code\":\"resource_missing\"}}",
			"", "", 0, 0, "resource_missing"),
		Case("a bad key", 401, "{\"error\":{\"type\":\"invalid_request_error\"}}",
			"", "", 0, 0, "invalid_request_error"),
		Case("Stripe's own error", 500, "{\"error\":{\"type\":\"api_error\"}}",
			"", "", 0, 1, "HTTP 500"),
		Case("the key's request still in flight", 409, "{\"error\":{\"type\":\"idempotency_error\"}}",
			"", "", 0, 1, "HTTP 409"),
		Case("rate limited", 429, "{\"error\":{\"type\":\"rate_limit_error\"}}",
			"", "", 0, 1, "HTTP 429"),
		Case("not Stripe's answer", 200, "<html>proxy</html>",
			"", "", 0, 1, "HTTP 200"),
		Case("an answer naming no intent", 200, "{\"object\":\"payment_intent\"}",
			"", "", 0, 1, "no payment intent"),
		Case("a 4xx with no error", 403, "{\"id\":\"pi_7\"}",
			"", "", 0, 1, "HTTP 403"),
	};
	for(i := 0; i < len cases; i++) {
		c := cases[i];
		(id, status, err, unsure) := stripe->chargeresult(c.code, c.body);
		t.assert(unsure == c.unsure, sys->sprint("%s: uncertain %d, want %d (%s)", c.what, unsure, c.unsure, err));
		t.assert((err == nil) == c.paid, sys->sprint("%s: paid %d, want %d (%s)", c.what, err == nil, c.paid, err));
		t.assert(id == c.id, sys->sprint("%s: intent %q, want %q", c.what, id, c.id));
		t.assert(status == c.status, sys->sprint("%s: status %q, want %q", c.what, status, c.status));
		if(c.errhas != nil)
			t.assert(has(err, c.errhas), sys->sprint("%s: error %q names %q", c.what, err, c.errhas));
	}
}

# a charge with no one to charge is not sent
testNoCustomer(t: ref T)
{
	(nil, nil, err, unsure) := stripe->charge(500, "usd", "x", "", "pm_1", "k");
	t.assert(err != nil && !unsure, "no customer: " + err);
	(nil, nil, err, unsure) = stripe->charge(500, "usd", "x", "cus_1", nil, "k");
	t.assert(err != nil && !unsure, "no payment method: " + err);
}

spent(a: ref Wallet->Account): string
{
	b := wallet->budgetfor(a);
	if(b == nil)
		return "none";
	return ethcrypto->betodec(b.spent);
}

testRelease(t: ref T)
{
	a := ref Wallet->Account("releasetest", Wallet->ACCT_STRIPE, "stripe", "stripe:releasetest");
	wallet->setbudget(a, ref Wallet->Budget(ethcrypto->dectobe("5000"), ethcrypto->dectobe("10000"), nil, "USD"));
	t.assert(wallet->reserve(a, ethcrypto->dectobe("300")) == nil, "reserve 300");
	t.assert(wallet->reserve(a, ethcrypto->dectobe("4000")) == nil, "reserve 4000");
	t.assert(spent(a) == "4300", "spent 4300: " + spent(a));
	wallet->release(a, ethcrypto->dectobe("4000"));
	t.assert(spent(a) == "300", "a refused 4000 given back: " + spent(a));
	# a borrow across bytes
	t.assert(wallet->reserve(a, ethcrypto->dectobe("4700")) == nil, "reserve 4700");
	wallet->release(a, ethcrypto->dectobe("257"));
	t.assert(spent(a) == "4743", "5000 - 257: " + spent(a));
	wallet->release(a, ethcrypto->dectobe("99999"));
	t.assert(spent(a) == "0", "never below zero: " + spent(a));
	t.assert(wallet->reserve(a, ethcrypto->dectobe("5000")) == nil, "and the cap is whole again");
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

	stripe = load Stripe Stripe->PATH;
	wallet = load Wallet Wallet->PATH;
	ethcrypto = load Ethcrypto Ethcrypto->PATH;
	if(stripe == nil || wallet == nil || ethcrypto == nil){
		sys->fprint(sys->fildes(2), "stripe_test: cannot load: %r\n");
		raise "fail:load";
	}
	if((err := stripe->init("sk_test_nokey")) != nil){
		sys->fprint(sys->fildes(2), "stripe_test: init: %s\n", err);
		raise "fail:init";
	}
	ethcrypto->init();
	if((werr := wallet->init()) != nil){
		sys->fprint(sys->fildes(2), "stripe_test: wallet: %s\n", werr);
		raise "fail:init";
	}

	run("ChargeResult", testChargeResult);
	run("NoCustomer", testNoCustomer);
	run("Release", testRelease);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
