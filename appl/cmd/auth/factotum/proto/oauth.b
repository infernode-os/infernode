implement Authproto;

#
# proto=oauth: an OAuth 2.0 access token, refreshed here.
#
# A key holds what a refresh needs: the client (client_id, its
# !client_secret if it has one), the token endpoint (tokenurl), the
# !refresh_token, and the current !access_token with when it expires.
# Asked for, the key is answered as a pass key is, "user token", with
# an access token that is good for a minute at least: a service calls
# getuserpasswd and never sees the refresh token, or the client's
# secret.  A refresh token the server sends in place of the old one
# replaces it in the key, and the keys are saved.
#
# A key with an !access_token and nothing to refresh it with (a token
# that does not expire: Slack's) is answered with that token.
#

include "sys.m";
	sys: Sys;

include "daytime.m";
	daytime: Daytime;

include "oauth.m";
	oauth: OAuth;

include "../authio.m";
	authio:	Authio;
	Attr, IO, Key: import authio;

# a token this near its end is refreshed before it is given out
MARGIN: con 60;

init(f: Authio): string
{
	sys = load Sys Sys->PATH;
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return sys->sprint("cannot load %s: %r", Daytime->PATH);
	authio = f;
	return nil;
}

interaction(attrs: list of ref Attr, io: ref Authio->IO): string
{
	(key, err) := io.findkey(attrs, nil);
	if(key == nil)
		return err;
	user := authio->lookattrval(key.attrs, "user");
	if(user == nil)
		user = "";

	access := authio->lookattrval(key.secrets, "!access_token");
	expires := int authio->lookattrval(key.attrs, "expires");
	rt := authio->lookattrval(key.secrets, "!refresh_token");
	now := daytime->now();
	if(access == nil || expires != 0 && expires - MARGIN <= now) {
		if(rt == nil) {
			if(access == nil)
				return "key has no access or refresh token";
			return "the access token has expired and the key has no refresh token";
		}
		oauth = load OAuth OAuth->PATH;
		if(oauth == nil)
			return sys->sprint("cannot load %s: %r", OAuth->PATH);
		if((e := oauth->init()) != nil)
			return e;
		c := ref OAuth->Client(authio->lookattrval(key.attrs, "client_id"),
			authio->lookattrval(key.secrets, "!client_secret"),
			authio->lookattrval(key.attrs, "tokenurl"));
		(t, rerr) := oauth->refresh(c, rt, nil);
		if(t == nil)
			return "refresh: " + rerr;
		access = t.access;
		# One sign-in makes a key for each service (IMAP and SMTP),
		# all holding its refresh token: each is given what the
		# refresh gave, or a server that rotates refresh tokens would
		# refuse the others' at their next use.
		(sibs, nil) := io.findkeys(authio->parseline("proto=oauth"), nil);
		n := 0;
		for(; sibs != nil; sibs = tl sibs) {
			k := hd sibs;
			if(k != key && authio->lookattrval(k.secrets, "!refresh_token") != rt)
				continue;
			update(k, t);
			n++;
		}
		if(n == 0)
			update(key, t);
		authio->keychanged();
	}
	a := sys->aprint("%q %q", user, access);
	io.write(a, len a);
	return nil;
}

update(k: ref Key, t: ref OAuth->Token)
{
	k.secrets = setattr(k.secrets, "!access_token", t.access);
	if(t.refresh != nil)
		k.secrets = setattr(k.secrets, "!refresh_token", t.refresh);
	if(t.expires != 0)
		k.attrs = setattr(k.attrs, "expires", string t.expires);
	else
		k.attrs = delattr(k.attrs, "expires");
}

# A key that can give a token: one it holds, or what refreshes one
keycheck(k: ref Authio->Key): string
{
	rt := authio->lookattrval(k.secrets, "!refresh_token");
	if(rt == nil) {
		if(authio->lookattrval(k.secrets, "!access_token") == nil)
			return "an oauth key needs !refresh_token= or !access_token=";
		return nil;
	}
	if(authio->lookattrval(k.attrs, "client_id") == nil)
		return "an oauth key with a refresh token needs client_id=";
	u := authio->lookattrval(k.attrs, "tokenurl");
	if(u == nil)
		return "an oauth key with a refresh token needs tokenurl=";
	if(!prefix(u, "https://") && !prefix(u, "http://127.0.0.1") && !prefix(u, "http://localhost"))
		return "an oauth key's tokenurl must be https://";
	return nil;
}

setattr(l: list of ref Attr, name, val: string): list of ref Attr
{
	for(r := l; r != nil; r = tl r)
		if((hd r).name == name) {
			(hd r).val = val;
			return l;
		}
	# the tag of an "attr=value" the parser makes
	a := authio->parseline("x=y");
	n := hd a;
	n.name = name;
	n.val = val;
	return n :: l;
}

delattr(l: list of ref Attr, name: string): list of ref Attr
{
	r: list of ref Attr;
	for(; l != nil; l = tl l)
		if((hd l).name != name)
			r = hd l :: r;
	return r;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}
