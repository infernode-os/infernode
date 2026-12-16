implement Stripe;

#
# Stripe API client.
#
# Uses Stripe's REST API with Basic auth (secret key as username).
# All requests go to https://api.stripe.com/v1/
#
# API key is provided at init time (retrieved from factotum by caller).
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;

include "bufio.m";
	bufio: Bufio;

include "json.m";
	json: JSON;
	JValue: import json;

include "encoding.m";
	base64: Encoding;

include "webclient.m";
	webclient: Webclient;
	Header, Response: import webclient;

include "stripe.m";

APIBASE: con "https://api.stripe.com/v1";

secretkey: string;

init(apikey: string): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	kr = load Keyring Keyring->PATH;
	if(kr == nil)
		return "cannot load Keyring";
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return "cannot load Bufio";
	json = load JSON JSON->PATH;
	if(json == nil)
		return "cannot load JSON";
	json->init(bufio);
	base64 = load Encoding Encoding->BASE64PATH;
	if(base64 == nil)
		return "cannot load base64";
	webclient = load Webclient Webclient->PATH;
	if(webclient == nil)
		return "cannot load Webclient";
	err := webclient->init();
	if(err != nil)
		return "webclient: " + err;

	if(apikey == nil || apikey == "")
		return "empty API key";
	secretkey = apikey;
	return nil;
}

#
# Charge a customer's saved payment method: one PaymentIntent, created
# and confirmed in one request (confirm=true), off_session since no one
# is there to authenticate it, and with no redirect-based methods (no
# one to follow a redirect either).  The intent this made before was
# never confirmed: no payment method, no confirm, so no money moved,
# yet its id came back as a payment made.
#
# POST /v1/payment_intents
#
charge(amount: int, currency, description, customer, paymentmethod, idempotencykey: string): (string, string, string, int)
{
	if(secretkey == "")
		return (nil, nil, "stripe not initialized", 0);
	if(customer == nil || customer == "" || paymentmethod == nil || paymentmethod == "")
		return (nil, nil, "no customer and payment method to charge", 0);

	body := "amount=" + string amount +
		"&currency=" + urlencode(currency) +
		"&description=" + urlencode(description) +
		"&customer=" + urlencode(customer) +
		"&payment_method=" + urlencode(paymentmethod) +
		"&confirm=true" +
		"&off_session=true" +
		"&automatic_payment_methods[enabled]=true" +
		"&automatic_payment_methods[allow_redirects]=never";

	(resp, err) := apipost("/payment_intents", body, idempotencykey);
	if(err != nil)
		return (nil, nil, err, 1);
	return chargeresult(resp.statuscode, string resp.body);
}

#
# What a charge's response says: (PaymentIntent id, its status, error,
# uncertain).  Paid is status "succeeded"; "processing" is accepted and
# not yet settled.  Anything else is not a payment.
#
# Uncertain is a response that does not say what Stripe did: a 5xx, a
# 409 (a request with this key still in flight), a 429, or a body that
# is not Stripe's.  The same request again (the same Idempotency-Key)
# is safe and is answered with what Stripe did.  Any other 4xx is
# Stripe's refusal: no money moved (a 402 decline names the intent it
# left unpaid).
#
chargeresult(statuscode: int, body: string): (string, string, string, int)
{
	jv := parsejson(body);
	if(statuscode >= 500 || statuscode == 409 || statuscode == 429 ||
	   statuscode < 200 || jv == nil || !jv.isobject())
		return (nil, nil, sys->sprint("HTTP %d from Stripe", statuscode), 1);

	if(statuscode >= 300) {
		errobj := jv.get("error");
		if(errobj == nil || !errobj.isobject())
			return (nil, nil, sys->sprint("HTTP %d from Stripe", statuscode), 1);
		msg := getstr(errobj, "code");
		if(msg == "")
			msg = getstr(errobj, "type");
		if((dc := getstr(errobj, "decline_code")) != "")
			msg += " (" + dc + ")";
		if(msg == "")
			msg = sys->sprint("HTTP %d", statuscode);
		id := "";
		status := "";
		pi := errobj.get("payment_intent");
		if(pi != nil && pi.isobject()) {
			id = getstr(pi, "id");
			status = getstr(pi, "status");
		}
		return (id, status, "declined: " + msg, 0);
	}

	id := getstr(jv, "id");
	status := getstr(jv, "status");
	if(id == "" || status == "")
		return (nil, nil, "Stripe's answer names no payment intent", 1);
	case status {
	"succeeded" or "processing" =>
		return (id, status, nil, 0);
	}
	return (id, status, "not paid: " + status, 0);
}

