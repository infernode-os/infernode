implement OAuth;

#
# OAuth 2.0 for a client on this machine: oauth(2).
#

include "sys.m";
	sys: Sys;

include "legacy.m";

include "bufio.m";
	bufio: Bufio;

include "keyring.m";
	keyring: Keyring;

include "security.m";
	random: Random;

include "encoding.m";
	base64: Encoding;

include "daytime.m";
	daytime: Daytime;

include "json.m";
	json: JSON;
	JValue: import json;

include "webclient.m";
	webclient: Webclient;
	Header: import webclient;

include "oauth.m";

init(): string
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	keyring = load Keyring Keyring->PATH;
	random = load Random Random->PATH;
	base64 = load Encoding Encoding->BASE64PATH;
	daytime = load Daytime Daytime->PATH;
	json = load JSON JSON->PATH;
	if(bufio == nil || keyring == nil || random == nil || base64 == nil ||
	   daytime == nil || json == nil)
		return sys->sprint("oauth: cannot load a module: %r");
	json->init(bufio);
	# OAuth is an exception to the core (/lib/sh/core): identity
	# providers speak the public web's TLS.  The HTTP client, and the
	# TLS under it, are loaded in a process with the legacy pieces
	# (legacy(2)), and so speak them; the caller (factotum, auth/oauth)
	# keeps its name space.
	r := chan of string;
	spawn legacyweb(r);
	e := <-r;
	if(e != nil)
		return "oauth: webclient: " + e;
	# What is posted here is secrets (the client's, a refresh token, a
	# code and its verifier): it goes to the endpoint named and no
	# further.  A 307 or 308 would have sent it wherever the answer said.
	webclient->setredirects(0);
	return nil;
}

# base64 without padding, with - and _ (RFC 4648 section 5)
b64url(a: array of byte): string
{
	s := base64->enc(a);
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'+' =>	r[len r] = '-';
		'/' =>	r[len r] = '_';
		'=' =>	;
		* =>	r[len r] = s[i];
		}
	return r;
}

pkce(): (string, string)
{
	# 32 random bytes give a verifier of 43 characters, the least
	# RFC 7636 allows
	v := b64url(random->randombuf(Random->NotQuiteRandom, 32));
	d := array[Keyring->SHA256dlen] of byte;
	b := array of byte v;
	keyring->sha256(b, len b, d, nil);
	return (v, b64url(d));
}

state(): string
{
	return b64url(random->randombuf(Random->NotQuiteRandom, 16));
}

authurl(authorize: string, c: ref Client, redirect, scope, st, challenge: string,
	extra: list of (string, string)): string
{
	l := ("response_type", "code") ::
		("client_id", c.id) ::
		("redirect_uri", redirect) ::
		("state", st) ::
		("code_challenge", challenge) ::
		("code_challenge_method", "S256") :: nil;
	if(scope != nil)
		l = ("scope", scope) :: l;
	for(; extra != nil; extra = tl extra)
		l = hd extra :: l;
	sep := "?";
	for(i := 0; i < len authorize; i++)
		if(authorize[i] == '?')
			sep = "&";
	return authorize + sep + formencode(l);
}

exchange(c: ref Client, code, verifier, redirect: string): (ref Token, string)
{
	l := ("grant_type", "authorization_code") ::
		("code", code) ::
		("redirect_uri", redirect) ::
		("code_verifier", verifier) :: nil;
	return tokenpost(c, l);
}

refresh(c: ref Client, refreshtoken, scope: string): (ref Token, string)
{
	if(refreshtoken == nil)
		return (nil, "no refresh token");
	l := ("grant_type", "refresh_token") ::
		("refresh_token", refreshtoken) :: nil;
	if(scope != nil)
		l = ("scope", scope) :: l;
	return tokenpost(c, l);
}

