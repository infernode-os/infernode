implement PublicnetTest;

#
# publicnet(2) (appl/lib/publicnet.b), which keeps Charon's fetches off
# private networks and local files: private and reserved IPv4 addresses
# are not public, malformed ones are refused, `dialaddr` gives no
# address for loopback and pins a public one, and `transitionallowed`
# refuses a page from the network going to `file:`, in any case. Charon
# fetched private addresses, and went from network pages to local files.
#
# The addresses: 0.0.0.0, 10/8, 100.64/10, 127/8, 169.254.169.254,
# 172.16/12, 192.168/16, 198.18/15, 224/4 and the limited broadcast not
# public; the empty string, three and five parts, 256, `::1` and
# `localhost` malformed; 8.8.8.8 public. A page opened directly may
# still go to `file:`, and a network page to `https:`.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "publicnet.m";
	publicnet: Publicnet;

PublicnetTest: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	publicnet = load Publicnet Publicnet->PATH;
	if(publicnet == nil) {
		sys->print("PUBLICNET FAIL: load: %r\n");
		return;
	}
	publicnet->init();
	private := array[] of {
		"0.0.0.0", "10.0.0.1", "100.64.0.1", "127.0.0.1",
		"169.254.169.254", "172.16.0.1", "192.168.1.1",
		"198.18.0.1", "224.0.0.1", "255.255.255.255"
	};
	for(i := 0; i < len private; i++)
		if(publicnet->publicipv4(private[i]) != 0) {
			sys->print("PUBLICNET FAIL: accepted private/reserved %s\n", private[i]);
			return;
		}
	malformed := array[] of {"", "1.2.3", "1.2.3.4.5", "256.1.1.1", "::1", "localhost"};
	for(i = 0; i < len malformed; i++)
		if(publicnet->publicipv4(malformed[i]) != -1) {
			sys->print("PUBLICNET FAIL: accepted malformed %s\n", malformed[i]);
			return;
		}
	if(publicnet->publicipv4("8.8.8.8") != 1) {
		sys->print("PUBLICNET FAIL: rejected public address\n");
		return;
	}
	(addr, err) := publicnet->dialaddr("127.0.0.1", "80");
	if(err == nil || addr != nil) {
		sys->print("PUBLICNET FAIL: loopback dial address issued\n");
		return;
	}
	(addr, err) = publicnet->dialaddr("8.8.8.8", "53");
	if(err != nil || addr != "tcp!8.8.8.8!53") {
		sys->print("PUBLICNET FAIL: public pin addr=%s err=%s\n", addr, err);
		return;
	}
	if(publicnet->transitionallowed("https://example.invalid/page", "file")) {
		sys->print("PUBLICNET FAIL: allowed network-to-file transition\n");
		return;
	}
	if(publicnet->transitionallowed("HTTPS://example.invalid/page", "FILE")) {
		sys->print("PUBLICNET FAIL: allowed mixed-case network-to-file transition\n");
		return;
	}
	if(!publicnet->transitionallowed("https://example.invalid/page", "https")) {
		sys->print("PUBLICNET FAIL: denied network-to-network transition\n");
		return;
	}
	if(!publicnet->transitionallowed("", "file")) {
		sys->print("PUBLICNET FAIL: denied direct local file transition\n");
		return;
	}
	sys->print("PUBLICNET PASS: classify, deny loopback, pin public address, block network-to-local\n");
}