#
# Get account balance.
# GET /v1/balance
#
balance(): (string, string)
{
	if(secretkey == "")
		return (nil, "stripe not initialized");

	(resp, err) := apiget("/balance");
	if(err != nil)
		return (nil, err);

	jv := parsejson(string resp.body);
	if(jv == nil)
		return (nil, "invalid JSON response");

	# Parse available balance
	avail := jv.get("available");
	if(avail == nil || !avail.isarray())
		return ("0", nil);

	result := "";
	pick a := avail {
	Array =>
		for(i := 0; i < len a.a; i++) {
			b := a.a[i];
			if(b != nil && b.isobject()) {
				amt := getstr(b, "amount");
				cur := getstr(b, "currency");
				if(result != "")
					result += ", ";
				result += amt + " " + cur;
			}
		}
	}

	if(result == "")
		result = "0";
	return (result, nil);
}

#
# List recent charges.
# GET /v1/charges?limit=N
#
recent(count: int): (string, string)
{
	if(secretkey == "")
		return (nil, "stripe not initialized");

	(resp, err) := apiget("/charges?limit=" + string count);
	if(err != nil)
		return (nil, err);

	jv := parsejson(string resp.body);
	if(jv == nil)
		return (nil, "invalid JSON response");

	data := jv.get("data");
	if(data == nil || !data.isarray())
		return ("no charges", nil);

	result := "";
	pick a := data {
	Array =>
		for(i := 0; i < len a.a; i++) {
			ch := a.a[i];
			if(ch != nil && ch.isobject()) {
				id := getstr(ch, "id");
				amt := getstr(ch, "amount");
				cur := getstr(ch, "currency");
				status := getstr(ch, "status");
				result += id + " " + amt + " " + cur + " " + status + "\n";
			}
		}
	}

	if(result == "")
		result = "no charges\n";
	return (result, nil);
}

#
# HTTP helpers
#

apiget(path: string): (ref Response, string)
{
	url := APIBASE + path;
	hdrs := authheader() :: nil;
	return webclient->request("GET", url, hdrs, nil);
}

apipost(path: string, body, idempotencykey: string): (ref Response, string)
{
	url := APIBASE + path;
	hdrs :=
		authheader() ::
		Header("Content-Type", "application/x-www-form-urlencoded") ::
		nil;
	if(idempotencykey != nil && idempotencykey != "")
		hdrs = Header("Idempotency-Key", idempotencykey) :: hdrs;
	return webclient->request("POST", url, hdrs, array of byte body);
}

# Stripe uses Basic auth with secret key as username, empty password
authheader(): Header
{
	creds := secretkey + ":";
	encoded := base64->enc(array of byte creds);
	return Header("Authorization", "Basic " + encoded);
}

#
# Utility helpers
#

parsejson(s: string): ref JValue
{
	iob := bufio->sopen(s);
	if(iob == nil)
		return nil;
	(jv, nil) := json->readjson(iob);
	return jv;
}

getstr(jv: ref JValue, field: string): string
{
	v := jv.get(field);
	if(v == nil)
		return "";
	if(v.isstring()) {
		pick sv := v {
		String =>
			return sv.s;
		}
	}
	if(v.isint()) {
		pick iv := v {
		Int =>
			return string iv.value;
		}
	}
	return "";
}

# Simple URL encoding for Stripe form bodies
urlencode(s: string): string
{
	result := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		   (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~')
			result[len result] = c;
		else if(c == ' ')
			result += "+";
		else
			result += sys->sprint("%%%02X", c);
	}
	return result;
}
