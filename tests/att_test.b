implement AttTest;

#
# att(2): a GATT client against a server scripted here -- a mouse's
# attribute table, as a HID-over-GATT device presents it -- with the
# discovery cut at the ATT MTU so that every "continue from the last
# handle" path runs, plus reads, writes, subscriptions, notifications
# and the errors.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bthci.m";
	bthci: Bthci;
include "att.m";
	att: Att;
	Client, Characteristic, Service, Ev: import att;
include "testing.m";
	testing: Testing;
	T: import testing;

AttTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/att_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" => ;
	"fail:skip" => ;
	"*" => t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# the server's table: (handle, type uuid16, value); a group end for
# service declarations is the handle before the next service
Attr: adt {
	handle:	int;
	uuid:	int;
	value:	array of byte;
};

get2(a: array of byte, i: int): int
{
	return int a[i] | (int a[i+1] << 8);
}

put2(a: array of byte, i, v: int)
{
	a[i] = byte v;
	a[i+1] = byte (v >> 8);
}

u16(v: int): array of byte
{
	a := array[2] of byte;
	put2(a, 0, v);
	return a;
}

chardecl(props, value, uuid: int): array of byte
{
	a := array[5] of byte;
	a[0] = byte props;
	put2(a, 1, value);
	put2(a, 3, uuid);
	return a;
}

