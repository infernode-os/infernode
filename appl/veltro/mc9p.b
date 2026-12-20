implement Mc9p;

#
# mc9p - 9P-based MCP alternative where filesystem IS schema
#
# Design: Each domain is a directory, each endpoint is a file.
# Write request to file, read response from file.
#
# Example:
#   mc9p -r /srv/model-input fs
#   echo "https://example.com" > /mnt/mcp/http/get
#   cat /mnt/mcp/http/get  -> HTTP response body
#
# Filesystem structure:
#   /mnt/mcp/
#   ├── _meta/
#   │   ├── name        -> provider name
#   │   ├── version     -> version string
#   │   └── caps        -> enabled domains
#   ├── http/           <- HTTP domain
#   │   ├── get         -> write URL, read response
#   │   ├── post        -> write "URL\nbody", read response
#   │   └── headers     -> current headers
#   └── fs/             <- Filesystem domain
#       ├── read        -> write path, read content
#       └── list        -> write path, read entries
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;

include "legacy.m";

include "draw.m";

include "arg.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg: import styxservers;

include "string.m";
	str: String;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "tls.m";
	tlsmod: TLS;
	Conn: import tlsmod;

include "publicnet.m";
	publicnet: Publicnet;

Mc9p: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

# Qid types for synthetic files
Qroot: con 0;
Qmeta: con 1;
Qmetaname: con 2;
Qmetaversion: con 3;
Qmetacaps: con 4;

# Domain directories start at 100
Qdomainbase: con 100;
# Endpoints start at 1000
Qendpointbase: con 1000;

# Endpoint info
EndpointInfo: adt {
	name:   string;
	domain: string;
	qid:    int;
};

# Domain info
DomainInfo: adt {
	name:      string;
	qid:       int;
	endpoints: list of ref EndpointInfo;
};

stderr: ref Sys->FD;
user: string;
domains: list of ref DomainInfo;
providername := "mc9p";
providerversion := "1.0";
mountpt := "/mnt/mcp";	# application mount point — we author the schema (docs/NAMESPACE-LAYOUT.md)
hasnet := 0;
# -n alone dials public addresses only, as webfetch does: whoever can write
# the http endpoints (any child given /mnt/mcp) is not given the loopback
# and the LAN the server's host can reach.  -l allows them (tests, a local
# service meant to be reached).
allowlocal := 0;
fsroot: string;

nomod(s: string)
{
	sys->fprint(stderr, "mc9p: can't load %s: %r\n", s);
	raise "fail:load";
}

