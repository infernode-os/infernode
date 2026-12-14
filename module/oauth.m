#
# oauth.m - OAuth 2.0 for a client on this machine (oauth(2))
#
# The pieces a sign-in and a token's refresh are made of: PKCE
# (RFC 7636), the authorization request with a loopback redirect
# (RFC 8252), the code exchanged for tokens and a refresh token for a
# new access token (RFC 6749), and the device authorization grant
# (RFC 8628).  auth/oauth(8) signs in with them; factotum's oauth
# protocol (factotum(4)) refreshes with them.  Nothing here stores a
# token: that is factotum's.
#

OAuth: module
{
	PATH:	con "/dis/lib/oauth.dis";

	Client: adt {
		id:	string;
		secret:	string;		# nil for a public client (the usual on a device)
		tokenurl:	string;	# https:// (http:// only to the loopback)
	};

	Token: adt {
		access:	string;
		refresh:	string;	# nil when none was given (or none changed)
		expires:	int;	# seconds since the epoch; 0 when not said
		scope:	string;
		kind:	string;		# token_type, as given ("Bearer")
	};

	Device: adt {
		code:	string;		# device_code: the client's to poll with
		usercode:	string;	# what the user types
		uri:	string;		# where they type it
		uricomplete:	string;	# the same with the code in it, when given
		interval:	int;	# seconds between polls
		expires:	int;	# seconds since the epoch
	};

	init:	fn(): string;

	# A PKCE verifier and its S256 challenge
	pkce:	fn(): (string, string);
	# An unguessable state value
	state:	fn(): string;

	# The authorization request's URL.  extra: further parameters
	# a provider wants (access_type=offline, prompt=consent).
	authurl:	fn(authorize: string, c: ref Client, redirect, scope, state, challenge: string,
			extra: list of (string, string)): string;

	# The code exchanged for tokens
	exchange:	fn(c: ref Client, code, verifier, redirect: string): (ref Token, string);
	# A refresh token exchanged for a new access token (and, where
	# the server rotates them, a new refresh token)
	refresh:	fn(c: ref Client, refreshtoken, scope: string): (ref Token, string);

	# The device grant: start it, then poll until the user has
	# approved (or refused, or it expires)
	devicestart:	fn(c: ref Client, deviceurl, scope: string): (ref Device, string);
	devicepoll:	fn(c: ref Client, d: ref Device): (ref Token, string);

	# application/x-www-form-urlencoded, both ways
	# nil, or why a URL is not one a secret is sent to: https://, or
	# http:// to the loopback (127.0.0.1, localhost, [::1]) by its
	# host, not by how the URL begins
	urlok:	fn(url: string): string;
	# whether s has a control character
	hasctl:	fn(s: string): int;

	formencode:	fn(l: list of (string, string)): string;
	formdecode:	fn(s: string): list of (string, string);
	formval:	fn(l: list of (string, string), name: string): string;
	pctencode:	fn(s: string): string;
};