devicestart(c: ref Client, deviceurl, scope: string): (ref Device, string)
{
	if((e := urlok(deviceurl)) != nil)
		return (nil, e);
	l := ("client_id", c.id) :: nil;
	if(scope != nil)
		l = ("scope", scope) :: l;
	(jv, err) := post(deviceurl, l);
	if(err != nil)
		return (nil, err);
	d := ref Device;
	d.code = jstr(jv, "device_code");
	d.usercode = jstr(jv, "user_code");
	d.uri = jstr(jv, "verification_uri");
	if(d.uri == nil)
		d.uri = jstr(jv, "verification_url");	# Google's name for it
	d.uricomplete = jstr(jv, "verification_uri_complete");
	d.interval = jint(jv, "interval");
	if(d.interval <= 0)
		d.interval = 5;
	if(d.interval > 600)
		d.interval = 600;
	# what the user is shown and sent to
	if(hasctl(d.code) || hasctl(d.usercode) || hasctl(d.uri) || hasctl(d.uricomplete))
		return (nil, "device authorization: a control character in the answer");
	ue := urlok(d.uri);
	if(d.uri != nil && ue != nil)
		return (nil, "device authorization: verification_uri: " + ue);
	if(d.uricomplete != nil && (ue = urlok(d.uricomplete)) != nil)
		return (nil, "device authorization: verification_uri_complete: " + ue);
	ex := jint(jv, "expires_in");
	if(ex <= 0)
		ex = 600;
	d.expires = daytime->now() + ex;
	if(d.code == nil || d.usercode == nil || d.uri == nil)
		return (nil, "device authorization: the answer has no device_code, user_code or verification_uri");
	return (d, nil);
}

devicepoll(c: ref Client, d: ref Device): (ref Token, string)
{
	interval := d.interval;
	for(;;) {
		if(daytime->now() >= d.expires)
			return (nil, "device authorization: expired before it was approved");
		sys->sleep(interval * 1000);
		l := ("grant_type", "urn:ietf:params:oauth:grant-type:device_code") ::
			("device_code", d.code) :: nil;
		(t, err) := tokenpost(c, l);
		if(t != nil)
			return (t, nil);
		# RFC 8628 3.5: these two mean go on asking
		if(prefix(err, "authorization_pending"))
			continue;
		if(prefix(err, "slow_down")) {
			interval += 5;
			continue;
		}
		return (nil, err);
	}
}

#
# The token endpoint
#

tokenpost(c: ref Client, l: list of (string, string)): (ref Token, string)
{
	if((e := urlok(c.tokenurl)) != nil)
		return (nil, e);
	l = ("client_id", c.id) :: l;
	if(c.secret != nil)
		l = ("client_secret", c.secret) :: l;
	(jv, err) := post(c.tokenurl, l);
	if(err != nil)
		return (nil, err);
	t := ref Token;
	t.access = jstr(jv, "access_token");
	t.refresh = jstr(jv, "refresh_token");
	t.scope = jstr(jv, "scope");
	t.kind = jstr(jv, "token_type");
	if(t.access == nil)
		return (nil, "the token endpoint's answer has no access_token");
	# A token is kept on a line of factotum's key file and sent in a
	# header: one with a control character in it is no token.  The
	# field is named, never the value.
	if(hasctl(t.access))
		return (nil, "the token endpoint's answer has a control character in access_token");
	if(hasctl(t.refresh))
		return (nil, "the token endpoint's answer has a control character in refresh_token");
	if(hasctl(t.scope))
		return (nil, "the token endpoint's answer has a control character in scope");
	if(hasctl(t.kind))
		return (nil, "the token endpoint's answer has a control character in token_type");
	ex := jint(jv, "expires_in");
	if(ex > 0)
		t.expires = daytime->now() + ex;
	return (t, nil);
}

# A form posted, the answer's JSON object.  An OAuth error (RFC 6749
# 5.2) comes back as "error: description", its code first.
post(url: string, l: list of (string, string)): (ref JValue, string)
{
	hdrs := Header("Content-Type", "application/x-www-form-urlencoded") ::
		Header("Accept", "application/json") :: nil;
	(r, err) := webclient->request("POST", url, hdrs, array of byte formencode(l));
	if(r == nil)
		return (nil, hostof(url) + ": " + err);
	if(r.statuscode >= 300 && r.statuscode < 400)
		return (nil, sys->sprint("%s: %d: a redirect, which is not followed with a secret", hostof(url), r.statuscode));
	(jv, jerr) := json->readjson(bufio->aopen(r.body));
	if(jv == nil || !jv.isobject()) {
		if(r.statuscode != 200)
			return (nil, sys->sprint("%s: %d %s", hostof(url), r.statuscode, r.status));
		return (nil, hostof(url) + ": the answer is not a JSON object: " + jerr);
	}
	if((code := jstr(jv, "error")) != nil) {
		if((desc := jstr(jv, "error_description")) != nil)
			return (nil, clean(code + ": " + desc));
		return (nil, clean(code));
	}
	if(r.statuscode != 200)
		return (nil, sys->sprint("%s: %d %s", hostof(url), r.statuscode, r.status));
	return (jv, nil);
}