usage()
{
	sys->fprint(stderr, "Usage: mc9p [-D] [-m mountpoint] [-n [-l]] [-r fsroot] domain [domain ...]\n");
	sys->fprint(stderr, "  -D            Enable 9P debug tracing\n");
	sys->fprint(stderr, "  -m mountpoint Mount point (default: /mnt/mcp)\n");
	sys->fprint(stderr, "  -n            Enable network access (for http domain), public addresses only\n");
	sys->fprint(stderr, "  -l            With -n, also dial loopback and private addresses\n");
	sys->fprint(stderr, "  -r fsroot     Clamp fs endpoints to this directory (required for fs)\n");
	sys->fprint(stderr, "\n");
	sys->fprint(stderr, "Available domains:\n");
	sys->fprint(stderr, "  http  - HTTP client (get, post, headers)\n");
	sys->fprint(stderr, "  fs    - Filesystem access (read, list)\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	stderr = sys->fildes(2);

	styx = load Styx Styx->PATH;
	if(styx == nil)
		nomod(Styx->PATH);
	styx->init();

	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		nomod(Styxservers->PATH);
	styxservers->init(styx);

	str = load String String->PATH;
	if(str == nil)
		nomod(String->PATH);

	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		nomod(Bufio->PATH);

	arg := load Arg Arg->PATH;
	if(arg == nil)
		nomod(Arg->PATH);
	arg->init(args);

	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mountpt = arg->earg();
		'n' =>	hasnet = 1;
		'l' =>	allowlocal = 1;
		'r' =>	fsroot = strip(arg->earg());
		* =>	usage();
		}
	args = arg->argv();
	arg = nil;

	if(args == nil)
		usage();

	# Build domain registry
	initdomains(args);

	if(domains == nil) {
		sys->fprint(stderr, "mc9p: no valid domains specified\n");
		raise "fail:no domains";
	}
	if(finddomain("fs") != nil) {
		if(!validabspath(fsroot) || fsroot == "/") {
			sys->fprint(stderr, "mc9p: fs requires a non-root absolute -r directory\n");
			raise "fail:fs root";
		}
		(ok, d) := sys->stat(fsroot);
		if(ok < 0 || (d.mode & Sys->DMDIR) == 0) {
			sys->fprint(stderr, "mc9p: invalid fs root %s: %r\n", fsroot);
			raise "fail:fs root";
		}
	}

	sys->pctl(Sys->FORKFD, nil);

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr, "mc9p: can't create pipe: %r\n");
		raise "fail:pipe";
	}

	navops := chan of ref Navop;
	spawn navigator(navops);

	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	fds[0] = nil;

	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, navops);
	<-pidc;

	# Ensure mount point exists
	ensuredir(mountpt);

	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(stderr, "mc9p: mount failed: %r\n");
		raise "fail:mount";
	}
	# The server has attached every device it needs. Refuse later host-device
	# walks so a symlink inside fsroot cannot escape the lexical root clamp.
	sys->pctl(Sys->NODEVS, nil);
}

# Initialize domains from argument list
initdomains(args: list of string)
{
	domains = nil;
	domqid := Qdomainbase;
	epqid := Qendpointbase;

	for(; args != nil; args = tl args) {
		name := str->tolower(hd args);
		eps := domainendpoints(name);
		if(eps == nil) {
			sys->fprint(stderr, "mc9p: unknown domain '%s', skipping\n", name);
			continue;
		}

		# Check for duplicates
		if(finddomain(name) != nil)
			continue;

		# Create endpoint list
		eplist: list of ref EndpointInfo;
		for(; eps != nil; eps = tl eps) {
			epname := hd eps;
			ep := ref EndpointInfo(epname, name, epqid);
			eplist = ep :: eplist;
			epqid++;
		}

		# Reverse to maintain order
		reveps: list of ref EndpointInfo;
		for(e := eplist; e != nil; e = tl e)
			reveps = hd e :: reveps;

		di := ref DomainInfo(name, domqid, reveps);
		domains = di :: domains;
		domqid++;
	}

	# Reverse to maintain argument order
	rev: list of ref DomainInfo;
	for(d := domains; d != nil; d = tl d)
		rev = hd d :: rev;
	domains = rev;
}

# Get endpoints for a domain
domainendpoints(name: string): list of string
{
	case name {
	"http" =>
		return "get" :: "post" :: "headers" :: nil;
	"fs" =>
		return "read" :: "list" :: "stat" :: nil;
	}
	return nil;
}

# Find domain by name
finddomain(name: string): ref DomainInfo
{
	for(d := domains; d != nil; d = tl d) {
		if((hd d).name == name)
			return hd d;
	}
	return nil;
}

# Find domain by qid
finddomainbyqid(qid: int): ref DomainInfo
{
	for(d := domains; d != nil; d = tl d) {
		if((hd d).qid == qid)
			return hd d;
	}
	return nil;
}

# Find endpoint by qid
findendpointbyqid(qid: int): ref EndpointInfo
{
	for(d := domains; d != nil; d = tl d) {
		for(e := (hd d).endpoints; e != nil; e = tl e) {
			if((hd e).qid == qid)
				return hd e;
		}
	}
	return nil;
}

