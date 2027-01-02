#
# HTTPS/HTTP client module
#
Webclient: module {
	PATH: con "/dis/lib/webclient.dis";

	init: fn(): string;

	MAXBODY: con 64*1024*1024;	# a whole page's worth, images included

	Header: adt {
		name:	string;
		value:	string;
	};

	Response: adt {
		statuscode:	int;
		status:		string;
		headers:	list of Header;
		body:		array of byte;
		url:		string;		# the URL that answered, after redirects
		truncated:	int;		# the body is its first bytes: it was longer than the caller's limit (or MAXBODY)

		hdrval:	fn(r: self ref Response, name: string): string;
	};

	# An HTTP state store (RFC 6265): cookies set by responses, sent
	# with the requests they match.  One jar is one browsing session.
	# set() takes what RFC 6265 §5.3 and its revision (6265bis) let a
	# response set: no control characters; a Domain the host is, or
	# ends in, that is not a name sites are registered under (one
	# label; co.uk, com.au and their like; a short list of others and
	# of hosting services: there is no Public Suffix List here, so a
	# registry not among them is not known for one); no Secure cookie
	# from a URL that is not https, and none that would replace or
	# shadow one; __Secure- and __Host- names as they promise.  A
	# Secure cookie is in header() only for an https URL.
	Cookie: adt {
		name, value:	string;
		domain, path:	string;	# domain lower case, without a leading dot
		hostonly:	int;		# no Domain attribute: this host only
		expires:	int;		# seconds since the epoch; 0: the session
		secure, httponly:	int;
	};

	Jar: adt {
		cookies:	list of ref Cookie;
		lk:	chan of int;	# fetches share a jar: one at a time
		vers:	int;	# counts the changes: a reader's copy is good while it is the same

		new:	fn(): ref Jar;
		header:	fn(j: self ref Jar, url: string): string;	# a Cookie: value, or nil
		set:	fn(j: self ref Jar, url, setcookie: string);	# from a Set-Cookie: value
		text:	fn(j: self ref Jar): string;	# one cookie per line (see add)
		add:	fn(j: self ref Jar, line: string): string;	# "domain path name=value expires secure httponly hostonly"
		clear:	fn(j: self ref Jar);
	};

	# How long request, requestpublic, requestjar, requesttypes, get and
	# post wait for a server: the whole exchange, redirects and body
	# included, is over within total milliseconds, and no more than
	# stall milliseconds pass with no byte moving on its connection.
	# Then the answer is "request timed out" and the connection is
	# hung up, as at requestbounded's deadline.  The TLS handshake of
	# tlsdial and tlsclient is given stall ("tls: handshake timed
	# out").  They start as DEADLINE and STALL, generous enough for a
	# 64 MB body on a slow line and a server slow to answer;
	# setdeadline changes them for this load of the module, 0 for
	# either being no limit.  A connect is the system's to time.
	DEADLINE: con 60*60*1000;
	STALL: con 5*60*1000;
	setdeadline:	fn(total, stall: int);

	# A connection is kept after its response for the next request to
	# the same place, for IDLEMS milliseconds; then it is closed, by
	# a Prog that is there only while a connection is kept.  A GET or
	# a HEAD alone is sent on a kept one: the server may be closing it,
	# and only those may be sent again.  setidle
	# changes the time for this load of the module (0: none is kept
	# past its response's use).
	IDLEMS: con 30*1000;
	setidle:	fn(ms: int);

	# How many redirects (301, 302, 303, 307, 308) a request follows,
	# for this load of the module: MAXREDIRECTS at first.  With 0 none
	# is followed and the redirect is the response.  A 307 or 308 is
	# followed with the request's body, to whatever origin the server
	# names: a caller whose body is a secret (a token endpoint's) sets
	# 0.
	MAXREDIRECTS: con 10;
	setredirects:	fn(n: int);

	# Host, Content-Length and Transfer-Encoding are the request's own:
	# ones among hdrs are not sent.  Credentials among hdrs go no
	# further than the origin asked (scheme, host and port).
	request:	fn(method, url: string, hdrs: list of Header,
			   body: array of byte): (ref Response, string);
	# Resolve and dial only validated public IPv4 destinations. Revalidates every
	# redirect and strips credential headers when the origin changes.
	requestpublic: fn(method, url: string, hdrs: list of Header,
			   body: array of byte): (ref Response, string);
	# request (public: requestpublic) for a caller that will not wait for
	# ever or take whatever comes: the whole exchange, redirects and body
	# included, is over within ms milliseconds, and no more than maxbody
	# bytes of body are kept (Response.truncated says when there were
	# more).  At the deadline the answer is "request timed out" and the
	# connection is hung up, so nothing goes on behind the caller's back.
	# ms 0: no deadline (and no stall limit: setdeadline's are not
	# requestbounded's); maxbody 0: MAXBODY.
	requestbounded: fn(method, url: string, hdrs: list of Header,
			   body: array of byte, public, ms, maxbody: int): (ref Response, string);
	# request, keeping cookies in jar across redirects, and decoding a
	# gzip, deflate or br Content-Encoding (asked for by the caller's
	# Accept-Encoding header).  A body that does not decode, or decodes
	# to more than MAXBODY, is an error.
	requestjar:	fn(method, url: string, hdrs: list of Header,
			   body: array of byte, jar: ref Jar): (ref Response, string);
	# requestjar, reading a successful response's body only if its
	# Content-Type is one of types: an entry ending in / is a prefix
	# (text/), one beginning with + a suffix (+xml), any other the type
	# itself; a response with no Content-Type is any.  A body not read
	# is nil, and the connection is closed rather than kept.  No types:
	# every body is read.
	requesttypes:	fn(method, url: string, hdrs: list of Header,
			   body: array of byte, jar: ref Jar, types: list of string): (ref Response, string);
	# requesttypes, following no redirect: one is the response, its
	# Location made whole (against the URL asked), for a caller that
	# judges each place it is sent to.
	# requesttypes, or requestonce, for a page framed in one at the
	# address site: the jar is for that site's own requests alone, each
	# redirect asked anew
	requestsite:	fn(method, url: string, hdrs: list of Header,
		body: array of byte, jar: ref Jar, types: list of string, once: int, site: string): (ref Response, string);
	# A request whose answer is wanted as it comes.  got is sent the
	# response once its header has been read, body nil, and again when
	# more of the body has come, response.body being what there is
	# (only as often as it is received); nothing for a redirect, unless
	# none is followed.  An encoded body is there only when it is whole
	# and decoded.  Once the header has come there is no deadline.
	# stop set, the connection is hung up and the request fails.
	Live: adt {
		got:	chan of ref Response;	# buffered
		stop:	int;
	};
	# requesttypes, or requestonce, or (site not nil) requestsite, so
	requestlive:	fn(method, url: string, hdrs: list of Header,
		body: array of byte, jar: ref Jar, types: list of string, once: int, site: string, l: ref Live): (ref Response, string);
	requestonce:	fn(method, url: string, hdrs: list of Header,
			   body: array of byte, jar: ref Jar, types: list of string): (ref Response, string);
	get:		fn(url: string): (ref Response, string);
	post:		fn(url, contenttype: string,
			   body: array of byte): (ref Response, string);

	# TLS-integrated dial: connect TCP + TLS handshake.  The fd is one
	# end of a pipe carried to and from the connection.  When the
	# server closes, or the connection fails, a read of it returns 0;
	# after the next write, reads return 0 and writes fail as on a
	# closed pipe.  Dropping the fd closes the connection.
	tlsdial:	fn(addr, servername: string): (ref Sys->FD, string);
	# TLS on a connection already open (STARTTLS); fd is not to be used after
	tlsclient:	fn(fd: ref Sys->FD, servername: string): (ref Sys->FD, string);
};
