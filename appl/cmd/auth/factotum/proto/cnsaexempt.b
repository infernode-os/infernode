implement Authproto;

#
# proto=cnsaexempt: the user's consent to reach a TLS server that is not
# CNSA's from a machine in CNSA mode (tls(2), factotum(4)).  A key is
#
#	proto=cnsaexempt server=api.anthropic.com
#	proto=cnsaexempt server=*.example.com
#
# with no secret: server= is a host name, or *.domain for any name
# ending .domain, case ignored.  "start proto=cnsaexempt role=client
# server=host" is done when a key names the host; with none, the
# agent reading needkey is asked for one (the user is prompted), and
# with nobody to ask it fails.  role=check asks nobody: done when a key
# names the host, and an error when none does (tls(2) asks it before a
# handshake, to know whether the user has allowed the host already).
#

include "sys.m";
	sys: Sys;

include "string.m";
	str: String;

include "../authio.m";
	authio:	Authio;
	Attr, IO, Key: import authio;

init(f: Authio): string
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	if(str == nil)
		return sys->sprint("load %s: %r", String->PATH);
	authio = f;
	return nil;
}

interaction(attrs: list of ref Attr, io: ref Authio->IO): string
{
	server := authio->lookattrval(attrs, "server");
	if(server == nil)
		return "no server= given";
	if(!hostname(server))
		return "server= is not a host name: "+server;
	(kl, nil) := io.findkeys(authio->parseline("proto=cnsaexempt"), "");
	if(names(kl, server))
		return nil;
	if(authio->lookattrval(attrs, "role") == "check")
		return "not allowed: "+server;
	(k, err) := io.needkey(authio->parseline("proto=cnsaexempt server="+server), "");
	if(k == nil)
		return err;
	if(!names(k :: nil, server))
		return "not allowed: "+server;
	return nil;
}

keycheck(k: ref Key): string
{
	s := authio->lookattrval(k.attrs, "server");
	if(s == nil)
		return "a cnsaexempt key needs server=";
	if(len s > 2 && s[0:2] == "*.")
		s = s[2:];
	if(!hostname(s))
		return "a cnsaexempt key's server= is a host name or *.domain: "+s;
	if(k.secrets != nil)
		return "a cnsaexempt key has no secret";
	return nil;
}

# whether a key in kl names server
names(kl: list of ref Key, server: string): int
{
	server = str->tolower(server);
	for(; kl != nil; kl = tl kl){
		p := str->tolower(authio->lookattrval((hd kl).attrs, "server"));
		if(p == server)
			return 1;
		if(len p > 2 && p[0:2] == "*." && len server > len p - 1 &&
		   server[len server - (len p - 1):] == p[1:])
			return 1;
	}
	return 0;
}

# letters, digits, '-', '.', ':' (an IPv6 address) and nothing else:
# nothing that is a pattern or another attribute
hostname(s: string): int
{
	if(s == nil)
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		     c == '-' || c == '.' || c == ':'))
			return 0;
	}
	return 1;
}