# Generate capabilities list
gencapslist(): string
{
	result := "";
	for(d := domains; d != nil; d = tl d) {
		if(result != "")
			result += "\n";
		result += (hd d).name;
	}
	return result;
}

rf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[Sys->NAMEMAX] of byte;
	n := sys->read(fd, b, len b);
	if(n < 0)
		return nil;
	return string b[0:n];
}

ensuredir(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd != nil) {
		fd = nil;
		return;
	}
	fd = sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755);
	if(fd != nil)
		fd = nil;
}

# Navigator for directory structure
navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(int n.path);
		Walk =>
			walkto(n);
		Readdir =>
			readdir(n, int n.path);
		}
	}
}

# Walk to a name within a directory
walkto(n: ref Navop.Walk)
{
	parent := int n.path;

	case parent {
	Qroot =>
		if(n.name == "_meta") {
			n.path = big Qmeta;
			n.reply <-= dirgen(int n.path);
			return;
		}
		# Check domains
		di := finddomain(n.name);
		if(di != nil) {
			n.path = big di.qid;
			n.reply <-= dirgen(int n.path);
			return;
		}
		n.reply <-= (nil, Enotfound);

	Qmeta =>
		case n.name {
		"name" =>
			n.path = big Qmetaname;
			n.reply <-= dirgen(int n.path);
		"version" =>
			n.path = big Qmetaversion;
			n.reply <-= dirgen(int n.path);
		"caps" =>
			n.path = big Qmetacaps;
			n.reply <-= dirgen(int n.path);
		* =>
			n.reply <-= (nil, Enotfound);
		}

	* =>
		# Walking within a domain directory
		if(parent >= Qdomainbase && parent < Qendpointbase) {
			di := finddomainbyqid(parent);
			if(di != nil) {
				for(e := di.endpoints; e != nil; e = tl e) {
					if((hd e).name == n.name) {
						n.path = big (hd e).qid;
						n.reply <-= dirgen(int n.path);
						return;
					}
				}
			}
		}
		n.reply <-= (nil, Enotfound);
	}
}

# Generate directory entry for a path
dirgen(path: int): (ref Sys->Dir, string)
{
	d := ref sys->zerodir;
	d.uid = user;
	d.gid = user;
	d.muid = user;
	d.atime = 0;
	d.mtime = 0;

	case path {
	Qroot =>
		d.name = ".";
		d.mode = Sys->DMDIR | 8r555;
		d.qid.qtype = Sys->QTDIR;
	Qmeta =>
		d.name = "_meta";
		d.mode = Sys->DMDIR | 8r555;
		d.qid.qtype = Sys->QTDIR;
	Qmetaname =>
		d.name = "name";
		d.mode = 8r444;
		d.length = big len providername;
	Qmetaversion =>
		d.name = "version";
		d.mode = 8r444;
		d.length = big len providerversion;
	Qmetacaps =>
		d.name = "caps";
		d.mode = 8r444;
		d.length = big len gencapslist();
	* =>
		# Check if it's a domain
		if(path >= Qdomainbase && path < Qendpointbase) {
			di := finddomainbyqid(path);
			if(di != nil) {
				d.name = di.name;
				d.mode = Sys->DMDIR | 8r555;
				d.qid.qtype = Sys->QTDIR;
			} else {
				return (nil, Enotfound);
			}
		} else if(path >= Qendpointbase) {
			# It's an endpoint
			ep := findendpointbyqid(path);
			if(ep != nil) {
				d.name = ep.name;
				d.mode = 8r666;  # Read/write
				# Response length is fid-specific and is reported by reads.
			} else {
				return (nil, Enotfound);
			}
		} else {
			return (nil, Enotfound);
		}
	}

	d.qid.path = big path;
	return (d, nil);
}


