implement Webclient;

#
# webrefuse -- a webclient(2) that reaches nothing, for
# tests/host/speechmodel_test.sh: bound over /dis/lib/webclient.dis.
# Each request adds its URL to /tmp/webcalls and answers as /tmp/webmode
# says: "refuse", the error of a server the user did not allow (tls(2),
# CNSA); "allowthenrefuse", the error of one allowed just now the first
# time and the refusal after.
#

include "sys.m";
	sys: Sys;
include "webclient.m";

calls := 0;

init(): string
{
	sys = load Sys Sys->PATH;
	return nil;
}

mode(): string
{
	fd := sys->open("/tmp/webmode", Sys->OREAD);
	if(fd == nil)
		return "refuse";
	b := array[64] of byte;
	n := sys->read(fd, b, len b);
	while(n > 0 && (b[n-1] == byte '\n' || b[n-1] == byte ' '))
		n--;
	if(n <= 0)
		return "refuse";
	return string b[0:n];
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
	if(mode() == "allowthenrefuse" && calls++ == 0)
		return (nil, "tls: the server is not CNSA's; allowed now, connect again");
	return (nil, "tls: the server is not CNSA's and is not allowed");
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
	return ref Jar(nil, chan[1] of int);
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