# a mouse: GAP, then HID with protocol mode, a boot mouse input
# report (notify) with its CCCD, a report map, and an input Report
# with a Report Reference and CCCD; then the battery service
table(): list of ref Attr
{
	l: list of ref Attr;
	l = ref Attr(1, Att->Uprimary, u16(16r1800)) :: l;
	l = ref Attr(2, Att->Ucharacteristic, chardecl(Att->Pread, 3, 16r2a00)) :: l;
	l = ref Attr(3, 16r2a00, array of byte "Test Mouse") :: l;
	l = ref Attr(16r10, Att->Uprimary, u16(Att->Uhidservice)) :: l;
	l = ref Attr(16r11, Att->Ucharacteristic, chardecl(Att->Pread|Att->Pwritenorsp, 16r12, Att->Uprotocolmode)) :: l;
	l = ref Attr(16r12, Att->Uprotocolmode, array[] of { byte 1 }) :: l;
	l = ref Attr(16r13, Att->Ucharacteristic, chardecl(Att->Pread|Att->Pnotify, 16r14, Att->Ubootmousein)) :: l;
	l = ref Attr(16r14, Att->Ubootmousein, array[] of { byte 0, byte 0, byte 0 }) :: l;
	l = ref Attr(16r15, Att->Ucccd, u16(0)) :: l;
	l = ref Attr(16r16, Att->Ucharacteristic, chardecl(Att->Pread, 16r17, Att->Ureportmap)) :: l;
	l = ref Attr(16r17, Att->Ureportmap, array[] of { byte 16r05, byte 16r01, byte 16r09, byte 16r02 }) :: l;
	l = ref Attr(16r18, Att->Ucharacteristic, chardecl(Att->Pread|Att->Pnotify, 16r19, Att->Ureport)) :: l;
	l = ref Attr(16r19, Att->Ureport, array[] of { byte 0 }) :: l;
	l = ref Attr(16r1a, Att->Ucccd, u16(0)) :: l;
	l = ref Attr(16r1b, Att->Ureportref, array[] of { byte 1, byte 1 }) :: l;
	l = ref Attr(16r20, Att->Uprimary, u16(16r180f)) :: l;
	l = ref Attr(16r21, Att->Ucharacteristic, chardecl(Att->Pread, 16r22, 16r2a19)) :: l;
	l = ref Attr(16r22, 16r2a19, array[] of { byte 99 }) :: l;
	r: list of ref Attr;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# the group end of a service declaration
groupend(tab: list of ref Attr, start: int): int
{
	end := 16rffff;
	for(; tab != nil; tab = tl tab)
		if((hd tab).uuid == Att->Uprimary && (hd tab).handle > start && (hd tab).handle - 1 < end)
			end = (hd tab).handle - 1;
	return end;
}

errpdu(op, h, code: int): array of byte
{
	a := array[5] of byte;
	a[0] = byte Att->Oerror;
	a[1] = byte op;
	put2(a, 2, h);
	a[4] = byte code;
	return a;
}

# the server answers one request, within mtu bytes
serve(tab: list of ref Attr, req: array of byte, mtu: int, written: ref (int, array of byte)): array of byte
{
	op := int req[0];
	case op {
	Att->Omtureq =>
		a := array[3] of byte;
		a[0] = byte Att->Omtursp;
		put2(a, 1, 64);
		return a;
	Att->Oreadbygroupreq =>
		start := get2(req, 1);
		end := get2(req, 3);
		u := get2(req, 5);
		out := array[2] of byte;
		out[0] = byte Att->Oreadbygrouprsp;
		out[1] = byte 6;
		for(l := tab; l != nil; l = tl l){
			a := hd l;
			if(a.handle < start || a.handle > end || a.uuid != u)
				continue;
			if(len out + 6 > mtu)
				break;
			e := array[6] of byte;
			put2(e, 0, a.handle);
			put2(e, 2, groupend(tab, a.handle));
			e[4:] = a.value;
			out = cat(out, e);
		}
		if(len out == 2)
			return errpdu(op, start, Att->Eattrnotfound);
		return out;
	Att->Oreadbytypereq =>
		start := get2(req, 1);
		end := get2(req, 3);
		u := get2(req, 5);
		out := array[2] of byte;
		out[0] = byte Att->Oreadbytypersp;
		out[1] = byte 7;
		for(l := tab; l != nil; l = tl l){
			a := hd l;
			if(a.handle < start || a.handle > end || a.uuid != u)
				continue;
			if(len out + 7 > mtu)
				break;
			e := array[7] of byte;
			put2(e, 0, a.handle);
			e[2:] = a.value;
			out = cat(out, e);
		}
		if(len out == 2)
			return errpdu(op, start, Att->Eattrnotfound);
		return out;
	Att->Ofindinforeq =>
		start := get2(req, 1);
		end := get2(req, 3);
		out := array[2] of byte;
		out[0] = byte Att->Ofindinforsp;
		out[1] = byte 1;
		for(l := tab; l != nil; l = tl l){
			a := hd l;
			if(a.handle < start || a.handle > end)
				continue;
			if(len out + 4 > mtu)
				break;
			e := array[4] of byte;
			put2(e, 0, a.handle);
			put2(e, 2, a.uuid);
			out = cat(out, e);
		}
		if(len out == 2)
			return errpdu(op, start, Att->Eattrnotfound);
		return out;
	Att->Oreadreq =>
		h := get2(req, 1);
		for(l := tab; l != nil; l = tl l)
			if((hd l).handle == h)
				return cat(array[] of { byte Att->Oreadrsp }, (hd l).value);
		return errpdu(op, h, Att->Einvalidhandle);
	Att->Owritereq =>
		h := get2(req, 1);
		for(l := tab; l != nil; l = tl l)
			if((hd l).handle == h){
				(hd l).value = req[3:];
				*written = (h, req[3:]);
				return array[] of { byte Att->Owritersp };
			}
		return errpdu(op, h, Att->Einvalidhandle);
	}
	return errpdu(op, 0, Att->Enotsupported);
}

cat(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

# run the client's events through the server until nothing is in flight
Result: adt {
	found:	list of (ref Service, list of ref Characteristic);
	nosuch:	int;
	values:	list of (int, array of byte);
	written: int;
	notified: list of (int, array of byte);
	failed:	list of (int, int);
	mtu:	int;
	sent:	int;
};

drive(c: ref Client, tab: list of ref Attr, evs: list of ref Ev, mtu: int, r: ref Result, w: ref (int, array of byte))
{
	for(rounds := 0; evs != nil && rounds < 200; rounds++){
		more: list of ref Ev;
		for(; evs != nil; evs = tl evs){
			pick e := hd evs {
			Send =>
				r.sent++;
				if(int e.pdu[0] == Att->Owritecmd || int e.pdu[0] == Att->Oconfirm)
					continue;
				for(x := c.recv(serve(tab, e.pdu, mtu, w)); x != nil; x = tl x)
					more = hd x :: more;
			Found =>	r.found = (e.s, e.chars) :: r.found;
			Nosuch =>	r.nosuch = e.uuid;
			Value =>	r.values = (e.handle, e.value) :: r.values;
			Written =>	r.written = e.handle;
			Notified =>	r.notified = (e.handle, e.value) :: r.notified;
			Failed =>	r.failed = (e.op, e.code) :: r.failed;
			Mtu =>		r.mtu = e.mtu;
			}
		}
		for(; more != nil; more = tl more)
			evs = hd more :: evs;
	}
}

newresult(): ref Result
{
	return ref Result(nil, 0, nil, 0, nil, nil, 0, 0);
}

testDiscovery(t: ref T)
{
	tab := table();
	w := ref (0, array[0] of byte);
	for(mtu := 23; mtu <= 64; mtu += 41){
		c := Client.new();
		r := newresult();
		drive(c, tab, c.discover(Att->Uhidservice), mtu, r, w);
		t.asserteq(len r.found, 1, sys->sprint("the HID service is found at MTU %d", mtu));
		if(r.found == nil)
			continue;
		(s, chars) := hd r.found;
		t.asserteq(s.start, 16r10, "it starts at 0x10");
		t.asserteq(s.end, 16r1f, "and ends before the battery service");
		t.asserteq(len chars, 4, "with four characteristics");
		pm, boot, rmap, rep: ref Characteristic;
		for(l := chars; l != nil; l = tl l)
			case (hd l).uuid {
			Att->Uprotocolmode =>	pm = hd l;
			Att->Ubootmousein =>	boot = hd l;
			Att->Ureportmap =>	rmap = hd l;
			Att->Ureport =>		rep = hd l;
			}
		t.assert(pm != nil && boot != nil && rmap != nil && rep != nil, "protocol mode, boot mouse input, report map, report");
		if(boot != nil){
			t.asserteq(boot.value, 16r14, "the boot report's value handle");
			t.asserteq(boot.props & Att->Pnotify, Att->Pnotify, "which notifies");
			t.asserteq(boot.cccd(), 16r15, "and has a CCCD");
			t.asserteq(boot.reportref(), -1, "but no report reference");
		}
		if(rep != nil){
			t.asserteq(rep.cccd(), 16r1a, "the report's CCCD");
			t.asserteq(rep.reportref(), 16r1b, "and report reference");
		}
		if(rmap != nil)
			t.asserteq(len rmap.descs, 0, "the report map has no descriptors, and the gap before the next declaration is not one");
		t.assert(r.sent > 4, sys->sprint("discovery took %d requests at MTU %d", r.sent, mtu));
	}
	# a service that is not there
	c := Client.new();
	r := newresult();
	drive(c, tab, c.discover(16r1234), 23, r, w);
	t.asserteq(r.nosuch, 16r1234, "a missing service is reported as such, from the end of the table");
	t.asserteq(len r.found, 0, "and nothing found");
}

testUse(t: ref T)
{
	tab := table();
	w := ref (0, array[0] of byte);
	c := Client.new();
	r := newresult();
	drive(c, tab, c.exchangemtu(64), 64, r, w);
	t.asserteq(r.mtu, 23, "the MTU is the smaller of ours (23 by default) and theirs");
	drive(c, tab, c.read(16r17), 23, r, w);
	t.asserteq(len r.values, 1, "a read is answered");
	if(r.values != nil){
		(h, v) := hd r.values;
		t.asserteq(h, 16r17, "for the handle asked");
		t.asserteq(len v, 4, "with the report map");
	}
	drive(c, tab, c.subscribe(16r15, 0), 23, r, w);
	t.asserteq(r.written, 16r15, "subscribing writes the CCCD");
	(wh, wv) := *w;
	t.asserteq(wh, 16r15, "and the server saw it");
	t.asserteq(int wv[0], 1, "as notifications on");
	# two requests at once queue: the second goes when the first is answered
	evs := c.read(16r12);
	evs2 := c.read(16r22);
	t.asserteq(len evs, 1, "the first request goes at once");
	t.asserteq(len evs2, 0, "the second waits its turn");
	drive(c, tab, evs, 23, r, w);
	t.asserteq(len r.values, 3, "both are answered in turn");
	# a write command takes no turn
	evs = c.writecmd(16r12, array[] of { byte 0 });
	t.asserteq(len evs, 1, "a write command goes out");
	t.asserteq(c.pending, 0, "and awaits no answer");
	# a notification and an indication
	n := array[] of { byte Att->Onotify, byte 16r14, byte 0, byte 1, byte 5, byte 16rfe };
	drive(c, tab, c.recv(n), 23, r, w);
	t.asserteq(len r.notified, 1, "a notification is delivered");
	if(r.notified != nil){
		(nh, nv) := hd r.notified;
		t.asserteq(nh, 16r14, "from the boot report");
		t.asserteq(len nv, 3, "three bytes: buttons, dx, dy");
	}
	ind := array[] of { byte Att->Oindicate, byte 16r19, byte 0, byte 7 };
	evs = c.recv(ind);
	t.asserteq(len evs, 2, "an indication is confirmed and delivered");
	pick ce := hd evs {
	Send =>	t.asserteq(int ce.pdu[0], Att->Oconfirm, "confirmed first");
	* =>	t.error("expected the confirmation first");
	}
	# errors
	drive(c, tab, c.read(16r99), 23, r, w);
	t.asserteq(len r.failed, 1, "a read of a bad handle fails");
	if(r.failed != nil){
		(op, code) := hd r.failed;
		t.asserteq(op, Att->Oreadreq, "naming the request");
		t.asserteq(code, Att->Einvalidhandle, "and the reason");
	}
	t.assertseq(att->errtext(Att->Einsufauthn), "insufficient authentication", "error text");
}

# what one round of events holds: requests sent, and whether it failed or found
sends(evs: list of ref Ev): list of array of byte
{
	l: list of array of byte;
	for(; evs != nil; evs = tl evs)
		pick e := hd evs {
		Send =>	l = e.pdu :: l;
		}
	return l;
}

nfailed(evs: list of ref Ev): int
{
	n := 0;
	for(; evs != nil; evs = tl evs)
		pick e := hd evs {
		Failed =>	n++;
		}
	return n;
}

nfound(evs: list of ref Ev): int
{
	n := 0;
	for(; evs != nil; evs = tl evs)
		pick e := hd evs {
		Found =>	n++;
		}
	return n;
}

# a Read By Group Type Response naming the HID service at 0x10-0x20
hidgroup(): array of byte
{
	return array[] of {byte Att->Oreadbygrouprsp, byte 6, byte 16r10, byte 0, byte 16r20, byte 0, byte 16r12, byte 16r18};
}

#
# Discovery moves forward by the handles the server names.  A server that
# names none, or ones that go nowhere, ends the discovery; it does not get
# the same request again, and what it sends is not kept without bound.
#
testStalled(t: ref T)
{
	# a group response with no entries
	c := Client.new();
	c.discover(Att->Uhidservice);
	evs := c.recv(array[] of {byte Att->Oreadbygrouprsp, byte 6});
	t.asserteq(len sends(evs), 0, "an empty group response is not answered with the same request");
	t.asserteq(nfailed(evs), 1, "the discovery is reported failed");
	t.asserteq(c.pending, 0, "and nothing is left pending");

	# a group whose end is before its start
	c = Client.new();
	c.discover(Att->Uhidservice);
	evs = c.recv(array[] of {byte Att->Oreadbygrouprsp, byte 6, byte 1, byte 0, byte 0, byte 0, byte 0, byte 16r18});
	t.asserteq(len sends(evs), 0, "a group that ends before it starts moves nothing");
	t.asserteq(nfailed(evs), 1, "and fails the discovery");

	# the service found; then characteristics below what was asked, over and over
	c = Client.new();
	c.discover(Att->Uhidservice);
	evs = c.recv(hidgroup());
	t.asserteq(len sends(evs), 1, "the service found, its characteristics are asked for");
	low := array[] of {byte Att->Oreadbytypersp, byte 7, byte 1, byte 0, byte 2, byte 2, byte 0, byte 16r4d, byte 16r2a};
	evs = c.recv(low);
	t.asserteq(len sends(evs), 0, "a characteristic outside the service asks for nothing more");
	t.asserteq(nfailed(evs), 1, "and fails the discovery");
	t.asserteq(len c.chars, 0, "keeping nothing");
	for(i := 0; i < 100; i++)
		c.recv(low);
	t.asserteq(len c.chars, 0, "however often it is sent");

	# descriptors that name handle 0: the characteristic is done, discovery goes on to the end
	c = Client.new();
	c.discover(Att->Uhidservice);
	c.recv(hidgroup());
	evs = c.recv(array[] of {byte Att->Oreadbytypersp, byte 7, byte 16r11, byte 0, byte 2, byte 16r12, byte 0, byte 16r4d, byte 16r2a});
	# the server has no more characteristics
	if(len sends(evs) == 1 && int (hd sends(evs))[0] == Att->Oreadbytypereq)
		evs = c.recv(array[] of {byte 16r01, byte Att->Oreadbytypereq, byte 16r13, byte 0, byte Att->Eattrnotfound});
	t.assert(len sends(evs) == 1 && int (hd sends(evs))[0] == Att->Ofindinforeq, "the descriptors are asked for");
	zero := array[] of {byte Att->Ofindinforsp, byte 1, byte 0, byte 0, byte 2, byte 16r29};
	evs = c.recv(zero);
	t.asserteq(nfound(evs), 1, "a descriptor at handle 0 ends that characteristic, and the service is found");
	t.asserteq(len sends(evs), 0, "with no request sent again");
}

#
# A request made while discovery runs is sent when discovery ends.
#
testQueueAfterDiscovery(t: ref T)
{
	tab := table();
	w := ref (0, array[0] of byte);
	c := Client.new();
	r := newresult();
	evs := c.discover(Att->Uhidservice);
	t.asserteq(len sends(c.read(16r14)), 0, "a read made during discovery waits");
	drive(c, tab, evs, 23, r, w);
	t.asserteq(len r.found, 1, "discovery finishes");
	t.asserteq(len r.values, 1, "and the read that waited was sent and answered");
	t.asserteq(c.pending, 0, "with nothing left pending");
	t.assert(c.q == nil, "or queued");
}

#
# The MTU is never below ATT's minimum.
#
testMtuFloor(t: ref T)
{
	c := Client.new();
	c.exchangemtu(100);
	c.recv(array[] of {byte 16r03, byte 0, byte 0});
	t.asserteq(c.mtu, Att->Defmtu, "an MTU of 0 from the peer is the minimum");
	c = Client.new();
	c.exchangemtu(100);
	c.recv(array[] of {byte 16r03, byte 22, byte 0});
	t.asserteq(c.mtu, Att->Defmtu, "and so is 22");
	c = Client.new();
	c.exchangemtu(100);
	c.recv(array[] of {byte 16r03, byte 64, byte 0});
	t.assert(c.mtu <= 64 && c.mtu >= Att->Defmtu, "a real one is taken");
}

#
# The peer's requests are answered: a peripheral asks the central over
# the same bearer, and one not answered in 30 s gives the bearer up (a
# Microsoft mouse dropped its link 30 s after each connection). Every
# request gets exactly one PDU back; commands, confirmations and
# responses get none; a request of ours stays out meanwhile.
#
testServe(t: ref T)
{
	c := Client.new();
	c.discover(Att->Uhidservice);	# a request of ours out
	mine := c.pending;
	# (request, its handle field, the error code wanted; 0: the MTU response)
	cases := array[] of {
		(array[] of {byte 16r02, byte 16r05, byte 16r02}, 0, 0),
		(array[] of {byte 16r10, byte 1, byte 0, byte 16rff, byte 16rff, byte 0, byte 16r28}, 1, Att->Eattrnotfound),
		(array[] of {byte 16r08, byte 1, byte 0, byte 16rff, byte 16rff, byte 16r03, byte 16r2a}, 1, Att->Eattrnotfound),
		(array[] of {byte 16r04, byte 7, byte 0, byte 16rff, byte 16rff}, 7, Att->Eattrnotfound),
		(array[] of {byte 16r06, byte 1, byte 0, byte 16rff, byte 16rff, byte 0, byte 16r28, byte 0, byte 16r18}, 1, Att->Eattrnotfound),
		(array[] of {byte 16r0a, byte 16r34, byte 16r12}, 16r1234, Att->Einvalidhandle),
		(array[] of {byte 16r0c, byte 3, byte 0, byte 0, byte 0}, 3, Att->Einvalidhandle),
		(array[] of {byte 16r12, byte 9, byte 0, byte 1, byte 0}, 9, Att->Einvalidhandle),
		(array[] of {byte 16r16, byte 9, byte 0, byte 0, byte 0}, 9, Att->Einvalidhandle),
		(array[] of {byte 16r18, byte 1}, 0, Att->Einvalidhandle),
		(array[] of {byte 16r0e, byte 2, byte 0, byte 3, byte 0}, 2, Att->Einvalidhandle),
		(array[] of {byte 16r20, byte 2, byte 0, byte 3, byte 0}, 2, Att->Einvalidhandle),
		(array[] of {byte 16r3e, byte 1, byte 0}, 1, Att->Enotsupported),
		(array[] of {byte 16r02}, 0, 0),		# short: answered all the same
	};
	for(i := 0; i < len cases; i++){
		(req, h, code) := cases[i];
		l := sends(c.recv(req));
		t.asserteq(len l, 1, sys->sprint("request 0x%02x is answered once", int req[0]));
		if(l == nil)
			continue;
		r := hd l;
		if(code == 0){
			t.asserteq(int r[0], Att->Omtursp, "an MTU exchange gets an MTU response");
			t.asserteq(len r, 3, "of three bytes");
			if(len r == 3)
				t.asserteq(int r[1] | int r[2]<<8, Att->Defmtu, "offering the MTU this client works to");
			continue;
		}
		t.asserteq(len r, 5, sys->sprint("0x%02x: an Error Response", int req[0]));
		if(len r < 5)
			continue;
		t.asserteq(int r[0], Att->Oerror, "is an error response");
		t.asserteq(int r[1], int req[0], "naming the request");
		t.asserteq(int r[2] | int r[3]<<8, h, "and its handle");
		t.asserteq(int r[4], code, sys->sprint("0x%02x: with its reason", int req[0]));
	}
	for(nl := array[] of {16r52, 16rd2, 16r1e, 16r1b, 16r13}; len nl > 0; nl = nl[1:]){
		evs := c.recv(array[] of {byte nl[0], byte 1, byte 0, byte 0});
		t.asserteq(len sends(evs), 0, sys->sprint("0x%02x is not answered", nl[0]));
	}
	t.asserteq(c.pending, mine, "our own request is still the one out");
	t.asserteq(c.mtu, Att->Defmtu, "the peer's MTU request leaves ours as it was");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	testing->init();
	bthci = load Bthci Bthci->PATH;
	bthci->init();
	att = load Att Att->PATH;
	att->init(bthci);
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Discovery", testDiscovery);
	run("Use", testUse);
	run("Stalled", testStalled);
	run("QueueAfterDiscovery", testQueueAfterDiscovery);
	run("MtuFloor", testMtuFloor);
	run("Serve", testServe);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