# Read directory contents
readdir(n: ref Navop.Readdir, path: int)
{
	entries: list of int;

	case path {
	Qroot =>
		# Root contains _meta and all domains
		entries = Qmeta :: nil;
		for(d := domains; d != nil; d = tl d)
			entries = (hd d).qid :: entries;
	Qmeta =>
		entries = Qmetaname :: Qmetaversion :: Qmetacaps :: nil;
	* =>
		# Domain directory contains endpoints
		if(path >= Qdomainbase && path < Qendpointbase) {
			di := finddomainbyqid(path);
			if(di != nil) {
				for(e := di.endpoints; e != nil; e = tl e)
					entries = (hd e).qid :: entries;
			}
		}
	}

	# Reverse to get original order
	rev: list of int;
	for(; entries != nil; entries = tl entries)
		rev = hd entries :: rev;

	# Generate directory entries
	for(i := 0; rev != nil; rev = tl rev) {
		if(i >= n.offset) {
			(d, nil) := dirgen(hd rev);
			if(d != nil)
				n.reply <-= (d, nil);
		}
		i++;
	}
	n.reply <-= (nil, nil);
}

# Main server loop
serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int, navops: chan of ref Navop)
{
	pidc <-= sys->pctl(0, nil);
	legacybind();

Serve:
	for(;;) {
		gm := <-tchan;
		if(gm == nil)
			break Serve;

		pick m := gm {
		Readerror =>
			break Serve;

		Read =>
			fid := srv.getfid(m.fid);
			if(fid == nil) {
				srv.reply(ref Rmsg.Error(m.tag, "bad fid"));
				continue;
			}

			path := int fid.path;
			case path {
			Qmetaname =>
				srv.reply(styxservers->readstr(m, providername));
			Qmetaversion =>
				srv.reply(styxservers->readstr(m, providerversion));
			Qmetacaps =>
				srv.reply(styxservers->readstr(m, gencapslist()));
			* =>
				if(path >= Qendpointbase) {
					ep := findendpointbyqid(path);
					response := fidresponse(fid, path);
					if(ep != nil && response != nil) {
						srv.reply(styxservers->readbytes(m, response));
					} else {
						srv.reply(styxservers->readbytes(m, nil));
					}
				} else {
					srv.default(gm);
				}
			}

		Write =>
			fid := srv.getfid(m.fid);
			if(fid == nil) {
				srv.reply(ref Rmsg.Error(m.tag, "bad fid"));
				continue;
			}

			path := int fid.path;
			if(path >= Qendpointbase) {
				ep := findendpointbyqid(path);
				if(len m.data >= srv.msize - Styx->IOHDRSZ) {
					# A request is one write. The kernel sends a write
					# longer than a 9P message as several, and each was
					# run as a request of its own: a POST over 8K went
					# out cut short, and the rest was answered "invalid
					# URL", which is what the client then read. A write
					# that fills a message is the first piece of one, and
					# refusing it stops the kernel sending the others.
					# (Not by offset: a descriptor used for a second
					# request writes where its last read ended.)
					srv.reply(ref Rmsg.Error(m.tag, sys->sprint(
						"request longer than one 9P message (%d bytes at most); it was not sent",
						srv.msize - Styx->IOHDRSZ - 1)));
				} else if(ep != nil) {
					# Execute this fid's request and retain only this fid's response.
					fid.data = tagresponse(path, executeendpoint(ep, m.data));
					srv.reply(ref Rmsg.Write(m.tag, len m.data));
				} else {
					srv.reply(ref Rmsg.Error(m.tag, Enotfound));
				}
			} else {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
			}

		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

# Prefix a response with its endpoint qid. A fid may subsequently walk to a
# different endpoint; the tag prevents a stale response following that walk.
tagresponse(path: int, response: array of byte): array of byte
{
	if(response == nil)
		response = array[0] of byte;
	r := array[len response + 4] of byte;
	r[0] = byte (path >> 24);
	r[1] = byte (path >> 16);
	r[2] = byte (path >> 8);
	r[3] = byte path;
	r[4:] = response;
	return r;
}

fidresponse(fid: ref Styxservers->Fid, path: int): array of byte
{
	r := fid.data;
	if(r == nil || len r < 4)
		return nil;
	tag := (int r[0] << 24) | (int r[1] << 16) | (int r[2] << 8) | int r[3];
	if(tag != path)
		return nil;
	return r[4:];
}

# Execute an endpoint and return response
executeendpoint(ep: ref EndpointInfo, data: array of byte): array of byte
{
	request := string data;

	case ep.domain {
	"http" =>
		return array of byte exechttp(ep.name, request);
	"fs" =>
		return array of byte execfs(ep.name, request);
	}
	return array of byte "error: unknown domain";
}

# Execute HTTP endpoint
exechttp(endpoint, request: string): string
{
	if(!hasnet)
		return "error: network access not granted (use -n flag)";

	case endpoint {
	"get" =>
		return httpget(strip(request));
	"post" =>
		# Format: URL\nbody
		(url, body) := splitfirst(request, "\n");
		return httppost(strip(url), body);
	"headers" =>
		# what post sends (it said application/json)
		return "Content-Type: " + POSTTYPE + "\n";
	}
	return "error: unknown endpoint";
}

# Execute filesystem endpoint
execfs(endpoint, request: string): string
{
	path := strip(request);
	if(!validabspath(path) || !pathwithin(fsroot, path))
		return "error: path outside configured fs root";

	case endpoint {
	"read" =>
		return readfile(path);
	"list" =>
		return listdir(path);
	"stat" =>
		return statpath(path);
	}
	return "error: unknown endpoint";
}

validabspath(path: string): int
{
	if(path == nil || len path == 0 || path[0] != '/')
		return 0;
	start := 1;
	for(i := 1; i <= len path; i++) {
		if(i == len path || path[i] == '/') {
			part := path[start:i];
			if(part == "" || part == "." || part == "..")
				return 0;
			start = i + 1;
		}
	}
	return 1;
}

pathwithin(root, path: string): int
{
	if(path == root)
		return 1;
	return len path > len root && path[0:len root] == root && path[len root] == '/';
}

# HTTP GET request
# Dial host!port for the http domain: unless -l, through publicnet, which
# resolves the name, refuses a private or reserved address (loopback, the
# LAN, link-local, cloud metadata) and dials the address it checked.
dialhost(host, port: string): (int, Sys->Connection, string)
{
	none: Sys->Connection;
	addr := "tcp!" + host + "!" + port;
	if(!allowlocal) {
		if(publicnet == nil) {
			publicnet = load Publicnet Publicnet->PATH;
			if(publicnet == nil)
				return (-1, none, sys->sprint("can't load publicnet: %r"));
			publicnet->init();
		}
		if(publicnet->hostblocked(host))
			return (-1, none, "requests to internal/private network addresses are not allowed (mc9p -l allows them)");
		err: string;
		(addr, err) = publicnet->dialaddr(host, port);
		if(err != nil)
			return (-1, none, err);
	}
	(ok, conn) := sys->dial(addr, nil);
	if(ok < 0)
		return (ok, conn, sys->sprint("%r"));
	return (ok, conn, nil);
}

httpget(url: string): string
{
	# Simple HTTP client - requires /net access
	(scheme, host, port, path, err) := parseurl(url);
	if(err != nil)
		return "error: " + err;

	if(scheme == "https")
		return httpsget(host, port, path);

	(ok, conn, derr) := dialhost(host, port);
	if(ok < 0)
		return sys->sprint("error: cannot connect to %s: %s", host, derr);

	# Send request
	req := "GET " + path + " HTTP/1.0\r\n" +
	       "Host: " + host + "\r\n" +
	       "Connection: close\r\n" +
	       "\r\n";
	data := array of byte req;
	if(sys->write(conn.dfd, data, len data) < 0)
		return sys->sprint("error: write failed: %r");

	return answer(readall(conn.dfd));
}

# All of fd, as bytes: converted to text a read at a time, a character
# that fell across two reads became two bad ones.
readall(fd: ref Sys->FD): array of byte
{
	all := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		all = appendbytes(all, buf[0:n]);
	return all;
}

appendbytes(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

# The body of a response, or an error naming its status if the server
# refused: a 404's page used to come back as though it were the answer.
answer(raw: array of byte): string
{
	(status, nil, rbody) := parseresponse(string raw);
	(nf, f) := sys->tokenize(status, " \t\r");
	if(nf < 2 || len hd tl f != 3 || (hd tl f)[0] != '2')
		return "error: HTTP: " + strip(status) + "\n" + rbody;
	return rbody;
}

# HTTP POST request
httppost(url, body: string): string
{
	(scheme, host, port, path, err) := parseurl(url);
	if(err != nil)
		return "error: " + err;

	if(scheme == "https")
		return httpspost(host, port, path, body);

	(ok, conn, derr) := dialhost(host, port);
	if(ok < 0)
		return sys->sprint("error: cannot connect: %s", derr);

	data := postrequest(host, path, body);
	if(sys->write(conn.dfd, data, len data) != len data)
		return sys->sprint("error: write failed: %r");

	return answer(readall(conn.dfd));
}

POSTTYPE: con "application/x-www-form-urlencoded";

# A POST as bytes. Content-Length is the body's bytes: it was its
# characters, so a body with anything past ASCII was sent longer than
# it was said to be.
postrequest(host, path, body: string): array of byte
{
	b := array of byte body;
	hdr := "POST " + path + " HTTP/1.0\r\n" +
	       "Host: " + host + "\r\n" +
	       "Content-Length: " + string len b + "\r\n" +
	       "Content-Type: " + POSTTYPE + "\r\n" +
	       "Connection: close\r\n" +
	       "\r\n";
	return appendbytes(array of byte hdr, b);
}

# Load TLS module on first use
loadtls(): string
{
	if(tlsmod != nil)
		return nil;
	tlsmod = load TLS TLS->PATH;
	if(tlsmod == nil)
		return "cannot load TLS module";
	terr := tlsmod->init();
	if(terr != nil)
		return "TLS init: " + terr;
	return nil;
}

# HTTPS GET via TLS
httpsget(host, port, path: string): string
{
	lerr := loadtls();
	if(lerr != nil)
		return "error: " + lerr;

	(ok, conn, derr) := dialhost(host, port);
	if(ok < 0)
		return sys->sprint("error: cannot connect to %s: %s", host, derr);

	config := tlsmod->defaultconfig();
	config.servername = host;

	(tc, cerr) := tlsmod->client(conn.dfd, config);
	if(cerr != nil)
		return "error: TLS: " + cerr;

	req := "GET " + path + " HTTP/1.0\r\n" +
	       "Host: " + host + "\r\n" +
	       "Connection: close\r\n" +
	       "\r\n";
	data := array of byte req;
	if(tc.write(data, len data) < 0) {
		tc.close();
		return "error: TLS write failed";
	}

	all := array[0] of byte;
	buf := array[8192] of byte;
	while((n := tc.read(buf, len buf)) > 0)
		all = appendbytes(all, buf[0:n]);
	tc.close();

	return answer(all);
}

# HTTPS POST via TLS
httpspost(host, port, path, body: string): string
{
	lerr := loadtls();
	if(lerr != nil)
		return "error: " + lerr;

	(ok, conn, derr) := dialhost(host, port);
	if(ok < 0)
		return sys->sprint("error: cannot connect: %s", derr);

	config := tlsmod->defaultconfig();
	config.servername = host;

	(tc, cerr) := tlsmod->client(conn.dfd, config);
	if(cerr != nil)
		return "error: TLS: " + cerr;

	data := postrequest(host, path, body);
	if(tc.write(data, len data) < 0) {
		tc.close();
		return "error: TLS write failed";
	}

	all := array[0] of byte;
	buf := array[8192] of byte;
	while((n := tc.read(buf, len buf)) > 0)
		all = appendbytes(all, buf[0:n]);
	tc.close();

	return answer(all);
}

# Read file contents
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r", path);

	return string readall(fd);
}

# List directory
listdir(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r", path);

	result := "";
	for(;;) {
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			if(result != "")
				result += "\n";
			d := dirs[i];
			if(d.mode & Sys->DMDIR)
				result += d.name + "/";
			else
				result += d.name;
		}
	}
	return result;
}

# Stat a path
statpath(path: string): string
{
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return sys->sprint("error: cannot stat %s: %r", path);

	typestr := "file";
	if(d.mode & Sys->DMDIR)
		typestr = "dir";

	return sys->sprint("name: %s\ntype: %s\nsize: %bd\nmode: %uo\n",
		d.name, typestr, d.length, d.mode & 8r777);
}

# Parse URL
parseurl(url: string): (string, string, string, string, string)
{
	scheme := "http";
	port := "80";
	i: int;

	# A URL is one word. With a line break in it the rest went onto the
	# wire as header lines and a second request of the writer's making.
	for(i = 0; i < len url; i++)
		if(url[i] <= ' ' || url[i] == 16r7f)
			return ("", "", "", "", "invalid URL (a blank or control character in it)");

	if(len url > 7 && str->tolower(url[0:7]) == "http://") {
		url = url[7:];
	} else if(len url > 8 && str->tolower(url[0:8]) == "https://") {
		scheme = "https";
		port = "443";
		url = url[8:];
	} else {
		return ("", "", "", "", "invalid URL");
	}

	# Find path
	path := "/";
	for(i = 0; i < len url; i++) {
		if(url[i] == '/') {
			path = url[i:];
			url = url[0:i];
			break;
		}
	}

	# Find port
	host := url;
	for(i = 0; i < len url; i++) {
		if(url[i] == ':') {
			host = url[0:i];
			port = url[i+1:];
			break;
		}
	}

	return (scheme, host, port, path, nil);
}

# Parse HTTP response
parseresponse(response: string): (string, string, string)
{
	statusend := 0;
	for(; statusend < len response; statusend++) {
		if(response[statusend] == '\n')
			break;
	}
	if(statusend == 0)
		return ("", "", "");

	status := response[0:statusend];

	# Find headers end
	headersend := statusend + 1;
	for(; headersend < len response - 1; headersend++) {
		if(response[headersend] == '\n' &&
		   (response[headersend+1] == '\n' || response[headersend+1] == '\r'))
			break;
	}

	headers := "";
	if(headersend > statusend + 1)
		headers = response[statusend+1:headersend];

	# Find body
	bodystart := headersend + 1;
	if(bodystart < len response && response[bodystart] == '\r')
		bodystart++;
	if(bodystart < len response && response[bodystart] == '\n')
		bodystart++;

	body := "";
	if(bodystart < len response)
		body = response[bodystart:];

	return (status, headers, body);
}

# Strip whitespace
strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

# Split on first occurrence of separator
splitfirst(s, sep: string): (string, string)
{
	for(i := 0; i <= len s - len sep; i++) {
		if(s[i:i+len sep] == sep)
			return (s[0:i], s[i+len sep:]);
	}
	return (s, "");
}

# mc9p is an exception to the core (/lib/sh/core): MCP servers on the network speak the public web's TLS.  The legacy
# pieces are bound in this process's name space (legacy(2)) before any
# protocol is loaded here; what it serves is mounted in the caller's,
# which keeps the core.
legacybind()
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil) {
		sys->fprint(sys->fildes(2), "mc9p: cannot load %s: %r\n", Legacy->PATH);
		return;
	}
	if((e := legacy->bind()) != nil)
		sys->fprint(sys->fildes(2), "mc9p: %s\n", e);
}