# Tokens go only to https://, or to http:// on the loopback (a server
# on this machine, as a test runs)
urlok(url: string): string
{
	# no user@, which hostof would read as the host, and nothing a
	# URL does not have
	a := authority(url);
	for(i := 0; i < len a; i++)
		if(a[i] == '@' || a[i] == '\\')
			return "not an https URL: " + clean(url);
	if(hasctl(url) || a == nil)
		return "not an https URL: " + clean(url);
	if(prefix(url, "https://"))
		return nil;
	if(prefix(url, "http://")) {
		h := hostof(url);
		if(h == "127.0.0.1" || h == "localhost" || h == "[::1]")
			return nil;
	}
	return "not an https URL: " + clean(url);
}

# between :// and the path
authority(url: string): string
{
	for(i := 0; i < len url - 2; i++)
		if(url[i:i+3] == "://") {
			url = url[i+3:];
			for(i = 0; i < len url; i++)
				if(url[i] == '/' || url[i] == '?' || url[i] == '#')
					return url[0:i];
			return url;
		}
	return nil;
}

# whether s has a control character (a line break among them)
hasctl(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			return 1;
	return 0;
}

# s for a message: its control characters blanks
clean(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			s[i] = ' ';
	return s;
}

hostof(url: string): string
{
	for(i := 0; i < len url - 2; i++)
		if(url[i:i+3] == "://") {
			url = url[i+3:];
			break;
		}
	for(i = 0; i < len url; i++)
		if(url[i] == '/' || url[i] == '?' || url[i] == '#') {
			url = url[0:i];
			break;
		}
	if(len url > 0 && url[0] == '[') {
		for(i = 0; i < len url; i++)
			if(url[i] == ']')
				return url[0:i+1];
		return url;
	}
	for(i = 0; i < len url; i++)
		if(url[i] == ':')
			return url[0:i];
	return url;
}

jstr(jv: ref JValue, n: string): string
{
	v := jv.get(n);
	if(v == nil)
		return nil;
	pick s := v {
	String =>
		return s.s;
	Int =>
		return string s.value;
	}
	return nil;
}

jint(jv: ref JValue, n: string): int
{
	v := jv.get(n);
	if(v == nil)
		return 0;
	pick x := v {
	Int =>
		return int x.value;
	Real =>
		return int x.value;
	String =>
		return int x.s;
	}
	return 0;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

#
# application/x-www-form-urlencoded
#

formencode(l: list of (string, string)): string
{
	# the list is built backwards: reverse it so the fields go in the
	# order they were named
	r: list of (string, string);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	s := "";
	for(; r != nil; r = tl r) {
		(n, v) := hd r;
		if(s != "")
			s += "&";
		s += pctencode(n) + "=" + pctencode(v);
	}
	return s;
}

pctencode(s: string): string
{
	b := array of byte s;
	r := "";
	for(i := 0; i < len b; i++) {
		c := int b[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		   c == '-' || c == '.' || c == '_' || c == '~')
			r[len r] = c;
		else
			r += sys->sprint("%%%.2X", c);
	}
	return r;
}

formdecode(s: string): list of (string, string)
{
	l: list of (string, string);
	(nil, parts) := sys->tokenize(s, "&");
	for(; parts != nil; parts = tl parts) {
		p := hd parts;
		n := p;
		v := "";
		for(i := 0; i < len p; i++)
			if(p[i] == '=') {
				n = p[0:i];
				v = p[i+1:];
				break;
			}
		l = (pctdecode(n), pctdecode(v)) :: l;
	}
	r: list of (string, string);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

formval(l: list of (string, string), name: string): string
{
	for(; l != nil; l = tl l) {
		(n, v) := hd l;
		if(n == name)
			return v;
	}
	return nil;
}

pctdecode(s: string): string
{
	b := array of byte s;
	o := array[len b] of byte;
	n := 0;
	for(i := 0; i < len b; i++) {
		c := b[i];
		if(c == byte '+')
			c = byte ' ';
		else if(c == byte '%' && i + 2 < len b && hex(int b[i+1]) >= 0 && hex(int b[i+2]) >= 0) {
			c = byte (hex(int b[i+1]) << 4 | hex(int b[i+2]));
			i += 2;
		}
		o[n++] = c;
	}
	return string o[0:n];
}

hex(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

legacyweb(r: chan of string)
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil) {
		r <-= sys->sprint("cannot load %s: %r", Legacy->PATH);
		return;
	}
	if((e := legacy->bind()) != nil) {
		r <-= e;
		return;
	}
	webclient = load Webclient Webclient->PATH;
	if(webclient == nil) {
		r <-= sys->sprint("cannot load %s: %r", Webclient->PATH);
		return;
	}
	r <-= webclient->init();
}
