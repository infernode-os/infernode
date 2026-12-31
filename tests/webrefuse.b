implement Webclient;

#
# webrefuse -- a webclient(2) that reaches nothing, for
# tests/host/speechmodel_test.sh: bound over /dis/lib/webclient.dis.
# Each request adds its URL to /tmp/webcalls and answers with the error
# tls(2) gives for a server that takes none of the TLS offered.
#

include "sys.m";
	sys: Sys;
include "webclient.m";


init(): string
{
	sys = load Sys Sys->PATH;
	return nil;
}

request(nil, url: string, nil: list of Header, nil: array of byte): (ref Response, string)
{
	fd := sys->open("/tmp/webcalls", Sys->OWRITE);
	if(fd == nil)
		fd = sys->create("/tmp/webcalls", Sys->OWRITE, 8r666);
	if(fd != nil){
		sys->seek(fd, big 0, Sys->SEEKEND);
		sys->fprint(fd, "%s\n", url);
	}
	return (nil, "tls: alert level=2 desc=40 (handshake_failure): the peer takes none of the groups, suites, versions or signature schemes offered");
}

requestpublic(m, u: string, h: list of Header, b: array of byte): (ref Response, string)
{
	return request(m, u, h, b);
}

requestbounded(m, u: string, h: list of Header, b: array of byte, nil, nil, nil: int): (ref Response, string)
{
	return request(m, u, h, b);
}

requestjar(m, u: string, h: list of Header, b: array of byte, nil: ref Jar): (ref Response, string)
{
	return request(m, u, h, b);
}

requesttypes(m, u: string, h: list of Header, b: array of byte, nil: ref Jar, nil: list of string): (ref Response, string)
{
	return request(m, u, h, b);
}

requestonce(m, u: string, h: list of Header, b: array of byte, nil: ref Jar, nil: list of string): (ref Response, string)
{
	return request(m, u, h, b);
}

requestlive(m, u: string, h: list of Header, b: array of byte, nil: ref Jar, nil: list of string, nil: int, nil: string, nil: ref Live): (ref Response, string)
{
	return request(m, u, h, b);
}

requestsite(m, u: string, h: list of Header, b: array of byte, nil: ref Jar, nil: list of string, nil: int, nil: string): (ref Response, string)
{
	return request(m, u, h, b);
}

get(u: string): (ref Response, string)
{
	return request("GET", u, nil, nil);
}

post(u, nil: string, b: array of byte): (ref Response, string)
{
	return request("POST", u, nil, b);
}

setdeadline(nil, nil: int)
{
}

setidle(nil: int)
{
}

setredirects(nil: int)
{
}

tlsdial(nil, nil: string): (ref Sys->FD, string)
{
	return (nil, "webrefuse dials nothing");
}

tlsclient(nil: ref Sys->FD, nil: string): (ref Sys->FD, string)
{
	return (nil, "webrefuse dials nothing");
}

Response.hdrval(nil: self ref Response, nil: string): string
{
	return nil;
}

Jar.new(): ref Jar
{
	return ref Jar(nil, chan[1] of int, 0);
}

Jar.header(nil: self ref Jar, nil: string): string
{
	return nil;
}

Jar.set(nil: self ref Jar, nil, nil: string)
{
}

Jar.text(nil: self ref Jar): string
{
	return nil;
}

Jar.add(nil: self ref Jar, nil: string): string
{
	return nil;
}

Jar.clear(nil: self ref Jar)
{
}
