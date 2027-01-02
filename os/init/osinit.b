implement Init;

#
# Initial Dis program for the bare-metal AArch64 port.
#
# This is what disinit() loads and schedmod() runs -- the first Limbo
# code the kernel executes, and the point at which the machine stops
# being a C program and starts being Inferno. Nothing in it is
# board-specific; the board's own facts (the SD device, the pins the
# kernel claims) are read from the namespace, not compiled in.
#
# It is the counterpart of upstream's geninit.b, and it has grown the
# way that one did: it proves the VM and the namespace, walks the USB
# bus and starts the class drivers (etherusb, kbdusb, mouseusb), runs
# the built-in self-checks the harness asserts on, mounts the SD card
# on /n/dos, applies the rootpath policy (which root the card asks
# for), binds a writable /usr, and finally starts the shell with the
# profile -- which is where the userspace on the card takes over
# (auth/secstored, wm/logon, the desktop).
#
# Every file the kernel image carries is a recovery floor: enough to
# boot to a shell and repair a card, and no more. What a usable machine
# runs comes from the card or the network, so that fixing it does not
# mean reflashing a kernel.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bench.m";

include "sh.m";
include "keyring.m";

include "hid.m";

Init: module
{
	init:	fn();
};

init()
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return;
	# the set of keys that modules are held to (sign(3)), with none in it:
	# made here, it is that of everything started
	sys->open("#Σ/signerkey", Sys->OWRITE);

	sys->print("*** Dis is running on bare metal ***\n");

	#
	# Prove the namespace the C kernel built is reachable from Limbo.
	# fd 0/1/2 are already #c/cons, opened by disinit before we ran.
	#
	sys->print("init: reading /dev/sysname ... ");
	fd := sys->open("/dev/sysname", Sys->OREAD);
	if(fd == nil)
		sys->print("cannot open: %r\n");
	else {
		buf := array[64] of byte;
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			sys->print("empty\n");
		else
			sys->print("%q\n", string buf[0:n]);
	}

	#
	# Write through the namespace, from Limbo, to the device the C
	# kernel registered. If this line appears, the whole stack works:
	# Dis -> Sys module -> sysfile -> chan -> devcons -> UART.
	#
	sys->print("init: writing to /dev/cons ... ");
	cons := sys->open("/dev/cons", Sys->OWRITE);
	if(cons == nil)
		sys->print("cannot open: %r\n");
	else {
		msg := array of byte "hello from Limbo\n";
		if(sys->write(cons, msg, len msg) != len msg)
			sys->print("write failed: %r\n");
	}

	#
	# Exercise the allocator and the garbage collector from Limbo,
	# which is the part of the VM the C kernel's pool allocator is
	# actually underneath.
	#
	total := 0;
	for(i := 0; i < 1000; i++){
		s := array[256] of byte;
		total += len s;
	}
	sys->print("init: allocated %d bytes through the Dis heap\n", total);
	kernelimage();
	gpiocheck();
	smpticks();
	bootargs();

	#
	# A fixed arithmetic loop, timed. Reported so the harness can run
	# the same kernel with the JIT on and off and compare -- which is
	# the only comparison that means anything, since everything else
	# about the two images is identical.
	#
	# Deliberately integer-only and allocation-free: this measures the
	# code the JIT generates, not the allocator or the garbage
	# collector.
	#
	t0 := sys->millisec();
	acc := 0;
	for(k := 0; k < 2000000; k++)
		acc += (k*3) ^ (k>>2);
	t1 := sys->millisec();
	sys->print("bench: %d iterations in %d ms (acc=%d)\n", 2000000, t1-t0, acc);

	jitstress();
	fdcheck();

	#
	# Put the IP stack where Inferno expects it.
	#
	# #I is the device; /net is the conventional path, and everything
	# that speaks to the network -- including the shell -- looks there
	# rather than at the device name. It also makes the stack
	# reachable by typing: in the shell a bare '#' begins a comment,
	# so '#I/ipifc' cannot be written without quoting it.
	#
	# MBEFORE, not MREPL. devip's files must come first, but the
	# directory underneath carries /net/ether0 -- the mount point the
	# USB Ethernet driver publishes itself on -- and MREPL would hide
	# it, leaving the driver with nowhere to appear.
	if(sys->bind("#I", "/net", Sys->MBEFORE) < 0)
		sys->print("init: cannot bind #I on /net: %r\n");

	#
	# The spare Ethernet instances, #l2 and #l3, where a USB adapter
	# goes when ether0 is a kernel driver's (a Pi 4's GENET). Bound
	# here, before anything forks the namespace, so the console shell
	# sees /net/ether2 too; etherusb's own bind happens after the shell
	# has its copy. Empty until an adapter binds one. A kernel without
	# them refuses the attach, and nothing is lost.
	#
	sys->bind("#l2", "/net", Sys->MAFTER);
	sys->bind("#l3", "/net", Sys->MAFTER);

	#
	# And the Wi-Fi radio, #l1, for the same reason: everything that
	# forks from here -- the console, the desktop, Settings, wifi(1) --
	# finds the radio as /net/ether1. Bound only in the boot join's own
	# namespace, it was in none of theirs: Settings said there was no
	# Wi-Fi radio and wifi(1) could not join. No radio, no bind.
	#
	sys->bind("#l1", "/net", Sys->MAFTER);

	#
	# And the process device on /prog. sh reaches it as #p directly
	# for its wait file, so nothing has needed the conventional path
	# until now -- but a system you cannot list the processes of is
	# one you cannot diagnose, and that is exactly what #p is for.
	#
	if(sys->bind("#p", "/prog", Sys->MREPL) < 0)
		sys->print("init: cannot bind #p on /prog: %r\n");

	#
	# And the environment on /env.
	#
	# Inferno has no environ array: a variable IS a file, and
	# inheritance is a namespace operation rather than a copy. Until
	# #e was imported this kernel had noenv.c -- whose own header
	# said "use this when devenv.c not used" -- so a Limbo program
	# could not read or set a variable at all.
	#
	# MCREATE as well as MREPL: setting a variable CREATES a file, so
	# a mount point that forbids creation makes the environment
	# readable and not writable -- "mounted directory forbids
	# creation" from the shell, on what looks like an ordinary
	# assignment.
	if(sys->bind("#e", "/env", Sys->MREPL|Sys->MCREATE) < 0)
		sys->print("init: cannot bind #e on /env: %r\n");

	#
	# And the USB device framework on /usb. Same reason as the others:
	# '#' begins a comment in the shell, so the device name cannot be
	# typed, and a bus you cannot look at is a bus you cannot bring up.
	#
	if(sys->bind("#u", "/usb", Sys->MREPL) < 0)
		sys->print("init: cannot bind #u on /usb: %r\n");

	#
	# And the server device on /chan, which is where a Limbo program
	# that wants to BE a file server puts its names.
	#
	# sys->file2chan(dir, file) makes a file whose reads and writes
	# arrive on a channel the program owns. The kernel side of that is
	# #s, and by convention it lives at /chan -- so the argument
	# programs actually pass is the literal "/chan", and without this
	# bind they get "'/chan' file does not exist" and stop. wm/wm does
	# exactly that on its first line of work, because the window
	# manager reaches its clients through a served namespace and not
	# through anything privileged.
	#
	# MCREATE, because serving a name means CREATING it.
	#
	if(sys->bind("#s", "/chan", Sys->MREPL|Sys->MCREATE) < 0)
		sys->print("init: cannot bind #s on /chan: %r\n");

	#
	# And the jack: /dev/audio and /dev/audioctl (audio(3)), served by
	# the kernel's PWM-through-DMA driver (os/bcm/audiopwm.c). After
	# /dev, so the console's names win; the device costs nothing until
	# something opens it, and from then on it holds the jack at a
	# steady level rather than the buzz an unconfigured pin makes.
	#
	if(sys->bind("#A", "/dev", Sys->MAFTER) < 0)
		sys->print("init: cannot bind #A on /dev: %r\n");

	#
	# And the camera receiver and its I2C, where the board has them
	# (the Pi 4), likewise after /dev: nothing runs until a program
	# powers it, so they cost nothing to have bound.
	#
	for(devs := "#V" :: "#J" :: nil; devs != nil; devs = tl devs)
		if(sys->stat(hd devs).t0 >= 0 && sys->bind(hd devs, "/dev", Sys->MAFTER) < 0)
			sys->print("init: cannot bind %s on /dev: %r\n", hd devs);

	#
	# And where USB serial ports appear: usbserial makes eiaU0 and its
	# ctl and status files in #seia, a #s of their own, and that is
	# bound after /dev now, at boot, so that every namespace forked from
	# here -- the console shell's, the desktop's -- sees a port plugged
	# in at any time later. Empty until one is.
	#
	if(sys->bind("#seia", "/dev", Sys->MAFTER) < 0)
		sys->print("init: cannot bind #seia on /dev: %r\n");

	#
	# And the Dis VMs, /dev/vm (#944): one a core, each running
	# programs alongside the others. Here so every namespace forked from
	# init has them; vm(1) reaches #X directly anyway.
	#
	if(sys->bind("#X", "/dev", Sys->MAFTER) < 0)
		sys->print("init: cannot bind #X on /dev: %r\n");

	#
	# Bring up loopback.
	#
	# This is the first thing that exercises the stack rather than
	# merely linking it: cloning an interface, binding a medium to it,
	# and assigning an address all run real code, and the address
	# assignment is what inserts a route -- the v4addroute path whose
	# end-address arithmetic was wrong under LP64 until it was fixed.
	#
	# Loopback needs no hardware, which is the point. This board has
	# no usable network device until USB enumeration exists, so
	# loopback is the only way to exercise the stack at all.
	#
	ifc := sys->open("/net/ipifc/clone", Sys->ORDWR);
	if(ifc == nil)
		sys->print("init: cannot clone an interface: %r\n");
	else {
		nbuf := array[32] of byte;
		n := sys->read(ifc, nbuf, len nbuf);
		if(n <= 0)
			sys->print("init: cloned interface has no number: %r\n");
		else {
			ifcno := string nbuf[0:n];
			sys->print("init: ipifc %s cloned\n", ifcno);

			# The medium first: an address cannot be assigned to
			# an interface that is not bound to anything.
			if(sys->fprint(ifc, "bind loopback") < 0)
				sys->print("init: bind loopback failed: %r\n");
			else if(sys->fprint(ifc, "add 127.0.0.1 255.0.0.0") < 0)
				sys->print("init: add 127.0.0.1 failed: %r\n");
			else {
				sys->print("init: 127.0.0.1/8 configured on ipifc %s\n", ifcno);
				if(sys->fprint(ifc, "add ::1 /128") < 0)
					sys->print("init: add ::1 failed: %r\n");
			}
		}
	}

	#
	# Send a packet.
	#
	# Everything above proves the stack is present and configured.
	# This proves it MOVES DATA: an ICMP echo request goes out through
	# ipoput4, across the loopback medium, back in through ipiput4, is
	# recognised by icmp.c, answered, and delivered back to this
	# conversation. Checksums, the route lookup, the interface's self
	# addresses and the protocol demultiplexer are all on that path,
	# and none of them can be verified by reading a stats file.
	#
	# The write is 20 bytes of IP header the stack fills in itself,
	# then the ICMP header at offset 20 -- that layout is icmpkick's
	# contract, not a convention: it requires at least
	# ICMP_IPSIZE + ICMP_HDRSIZE and overwrites the addresses,
	# protocol, id and checksum.
	#
	#
	# In its own thread: if it blocks, the shell still comes up and
	# the machine stays inspectable. A diagnostic that takes the
	# system down with it cannot be used to diagnose anything.
	#
	spawn pingit();
	spawn tcpecho();
	sdsetup();


	#
	# Strict linking, if the card asks for it (strictlinksetup).
	#
	strictlinksetup();

	#
	# SP 800-90B's restart test, if the card and the command line ask
	# for it (rngrestart): this boot's first generator bytes kept, and
	# the next boot begun.
	#
	rngrestart();

	#
	# The radio's firmware lives on the card just mounted. The kernel
	# names no path: this is where the paths come from.
	#
	radiosetup();

	#
	# Spawned, and the shell starts straight after it.
	#
	# Making the shell WAIT for this walk was tried, so that the
	# prompt would be the last thing on screen rather than buried
	# under two screens of enumeration. It has to be reverted: every
	# build carrying that change failed to enumerate the low-speed
	# keyboard -- control transfers coming back as 0x55 -- and every
	# build without it enumerated cleanly, five to nothing against
	# four to nothing for. The mechanism is not understood, which is
	# exactly why the change does not stay: a prompt in a tidier
	# place is not worth a keyboard that does not work, and shipping
	# it while calling the failure intermittent would be shipping a
	# known regression under a friendlier name.
	#
	# What made it findable was building the last known-good commit
	# from a pristine copy and re-applying changes in groups, rather
	# than reasoning about which one looked guilty.
	#
	#
	# A writable /tmp before anything wants one.
	#
	# The root filesystem is compiled into the kernel image and is
	# read-only by construction, so every program that opens a
	# temporary file fails -- acme reports "can't create temp file
	# permission denied", which reads like a bug in acme rather than
	# a missing filesystem.
	#
	# CALLED, not spawned, for the same reason dossrv is: memfs
	# mounts in the namespace of the process that calls it and
	# returns once mounted. Spawning it puts the mount in a namespace
	# nobody else shares, and /tmp stays empty with no error
	# anywhere.
	#
	tmpsetup();
	mntsetup();

	#
	# The machine's own copy of the current release over /dis
	# (/lib/sh/distboot, dist(8)), on a board that asked for updates:
	# before anything is started that could load a module of it.
	#
	distsetup();

	#
	# One factotum for the machine, as Plan 9's boot program starts one
	# (sys/src/9/boot/bootauth.c), before anything asks for a key: the
	# radio's keys from the card go in it, the login screen loads the
	# user's from secstore into it and saves through it, and every
	# program started from here -- the shell, the network console, the
	# desktop -- finds it at /mnt/factotum.  After mntsetup, which makes
	# that name.  (The Wi-Fi join started one of its own, in a name
	# space of its own, for "the desktop's own after login", which
	# nothing ever started: the login screen found no factotum, and a
	# board's keys were never saved.)
	#
	factotumsetup();

	#
	# After tmpsetup, not before: the join needs a writable directory
	# to put a factotum mount point in, and until /tmp is a memory
	# filesystem the only /mnt available is the read-only one compiled
	# into the kernel. Ordered wrongly it announced itself only as
	# factotum failing to bind, which is a long way from the cause.
	#
	spawn buttonwatch();
	wifisetup();

	#
	# Bluetooth, the same way: a file on the card says what to do,
	# and nothing happens without one. Spawned; the shell must not
	# wait on a radio.
	#
	btsetup();

	#
	# The camera, where the board has one and the card says how it is
	# mounted: camsrv on /mnt/video for every session, as Bluetooth is.
	#
	camerasetup();

	#
	# The touch panel, if the kernel found one. Spawned because it is
	# a poll loop; it exits with one line on every machine without the
	# ribbon, which is expected and not an error.
	#
	touchstart();

	#
	# Ethernet the kernel drives itself, where there is such a thing.
	# Before the bus walk, which on such a machine finds no bus.
	#
	kernelether();

	spawn usbprobe();

	#
	# Programs the card says to start in VMs of their own: a server
	# that should not share a core with the desktop, say. Spawned, as
	# loading them can take a moment and the shell need not wait.
	#
	spawn vmsetup();

	#
	# A console over the network, so the serial cable is not the only
	# way in.
	#
	spawn netconsole();

	sys->print("\ninit: starting the shell\n\n");

	#
	# Hand over to /dis/sh.dis.
	#
	# Inferno has no exec(2): a command IS a Dis module, so running the
	# shell means loading it and calling its init(). It never returns
	# while the shell is running.
	#
	# sh's own initialise() loads Filepat, String, Bufio, Env and Arg
	# and calls badmodule() -- which is fatal -- on any that are
	# missing, so all five have to be in the kernel's root filesystem
	# alongside sh.dis itself.
	#
	sh := load Command Command->PATH;
	if(sh == nil){
		sys->print("init: cannot load %s: %r\n", Command->PATH);
		return;
	}

	#
	# The boot is over: tell the kernel, which releases the boot
	# watchdog a tryboot candidate armed in kmain.
	#
	# Here, and not earlier, because "booted" means "a shell can be
	# typed at": the module is loaded and the next statement runs it.
	# Not later, because sh->init does not return while the shell
	# runs. The USB walk and the network are still in flight in their
	# own threads and are deliberately NOT waited for -- a keyboard
	# behind a slow hub or a DHCP server that never answers must not
	# be what resets a working candidate back to the old kernel.
	#
	booted();

	#
	# -l, so the shell reads /lib/sh/profile.
	#
	# That is where "load std" happens, and without it sh can run
	# commands and pipelines but has no control flow whatever: if,
	# while and for live in loadable modules under /dis/sh rather than
	# in the shell itself, so "for(i in 1 2 3)" fails looking for
	# ./for.
	#
	#
	# With the console's descriptors and no others. The drivers started
	# above share this process's table, and sh begins with a copy of its
	# own (FORKFD): whatever one of them had open at that moment stayed
	# open in the copy for as long as the shell ran. It was a device's
	# control endpoint, and its driver could not open it ("already in
	# use"), or UDP port 68, and the next interface waited for it: a
	# USB Ethernet adapter with no address, one boot in several.
	#
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	sh->init(nil, "sh" :: "-l" :: nil);

	sys->print("init: the shell returned\n");
}

#
# How long boot may hold the prompt back for the bus walk, in
# milliseconds. Generous, because the walk is known to finish and the
# keyboard driver is on the other side of it; bounded, because a walk
# that hangs must not cost the shell.
#

Echoreq:	con 8;		# ICMP type: echo request
Echoreply:	con 0;		# ICMP type: echo reply
Ipsize:		con 20;		# icmp.c ICMP_IPSIZE
Hdrsize:	con 8;		# icmp.c ICMP_HDRSIZE
Pingwait:	con 20*1000;	# ms for the echo reply

pingread(d: ref Sys->FD, rep: array of byte, got: chan of int)
{
	got <-= sys->read(d, rep, len rep);
}

pingtimer(tmo: chan of int, ms: int)
{
	sys->sleep(ms);
	tmo <-= 1;
}

pingit()
{
	c := sys->open("/net/icmp/clone", Sys->ORDWR);
	if(c == nil){
		sys->print("init: cannot clone an icmp conversation: %r\n");
		return;
	}

	nbuf := array[32] of byte;
	n := sys->read(c, nbuf, len nbuf);
	if(n <= 0){
		sys->print("init: icmp clone gave no number: %r\n");
		return;
	}
	conv := string nbuf[0:n];

	#
	# The "!1" is not a port ICMP has any use for -- it has none. The
	# generic connect parser in devip.c requires an addr!port pair and
	# rejects a bare address as "malformed address", so every protocol
	# has to supply one whether it means anything or not.
	#
	if(sys->fprint(c, "connect 127.0.0.1!1") < 0){
		sys->print("init: icmp connect failed: %r\n");
		return;
	}

	d := sys->open("/net/icmp/" + conv + "/data", Sys->ORDWR);
	if(d == nil){
		sys->print("init: cannot open icmp data: %r\n");
		return;
	}

	req := array[Ipsize + Hdrsize + 8] of byte;
	for(i := 0; i < len req; i++)
		req[i] = byte 0;
	req[Ipsize] = byte Echoreq;		# type
	req[Ipsize + 1] = byte 0;		# code
	req[Ipsize + 6] = byte 0;		# sequence, high
	req[Ipsize + 7] = byte 1;		# sequence, low

	if(sys->write(d, req, len req) != len req){
		sys->print("init: icmp write failed: %r\n");
		return;
	}

	#
	# The reply is waited for, not for ever: a lost one used to leave
	# this thread blocked in read and print nothing at all, so a boot
	# missing its "echo reply" line said nothing about why.  Loopback
	# answers in a millisecond; 20 seconds is for QEMU's TCG on a busy
	# runner.
	#
	rep := array[256] of byte;
	got := chan[1] of int;
	spawn pingread(d, rep, got);
	tmo := chan[1] of int;
	spawn pingtimer(tmo, Pingwait);
	alt {
	n = <-got =>
		;
	<-tmo =>
		sys->print("init: no ICMP echo reply after %d ms\n", Pingwait);
		return;
	}
	if(n < Ipsize + Hdrsize){
		sys->print("init: no echo reply (read %d): %r\n", n);
		return;
	}

	if(int rep[Ipsize] == Echoreply)
		sys->print("init: ICMP echo reply from 127.0.0.1 (%d bytes)\n", n);
	else
		sys->print("init: unexpected ICMP type %d\n", int rep[Ipsize]);
}

#
# A TCP connection to ourselves over loopback.
#
# ICMP proves the stack moves packets. TCP proves it does the hard
# part: a three-way handshake, sequence numbers advancing on both
# sides, windows, and an ordered byte stream in each direction. It is
# also the direct exercise of the arithmetic that was wrong under LP64
# -- every segment compares sequence numbers through seq_lt and
# friends, and the connection simply stalls if they answer wrongly.
#
# The listener has to be a separate thread because opening the listen
# file blocks until somebody connects.
#
Tcpport:	con "9999";

tcpecho()
{
	sync := chan of int;

	spawn tcplistener(sync);
	if(<-sync != 1){
		sys->print("init: tcp listener failed to announce\n");
		return;
	}

	c := sys->open("/net/tcp/clone", Sys->ORDWR);
	if(c == nil){
		sys->print("init: cannot clone a tcp conversation: %r\n");
		return;
	}
	nbuf := array[32] of byte;
	n := sys->read(c, nbuf, len nbuf);
	if(n <= 0){
		sys->print("init: tcp clone gave no number: %r\n");
		return;
	}
	conv := string nbuf[0:n];

	if(sys->fprint(c, "connect 127.0.0.1!" + Tcpport) < 0){
		sys->print("init: tcp connect failed: %r\n");
		return;
	}

	d := sys->open("/net/tcp/" + conv + "/data", Sys->ORDWR);
	if(d == nil){
		sys->print("init: cannot open tcp data: %r\n");
		return;
	}

	msg := array of byte "hello-tcp";
	if(sys->write(d, msg, len msg) != len msg){
		sys->print("init: tcp write failed: %r\n");
		return;
	}

	rbuf := array[64] of byte;
	rn := sys->read(d, rbuf, len rbuf);
	if(rn <= 0){
		sys->print("init: tcp read failed: %r\n");
		return;
	}

	sys->print("init: TCP echo over loopback returned %q\n",
		string rbuf[0:rn]);
}

tcplistener(sync: chan of int)
{
	a := sys->open("/net/tcp/clone", Sys->ORDWR);
	if(a == nil){
		sync <-= 0;
		return;
	}
	nbuf := array[32] of byte;
	n := sys->read(a, nbuf, len nbuf);
	if(n <= 0){
		sync <-= 0;
		return;
	}
	conv := string nbuf[0:n];

	if(sys->fprint(a, "announce " + Tcpport) < 0){
		sync <-= 0;
		return;
	}
	sync <-= 1;

	# Blocks until the other side connects; returns the NEW
	# conversation carrying the accepted connection.
	l := sys->open("/net/tcp/" + conv + "/listen", Sys->ORDWR);
	if(l == nil)
		return;
	ln := sys->read(l, nbuf, len nbuf);
	if(ln <= 0)
		return;
	nconv := string nbuf[0:ln];

	d := sys->open("/net/tcp/" + nconv + "/data", Sys->ORDWR);
	if(d == nil)
		return;

	buf := array[64] of byte;
	rn := sys->read(d, buf, len buf);
	if(rn > 0)
		sys->write(d, buf[0:rn], rn);
}

#
# Ask the USB root hub about its port.
#
# This is the first thing that drives the DWC OTG controller through
# the interface a real enumerator would use: an 8-byte setup packet
# written to the root hub's control endpoint, and the reply read back.
# devusb.c intercepts requests to the root hub and turns them into
# hp->portstatus(), so a correct answer means the whole chain works --
# #u's endpoint machinery, the Hci binding, and usbdwc's register
# access.
#
# The root hub is ep1.0, not ep0.0: devusb numbers devices from 1 and
# the hub is the first device on the bus.
#
Rd2h:		con 16r80;	# device to host
Rh2d:		con 16r00;	# host to device
Rclass:		con 16r20;	# class request
Rother:		con 3;		# recipient: other (a port)
Riface:		con 1;		# recipient: an interface
Dreport:	con 16r22;	# descriptor type: a HID report descriptor

Rgetstatus:	con 0;
Rsetfeature:	con 3;
Rsetaddress:	con 5;
Rsetconfig:	con 9;
Rgetdesc:	con 6;

#
# Hub feature selectors. The root hub understands only the first two,
# because devusb answers for it and switches on wValue rather than on
# the request code. A REAL hub is a device like any other: the request
# code matters, and it also has to be told to turn its ports on.
#
Fportenable:	con 1;
Fportreset:	con 4;

#
# How long to let a device settle after its port is reset, and how many
# times to reset it before giving up on it.
#
Resetrecovery:	con 50;
Watchival:	con 1000;	# how often a hub's ports are re-read, ms
Enumattempts:	con 3;
Fportpower:	con 8;

Ddev:		con 1;		# descriptor type: device
Dconf:		con 2;		# descriptor type: configuration
Dhub:		con 16r29;	# descriptor type: hub
Clhub:		con 9;		# device class: hub
Clhid:		con 3;		# interface class: human interface
Clstorage:	con 8;		# interface class: mass storage
Sscsi:		con 6;		# ...subclass: SCSI transparent command set
Pbulkonly:	con 16r50;	# ...protocol: bulk-only transport
Hidkbd:		con 1;		# HID boot protocol: keyboard
Hidmouse:	con 2;		# HID boot protocol: mouse
Clvendor:	con 255;	# device class: vendor-specific
Vmicrochip:	con 16r0424;	# Microchip/SMSC: the LAN78xx family
Clcomm:		con 2;		# device class: communications
Sacm:		con 2;		# ...subclass: abstract control model (a serial port, or RNDIS)
Prndis:		con 255;	# ...the vendor protocol of that subclass: Microsoft's RNDIS
Secm:		con 6;		# ...subclass: Ethernet control model
Sncm:		con 13;		# ...subclass: network control model
Clwireless:	con 16rE0;	# interface class: wireless controller (RNDIS's other guise)
Vftdi:		con 16r0403;	# FTDI: FT232 and family, serial adapters
Vsilabs:	con 16r10C4;	# Silicon Labs: CP210x serial adapters

HPpresent:	con 16r1;
HPenable:	con 16r2;
HPreset:	con 16r10;	# the hub clears this itself when the reset is done
HPpower:	con 16r100;
HPslow:		con 16r200;
HPhigh:		con 16r400;
HPsuper:	con 16r800;	# not a hub's: an xHCI root port at SuperSpeed (os/port/usb.h)

#
# A control request is eight bytes on the wire in every case, so one
# helper covers the whole protocol: write the setup packet, read the
# reply. The endpoint file is the transaction -- there is no ioctl, no
# submit-and-poll, and nothing to free.
#
ctlreq(d: ref Sys->FD, rtype, req, value, index, length: int, rep: array of byte): int
{
	setup := array[8] of byte;
	setup[0] = byte rtype;
	setup[1] = byte req;
	setup[2] = byte (value & 16rFF);
	setup[3] = byte ((value >> 8) & 16rFF);
	setup[4] = byte (index & 16rFF);
	setup[5] = byte ((index >> 8) & 16rFF);
	setup[6] = byte (length & 16rFF);
	setup[7] = byte ((length >> 8) & 16rFF);

	if(sys->write(d, setup, len setup) != len setup)
		return -1;

	#
	# The reply must always be collected, even when it is not wanted.
	# devusb stashes it in ep->rhrepl and rhubread refuses to answer
	# twice; leaving one behind means the NEXT request reads a stale
	# value, or falls through to the controller and blocks there.
	#
	return sys->read(d, rep, len rep);
}

#
# GET_STATUS on a hub port. wValue is 0 for a real hub because the
# standard says so, and 0 for the root hub because devusb switches on
# wValue and 0 is what selects portstatus there -- so one shape serves
# both.
#
portstatus(d: ref Sys->FD, port: int): int
{
	rep := array[4] of byte;

	if(ctlreq(d, Rd2h|Rclass|Rother, Rgetstatus, 0, port, len rep, rep) < len rep)
		return -1;
	return int rep[0] | (int rep[1] << 8);
}

#
# SET_FEATURE on a hub port, with no data stage. The read still has to
# happen: for the root hub devusb parks the reply in ep->rhrepl and
# refuses to answer twice, so an uncollected one is handed to the NEXT
# request instead.
#
portfeature(d: ref Sys->FD, port, feature: int): int
{
	rep := array[4] of byte;

	return ctlreq(d, Rh2d|Rclass|Rother, Rsetfeature, feature, port, 0, rep);
}

statusflags(status: int): string
{
	# Limbo has no conditional expression -- if is a statement.
	flags := "";
	if(status & HPpresent)
		flags += " present";
	if(status & HPenable)
		flags += " enabled";
	if(status & HPpower)
		flags += " powered";
	if(status & HPslow)
		flags += " lowspeed";
	if(status & HPhigh)
		flags += " highspeed";
	if(status & HPsuper)
		flags += " superspeed";
	return flags;
}

#
# Speed is only meaningful after a reset: before one the port has not
# yet negotiated, so asking is guesswork. Read it rather than assume it
# -- newdev takes the speed as an argument and gets the maximum packet
# size wrong if it is told the wrong one.
#
# What dumpconfig last saw on a HID interface; 0 if none.
hidproto := 0;
isdisk := 0;		# dumpconfig saw a mass-storage interface (SCSI over bulk-only)
isacm := 0;		# ...a serial port's control interface (CDC-ACM)
isether := 0;		# ...a USB Ethernet interface (RNDIS, ECM, NCM)
isvendorif := 0;	# ...a vendor-specific interface
hidep := -1;
hidmaxpkt := 0;
hidival := 0;
hidiface := 0;	# the HID interface's number: its report descriptor is asked for by it
hidsub := 0;	# its subclass: 1 if it can speak the boot protocol
ishid := 0;	# dumpconfig saw a HID interface, whatever protocol it declared

speedname(status: int): string
{
	if(status & HPsuper)
		return "super";
	if(status & HPhigh)
		return "high";
	if(status & HPslow)
		return "low";
	return "full";
}

#
# The drivers compiled into this kernel with it, by the kernel's own root
# (#/) and not by /dis: a release put over that (distsetup) has none of
# them, and has a touch of its own, touch(1).
#
KDIS: con "#//dis/";

touchstart()
{
	t := load Command KDIS+"touch.dis";
	if(t == nil){
		sys->print("init: cannot load %stouch.dis: %r\n", KDIS);
		return;
	}
	spawn t->init(nil, "touch" :: nil);
}

#
# On the board, wired Ethernet is a USB device: the bus walk finds it,
# etherusb brings it up and hands its endpoints to #l. A machine whose
# Ethernet is a kernel driver (os/virt) has an ether0 that is live from
# boot, and the tell is its address: the netif's addr file reads as
# zeros until something has claimed instance 0, which on the board is
# etherusb's bind, some seconds from now. So a non-zero address here
# means there is nothing to bring up and only the configuring is left,
# which is etherusb's -k.
#
kernelether()
{
	fd := sys->open("#l/ether0/addr", Sys->OREAD);
	if(fd == nil)
		return;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 12)
		return;
	for(i := 0; i < 12; i++)
		if(int buf[i] != '0'){
			sys->print("init: ether0 is a kernel link driver (%s)\n", string buf[0:12]);
			runstart(KDIS+"etherusb.dis", "-k", -1, 0, 0, nil);
			return;
		}
}

usbprobe()
{
	#
	# Signal completion however this returns.
	#
	# Every early exit below is a plain "return", and the shell is
	# waiting on this channel; a probe that gives up quietly must not
	# also hold the prompt back.
	#
	{
		usbwalk();
	} exception {
	* =>
		sys->print("init: usb probe failed\n");
	}
}

usbwalk()
{
	roots := roothubs();
	if(roots == nil){
		sys->print("init: no USB host controller\n");
		return;
	}
	found := 0;
	walking = 1;
	for(; roots != nil; roots = tl roots){
		(name, nports) := hd roots;
		found += rootwalk(name, nports);
	}
	if(found == 0)
		sys->print("init: USB bus is empty\n");
	startpending();
}

#
# The host controllers' root hubs, in devusb's order, and how many
# ports each has. #u/usb/ctl lists every endpoint on a line of its own
# and follows a root hub's with what the controller said of itself:
#
#	ep1.0 enabled control rw speed high ... idle
#	ports 1 dwcotg
#
# A Pi 3 has one controller with one port, which is all this walker
# knew until there was an xHCI: QEMU's has eight, a Pi 4's VL805 five,
# and a Pi 4 has a DWC OTG as well.
#
#
# Set if any host controller is an xHCI, which no Raspberry Pi 3 has.
#
# Two changes to the hub watcher below were found and proved on xHCI,
# under emulation, and nowhere else: it starts from what the walk saw
# rather than looking again, and it gives up on a hub that has gone.
# Both are as true of a Pi 3's walker in principle. But that board is in
# production on the behaviour it has, the second change DETACHES
# DEVICES on the strength of failed status reads -- and the hub it
# would be judging on a 3B+ is the one the Ethernet is on -- and there
# is no evidence from a board about how often those reads fail. So a
# machine with no xHCI gets the watcher it has always had, exactly,
# until someone has tried the new one on it. (Issue #679.)
#
havexhci := 0;

roothubs(): list of (string, int)
{
	(txt, err) := slurp("/usb/usb/ctl");
	if(err < 0)
		return nil;
	roots: list of (string, int);
	last := "";
	(nil, lines) := sys->tokenize(txt, "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf < 2)
			continue;
		if(len hd f > 2 && (hd f)[0:2] == "ep"){
			last = hd f;
			continue;
		}
		if(hd f == "ports" && last != ""){
			roots = (last, int hd tl f) :: roots;
			if(nf >= 3 && hd tl tl f == "xhci")
				havexhci = 1;
			last = "";
		}
	}
	rev: list of (string, int);
	for(; roots != nil; roots = tl roots)
		rev = hd roots :: rev;
	return rev;
}

#
# Every port of one root hub. Returns how many had something on them.
#
# The messages for the first controller are the ones a Pi 3 has always
# printed, because the harness reads them; another controller's name
# the hub.
#
rootwalk(name: string, nports: int): int
{
	tag := "";
	if(name != "ep1.0")
		tag = " " + name;

	d := sys->open("/usb/usb/" + name + "/data", Sys->ORDWR);
	if(d == nil){
		sys->print("init: cannot open the usb root hub%s: %r\n", tag);
		return 0;
	}

	found := 0;
	hubs := 0;	# root ports with a hub on them
	devs := array[nports+1] of { * => "" };	# port -> the device on it
	seen := array[nports+1] of { * => 0 };	# port -> was anything there when this looked
	for(port := 1; port <= nports; port++){
		status := portstatus(d, port);
		if(status < 0){
			sys->print("init: usb%s port %d status failed: %r\n", tag, port);
			continue;
		}
		seen[port] = (status & HPpresent) != 0;
		if((status & HPpresent) == 0){
			# one line for an empty port only where there is one port to be empty
			if(nports == 1)
				sys->print("init: USB root hub%s port %d status %#4.4x%s\n",
					tag, port, status, statusflags(status));
			continue;
		}
		found++;
		sys->print("init: USB root hub%s port %d status %#4.4x%s\n",
			tag, port, status, statusflags(status));

		#
		# Reset the port. A device that is merely present is not yet
		# addressable: until the port is reset it has not negotiated a
		# speed and does not answer on the default address.
		#
		if(portfeature(d, port, Fportreset) < 0){
			sys->print("init: usb%s port %d reset failed: %r\n", tag, port);
			continue;
		}

		status = portstatus(d, port);
		if(status < 0){
			sys->print("init: usb%s port %d status after reset failed: %r\n", tag, port);
			continue;
		}
		sys->print("init: USB%s port %d after reset %#4.4x%s\n",
			tag, port, status, statusflags(status));

		if((status & HPenable) == 0){
			sys->print("init: USB%s port %d did not enable\n", tag, port);
			continue;
		}

		(ok, dev) := enumerate("/usb/usb/" + name + "/ctl", d, port, speedname(status), "");
		#
		# The root port has no watcher to clean up after it: a device that
		# failed to come up here would otherwise hold its ep0 for the life
		# of the machine.
		#
		if(ok < 0 && dev != "")
			detachdev(dev);
		else
			devs[port] = dev;
		if(ok >= 0 && enumhub)
			hubs++;
	}

	#
	# Root ports that are sockets get the watcher a hub's ports get: the
	# same code, since a root hub answers the same requests. A controller
	# with ONE root port is a DWC OTG. On a 3B+ that port has a hub
	# soldered to it (its Ethernet's) -- left as it always was, unwatched.
	# On a Zero 2 W it is the OTG socket: nothing on it at boot, or a
	# device that is no hub, means a socket, and it is watched, so what
	# is plugged in after boot is set up (it was never seen). A hub
	# plugged into a Zero's socket before boot is walked and its ports
	# watched, as on a 3B+; the hub's own unplugging is not.
	# An xHCI's ports are where things are plugged in: all of
	# them under QEMU, the SuperSpeed ones on a Raspberry Pi 4.
	#
	if(nports > 1 || hubs == 0)
		spawn hubwatch(d, name, nports, "", devs, seen);
	return found;
}

#
# Bring one device up on a port of some hub, and if it turns out to be
# a hub itself, walk it too.
#
# hubctl is the ctl file of the hub the device hangs off -- the root
# hub's for the first call, a real hub's for the recursive ones. depth
# is only used to indent the report.
#
#
# Reset a hub port again and wait for the device to come back.
#
# Takes the hub's OPEN fd rather than reopening it by path. Reopening
# was wrong twice over: devusb hands out an endpoint to one opener, so
# the second open failed and the retry gave up immediately -- and the
# failed namespace walk left a channel that was then closed twice,
# panicking the kernel with "cclose" the moment any device failed to
# enumerate. A device failing to enumerate is common enough on this
# board that it took the machine down on most boots.
#
reresetport(d: ref Sys->FD, port: int, indent: string): int
{
	sys->print("init: %sport %d did not answer; resetting it again\n",
		indent, port);
	if(portfeature(d, port, Fportreset) < 0)
		return -1;

	for(w := 0; w < 25; w++){		# up to half a second
		sys->sleep(20);
		status := portstatus(d, port);
		if(status < 0)
			return -1;
		if(status & HPenable)
			break;
		if((status & HPreset) == 0)
			break;
	}
	sys->sleep(Resetrecovery);
	return 0;
}

#
# Returns (status, device): status is 0 if the device came up, and
# device is the devusb name newdev gave it -- "" if it never got one,
# and otherwise the name WHETHER OR NOT it came up, because a device
# that failed half way through still exists in devusb and the caller
# has to be able to detach it. Nothing about the device is kept in a
# global: this runs concurrently, once per hub watcher.
#
# Set by enumerate when the device it brought up was a hub.
enumhub := 0;

enumerate(hubctl: string, hubd: ref Sys->FD, port: int, speed, indent: string): (int, string)
{
	enumhub = 0;
	c := sys->open(hubctl, Sys->ORDWR);
	if(c == nil){
		sys->print("init: cannot open %s: %r\n", hubctl);
		return (-1, "");
	}

	#
	# newdev allocates the endpoint and leaves its NAME to be read
	# back from the same fd -- devusb stashes it in Chan.aux. So the
	# ctl file has to be held open across both operations; opening it
	# twice would allocate a device and then lose its name.
	#
	if(sys->fprint(c, "newdev %s %d", speed, port) < 0){
		sys->print("init: usb newdev failed: %r\n");
		return (-1, "");
	}

	#
	# pread at 0, not read. The write above advanced the fd's offset
	# past the end of the (not yet written) name, and ctlread ends in
	# readstr(offset, ...), which answers 0 for any offset past the
	# string. That looks exactly like an empty ctl file, and %r then
	# prints whatever unrelated error was last set. Plan 9's usbd
	# preads at 0 for the same reason.
	#
	nbuf := array[32] of byte;
	n := sys->pread(c, nbuf, len nbuf, big 0);
	if(n <= 0){
		sys->print("init: usb newdev gave no name (%d)\n", n);
		return (-1, "");
	}
	name := string nbuf[0:n];

	d := sys->open("/usb/usb/" + name + "/data", Sys->ORDWR);
	if(d == nil){
		sys->print("init: cannot open %s: %r\n", name);
		return (-1, name);
	}

	#
	# GET_DESCRIPTOR(DEVICE) on the default address. The device has
	# not been given an address yet and does not need one for this:
	# usbdwc leaves the address field zero while the device is in
	# Dconfig, which is what the bus expects of a device that has just
	# been reset.
	#
	#
	# Retried, because the first attempt is also how the driver
	# discovers which DMA address form this controller understands:
	# it flips after a timeout, and the retry is what tests the
	# other one. A device that answers on the second attempt has
	# told us something the first attempt could not.
	#
	#
	# Check the descriptor, do not just count the bytes.
	#
	# A device descriptor begins with its own length (18) and its type
	# (1). Accepting any 18 bytes means accepting 18 bytes of
	# anything -- which is exactly what happened: a low-speed
	# keyboard whose transfer returned 0x55 repeating was reported as
	# "0x5555:0x5555 class 85 maxpkt 85 usb 85.5", the retry loop saw
	# a full-length read and stopped, and the driver then programmed
	# a maximum packet size of 85 from a field that was never a
	# field.
	#
	# Two bytes of validation turn that into a retry, and a retry is
	# worth having: the identical device on the next port enumerates
	# correctly, so this is a transfer that fails sometimes rather
	# than a device that cannot be read.
	#
	#
	# Between attempts, RESET THE PORT AGAIN -- on this same device.
	#
	# Re-reading a descriptor does not help one that came out of reset
	# wrong; only another reset does. But it has to be another reset
	# of the device already allocated, not another trip through
	# enumeration: newdev hands out a fresh device each time it is
	# called, so retrying from the top left the same keyboard
	# enumerated twice, and the second copy -- ep8.0 -- had no
	# endpoints for the driver to open.
	#
	desc := array[18] of byte;
	ok := 0;
	for(try := 0; try < Enumattempts; try++){
		if(try > 0 && reresetport(hubd, port, indent) < 0)
			break;
		n = ctlreq(d, Rd2h, Rgetdesc, Ddev << 8, 0, len desc, desc);
		if(n < len desc){
			sys->print("init: %sdevice descriptor read failed (%d): %r\n",
				indent, n);
			continue;
		}
		if(int desc[0] != len desc || int desc[1] != Ddev){
			sys->print("init: %sdevice descriptor is not one (len %d type %d)\n",
				indent, int desc[0], int desc[1]);
			continue;
		}
		ok = 1;
		break;
	}
	if(!ok){
		sys->print("init: %s%s never answered after reset\n", indent, name);
		return (-1, name);
	}
	if(try > 0)
		sys->print("init: %sdescriptor read succeeded on attempt %d\n",
			indent, try+1);

	vendor := int desc[8] | (int desc[9] << 8);
	product := int desc[10] | (int desc[11] << 8);
	class := int desc[4];
	maxpkt := int desc[7];
	#
	# From USB 3.0 on, bMaxPacketSize0 is an exponent: 9 is 512 bytes,
	# the only size a SuperSpeed control endpoint has (USB 3.2, 9.6.1).
	# Taken as a count it told the controller ep0 moved 9-byte packets;
	# QEMU's xHCI let that pass, the Pi 4's VL805 refused every later
	# use of the endpoint with a Context State Error, and the first USB
	# disk plugged into the board was left without a driver ("no pair of
	# bulk endpoints": its configuration could not be read again).
	#
	if(int desc[3] >= 3 && maxpkt < 16)
		maxpkt = 1 << maxpkt;

	what := "";
	if(class == Clhub)
		what = " (hub)";

	sys->print("init: %sUSB %s %#4.4x:%#4.4x class %d%s maxpkt %d usb %d.%d\n",
		indent, name, vendor, product, class, what, maxpkt,
		int desc[3], int desc[2] >> 4);

	#
	# Now give it an address. Two steps that must happen in this
	# order: the request goes out on the wire while the device is
	# still answering on address 0, and only then is the kernel told,
	# because that is what makes usbdwc start putting the address in
	# the channel register.
	#
	# maxpkt first. devusb assumes 64 for anything not low speed, and
	# this device says 8; a control transfer split into the wrong
	# packet size is a bus error rather than a short read.
	#
	dctl := sys->open("/usb/usb/" + name + "/ctl", Sys->ORDWR);
	if(dctl == nil){
		sys->print("init: cannot open %s ctl: %r\n", name);
		return (-1, name);
	}
	sys->fprint(dctl, "maxpkt %d", maxpkt);

	nb := devnum(name);
	rep := array[4] of byte;
	if(ctlreq(d, Rh2d, Rsetaddress, nb, 0, 0, rep) < 0){
		sys->print("init: %s set address %d failed: %r\n", name, nb);
		return (-1, name);
	}
	sys->fprint(dctl, "address");

	#
	# SET_CONFIGURATION, which was missing entirely.
	#
	# SET_ADDRESS leaves the device in the Address state, where the
	# spec requires it to answer standard requests and nothing else.
	# Class-specific requests -- which is all of the hub port status
	# and port feature traffic below -- are only defined once the
	# device is Configured.
	#
	# QEMU's hub answered them anyway, so the bus walk worked in
	# emulation and the omission was invisible. The 3B+'s USB2514
	# follows the spec: every one of its four ports read back 0x0000,
	# with not even PORT_POWER set, and the SET_FEATURE that was meant
	# to turn that power on reported no error because the hub is
	# entitled to ignore it in that state.
	#
	if(configure(name, d, indent) < 0)
		return (-1, name);

	if(class == Clhub){
		hubwalk(name, d, dctl, indent + "  ");
		enumhub = 1;		# after the walk: its own enumerates clear it
		return (0, name);
	}

	hidproto = 0;
	hidiface = 0;
	hidsub = 0;
	ishid = 0;
	isdisk = 0;
	isacm = 0;
	isether = 0;
	isvendorif = 0;
	hidep = -1;
	dumpconfig(d, indent + "  ");

	#
	# A HID interface that names no boot protocol (0) is a pointer
	# OR a keyboard, and only its report descriptor says which: a
	# keyboard without the boot protocol declares none, as do most
	# touchscreens and tablets. It used to go to mouseusb whatever it
	# was, which turned such a keyboard away as "not a pointer". Ask
	# the descriptor now, while the control endpoint is still ours --
	# only for these interfaces, so a boot keyboard or mouse costs no
	# extra transfer.
	#
	kbdbydesc := 0;
	if(ishid && hidproto == 0 && hidep >= 0)
		kbdbydesc = iskeyboard(d, hidiface, indent);

	#
	# Let go of the device's control endpoint and ctl file BEFORE the
	# driver is started, and explicitly. They are exclusive-open in
	# devusb and the driver is a separate process that opens them the
	# moment it runs. Nothing below needs them; the driver is told the
	# name.
	#
	d = nil;
	dctl = nil;

	#
	# Hand the endpoint over rather than making the driver find it.
	#
	# The walk has just read and parsed this device's configuration
	# descriptor; the driver used to read and parse it AGAIN over the
	# same fragile low-speed control pipe, for the same three numbers.
	# Once was already a coin toss on this controller -- doing it
	# twice doubled the chance of a device coming up without a driver,
	# and the second attempt happens later, when the bus is busier.
	#
	#
	# The keyboard driver, like the pointer's, is told the interface
	# (its class requests go to it), the vid:pid (for the quirks
	# file) and the subclass (whether it has a boot protocol at all).
	#
	if(hidproto == Hidkbd || kbdbydesc)
		startdriver(KDIS+"kbdusb.dis", name, hidep, hidmaxpkt, hidival,
			string hidiface :: sys->sprint("%.4ux:%.4ux", vendor, product) ::
			string hidsub :: nil);
	else if(ishid && hidep >= 0)
		#
		# The pointer driver reads the interface's report descriptor
		# (a touchscreen calls itself a mouse and reports positions),
		# so it is told which interface, and the device's vid:pid for
		# the card's quirks file.
		#
		startdriver(KDIS+"mouseusb.dis", name, hidep, hidmaxpkt, hidival,
			string hidiface :: sys->sprint("%.4ux:%.4ux", vendor, product) ::
			string hidproto :: nil);
	#
	# A disk, on any controller. It was xHCI's alone until it had run on
	# a DWC OTG board (#679: no new Pi 3 behaviour on emulator evidence):
	# on a Zero 2 W, a disk on its OTG socket read back whole (16 MB,
	# the same MD5 as the image) and its FAT mounted.
	#
	else if(isdisk)
		startdriver(KDIS+"diskusb.dis", name, -1, 0, 0, nil);

	#
	# Hand it to a class driver, which is a program. The bus walk's
	# job ends at "there is a device of this class at this endpoint";
	# what to say to it is not the kernel's business.
	#
	#
	# Hand over on class OR on identity.
	#
	# CDC devices announce themselves by class. The LAN78xx does not:
	# the 3B+'s onboard Ethernet enumerates as 0424:7800 with class
	# 255, vendor-specific, because its control interface is a set of
	# vendor register reads and writes rather than anything the CDC
	# spec describes. Dispatching on class alone finds every USB
	# Ethernet device except the one soldered to this board.
	#
	# The id check is deliberately narrow -- Microchip's vendor id,
	# which covers the LAN78xx family etherusb knows -- rather than
	# "start the driver for anything vendor-specific", which would
	# spawn a driver per unknown device and call that discovery.
	#
	#
	# A serial port: a CDC-ACM control interface that is not part of a
	# network adapter (the Jetson's gadget is serial AND Ethernet, and
	# stays etherusb's), or a vendor interface on an FTDI or CP210x.
	# usbserial serves it as /dev/eiaU<n>, on any controller: it was
	# xHCI's alone (as disks were, #679) until it had run on a DWC OTG
	# board, the Zero 2 W's socket.
	#
	serial := (isacm && !isether) ||
		(isvendorif && (vendor == Vftdi || vendor == Vsilabs));
	if(serial)
		startdriver(KDIS+"usbserial.dis", name, -1, 0, 0, nil);
	#
	# Ethernet by the device's class (2), or by an Ethernet interface
	# in a device that declares itself a composite (class 0 or 239,
	# "see the interfaces"): a phone or a Linux gadget offering
	# Ethernet beside a serial port went undriven while only the
	# device class was asked. Not when the device is a disk as well
	# (the Jetson's stock gadget is RNDIS, NCM, a serial port and a
	# disk): diskusb has it, and a second driver would race it for
	# the control endpoint, which is exclusive -- whichever lost
	# would get nothing. Sharing one is not done yet.
	#
	else if(class == Clcomm || isether && !isdisk || (class == Clvendor && vendor == Vmicrochip))
		startdriver(KDIS+"etherusb.dis", name, -1, 0, 0, nil);
	return (0, name);
}


#
# A shell on a TCP port.
#
# The serial line is the only way to reach this board, and it is a poor
# one: it carries the console AND every kernel message, a window system
# reading /dev/keyboard splits typed input with the shell (they are the
# same queue in devcons), and it tethers the machine to a desk. A
# network console has none of those problems -- each connection gets
# its own shell with its own file descriptors, and kernel output still
# goes to the serial console where it belongs.
#
# styxlisten would be the usual way to do this, and it is not used
# because it loads $Keyring unconditionally, which would mean linking
# the whole crypto stack into a kernel that has no other use for it
# yet. This is the same idea in thirty lines of the Sys module.
#
# OFF UNLESS THE CARD SAYS OTHERWISE, and this is the important part.
#
# It hands a shell to whoever connects. Started unconditionally and
# announced on every interface, as it was, that is an unauthenticated
# shell on whatever network the board happens to be plugged into --
# which is not a posture any default should have. It is the same
# argument the ring-fence rule in CLAUDE.md makes about the evaluation
# harness, and it applies here for the same reason.
#
# So it starts only if a file exists on the boot partition, which takes
# physical access to the card to create the first time. No file, no
# listener, nothing open: that is what a fresh build does.
#
# The file's first line, if it has one, is a token the caller must send
# before it is given a shell. Be honest about what that is worth: the
# token crosses the wire in the clear, on a kernel with no $Keyring to
# do better with -- see the modinit list in os/arm64/main.c, there is
# no crypto linked here. It stops a port scan and a curious neighbour.
# It does not stop anyone who can watch the traffic, and it is not a
# substitute for the authentication this wants once libsec is in the
# kernel.
#
#
# ONE INTERFACE, if the file says so. A later line "interface ether0"
# (any name under /net) makes the console answer only connections that
# arrive at that interface's own addresses: the port is still announced
# on every interface, but a connection whose local address belongs to
# another one -- the guest Wi-Fi, say -- is closed before the token is
# asked for. It is checked per connection against the interface's
# addresses at that moment, so it works whenever DHCP gets round to
# giving one, and the card never has to carry an IP. The documented
# posture is a wired-only console (docs/BAREMETAL.md, section 7): a
# cleartext token on a shared radio network is a token for anyone who
# is listening.
#
Netconsport: con "tcp!*!17010";
Netconsfile: con "/n/dos/netconsole";
Netconsauthlimit: con 4;
Netconsauthms: con 15000;
Netconsauthrate: con 8;
netconslots: chan of int;
netconsratewindow := 0;
netconsratecount := 0;

#
# The token, and whether the console should run at all.
#
# Returns (token, enabled). An empty token with enabled set means the
# file was there and said nothing -- the operator asked for a console
# with no check on it, which is their call to make and is announced
# loudly rather than quietly honoured.
#
netconstoken(): (string, int, string)
{
	(f, ok) := slurp(Netconsfile);
	if(!ok)
		return ("", 0, "");
	# the token is the first line, exactly as before (empty is no token);
	# later lines may say "interface <name>"
	tok := f;
	rest := "";
	for(i := 0; i < len f; i++)
		if(f[i] == '\n' || f[i] == '\r'){
			tok = f[0:i];
			rest = f[i:];
			break;
		}
	iface := "";
	(nil, lines) := sys->tokenize(rest, "\r\n");
	for(; lines != nil; lines = tl lines){
		(nw, w) := sys->tokenize(hd lines, " \t");
		if(nw == 2 && hd w == "interface")
			iface = hd tl w;
	}
	return (tok, 1, iface);
}

#
# Does a connection's local address belong to /net/<iface>? Asked of
# the IP stack each time: the interface's addresses are whatever DHCP
# has given it by now. /net/ipifc/N/status begins "device /net/ether0
# ..." and each following line starts with one of its addresses.
#
netconsifcaddr(iface, local: string): int
{
	(nil, lw) := sys->tokenize(local, "!\n ");
	if(lw == nil)
		return 0;
	laddr := hd lw;
	fd := sys->open("/net/ipifc", Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;){
		(nd, d) := sys->dirread(fd);
		if(nd <= 0)
			break;
		for(i := 0; i < nd; i++){
			if(d[i].name[0] < '0' || d[i].name[0] > '9')
				continue;
			(st, ok) := slurp("/net/ipifc/" + d[i].name + "/status");
			if(!ok)
				continue;
			(nil, ls) := sys->tokenize(st, "\n");
			if(ls == nil)
				continue;
			(nf, f) := sys->tokenize(hd ls, " \t");
			if(nf < 2 || hd tl f != "/net/" + iface)
				continue;
			for(ls = tl ls; ls != nil; ls = tl ls){
				(na, a) := sys->tokenize(hd ls, " \t");
				if(na > 0 && hd a == laddr)
					return 1;
			}
		}
	}
	return 0;
}

#
# Read one line, bounded.
#
# A caller that opens the connection and says nothing must not hold a
# process for ever, and one that sends no newline must not be able to
# make this read without limit.
#
netconsline(fd: ref Sys->FD): string
{
	buf := array[256] of byte;
	nb := 0;
	while(nb < len buf){
		# Read only through the terminator.  A bulk read can also consume the
		# first shell command when a client sends "token\ncommand\n" in one
		# TCP segment; there is no way to put those bytes back for sh.
		n := sys->read(fd, buf[nb:nb+1], 1);
		if(n <= 0)
			break;
		nb += n;
		if(buf[nb-1] == byte '\n' || buf[nb-1] == byte '\r')
			return string buf[0:nb-1];
	}
	if(nb == 0)
		return "";
	return string buf[0:nb];
}

# Fixed-work comparison over the complete input bound.  The token still
# crosses the wire in clear; this only removes a timing oracle for online
# guesses made by a peer that cannot already observe the traffic.
netconstok(got, want: string): int
{
	diff := len got ^ len want;
	for(i := 0; i < 256; i++){
		g := w := 0;
		if(i < len got)
			g = int got[i];
		if(i < len want)
			w = int want[i];
		diff |= g ^ w;
	}
	return diff == 0;
}

netconsrateallow(): int
{
	now := sys->millisec();
	if(netconsratecount == 0 || now < netconsratewindow || now-netconsratewindow >= 1000){
		netconsratewindow = now;
		netconsratecount = 0;
	}
	if(netconsratecount >= Netconsauthrate)
		return 0;
	netconsratecount++;
	return 1;
}

netconsole()
{
	(tok, enabled, iface) := netconstoken();
	if(!enabled){
		#
		# Said once, and not as a warning: this is the default and
		# the default is correct. Somebody looking for the console
		# needs to know which file turns it on.
		#
		sys->print("init: no network console (create %s to enable)\n",
			Netconsfile);
		return;
	}
	netconslots = chan[Netconsauthlimit] of int;

	(ok, c) := sys->announce(Netconsport);
	if(ok < 0){
		sys->print("init: no network console: %r\n");
		return;
	}
	where := "every interface";
	if(iface != "")
		where = "/net/" + iface + " only";
	if(tok == "")
		sys->print("init: network console on %s (%s), NO TOKEN SET -- "
			+ "anything that can reach it gets a shell\n",
			Netconsport, where);
	else
		sys->print("init: network console on %s (%s), token required\n",
			Netconsport, where);
	if(iface == "")
		sys->print("init: network console answers on every interface; "
			+ "add \"interface ether0\" to %s to keep it to the wire\n",
			Netconsfile);
	for(;;){
		(lok, nc) := sys->listen(c);
		if(lok < 0){
			sys->print("init: network console listen: %r\n");
			return;
		}
		if(iface != "" && !netconsifcaddr(iface, slurp(nc.dir + "/local").t0)){
			# not this interface: closed before it is asked for anything
			sys->print("init: network console: refused %s (not on /net/%s)\n",
				slurp(nc.dir + "/remote").t0, iface);
			nc.cfd = nil;
			continue;
		}
		fd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if(fd == nil){
			sys->print("init: network console open: %r\n");
			continue;
		}
		remote := slurp(nc.dir + "/remote").t0;
		alt {
		netconslots <-= 1 =>
			# A connection already over the concurrency cap must not spend
			# the shared attempt budget and starve a peer when a slot opens.
			if(tok != "" && !netconsrateallow()){
				<-netconslots;
				sys->print("init: network console: token rate limit reached from %s\n", remote);
				sys->fprint(fd, "busy\n");
				fd = nil;
			}else
				spawn netshell(fd, tok, remote);
		* =>
			sys->print("init: network console: pre-token limit reached from %s\n", remote);
			sys->fprint(fd, "busy\n");
			fd = nil;
		}
	}
}

netshell(fd: ref Sys->FD, tok, remote: string)
{
	#
	# Checked before anything else, and before the namespace is
	# forked: a caller that cannot say the word gets no process
	# state of ours at all.
	#
	if(tok != ""){
		cancel := chan[1] of int;
		spawn netconswatch(cancel, sys->pctl(0, nil), remote);
		sys->fprint(fd, "token: ");
		line := netconsline(fd);
		cancel <-= 1;
		if(!netconstok(line, tok)){
			sys->fprint(fd, "no\n");
			return;
		}
	} else
		<-netconslots;

	#
	# A private set of file descriptors and a private namespace, so
	# one session cannot disturb another or the console shell. NEWFD
	# keeps only this connection; the dups then make it stdin, stdout
	# and stderr, which is all a shell needs.
	#
	sys->pctl(Sys->NEWFD | Sys->FORKNS, fd.fd :: nil);
	sys->dup(fd.fd, 0);
	sys->dup(fd.fd, 1);
	sys->dup(fd.fd, 2);

	#
	# The connection server and DNS, which the boot's shell starts
	# (lib/sh/profile's ndb/cs) and which post themselves in #s, bound
	# in /net as that shell has them. The session's namespace is a copy
	# of init's, made before them: without /net/cs a dial of a name
	# (getauthinfo's net!signer!inflogin) went to /net/net/clone, and
	# enrolment from the console failed. Neither is there yet early in
	# a boot: then the session is as it was.
	#
	sys->bind("#scs", "/net", Sys->MBEFORE);
	sys->bind("#sdns", "/net", Sys->MBEFORE);

	sh := load Command "/dis/sh.dis";
	if(sh == nil){
		sys->fprint(fd, "cannot load /dis/sh.dis: %r\n");
		return;
	}
	sh->init(nil, "sh" :: nil);
}

netconstimer(c: chan of int)
{
	# Do not keep the connection alive merely because its watchdog sleeps.
	sys->pctl(Sys->NEWFD, nil);
	sys->sleep(Netconsauthms);
	c <-= 1;
}

netconswatch(cancel: chan of int, pid: int, remote: string)
{
	# Drop the inherited connection before waiting.  The blocked netshell
	# owns it; killing that process closes it and wakes the peer.
	sys->pctl(Sys->NEWFD, nil);
	tmo := chan[1] of int;
	spawn netconstimer(tmo);
	alt {
	<-cancel =>
		<-netconslots;
	<-tmo =>
		<-netconslots;
		sys->print("init: network console: token timeout from %s\n", remote);
		killproc(pid);
	}
}

#
# Load a class driver and let it run in its own process.
#
# A command in Inferno is a Dis module -- there is no exec(2) -- so
# starting one means loading it and calling init(). It is spawned
# rather than called so that a driver which blocks waiting for its
# device does not stop the rest of the bus walk.
#
#
# Name the partitions on the SD card, and serve the FAT one.
#
# The kernel offers named byte ranges and knows nothing about partition
# tables; reading the master boot record is policy, so it happens here.
# Whoever reads it decides what the ranges are called, and dossrv --
# an ordinary Limbo program with no special privilege -- turns the FAT
# one into a namespace.
#
#
# Mount an in-memory filesystem on /tmp.
#
Firmwaredir: con "/n/dos/firmware";
Wififile: con "/n/dos/wifi";
Btfile: con "/n/dos/bt";
Btkeys: con "/n/dos/btkeys";
Btfactotum: con "/tmp/factotum";
Camerafile: con "/n/dos/camera";

radiosetup()
{
	#
	# The radio's ctl verbs go to a conversation, not to a file named
	# ctl: netif serves addr, clone, stats and ifstats at the top of
	# an interface and puts ctl inside each numbered conversation, so
	# opening clone is how a writer gets one. The first version wrote
	# to "#l1/ether1/ctl", which does not exist; under emulation the
	# attach refused before the walk got that far and the mistake did
	# not show until a board had a radio that answered.
	#
	fd := sys->open("#l1/ether1/clone", Sys->OWRITE);
	if(fd == nil){
		sys->print("init: radio: %r\n");
		return;
	}
	base := radiofirmware();
	if(base == nil)
		return;
	f := Firmwaredir + "/" + base;
	cmd := "firmware " + f + ".bin " + f + ".txt";
	if(sys->stat(f + ".clm_blob").t0 >= 0)
		cmd += " " + f + ".clm_blob";
	if(sys->fprint(fd, "%s", cmd) < 0)
		sys->print("init: radio: firmware %s: %r\n", base);
	else
		sys->print("init: radio: firmware %s loaded\n", base);
}

#
# Which firmware the radio takes, by the chip the driver found
# ("chip: 0xa9a6 rev 2" in ifstats); the base of the file names on the
# card, nil if the chip is none this knows. The regulatory table
# (.clm_blob) goes with it when the card has one.
#
#	0x4345 rev 6	CYW43455: the 3B+, 3A+ and Pi 4
#	43430 rev 2	CYW43436: a Zero 2 W
#	43430 rev 1	CYW43436s (a Zero 2 W) or CYW43438 (a 3B, a Zero W):
#			the same id. Linux tells them apart by the board;
#			here the card does, as it does the Bluetooth patch:
#			a Zero 2 W card has the 43436s's files and no 43430's.
#
radiofirmware(): string
{
	(st, nil) := slurp("#l1/ether1/ifstats");
	(nil, ws) := sys->tokenize(st, " \t\n");
	for(; ws != nil && tl ws != nil; ws = tl ws){
		if(hd ws != "chip:")
			continue;
		chip := hd tl ws;
		rev := "";
		if(tl tl ws != nil && tl tl tl ws != nil && hd tl tl ws == "rev")
			rev = hd tl tl tl ws;
		case chip {
		"0x4345" =>
			return "brcmfmac43455-sdio";
		"0xa9a6" =>
			if(rev == "2")
				return "brcmfmac43436-sdio";
			if(rev == "1"){
				if(sys->stat(Firmwaredir + "/brcmfmac43436s-sdio.bin").t0 >= 0)
					return "brcmfmac43436s-sdio";
				return "brcmfmac43430-sdio";
			}
		}
		sys->print("init: radio: chip %s rev %s: no firmware known for it\n", chip, rev);
		return nil;
	}
	sys->print("init: radio: ifstats names no chip\n");
	return nil;
}

#
# Join a wireless network before anyone has logged in.
#
# The key has to come from somewhere the machine can read by itself,
# and on a board with no secure store that means a plain file on the
# card, protected by whoever can hold the card and by nothing else.
# That is what Plan 9 does -- factotum -S takes the machine's key from
# NVRAM at boot, and on a PC readnvram's last resorts are a partition
# called nvram and a file called plan9.nvr in the FAT boot partition --
# and what Inferno's own keyfs(4) does with -n, whose manual says
# plainly that "obviously that file should be well-protected from
# ordinary observers". We say it too, in those words, in the README.
#
# The file is DATA and is never executed: "name value" a line, unknown
# names ignored, and the whole feature off unless the file exists, so a
# board nobody has configured behaves exactly as it did before.
#
#	essid    My Network
#	password the passphrase, rest of line
#
# The supplicant takes its passphrase only from factotum, which is
# right and is not weakened here: this hands factotum the key the way a
# person would, in a namespace of its own so the desktop's factotum is
# untouched.
#
wifisetup()
{
	(txt, found) := slurp(Wififile);
	if(!found)
		return;			# not configured; nothing to say
	(essid, pass) := wifikey(txt);
	if(essid == nil){
		sys->print("init: wifi: %s names no essid\n", Wififile);
		return;
	}
	if(pass == nil){
		sys->print("init: wifi: %s has no password for %s\n", Wififile, essid);
		return;
	}
	spawn wifijoin(essid, pass);
	pass = nil;
}

#
# Bluetooth. /n/dos/bt holds the ctl lines for /net/bt, one per line,
# written in order once bt9p is up -- typically
#
#	firmware /n/dos/firmware/BCM4345C0.hcd
#	up
#	bdaddr b8:27:eb:ca:4c:8e
#	name infernode
#	class 0x000104
#	pairable on
#	discoverable on
#	baud 3000000
#
# so what the board does with its radio is the card's decision and
# nothing is assumed here: no file, no Bluetooth. Link keys live in
# /n/dos/btkeys in factotum's own syntax, loaded by bt9p itself.
#
# In THIS namespace, not a forked one, unlike the WiFi join: /net/bt
# is for every session, and the network console forks from here.
# factotum is the machine's (factotumsetup), reached through its global
# srv entry under /tmp as bt9p was given it.
#
#
# The mount is made HERE, before the shell, in milliseconds: bt9p's
# init returns once its tree is on /net, and the shell that starts
# next -- and forks its namespace as it does -- inherits it, as do the
# network console and the desktop that fork from the shell. What takes
# time, the firmware and the radio, happens afterwards in a thread the
# shell does not wait for. (Spawning the whole thing put /net/bt in a
# namespace the shell had already copied from, and only later network
# console sessions could see it.)
#
btsetup()
{
	(txt, found) := slurp(Btfile);
	if(!found)
		return;
	btradiopm();
	# the radio's own device where the board has one (#H, #1330), its
	# UART as a serial port where it has not yet
	transport := "/dev/eia0";
	if(sys->bind("#H", "/dev", Sys->MAFTER) >= 0 && sys->stat("/dev/hci0/data").t0 == 0)
		transport = "/dev/hci0/data";
	else if(sys->bind("#t", "/dev", Sys->MAFTER) < 0){
		sys->print("init: bt: no radio (#H) and no serial ports (#t): %r\n");
		return;
	}
	# the srv entry binds whether or not factotum has posted to it yet;
	# bt9p reads the keys at its first up, and btjoin asks the
	# machine's factotum (factotumsetup) for that
	sys->create(Btfactotum, Sys->OREAD, Sys->DMDIR|8r700);
	sys->bind("#sfactotum", Btfactotum, Sys->MREPL);
	bt := load Command "/dis/bt9p.dis";
	if(bt == nil){
		sys->print("init: bt: cannot load /dis/bt9p.dis: %r\n");
		return;
	}
	{
		bt->init(nil, "bt9p" :: "-t" :: transport :: "-k" :: Btkeys :: "-f" :: Btfactotum :: nil);
	} exception e {
	"fail:*" =>
		sys->print("init: bt: bt9p: %s\n", e[5:]);
		return;
	}
	spawn btjoin(txt);
}

#
# A board using Bluetooth has its Wi-Fi's power save on, if its radio
# needs it (below). The two share
# one antenna, and with power save off the Wi-Fi half never yields it:
# every LE connection failed to be established while Wi-Fi was
# associated (a Pi 5, 0 of 4; on, 4 of 4). Off is the driver's default
# for its latency, so only a board whose card configures Bluetooth pays
# it. The driver keeps the setting for the radio's bring-up, whenever
# that comes; no radio, nothing done.
#
# Its coexistence mode is 4 as well: with the firmware's own, under
# heavy Wi-Fi traffic an LE connection was made 1 time in 11; with 4,
# 6 in 7. It costs about half the Wi-Fi's receive rate while a
# Bluetooth link is up (31 Mbit/s to 16 on a Pi 5), nothing while none
# is (#1401).
#
# Both are the CYW43455's alone (the 3B+, Pi 4 and Pi 5), where LE
# needs them. The Zero 2 W's CYW43436 makes its LE connections with the
# firmware's own settings, and each of these costs it its Wi-Fi under
# load (2026-12-12): with power save 2 it lost its association 8 times
# in two hours (17 failed reassociations, TCP stalled up to three
# minutes); with coexistence mode 4, while Bluetooth scanned, TCP fell
# to 2-3.6 Mbit/s with gaps up to 84 s (mode 1: 5.5-7.5, none). So there
# the firmware's are left alone.
#
btradiopm()
{
	if(radiochip() != "0x4345")
		return;
	fd := sys->open("#l1/ether1/clone", Sys->OWRITE);
	if(fd != nil){
		sys->fprint(fd, "pm 2");
		sys->fprint(fd, "btcmode 4");
	}
}

# the radio's chip id as ifstats gives it ("0x4345", "0xa9a6"), or nil
radiochip(): string
{
	(st, nil) := slurp("#l1/ether1/ifstats");
	(nil, ws) := sys->tokenize(st, " \t\n");
	for(; ws != nil && tl ws != nil; ws = tl ws)
		if(hd ws == "chip:")
			return hd tl ws;
	return nil;
}

btjoin(txt: string)
{
	if(sys->stat(Btfactotum + "/ctl").t0 < 0){
		sys->print("init: bt: no factotum at %s: %r\n", Btfactotum);
		return;
	}
	fd := sys->open("/net/bt/ctl", Sys->OWRITE);
	if(fd == nil){
		sys->print("init: bt: /net/bt/ctl: %r\n");
		return;
	}
	ownaddr := 0;
	for(i := 0; i < len txt;){
		j := i;
		while(j < len txt && txt[j] != '\n')
			j++;
		line := txt[i:j];
		i = j + 1;
		if(line == nil || line[0] == '#')
			continue;
		if(len line > 7 && line[0:7] == "bdaddr ")
			ownaddr = 1;
		if(sys->fprint(fd, "%s", line) < 0)
			sys->print("init: bt: %s: %r\n", line);
	}
	#
	# A 3B+'s controller has no address of its own: after the patch it
	# reports the patch's default, the same on every board, so two of
	# them would be one device to everything they pair with. Unless the
	# bt file named one, btboardaddr gives it the board's, as Raspberry
	# Pi OS does; a 4B's controller has its own and is left alone.
	#
	if(!ownaddr){
		ba := load Command "/dis/btboardaddr.dis";
		if(ba == nil)
			sys->print("init: bt: cannot load /dis/btboardaddr.dis: %r\n");
		else{
			{
				ba->init(nil, "btboardaddr" :: nil);
			} exception e {
			"fail:*" =>
				sys->print("init: bt: btboardaddr: %s; add a bdaddr line to %s\n", e[5:], Btfile);
			}
		}
	}
	(a, got) := slurp("/net/bt/addr");
	if(got)
		sys->print("init: bt: %s", a);
}

#
# The camera. /n/dos/camera holds ctl lines for camsrv(4), one per
# line, written in order once it is mounted -- for a camera mounted on
# its side, say,
#
#	rotate 90
#
# How the camera sits is a fact about this installation, so it is the
# card's to say, as the radio's settings are; the same kernel and the
# same camsrv serve any mounting. No file, nothing started here, and
# wm/camera starts camsrv for itself as on any other machine. No
# receiver (#V: a board other than the Pi 4 or 5), the file is not read.
#
# In THIS namespace, as /net/bt is, so the console shell, the network
# console and the desktop all inherit /mnt/video/0; the mount point
# appears on reference, mntsetup() having put mntgen after /mnt.
# camsrv costs nothing idle: the sensor is powered only while
# something reads a frame. The lines are DATA, ctl verbs that camsrv
# checks; nothing in the file is run.
#
camerasetup()
{
	if(sys->stat("#V").t0 < 0)
		return;
	(txt, found) := slurp(Camerafile);
	if(!found)
		return;
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		sys->print("init: camera: pipe: %r\n");
		return;
	}
	spawn camserve(p[1]);
	p[1] = nil;
	if(sys->mount(p[0], nil, "/mnt/video", Sys->MREPL, "") < 0){
		sys->print("init: camera: mount on /mnt/video: %r\n");
		return;
	}
	p[0] = nil;
	fd := sys->open("/mnt/video/0/ctl", Sys->OWRITE);
	if(fd == nil){
		sys->print("init: camera: /mnt/video/0/ctl: %r\n");
		return;
	}
	for(i := 0; i < len txt;){
		j := i;
		while(j < len txt && txt[j] != '\n')
			j++;
		line := txt[i:j];
		i = j + 1;
		if(line == nil || line[0] == '#')
			continue;
		if(sys->fprint(fd, "%s", line) < 0)
			sys->print("init: camera: %s: %r\n", line);
	}
	(f, got) := slurp("/mnt/video/0/fmt");
	if(got)
		sys->print("init: camera: /mnt/video %s", f);
}

# camsrv serves 9P on its standard input
camserve(fd: ref Sys->FD)
{
	# the pipe's other end stays with the mount alone
	sys->pctl(Sys->NEWFD, fd.fd :: 1 :: 2 :: nil);
	if(sys->dup(fd.fd, 0) < 0){
		sys->print("init: camera: dup: %r\n");
		return;
	}
	fd = nil;
	cam := load Command "/dis/camsrv.dis";
	if(cam == nil){
		sys->print("init: camera: cannot load /dis/camsrv.dis: %r\n");
		return;
	}
	{
		cam->init(nil, "camsrv" :: nil);
	} exception e {
	"fail:*" =>
		sys->print("init: camera: camsrv: %s\n", e[5:]);
	}
}

#
# One "name value" line at a time; the value is the rest of the line,
# because a network name and a passphrase may both contain spaces.
#
wifikey(txt: string): (string, string)
{
	essid, pass: string;

	for(i := 0; i < len txt;){
		j := i;
		while(j < len txt && txt[j] != '\n')
			j++;
		line := txt[i:j];
		i = j + 1;
		k := 0;
		while(k < len line && line[k] != ' ' && line[k] != '\t')
			k++;
		name := line[0:k];
		while(k < len line && (line[k] == ' ' || line[k] == '\t'))
			k++;
		val := line[k:];
		case name {
		"essid" =>	essid = val;
		"password" =>	pass = val;
		}
	}
	return (essid, pass);
}

wifijoin(essid, pass: string)
{
	#
	# A namespace of its own, for the radio's interface and the
	# supplicant.  The key goes in the machine's factotum
	# (factotumsetup), which ip/wpa asks at /mnt/factotum.
	#
	sys->pctl(Sys->FORKNS, nil);
	fd := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
	if(fd == nil){
		sys->print("init: wifi: no factotum: %r\n");
		return;
	}
	if(sys->fprint(fd, "key proto=wpapsk role=client essid=%q !password=%q", essid, pass) < 0){
		sys->print("init: wifi: factotum refused the key: %r\n");
		return;
	}
	fd = nil;
	pass = nil;
	# bound on /net before the namespace was forked; once is enough
	if(sys->stat(Wifidev + "/clone").t0 < 0 && sys->bind("#l1", "/net", Sys->MAFTER) < 0){
		sys->print("init: wifi: no radio: %r\n");
		return;
	}
	wpa := load Command "/dis/ip/wpa.dis";
	if(wpa == nil){
		sys->print("init: wifi: cannot load ip/wpa: %r\n");
		return;
	}
	#
	# Twice, because the first association after a boot fails on this
	# board about as often as it succeeds and the second does not.
	# That is a defect in its own right, recorded as such; retrying is
	# what makes the boot work while it stands.
	#
	#
	# 90 seconds, not 25. The supplicant now re-joins on its own after
	# a failed or lost association (ip/wpa: clear the latched essid,
	# write the element, write the name), and measured on the board
	# that takes about 40 seconds from "link lost" to "group key
	# installed". A 25-second budget killed it mid-handshake on every
	# boot whose first association flaked -- and a supplicant killed
	# mid-join leaves the radio in a state the next one could not join
	# from either, so all three tries failed where the old passive
	# loop's kill-and-restart had succeeded. The budget has to cover
	# one in-loop recovery, with margin.
	#
	pids := chan of int;
	pid := 0;
	for(try := 0; try < 3; try++){
		spawn wparun(wpa, essid, pids);
		pid = <-pids;
		for(w := 0; w < 90; w++){
			sys->sleep(1000);
			if(stooddown(essid))
				return;
			if(keyed())
				break;
		}
		if(keyed())
			break;
		#
		# Stop it before trying again. Two supplicants on one radio
		# take turns re-associating over each other and neither
		# finishes a handshake; the board showed that plainly, and a
		# retry that left the first one running reproduced it.
		#
		if(try < 2){
			killproc(pid);
			sys->sleep(2000);
		}
	}
	#
	# Not joined after three tries: the network is not here (yet).
	# This gave up for good, so a board that booted away from its
	# network, or before the router was up, never had Wi-Fi until it
	# was rebooted. The last supplicant is left running instead -- it
	# keeps re-joining by itself, at a widening interval -- and the
	# address is asked for whenever it gets there.
	#
	#
	# And if that one exits (it does when a join is refused outright,
	# or the network is not there), another is started: waiting on
	# keyed() alone waited for good on a supplicant that had gone,
	# and a Pi 5 whose three had each exited, and a Pi 4 whose card
	# named a network that had gone, had no Wi-Fi until rebooted.
	#
	if(!keyed()){
		sys->print("init: wifi: %s did not authenticate yet; still trying (see %s)\n", essid, Wpalog);
		gone := 0;
		while(!keyed()){
			sys->sleep(10*1000);
			if(stooddown(essid))
				return;
			if(!running(pid) && ++gone >= 3){
				spawn wparun(wpa, essid, pids);
				pid = <-pids;
				gone = 0;
			}
		}
	}
	sys->print("init: wifi: authenticated to %s\n", essid);
	sys->sleep(1000);
	ifcno := wifiaddr();
	if(ifcno != nil)
		wifiwatch(ifcno, essid);
}

#
# A re-join after a lost link is a new four-way handshake, and the
# supplicant writes "pairwise transmit key installed" once in each. It
# is counted, and said, and nothing else is done: the address and the
# routes are left as they are.
#
# This counted "group key" lines, and dropped the address and started
# a new DHCP client at each one. But a router sends new group keys to a
# station that never left -- a routine rekey -- and every one of those
# was taken for a re-join: the address went, every connection on Wi-Fi
# broke, and removing the address took the default route with it, which
# is ether0's, on the same subnet, so nothing off the subnet was reached
# again until a reboot. A Pi 5 under a soak did it from the first rekey.
# The lease needs nothing from here: ip/dhcp -m runs for as long as it
# does, and renews it, or finds another, by itself.
#
wifiwatch(ifcno, essid: string)
{
	seen := keycount();
	rx := rxcount();
	quiet := 0;		# ms since the radio last delivered a frame
	deaf := Deaf;		# how long that may last before joining again
	sincejoin := Deaf;	# ms since this watcher last asked for a join
	for(;;){
		sys->sleep(Livepoll);
		sincejoin += Livepoll;
		if(stooddown(essid))
			return;

		#
		# A radio can be associated and hear nothing. An access point
		# that restarts forgets its stations; the station learns it
		# only when it next transmits and is turned away, and this
		# board, with its wired interface on the same subnet, sends
		# its replies out the wire: 31 frames on the radio in a day.
		# So the firmware kept the access point's beacons, reported
		# nothing, and the board was deaf on Wi-Fi from 10:20 until a
		# join was asked for by hand at 21:30 (2026-10-11). The
		# network is quiet at times, so silence alone proves
		# nothing: after Probeafter of it the gateway is asked for
		# its address, out of the radio, and a live link answers.
		# After deaf of silence the network is joined again, as the
		# supplicant itself does after "link lost"; the handshake
		# that follows is counted below as a re-join, and the
		# address is asked for again. A join that does not help
		# makes the next wait twice as long, so a network that is
		# simply gone is not joined every minute.
		#
		#
		# Only a radio that says it is associated. One that says it is
		# not has reported its loss, and the supplicant is already
		# joining: this watch joining as well raced it (the kernel's
		# "double sleep", before ether4330 took one join at a time)
		# and, once the network was back, made a second join and a
		# second address request (2026-10-14, the 5 GHz radio
		# switched off at the router for five minutes).
		#
		r := rxcount();
		if(wifistatus() != "associated"){
			rx = r;
			quiet = 0;
		}else if(r != rx){
			rx = r;
			quiet = 0;
			if(sincejoin > Deaf)
				deaf = Deaf;	# heard, and not just the handshake a join brings
		}else if(r >= 0){
			quiet += Livepoll;
			if(quiet >= deaf){
				sys->print("init: wifi: nothing heard on %s for %d s; joining %s again\n",
					Wifidev, quiet/1000, essid);
				rejoin(essid);
				quiet = 0;
				sincejoin = 0;
				if(deaf < Deafmax)
					deaf *= 2;
			}else if(quiet >= Probeafter)
				arpprobe(ifcno);
		}

		n := keycount();
		if(n <= seen){
			seen = n;	# a supplicant restarted with a new log
			continue;
		}
		seen = n;
		sys->print("init: wifi: re-joined; the address and its lease are left to ip/dhcp\n");
	}
}

Wifidev: con "/net/ether1";
Livepoll: con 10*1000;
Probeafter: con 30*1000;
Deaf: con 60*1000;
Deafmax: con 16*60*1000;

# the driver's "status:" line in ifstats: associated, connecting, ...
wifistatus(): string
{
	(st, nil) := slurp(Wifidev + "/ifstats");
	(nil, lines) := sys->tokenize(st, "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf == 2 && hd f == "status:")
			return hd tl f;
	}
	return nil;
}

#
# Whether another join has the radio: its essid is set and is not the
# one the card names. Settings' Join and wifi(1) take the radio by
# leaving and joining their own network; the boot's join then stands
# down. It went on restarting its supplicant for the card's network,
# and re-joined it whenever the link went quiet, so a network chosen
# after boot lost the radio to one that, often, was not even in range.
#
taken(essid: string): int
{
	(st, nil) := slurp(Wifidev + "/ifstats");
	(nil, lines) := sys->tokenize(st, "\n");
	for(; lines != nil; lines = tl lines){
		l := hd lines;
		if(len l > 7 && l[0:7] == "essid: "){
			e := l[7:];
			return e != "" && e != essid;
		}
	}
	return 0;
}

stooddown(essid: string): int
{
	if(!taken(essid))
		return 0;
	sys->print("init: wifi: another join has the radio; leaving %s to it\n", essid);
	return 1;
}

# frames the radio has delivered: "in: n" in its stats; -1 if unreadable
rxcount(): int
{
	(st, nil) := slurp(Wifidev + "/stats");
	(nil, lines) := sys->tokenize(st, "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf == 2 && hd f == "in:")
			return int hd tl f;
	}
	return -1;
}

# what the supplicant writes after "link lost": the firmware joins again
rejoin(essid: string)
{
	fd := sys->open(Wifidev + "/clone", Sys->ORDWR);
	if(fd == nil || sys->fprint(fd, "essid %s", essid) < 0)
		sys->print("init: wifi: essid %s: %r\n", essid);
}

#
# "Who has the gateway?", broadcast out of the radio itself rather than
# wherever the routes would send it, from the radio's own address. Its
# answer is a frame the radio delivers, which is all that is wanted.
#
arpprobe(ifcno: string)
{
	me := ip4(ifcaddr(ifcno));	# nil for "none"
	gw := defaultgw();
	mac := wifimac();
	if(me == nil || gw == nil || mac == nil)
		return;
	fd := sys->open(Wifidev + "/clone", Sys->ORDWR);
	if(fd == nil)
		return;
	b := array[16] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0 || sys->fprint(fd, "connect %d", 16r0806) < 0)
		return;
	(nil, conv) := sys->tokenize(string b[0:n], " \t\n");
	if(conv == nil)
		return;
	data := sys->open(Wifidev + "/" + hd conv + "/data", Sys->OWRITE);
	if(data == nil)
		return;
	f := array[14+28] of { * => byte 0 };
	for(i := 0; i < 6; i++){
		f[i] = byte 16rff;		# to everyone
		f[6+i] = mac[i];
		f[22+i] = mac[i];		# sender hardware address
	}
	f[12] = byte 16r08; f[13] = byte 16r06;	# ARP
	f[15] = byte 1;				# Ethernet
	f[16] = byte 16r08;			# IPv4
	f[18] = byte 6; f[19] = byte 4;
	f[21] = byte 1;				# a request
	f[28:] = me;				# sender protocol address
	f[38:] = gw;				# target protocol address
	sys->write(data, f, len f);
}

# the default route's gateway: "0.0.0.0 /96 <gateway> ..." in /net/iproute
defaultgw(): array of byte
{
	(rt, nil) := slurp("/net/iproute");
	(nil, lines) := sys->tokenize(rt, "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf >= 3 && hd f == "0.0.0.0" && hd tl f == "/96")
			return ip4(hd tl tl f);
	}
	return nil;
}

wifimac(): array of byte
{
	(a, nil) := slurp(Wifidev + "/addr");
	if(len a < 12)
		return nil;
	m := array[6] of byte;
	for(i := 0; i < 6; i++){
		hi := hexval(a[2*i]);
		lo := hexval(a[2*i+1]);
		if(hi < 0 || lo < 0)
			return nil;
		m[i] = byte (hi<<4 | lo);
	}
	return m;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

ip4(s: string): array of byte
{
	(n, f) := sys->tokenize(s, ".");
	if(n != 4)
		return nil;
	b := array[4] of byte;
	for(i := 0; i < 4; i++){
		b[i] = byte int hd f;
		f = tl f;
	}
	return b;
}

keycount(): int
{
	(log, nil) := slurp(Wpalog);
	n := 0;
	for(i := 0; i + 21 <= len log; i++)
		if(log[i:i+21] == "pairwise transmit key")
			n++;
	return n;
}

Wpalog: con "/tmp/wpa.log";

#
# The supplicant, with its own file descriptors so its diagnostics can
# be caught in a file. What it says is the only honest signal that the
# network is usable: the radio reports itself associated as soon as it
# has joined, which happens again by itself after a handshake fails, so
# a boot that waited on the radio went on to ask for an address over a
# link that had no keys.
#
wparun(wpa: Command, essid: string, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	# not FORKFD: a copy would keep open what a driver has open now
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	fd := sys->create(Wpalog, Sys->OWRITE, 8r600);
	if(fd != nil)
		sys->dup(fd.fd, 2);
	wpa->init(nil, "wpa" :: "-s" :: essid :: "/net/ether1" :: nil);
}

#
# The supplicant says "group key N installed" last, after both
# pairwise keys. Nothing else it prints means the link can carry
# traffic.
#
keyed(): int
{
	(log, nil) := slurp(Wpalog);
	for(i := 0; i + 9 <= len log; i++)
		if(log[i:i+9] == "group key")
			return 1;
	return 0;
}

# whether a process is still there
running(pid: int): int
{
	(ok, nil) := sys->stat("/prog/" + string pid + "/status");
	return ok >= 0;
}

killproc(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

#
# An interface with an address: its status file lists them one per
# line after the header, each indented.
#
#
# Whether the interface has an address of its own: a line of the status
# file after the first, other than the unspecified address. The DHCP
# client adds 0.0.0.0 before it asks (the stack sends nothing from an
# interface with no address) and only replaces it when a lease comes.
# Counted as an address, it made init take the first instant of every
# DHCP exchange for success: the Wi-Fi was reported up with an empty
# /net/ndb and never asked again, so a lost offer -- a Zero 2 W on a
# phone's hotspot at -70 dBm lost one boot in two -- left the board
# with no address for good.
#
hasaddress(ifcno: string): int
{
	(st, nil) := slurp("/net/ipifc/" + ifcno + "/status");
	for(i := 0; i + 1 < len st; i++)
		if(st[i] == '\n' && st[i+1] == '\t'){
			j := i + 2;
			k := j;
			while(k < len st && st[k] != ' ' && st[k] != '\t' && st[k] != '\n')
				k++;
			a := st[j:k];
			if(a != "0.0.0.0" && a != "::")
				return 1;
		}
	return 0;
}

# an interface's first address, from its status's lines after the
# first ("\t192.168.1.153 /120 ..."), or "none"
ifcaddr(ifcno: string): string
{
	(st, nil) := slurp("/net/ipifc/" + ifcno + "/status");
	(nil, lines) := sys->tokenize(st, "\n");
	if(lines == nil)
		return "none";
	for(lines = tl lines; lines != nil; lines = tl lines){
		(n, w) := sys->tokenize(hd lines, " \t");
		if(n >= 1)
			return hd w;
	}
	return "none";
}

associated(): int
{
	(st, nil) := slurp("/net/ether1/ifstats");
	for(i := 0; i + 11 <= len st; i++)
		if(st[i:i+11] == "associated\n")
			return 1;
	return 0;
}

#
# A whole small file, and whether it was there at all -- the two are
# different questions and an empty file answers only the second.
#
#
# Boot placement in the Dis VMs (#944). /n/dos/vms, if the card has it,
# says what to start where, one program a line:
#
#	# vm  command and its arguments
#	1     svc/httpd/httpd -p 80
#	2     myserver
#
# A command is found as vm(1) finds it -- /dis/<name>.dis unless it is a
# path -- and runs with init's namespace and console. Arguments are
# words: there is no quoting here. Which programs go where, if anywhere,
# is the card's to say; with no file every program runs in VM 0, as on
# every kernel before there were VMs.
#
Vmsfile: con "/n/dos/vms";

vmsetup()
{
	(txt, found) := slurp(Vmsfile);
	if(!found)
		return;
	(nil, lines) := sys->tokenize(txt, "\n");
	for(; lines != nil; lines = tl lines){
		(nil, w) := sys->tokenize(hd lines, " \t\r");
		if(w == nil || (hd w)[0] == '#')
			continue;
		if(tl w == nil){
			sys->print("init: vms: \"%s\" names no command\n", hd lines);
			continue;
		}
		n := int hd w;
		if(string n != hd w){
			sys->print("init: vms: \"%s\": %s is not a VM number\n", hd lines, hd w);
			continue;
		}
		cmd := hd tl w;
		if(len cmd < 4 || cmd[len cmd - 4:] != ".dis")
			cmd += ".dis";
		if(cmd[0] != '/' && (len cmd < 2 || cmd[0:2] != "./"))
			cmd = "/dis/" + cmd;
		line := cmd;
		for(a := tl tl w; a != nil; a = tl a)
			line += " " + hd a;
		fd := sys->open("#X/vm/" + string n + "/run", Sys->ORDWR);
		if(fd == nil){
			sys->print("init: vms: no VM %d: %r\n", n);
			continue;
		}
		b := array of byte line;
		if(sys->write(fd, b, len b) != len b){
			sys->print("init: vms: %s in VM %d: %r\n", cmd, n);
			continue;
		}
		pid := array[16] of byte;
		r := sys->pread(fd, pid, len pid, big 0);
		p := "?";
		if(r > 0)
			p = string pid[0:r-1];
		sys->print("init: vm %d: %s, pid %s\n", n, line, p);
	}
}

slurp(name: string): (string, int)
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return ("", 0);
	s := "";
	buf := array[512] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		s += string buf[0:n];
	}
	return (s, 1);
}

#
# An address for the radio: an interface of our own bound to it, and
# the DHCP client, which adds and removes the placeholder address the
# stack needs before it will send anything.
#
wifiaddr(): string
{
	c := sys->open("/net/ipifc/clone", Sys->ORDWR);
	if(c == nil){
		sys->print("init: wifi: cannot clone an interface: %r\n");
		return nil;
	}
	nbuf := array[32] of byte;
	n := sys->read(c, nbuf, len nbuf);
	if(n <= 0){
		sys->print("init: wifi: ipifc clone gave no number\n");
		return nil;
	}
	ifcno := string nbuf[0:n];
	if(sys->fprint(c, "bind ether /net/ether1") < 0){
		sys->print("init: wifi: bind ether failed: %r\n");
		return nil;
	}
	for(try := 0; try < 2; try++){
		if(wifidhcp(ifcno))
			break;
		sys->print("init: wifi: no address yet; asking again\n");
		sys->sleep(5000);
	}
	#
	# Not given up on. This returned nil here, and nothing asked again:
	# a Pi 5 soak's radio authenticated after re-associating mid-
	# handshake, got no lease in either try, and had no address for the
	# rest of the boot -- while ip/dhcp run by hand a little later got
	# one at once. Authentication already keeps trying (above); the
	# address now does too, every 30 seconds, and the watcher starts
	# when it comes.
	#
	if(!hasaddress(ifcno)){
		sys->print("init: wifi: associated but no address yet; asking every 30 s\n");
		while(!wifidhcp(ifcno))
			sys->sleep(30*1000);
	}
	#
	# The interface's own address, from its status. This printed
	# /net/ndb, which is the last DHCP client's: on a board with
	# Ethernet too it said the wired address (a Pi 5: "ip=192.168.1.100"
	# for a radio given 192.168.1.153).
	#
	sys->print("init: wifi: address %s\n", ifcaddr(ifcno));
	return ifcno;
}

#
# The radio's DHCP client, run as ip/dhcp -m: kept running, so the lease
# is renewed, in a process group of its own, so that the next call --
# a re-join -- can stop all of it first.
#
# It used to be run in the foreground without -m, once at boot and again
# at every re-join. Without -m nothing reads the lease's channel, so the
# client's renewal process blocked on its first renewal for ever: no
# renewal, and one process left behind per run. A Pi 4 whose Wi-Fi
# re-joined every eight minutes had 93 of them after 13 hours, the whole
# of a 200 KB/hour climb in its main pool (memtags: newproc, newstack,
# newprog, newfgrp).
#
dhcpgrp := 0;

wifidhcp(ifcno: string): int
{
	if(dhcpgrp > 0){
		killgrp(dhcpgrp);
		dhcpgrp = 0;
	}
	dhcp := load Command "/dis/ip/dhcp.dis";
	if(dhcp == nil){
		sys->print("init: wifi: cannot load ip/dhcp: %r\n");
		return 0;
	}
	pidc := chan of int;
	spawn dhcprun(dhcp, ifcno, pidc);
	dhcpgrp = <-pidc;
	# One round of the client's asking is 2+4+8+16 s (dhcpclient's
	# Timeout0 and Ntries): wait it out rather than kill it in its last.
	for(i := 0; i < 70 && !hasaddress(ifcno); i++)
		sys->sleep(500);
	return hasaddress(ifcno);
}

dhcprun(dhcp: Command, ifcno: string, pidc: chan of int)
{
	pidc <-= sys->pctl(Sys->NEWPGRP, nil);
	{
		dhcp->init(nil, "dhcp" :: "-m" :: "/net/ipifc/" + ifcno :: nil);
	} exception {
	* =>
		;	# no lease: dhcp says why; wifidhcp sees no address
	}
}

killgrp(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

tmpsetup()
{
	mfs := load Command "/dis/memfs.dis";
	if(mfs == nil){
		sys->print("init: cannot load memfs: %r\n");
		return;
	}
	{
		mfs->init(nil, "memfs" :: "-m" :: "8388608" :: "/tmp" :: nil);
		sys->print("init: 8MB of memory mounted on /tmp\n");
	} exception e {
	"*" =>
		sys->print("init: memfs on /tmp failed: %s\n", e);
	}
}

#
# A press of the power button, where a board has one, is a clean halt:
# #P says whether it is down, and what it means is decided here. kfs and
# dossrv write through, and kfs marks itself clean when idle, so there is
# nothing to tell them.
#
buttonwatch()
{
	fd := sys->open("#P/button", Sys->OREAD);
	if(fd == nil)
		return;
	buf := array[8] of byte;
	held := 0;
	for(;;){
		sys->sleep(100);
		if(sys->pread(fd, buf, len buf, big 0) < 1)
			return;
		if(buf[0] != byte '1'){
			held = 0;
			continue;
		}
		if(++held < 2)
			continue;
		sys->print("init: power button: halting\n");
		ctl := sys->open("/dev/sysctl", Sys->OWRITE);
		if(ctl != nil)
			sys->fprint(ctl, "halt");
		return;
	}
}

#
# Mount points on demand, under /mnt.
#
# The root is the kernel's own, read only, and its /mnt holds the few
# mount points compiled into it (/mnt/ui, /mnt/wm, ...). A program that
# serves a tree of its own opens its mount point first -- matrix at
# /mnt/matrix, as any 9P server here may -- and on the hosted emulator
# that is a directory on the host. Here the open failed, the mount that
# followed failed with "'/mnt/matrix' does not exist", and matrix was
# gone before it drew anything, its complaint on the serial console.
#
# Inferno's answer to this is mntgen(4): a directory in which a name
# appears when it is first referenced and stays while it is in use.
# The hosted profile mounts it after /n ("mount -ac {mntgen} /n") for
# exactly this purpose; here it goes after /mnt, in the shared
# namespace the desktop inherits. What the kernel compiled in stays
# in front; a new name is generated behind it and is a mount point
# the moment it is walked to. Nothing of /tmp shows through /mnt,
# which a bind of the memory filesystem over it would have done.
factotumsetup()
{
	if(sys->stat("/mnt/factotum/ctl").t0 >= 0)
		return;
	# from the card: a machine running only the built-in root has
	# none, and says nothing about it (as the login profile's
	# secstored says nothing)
	fact := load Command "/dis/auth/factotum.dis";
	if(fact == nil)
		return;
	{
		fact->init(nil, "factotum" :: nil);
	} exception e {
	"*" =>
		sys->print("init: factotum: %s\n", e);
	}
	if(sys->stat("/mnt/factotum/ctl").t0 < 0)
		sys->print("init: no factotum at /mnt/factotum: %r\n");
}

mntsetup()
{
	mg := load Command "/dis/mntgen.dis";
	if(mg == nil){
		sys->print("init: cannot load mntgen: %r\n");
		return;
	}
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0){
		sys->print("init: mntgen: no pipe: %r\n");
		return;
	}
	spawn mntgenproc(mg, fds[0]);
	fds[0] = nil;
	if(sys->mount(fds[1], nil, "/mnt", Sys->MAFTER|Sys->MCREATE, nil) < 0)
		sys->print("init: cannot mount mntgen on /mnt: %r\n");
}

#
# Run in this process and so in the name space everything inherits, as
# the login profile runs it: system() returns when the script has.
# Alone: nothing else of the machine runs yet, so this takes no lock.  The
# login shell takes it, and is the one that installs releases; held here,
# by a shell that has gone on to nothing, it was held for ever.
#
distsetup()
{
	if(sys->stat("/usr/inferno/dist/on").t0 < 0 || sys->stat("/lib/sh/distboot").t0 < 0)
		return;
	sh := load Sh Sh->PATH;
	if(sh == nil){
		sys->print("init: dist: cannot load sh: %r\n");
		return;
	}
	sys->print("init: dist: this machine's copy of the current release\n");
	if((e := sh->system(nil, "load std; run /lib/sh/distboot start alone")) != nil)
		sys->print("init: dist: %s\n", e);
}

# mntgen serves 9P on its standard input; give it the pipe as that
# and nothing else but a standard error to complain on.
mntgenproc(mg: Command, fd: ref Sys->FD)
{
	sys->pctl(Sys->NEWFD, fd.fd :: 2 :: nil);
	sys->dup(fd.fd, 0);
	mg->init(nil, "mntgen" :: nil);
}

sdsetup()
{
	fd := sys->open("/dev/sdcard", Sys->OREAD);

	#
	# A board that booted from a drive and has no card, or was told
	# to on the command line, has this on the drive's first partition.
	# Only a drive's partition table names it, so elsewhere it is not
	# there.
	#
	if((fd == nil || bootword("nvmeroot")) && sys->stat("/dev/nvme0p1").t0 >= 0){
		dosmount("nvme0p1");
		return;
	}
	if(fd == nil)
		return;			# no card, which is not an error

	sec := array[512] of byte;
	if(sys->pread(fd, sec, len sec, big 0) != len sec){
		sys->print("init: cannot read the card\n");
		return;
	}
	if(int sec[510] != 16r55 || int sec[511] != 16rAA){
		sys->print("init: card has no partition table\n");
		return;
	}

	ctl := sys->open("/dev/sdctl", Sys->OWRITE);
	if(ctl == nil){
		sys->print("init: cannot open /dev/sdctl: %r\n");
		return;
	}

	dos := "";
	for(i := 0; i < 4; i++){
		p := 446 + i*16;
		ptype := int sec[p+4];	# 'type' is a Limbo keyword
		if(ptype == 0)
			continue;
		# 32 bits each, unsigned: as ints, a start or a size of 2^31
		# sectors or more (a terabyte) was written to sdctl negative
		start := big sec[p+8] | (big sec[p+9] << 8) |
			(big sec[p+10] << 16) | (big sec[p+11] << 24);
		nsec := big sec[p+12] | (big sec[p+13] << 8) |
			(big sec[p+14] << 16) | (big sec[p+15] << 24);

		name := sys->sprint("sd%d", i);
		if(sys->fprint(ctl, "part %s %bd %bd", name, start, nsec) < 0){
			sys->print("init: cannot name partition %d: %r\n", i);
			continue;
		}
		sys->print("init: /dev/%s: type %#2.2x, %bd sectors\n",
			name, ptype, nsec);

		#
		# The FAT types, and only the first one found.
		#
		# 0x0B and 0x0C are FAT32, 0x06 and 0x0E FAT16, 0x04 small
		# FAT16, 0x01 FAT12. The Pi's boot partition is 0x0C.
		#
		if(dos == "" && (ptype == 16r01 || ptype == 16r04 ||
		    ptype == 16r06 || ptype == 16r0B || ptype == 16r0C ||
		    ptype == 16r0E))
			dos = name;
	}

	if(dos == "")
		return;
	dosmount(dos);
}

# Whether the command line has this word.
bootword(w: string): int
{
	fd := sys->open("/dev/bootargs", Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 0;
	(nil, l) := sys->tokenize(string buf[0:n], " \t\r\n");
	for(; l != nil; l = tl l)
		if(hd l == w)
			return 1;
	return 0;
}

# The value of name=value on the boot command line, or nil.
bootvalue(name: string): string
{
	fd := sys->open("/dev/bootargs", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	(nil, l) := sys->tokenize(string buf[0:n], " \t\r\n");
	for(; l != nil; l = tl l){
		w := hd l;
		if(len w > len name && w[0:len name+1] == name + "=")
			return w[len name+1:];
	}
	return nil;
}

dosmount(dos: string)
{
	srv := load Command "/dis/dossrv.dis";
	if(srv == nil){
		sys->print("init: cannot load dossrv: %r\n");
		return;
	}
	#
	# Called, NOT spawned, and that is the whole difference between
	# this working and not.
	#
	# dossrv mounts the filesystem in the process that calls it and
	# returns once the mount is done; the server itself carries on in
	# a process it spawned. sh, meanwhile, forks its namespace the
	# moment it starts -- so a mount that lands after that is made in
	# a namespace the shell does not share, and /n/dos stays the empty
	# directory it was in the image. Spawning this raced the shell and
	# lost.
	#
	{
		srv->init(nil, "dossrv" :: "-f" :: "/dev/" + dos ::
			"-m" :: "/n/dos" :: nil);
		sys->print("init: /dev/%s mounted on /n/dos\n", dos);
	} exception {
	* =>
		sys->print("init: dossrv could not serve /dev/%s\n", dos);
		return;
	}

	rootpolicy();
}

#
# Which userspace to run, decided by DATA ON THE CARD -- never by the
# build. The kernel's compiled-in root is a recovery floor, not a
# system; the real /dis and /lib come from wherever /n/dos/rootpath
# says, in the order it says it:
#
#	local			the card's own dis/ and lib/ trees
#	net tcp!host!port	a styx server, mounted without auth
#	gefs part		a gefs(4) disk, #S/part (nvme0p3) or a path
#
# One line per source, applied top to bottom, every one a union bind
# AFTER the kernel root -- so the 47 recovery commands always resolve,
# and everything they lack falls through to the card or the network.
# The first source with a usr/ has /usr: "gefs nvme0p3" then "local"
# is a machine living on its disk with the card's trees behind it, and
# the card's usr/ must not replace the disk's.
# No file, or no matching trees, means the machine simply runs its
# built-in root, which is exactly what it did before this existed.
#
# This is the same choice upstream native Inferno hard-wired the other
# way: its bootinit.b mounts /n/remote and takes the whole system from
# a server, because 1996's native target was a diskless network
# computer. The mechanism is theirs; making the policy a card file is
# ours. A thin client writes "net ...", an autonomous node writes
# "local", a bench machine writes "local" and binds a development
# server over it by hand.
#
#
# The restart test of SP 800-90B (3.1.4; docs/ENTROPY-ASSESSMENT.md):
# the first bytes the hardware generator gives after each of a thousand
# boots. It runs only when the command line says rngassess (the kernel
# gives #c/hwrandomboot on no other boot) and says how many boots are
# wanted: the word rngrestart=N on the command line (cmdline.txt, edited
# with the card out), or a file /n/dos/rngrestart holding N. The word is
# the way to start it: a file written at the shell and followed at once
# by "echo reboot > /dev/sysctl" was not on the card after the reset
# (under QEMU; five seconds later it was), and the loop never began. Each boot
# appends its Firstbytes (4096) to /n/dos/rngboot.bin and resets the
# machine until the file holds that many; then it says so and boots on.
# Each boot also adds a line to /n/dos/rngboot.log, the board's own
# record of how it was running (#P/throttled, #P/cputemp: under-voltage
# and throttling now and since boot), so that a sample taken on a bad
# supply is known from the evidence and not from whoever was watching:
#
#	boot 17 throttled=0x00000 ok cputemp=51.2
#
# Anything that goes wrong stops the loop rather than resetting again:
# a loop that cannot write would reset for ever. To stop it by hand,
# take rngassess off cmdline.txt (or rngrestart=N, or remove
# /n/dos/rngrestart).
#
Rngrestartfile: con "/n/dos/rngrestart";
Rngbootfile: con "/n/dos/rngboot.bin";
Rnglogfile: con "/n/dos/rngboot.log";
Rngfirst: con 4096;

rngrestart()
{
	want := 0;
	from := bootvalue("rngrestart");
	if(from != nil){
		want = int from;
		from = "rngrestart=" + from + " on the command line";
	}else{
		fd := sys->open(Rngrestartfile, Sys->OREAD);
		if(fd == nil)
			return;
		buf := array[32] of byte;
		n := sys->read(fd, buf, len buf);
		if(n > 0)
			want = int string buf[0:n];
		from = Rngrestartfile;
	}
	if(want <= 0){
		sys->print("init: rngrestart: %s is not a number of boots; not collecting\n", from);
		return;
	}
	n: int;
	in := sys->open("/dev/hwrandomboot", Sys->OREAD);
	if(in == nil){
		sys->print("init: rngrestart: /dev/hwrandomboot: %r; not collecting\n");
		return;
	}
	b := array[Rngfirst] of byte;
	for(got := 0; got < Rngfirst; got += n){
		n = sys->read(in, b[got:], Rngfirst - got);
		if(n <= 0){
			sys->print("init: rngrestart: /dev/hwrandomboot: %r; not collecting\n");
			return;
		}
	}
	(ok, d) := sys->stat(Rngbootfile);
	if(ok >= 0 && d.length >= big want * big Rngfirst){
		sys->print("init: rngrestart: %s already holds %bd boots; done (take rngassess off the command line)\n",
			Rngbootfile, d.length / big Rngfirst);
		return;
	}
	out: ref Sys->FD;
	if(ok < 0)
		out = sys->create(Rngbootfile, Sys->OWRITE, 8r644);
	else{
		if(d.length % big Rngfirst != big 0){
			sys->print("init: rngrestart: %s is %bd bytes, not whole boots; not collecting\n", Rngbootfile, d.length);
			return;
		}
		out = sys->open(Rngbootfile, Sys->OWRITE);
	}
	if(out == nil){
		sys->print("init: rngrestart: %s: %r; not collecting\n", Rngbootfile);
		return;
	}
	off := big 0;
	if(ok >= 0)
		off = d.length;
	if(sys->pwrite(out, b, Rngfirst, off) != Rngfirst){
		sys->print("init: rngrestart: %s: %r; not collecting\n", Rngbootfile);
		return;
	}
	out = nil;	# its clunk is dossrv's sync
	(ok, d) = sys->stat(Rngbootfile);
	if(ok < 0 || d.length != off + big Rngfirst){
		sys->print("init: rngrestart: %s did not grow by one boot; stopped\n", Rngbootfile);
		return;
	}
	boots := int (d.length / big Rngfirst);
	if(rnglog(sys->sprint("boot %d %s\n", boots, boardhealth())) < 0){
		sys->print("init: rngrestart: %s: %r; stopped\n", Rnglogfile);
		return;
	}
	if(boots >= want){
		sys->print("init: rngrestart: %d boots collected in %s; done (take rngassess off the command line)\n",
			boots, Rngbootfile);
		return;
	}
	sys->print("init: rngrestart: boot %d of %d kept; resetting\n", boots, want);
	ctl := sys->open("#c/sysctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "reboot") < 0)
		sys->print("init: rngrestart: reboot: %r; stopped\n");
}

# One line appended to the restart collection's log.
rnglog(line: string): int
{
	fd := sys->open(Rnglogfile, Sys->OWRITE);
	if(fd == nil)
		fd = sys->create(Rnglogfile, Sys->OWRITE, 8r644);
	if(fd == nil)
		return -1;
	sys->seek(fd, big 0, Sys->SEEKEND);
	b := array of byte line;
	if(sys->write(fd, b, len b) != len b)
		return -1;
	return 0;
}

# The firmware's word on power and heat (#P, os/bcm/devarch.c), as
# "throttled=0x00000 ok cputemp=51.2"; "none" for a file a board does
# not have.
boardhealth(): string
{
	t := readline("#P/throttled");
	if(t == nil)
		t = "none";
	c := readline("#P/cputemp");
	if(c == nil)
		c = "none";
	return "throttled=" + t + " cputemp=" + c;
}

readline(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[0:n];
	while(s != nil && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	return s;
}

#
# Strict linking. A file /n/dos/strictlink (its contents are not read)
# makes the kernel refuse to link a module that has no type digests
# (dis(6)), as emu -L does: a module from before the compiler wrote
# them, or one not made by the compiler, is then not checked by its
# 32-bit signatures, which do not tell two types apart, but refused.
# Everything on a card built from this tree has them. One way, for the
# whole machine (os/port/devcons.c). No file, no change.
#
Strictlinkfile: con "/n/dos/strictlink";

strictlinksetup()
{
	if(sys->stat(Strictlinkfile).t0 < 0)
		return;
	fd := sys->open("#c/strictlink", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "1") < 0){
		sys->print("init: strictlink: the kernel refused strict linking: %r\n");
		return;
	}
	sys->print("init: strictlink: modules without type digests are refused\n");
}

rootpolicy()
{
	spec := "local";
	fd := sys->open("/n/dos/rootpath", Sys->OREAD);
	if(fd != nil){
		buf := array[256] of byte;
		n := sys->read(fd, buf, len buf);
		fd = nil;
		if(n > 0)
			spec = string buf[0:n];
	}

	(nil, lines) := sys->tokenize(spec, "\r\n");
	for(; lines != nil; lines = tl lines){
		(nil, toks) := sys->tokenize(hd lines, " \t");
		if(toks == nil)
			continue;
		case hd toks {
		"local" =>
			rootbind("/n/dos");
		"net" =>
			if(tl toks == nil){
				sys->print("init: rootpath: net needs an address\n");
				continue;
			}
			addr := hd tl toks;
			(dok, conn) := sys->dial(addr, nil);
			if(dok < 0){
				sys->print("init: rootpath: dial %s: %r\n", addr);
				continue;
			}
			if(sys->mount(conn.dfd, nil, "/n/remote", Sys->MREPL, "") < 0){
				sys->print("init: rootpath: mount %s: %r\n", addr);
				continue;
			}
			sys->print("init: root server %s on /n/remote\n", addr);
			rootbind("/n/remote");
		"gefs" =>
			if(tl toks == nil){
				sys->print("init: rootpath: gefs needs a partition\n");
				continue;
			}
			if(gefsroot(hd tl toks))
				rootbind("/n/gefs");
		* =>
			sys->print("init: rootpath: unknown source %s\n", hd toks);
		}
	}
}

#
# A gefs(4) disk as a root source. The server is the kernel's own copy
# (/dis/disk/gefs.dis, in the recovery root as dossrv is: the root's
# file server is part of what boots, and it must match the disk it
# reads whatever state the card is in). It is CALLED, as dossrv is; it
# mounts itself and returns, its server left running. Where, as 9front
# has them: the file system on /n/gefs, its adm tree (users, ctl,
# status) on /n/gefs.adm, every snapshot on /n/dump. A disk that will
# not load says why and the next rootpath line is tried.
#
gefsroot(part: string): int
{
	dev := part;
	if(dev[0] != '#' && dev[0] != '/')
		dev = "#S/" + dev;
	if(!isvolume(dev))
		return gefsrun(dev, nil);
	#
	# An encrypted volume (diskcrypt(4)), which gefs opens itself.
	# Nothing that keeps a key is up yet -- factotum and its secstore
	# are on the disk being opened -- so it is opened by a password's
	# slot, asked for here, at the console, three times at most. A
	# volume with no such slot is said by gefs. Not opened, the
	# machine runs from what else rootpath names: its recovery root
	# and the card.
	#
	sys->print("init: gefs %s is an encrypted volume\n", dev);
	for(try := 0; try < 3; try++){
		pw := askpass("password for " + dev + ": ");
		if(pw == nil){
			sys->print("init: rootpath: no password given; %s stays locked\n", dev);
			return 0;
		}
		sys->print("init: opening %s ...\n", dev);
		if(gefsrun(dev, pw))
			return 1;
	}
	sys->print("init: rootpath: %s stays locked\n", dev);
	return 0;
}

isvolume(dev: string): int
{
	fd := sys->open(dev, Sys->OREAD);
	if(fd == nil)
		return 0;
	magic := array[12] of byte;
	return sys->pread(fd, magic, len magic, big 0) == len magic && string magic == "diskcrypt 1 ";
}

# A line typed at the console with its echo off; nil if there is no
# console to ask at, or nothing was typed.
askpass(prompt: string): string
{
	cons := sys->open("/dev/cons", Sys->OREAD);
	ctl := sys->open("/dev/consctl", Sys->OWRITE);
	if(cons == nil || ctl == nil || sys->fprint(ctl, "rawon") < 0){
		sys->print("init: no console to ask for a password at: %r\n");
		return nil;
	}
	sys->print("%s", prompt);
	line := array[256] of byte;
	n := 0;
	b := array[1] of byte;
    Read:
	while(sys->read(cons, b, 1) == 1){
		case int b[0] {
		'\n' or '\r' =>
			break Read;
		16r08 or 16r7f =>
			# a rune back: its last byte and the bytes continuing it
			while(n > 0 && (int line[--n] & 16rC0) == 16r80)
				;
		16r15 =>
			n = 0;
		* =>
			if(n < len line)
				line[n++] = b[0];
		}
	}
	sys->fprint(ctl, "rawoff");
	sys->print("\n");
	s := string line[0:n];
	for(i := 0; i < len line; i++)
		line[i] = byte 0;
	return s;
}

# gefs on dev, at /n/gefs; pw, if there is one, the password of the
# volume dev is, which gefs reads from its standard input (-P).
gefsrun(dev, pw: string): int
{
	gefs := load Command "/dis/disk/gefs.dis";
	if(gefs == nil){
		sys->print("init: rootpath: cannot load /dis/disk/gefs.dis: %r\n");
		return 0;
	}
	args := "-M" :: "main:/n/gefs" :: "-M" :: "adm:/n/gefs.adm" :: "-M" :: "dump:/n/dump" :: dev :: nil;
	done := chan of string;
	if(pw != nil){
		p := array[2] of ref Sys->FD;
		if(sys->pipe(p) < 0){
			sys->print("init: rootpath: pipe: %r\n");
			return 0;
		}
		b := array of byte (pw + "\n");
		sys->write(p[1], b, len b);
		for(i := 0; i < len b; i++)
			b[i] = byte 0;
		p[1] = nil;
		spawn gefsproc(gefs, "disk/gefs" :: "-P" :: args, p[0], done);
		p[0] = nil;
	}else
		spawn gefsproc(gefs, "disk/gefs" :: args, nil, done);
	if((e := <-done) != nil){
		sys->print("init: rootpath: gefs %s: %s\n", dev, e);
		return 0;
	}
	(ok, d) := sys->stat("/n/gefs");
	if(ok < 0 || d.dtype != 'M'){
		sys->print("init: rootpath: gefs %s did not mount\n", dev);
		return 0;
	}
	sys->print("init: gefs %s on /n/gefs\n", dev);
	return 1;
}

# In file descriptors of its own (the name space is still everyone's),
# so that a password's pipe can be its standard input: the console's and
# the pipe alone, not a copy of the table the drivers share, as gefs runs
# for as long as the machine does and would keep open what one of them
# has open now.
gefsproc(gefs: Command, argv: list of string, in: ref Sys->FD, done: chan of string)
{
	if(in != nil){
		sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: in.fd :: nil);
		sys->dup(in.fd, 0);
		in = nil;
	}
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	{
		gefs->init(nil, argv);
	} exception e {
	"*" =>
		done <-= e;
		exit;
	}
	done <-= nil;
}

#
# A root source's trees as the session has them: read-only.
#
# A file server knows the user of a mount, not of each program that
# comes to use it: boot mounts the source once, as the owner, and a
# program that has since become none (a confined agent writes that to
# /dev/user) reaches the files through that mount, as the owner still.
# A card's FAT has no owners to check in any case. So what a server
# cannot tell apart, another refuses: /dis, /lib and the rest are bound
# not from the source (/n/dos) but from the same tree through a
# read-only export of it (/n/dos.ro; export(2), EXPREADONLY), where
# every create, write, remove and wstat, and an open to write or
# truncate, is answered with an error, whoever asks.
#
# The source keeps its own name. Its usr/ is /usr; on the card the
# files that say what the machine does (rootpath, wifi, bt, ...) are
# written there, and whoever updates the system writes /n/dos/dis and
# /n/dos/lib. The session sees the change, as both names are the one
# server's files.
#
# Once, for everyone: made before the shell and everything it starts,
# which inherit the binds. A source that cannot be lent this way is
# not used for the system's trees at all.
#
lend(base: string): string
{
	ro := base + ".ro";
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		sys->print("init: the trees of %s are not used: pipe: %r\n", base);
		return nil;
	}
	if(sys->export(p[0], base, Sys->EXPASYNC|Sys->EXPREADONLY) < 0){
		sys->print("init: the trees of %s are not used: export: %r\n", base);
		return nil;
	}
	p[0] = nil;
	if(sys->mount(p[1], nil, ro, Sys->MREPL, nil) < 0){
		sys->print("init: the trees of %s are not used: mount %s: %r\n", base, ro);
		return nil;
	}
	sys->print("init: %s lent read-only on %s\n", base, ro);
	return ro;
}

usrbound := 0;

#
# Union a root candidate's dis/ and lib/ over the system's, if it has
# them. Checked first, because a bind of a directory that is not there
# succeeds and then fails at every walk through it, which reads as a
# corrupt filesystem rather than a missing tree.
#
# The system's trees come from the source lent read-only (lend), and
# /usr from the source itself. One that cannot be lent gives neither.
#
rootbind(usr: string)
{
	base := lend(usr);
	if(base == nil)
		return;
	if(rootunion(base + "/dis", "/dis"))
		sys->print("init: /dis grown from %s/dis\n", base);
	if(rootunion(base + "/lib", "/lib"))
		sys->print("init: /lib grown from %s/lib\n", base);
	#
	# The source's fonts go before the kernel's. The kernel root has one
	# font, the login profile's, cut down to its Latin-1 line so that a
	# board with no source can still show a shell; it has the whole
	# font's name, and first in the union it was the one every program
	# opened: no bullet in a password, no dash, no script but Latin.
	# One bind does it: each directory is the source's from here.
	#
	if(sys->stat(base + "/fonts").t0 >= 0 &&
	   sys->bind(base + "/fonts", "/fonts", Sys->MBEFORE) >= 0)
		sys->print("init: /fonts grown from %s/fonts\n", base);
	#
	# Artwork, and it belongs here rather than in the kernel, beside
	# the fonts: a card read rather than kernel bytes every serial
	# load carries.
	#
	# Without this /icons is empty on the board: icon(2) finds no
	# /icons/ui/*.svg, so wm/dir, wm/deb and the rest show blank
	# buttons and no icons, Tk's cursors (/icons/tk) are missing, and
	# coffee opens /icons/coffee0.bit, gets nil, and prints "failed to
	# allocate image", which reads like memory trouble and is not.
	#
	if(rootunion(base + "/icons", "/icons"))
		sys->print("init: /icons grown from %s/icons\n", base);
	#
	# Acme's and Xenith's own commands (win, adiff, Mail, Agent, ...):
	# each binds /acme/dis or /xenith/dis before /dis at start, as on
	# the hosted emulator. Without these, win was "not found" in both.
	#
	if(rootunion(base + "/acme", "/acme"))
		sys->print("init: /acme grown from %s/acme\n", base);
	if(rootunion(base + "/xenith", "/xenith"))
		sys->print("init: /xenith grown from %s/xenith\n", base);

	#
	# /usr is not a union and not read-only: it is the machine's
	# writable home ground -- secstore accounts, keyrings, user state
	# all live under it, and what the session keeps of its own over
	# /lib (lib/sh/profile). MREPL because the kernel root's /usr is
	# an empty mount point with nothing to preserve; MCREATE because
	# the entire purpose is that things get created here.
	#
	(ok, nil) := sys->stat(usr + "/usr");
	if(ok >= 0 && !usrbound){
		if(sys->bind(usr + "/usr", "/usr", Sys->MREPL|Sys->MCREATE) < 0)
			sys->print("init: bind %s/usr: %r\n", usr);
		else{
			sys->print("init: /usr from %s/usr (writable)\n", usr);
			usrbound = 1;
		}
	}
}

#
# Union src over dst -- and then union each shared SUBDIRECTORY too.
#
# A union binds one level: after "bind -a card/dis /dis", the name
# /dis/lib still resolves to the FIRST lib in the union, the kernel
# root's, and the card's dis/lib behind it might as well not exist.
# Every directory both trees carry (lib, sh, wm...) needs its own
# union or the kernel's copy silently hides the card's -- which
# presented as /dis/lib/auth "not existing" on a card that plainly
# held it. Directories only the card has need nothing: the top-level
# union already reaches them.
#
rootunion(src, dst: string): int
{
	(ok, nil) := sys->stat(src);
	if(ok < 0)
		return 0;

	# Which subdirectories BOTH trees carry -- decided BEFORE the
	# bind, because afterwards the union itself answers every stat
	# and a card-only directory would get pointlessly unioned with
	# itself, listing its entries twice.
	shared: list of string;
	fd := sys->open(src, Sys->OREAD);
	if(fd != nil){
		for(;;){
			(n, dirs) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++){
				d := dirs[i];
				if((d.mode & Sys->DMDIR) == 0)
					continue;
				(dok, nil) := sys->stat(dst + "/" + d.name);
				if(dok >= 0)
					shared = d.name :: shared;
			}
		}
		fd = nil;
	}

	if(sys->bind(src, dst, Sys->MAFTER) < 0){
		sys->print("init: bind %s: %r\n", src);
		return 0;
	}
	for(; shared != nil; shared = tl shared)
		rootunion(src + "/" + hd shared, dst + "/" + hd shared);
	return 1;
}

#
# Class drivers are started AFTER the bus walk, not during it.
#
# A driver begins talking to its device the moment it starts, and on
# this controller that traffic is not innocent: the DWC has eight
# channels and one periodic schedule shared by every device on the
# bus, and a low-speed device behind a hub reaches it through split
# transactions that have to be issued in the right microframe. Bulk
# transfers from a high-speed device -- which is what etherusb starts
# doing immediately, and at line rate -- take channels and shift that
# schedule.
#
# The symptom was a mouse whose device descriptor read cleanly and
# whose configuration descriptor then came back as 0x55 repeating
# three times running, while the log showed etherusb's LAN78xx bring-up
# interleaved line for line with the walk that was failing. The same
# mouse enumerates perfectly on a boot where the ordering happens to
# differ, which is the signature of a timing collision rather than a
# bad device.
#
# So collect them and start them at the end. This is also what Plan 9's
# usbd does -- it enumerates the bus, then execs a driver per device --
# and for the same reason.
#
# Deferral only applies WHILE a walk is running. A device plugged in
# later is a walk of one device with nothing to collide with, so its
# driver starts straight away; queueing it would mean it never started
# at all, since nothing drains the queue outside a walk.
#
walking := 0;
pending: list of (string, string, int, int, int, list of string);

#
# Does this HID interface's report descriptor describe a keyboard? The
# Hid library is loaded only when there is such an interface to ask
# about, which on most machines is never.
#
iskeyboard(d: ref Sys->FD, iface: int, indent: string): int
{
	hid := load Hid Hid->PATH;
	if(hid == nil)
		return 0;
	hid->init();
	buf := array[1024] of byte;
	n := ctlreq(d, Rd2h|Riface, Rgetdesc, Dreport << 8, iface, len buf, buf);
	if(n <= 0)
		return 0;
	if(hid->keyboard(buf[0:n]) == nil)
		return 0;
	sys->print("init: %s  if %d declares no boot protocol; its report descriptor is a keyboard's\n", indent, iface);
	return 1;
}

startdriver(path, name: string, ep, maxpkt, ival: int, extra: list of string)
{
	if(walking){
		pending = (path, name, ep, maxpkt, ival, extra) :: pending;
		return;
	}
	runstart(path, name, ep, maxpkt, ival, extra);
}

runstart(path, name: string, ep, maxpkt, ival: int, extra: list of string)
{
	drv := load Command path;
	if(drv == nil){
		sys->print("init: cannot load %s: %r\n", path);
		return;
	}
	argv := path :: name :: nil;
	if(ep >= 0)	# endpoint, packet size, interval, then what else the driver was given
		argv = path :: name :: string ep :: string maxpkt :: string ival :: extra;
	spawn drv->init(nil, argv);
}

#
# Start what the walk found, in the order it was found.
#
# pending is built by prepending, so it is reversed here. The order is
# not cosmetic: the first device found is the one closest to the root
# hub, and bringing the bus up outward from there is the order the
# devices themselves were enumerated in.
#
startpending()
{
	walking = 0;
	l: list of (string, string, int, int, int, list of string);
	for(p := pending; p != nil; p = tl p)
		l = hd p :: l;
	pending = nil;
	for(; l != nil; l = tl l){
		(path, name, ep, maxpkt, ival, extra) := hd l;
		runstart(path, name, ep, maxpkt, ival, extra);
	}
}

#
# Read the configuration descriptor and report what the device offers.
#
# A device descriptor says what the device IS; the configuration
# descriptor says what it can DO -- which interfaces it has, and which
# endpoints each one needs. That is what a class driver has to read
# before it can open anything, because endpoint numbers are the
# device's choice, not a convention.
#
# It arrives as a run of variable-length descriptors packed end to end,
# each "length, type, ...", so it is walked rather than indexed.
#
#
# Read the configuration descriptor for its bConfigurationValue and
# select it. Returns -1 if the device cannot be configured, in which
# case nothing class-specific will work and there is no point going on.
#
configure(name: string, d: ref Sys->FD, indent: string): int
{
	hdr := array[9] of byte;
	rep := array[4] of byte;

	#
	# Read it, and CHECK IT, and retry if it is nonsense.
	#
	# A control transfer that comes back wrong does not report an
	# error -- it hands over whatever the buffer held, and on this
	# board a failed low-speed split fills it with 0x55, alternating
	# bits, a bus sampled at the wrong rate. Accepting that meant
	# SET_CONFIGURATION with a value of 85, which the device rejects
	# or ignores, so no endpoint ever worked and the keyboard driver
	# was never started -- with nothing in the log but a plausible
	# looking "configured (value 85)".
	#
	# A configuration descriptor names its own length and type, so it
	# can say whether it is one. The device descriptor is already
	# validated this way for the same reason; this is the other half.
	#
	cfgval := 0;
	for(try := 0; try < 3; try++){
		n := ctlreq(d, Rd2h, Rgetdesc, Dconf << 8, 0, len hdr, hdr);
		if(n < len hdr){
			sys->print("init: %s%s config descriptor failed (%d): %r\n",
				indent, name, n);
			continue;
		}
		if(int hdr[0] != 9 || int hdr[1] != Dconf){
			sys->print("init: %s%s bad config descriptor (len %d type %d), retrying\n",
				indent, name, int hdr[0], int hdr[1]);
			continue;
		}
		# byte 5 is bConfigurationValue; 0 would mean "unconfigured"
		cfgval = int hdr[5];
		break;
	}
	if(cfgval == 0){
		sys->print("init: %s%s offers no configuration to select\n",
			indent, name);
		return -1;
	}

	if(ctlreq(d, Rh2d, Rsetconfig, cfgval, 0, 0, rep) < 0){
		sys->print("init: %s%s set configuration %d failed: %r\n",
			indent, name, cfgval);
		return -1;
	}
	sys->print("init: %s%s configured (value %d)\n", indent, name, cfgval);
	return 0;
}

dumpconfig(d: ref Sys->FD, indent: string)
{
	#
	# Read it until it looks like a configuration descriptor.
	#
	# Control transfers to a low-speed device behind a translator come
	# back as 0x55 -- alternating bits -- often enough that a single
	# attempt is a coin toss, and the failure does NOT arrive as an
	# error: the length field reads 21845, which is 0x5555, and the
	# type reads 85. This device descriptor and this device's own
	# nine-byte config header both succeeded moments earlier, so it is
	# a transfer that fails sometimes and not a device that cannot be
	# read.
	#
	# It is worth retrying rather than reporting, because what is lost
	# is not a diagnostic: the interface class lives in here, and the
	# class is how a device is matched to a driver. A keyboard whose
	# configuration cannot be read is a keyboard with no driver, which
	# is the whole of "the keys do nothing".
	#
	total := 0;
	hdr := array[9] of byte;
	cfg: array of byte;
	for(try := 0; try < Enumattempts; try++){
		n := ctlreq(d, Rd2h, Rgetdesc, Dconf << 8, 0, len hdr, hdr);
		if(n < len hdr){
			sys->print("init: %sconfig descriptor header failed (%d)\n",
				indent, n);
			continue;
		}
		if(int hdr[0] != 9 || int hdr[1] != Dconf){
			sys->print("init: %sconfig header is not one (len %d type %d)\n",
				indent, int hdr[0], int hdr[1]);
			continue;
		}
		total = int hdr[2] | (int hdr[3] << 8);
		if(total < len hdr || total > 512){
			sys->print("init: %sconfig descriptor length %d unreasonable\n",
				indent, total);
			total = 0;
			continue;
		}

		cfg = array[total] of byte;
		n = ctlreq(d, Rd2h, Rgetdesc, Dconf << 8, 0, total, cfg);
		if(n < total){
			sys->print("init: %sconfig descriptor short (%d of %d)\n",
				indent, n, total);
			total = 0;
			continue;
		}
		#
		# The full read repeats the header, so it can be checked
		# against itself: a second transfer that returned garbage
		# disagrees with the first about what this descriptor is.
		#
		if(int cfg[0] != 9 || int cfg[1] != Dconf){
			sys->print("init: %sconfig body is not one (len %d type %d)\n",
				indent, int cfg[0], int cfg[1]);
			total = 0;
			continue;
		}
		break;
	}
	if(total == 0){
		sys->print("init: %sconfiguration unreadable; no driver can be matched\n",
			indent);
		return;
	}

	sys->print("init: %sconfig: %d interface(s), %d bytes, value %d\n",
		indent, int cfg[4], total, int cfg[5]);

	for(i := 0; i + 2 <= total; ){
		dlen := int cfg[i];
		dtype := int cfg[i+1];
		if(dlen < 2)
			break;

		case dtype {
		4 =>	# interface
			if(i + 9 <= total){
				sys->print("init: %s  if %d alt %d: class %d.%d.%d, %d endpoint(s)\n",
					indent, int cfg[i+2], int cfg[i+3],
					int cfg[i+5], int cfg[i+6], int cfg[i+7],
					int cfg[i+4]);
				#
				# HID lives on the INTERFACE, not the device:
				# a keyboard's device class is 0 and its
				# interface class is 3.1.1. Dispatching on
				# the device class alone therefore never sees
				# an input device at all.
				#
				#
				# The first HID interface, whatever its
				# protocol: a touchscreen or tablet often
				# declares none (0), not boot mouse (2).
				#
				if(int cfg[i+5] == Clhid && !ishid){
					ishid = 1;
					hidproto = int cfg[i+7];
					hidiface = int cfg[i+2];
					hidsub = int cfg[i+6];
				}
				if(int cfg[i+5] == Clstorage && int cfg[i+6] == Sscsi && int cfg[i+7] == Pbulkonly)
					isdisk = 1;
				#
				# The communications class is two things: a
				# serial port (abstract control model) and
				# Ethernet (RNDIS, which is the same subclass
				# with a vendor protocol, ECM and NCM). They
				# are told apart here, on the interface.
				#
				(ic, is, ip) := (int cfg[i+5], int cfg[i+6], int cfg[i+7]);
				if(ic == Clcomm && is == Sacm && ip != Prndis)
					isacm = 1;
				if((ic == Clcomm && (is == Sacm && ip == Prndis || is == Secm || is == Sncm))
				|| (ic == Clwireless && is == 1 && ip == 3))
					isether = 1;
				if(ic == Clvendor)
					isvendorif = 1;
			}
		5 =>	# endpoint
			if(i + 7 <= total){
				addr := int cfg[i+2];
				attr := int cfg[i+3];
				mx := int cfg[i+4] | (int cfg[i+5] << 8);
				dir := "out";
				if(addr & 16r80)
					dir = "in";
				sys->print("init: %s    ep%d %s %s maxpkt %d\n",
					indent, addr & 16rF, dir,
					eptype(attr & 3), mx);
				#
				# Keep the first interrupt-IN endpoint that
				# follows a HID interface. Endpoint
				# descriptors belong to the interface they
				# come after, so this is that interface's,
				# and the first is the one a boot-protocol
				# device reports on.
				#
				if(ishid && hidep < 0
				&& (addr & 16r80) && (attr & 3) == 3){
					hidep = addr & 16rF;
					hidmaxpkt = mx;
					hidival = int cfg[i+6];
				}
			}
		* =>
			;
		}
		i += dlen;
	}
}

eptype(t: int): string
{
	case t {
	0 =>	return "control";
	1 =>	return "iso";
	2 =>	return "bulk";
	3 =>	return "interrupt";
	}
	return "?";
}

#
# Reset a port and enumerate whatever is on it.
#
# Split out of the boot walk so the hub watcher can call exactly the
# same code when something is plugged in later. A device that arrives
# after boot has to go through precisely what a device present at boot
# goes through -- if the two paths differ, one of them is the one that
# never gets exercised.
#
portsetup(d: ref Sys->FD, name: string, port: int, indent: string): string
{
	#
	# Reset, and try again if the port does not enable.
	#
	# The root port needed exactly this and for the same reason: a
	# device that fluffs its reset handshake usually manages on a
	# second attempt, and giving up after one leaves it invisible.
	#
	# Issue the reset, then WAIT for the hub to finish it. An earlier
	# version slept a flat 50ms and re-issued the reset if the port
	# was not enabled, which made things worse: re-issuing
	# SET_FEATURE(PORT_RESET) RESTARTS the reset, so a port needing
	# longer than 50ms was interrupted and restarted three times and
	# never converged -- reporting 0x0311 (present, powered, low
	# speed, reset still asserted) every attempt.
	#
	# A hub clears the reset bit itself when it is done and sets
	# enable, so poll for that and only re-issue if the hub has
	# finished and still not enabled the port.
	#
	status := -1;
	for(rtry := 0; rtry < 3; rtry++){
		if(portfeature(d, port, Fportreset) < 0){
			sys->print("init: %sport %d reset failed: %r\n", indent, port);
			return "";
		}
		for(w := 0; w < 25; w++){		# up to half a second
			sys->sleep(20);
			status = portstatus(d, port);
			if(status < 0)
				break;
			if(status & HPenable)
				break;
			if((status & HPreset) == 0)
				break;		# hub finished, port not enabled
		}
		if(status < 0 || (status & HPenable))
			break;
		sys->print("init: %sport %d %#4.4x not enabled after reset, retrying\n",
			indent, port, status);
	}

	sys->print("init: %sport %d %#4.4x%s\n",
		indent, port, status, statusflags(status));
	if(status < 0 || (status & HPenable) == 0)
		return "";

	#
	# Let the device recover before speaking to it.
	#
	# A port that reports itself enabled is not yet a device that will
	# answer: the spec gives one up to 10ms after reset (TRSTRCY)
	# before it has to respond, and asking inside that window gets
	# nothing back -- which arrives as a buffer still holding 0x55
	# rather than as an error, because a control transfer that returns
	# no data does not report one.
	#
	sys->sleep(Resetrecovery);

	#
	# The device's name comes back from enumerate rather than through
	# a global: this runs in every hub's watcher at once, and two hubs
	# enumerating together through one shared variable handed each
	# other's device names to the wrong port -- so an unplug on one
	# hub could detach a device on the other.
	#
	# A device that did not make it through enumeration is detached
	# HERE, on the spot. It exists in devusb from the moment newdev
	# answered, and until now nothing released it: the boot walk has
	# no watcher yet, so a device pulled out mid-enumerate at boot left
	# its ep0 allocated for good, and even under the watcher a dead
	# device sat on the port until it was unplugged. What is returned
	# is only ever a device that is alive and owned by this port.
	#
	(ok, dev) := enumerate("/usb/usb/" + name + "/ctl", d, port, speedname(status), indent);
	if(ok < 0 && dev != ""){
		detachdev(dev);
		return "";
	}
	return dev;
}



#
# Walk a real hub: read how many ports it has, power them, and
# enumerate whatever is plugged into each.
#
# Nothing here is intercepted by the kernel. Every one of these is a
# control transfer to a device on the wire, which is the difference
# between this and the root hub -- there the request code was ignored
# and only wValue mattered.
#
hubwalk(name: string, d, dctl: ref Sys->FD, indent: string)
{
	#
	# devusb refuses newdev on anything that has not been declared a
	# hub, because a hub is the only kind of device that can have
	# something behind it.
	#
	sys->fprint(dctl, "hub");

	# Not "hd": that is the list-head operator, and using it as a
	# variable makes the parser reject every later line that touches
	# it rather than the declaration itself.
	hubd := array[8] of byte;
	n := ctlreq(d, Rd2h|Rclass, Rgetdesc, Dhub << 8, 0, len hubd, hubd);
	if(n < 5){
		sys->print("init: %s hub descriptor failed (%d): %r\n", name, n);
		return;
	}

	nports := int hubd[2];

	#
	# bPwrOn2PwrGood is in units of 2ms: how long after switching a
	# port on before its power is good. Reading a port before then
	# reports it empty, which looks exactly like nothing being
	# plugged in.
	#
	pwrgood := int hubd[5] * 2;
	if(pwrgood < 10)
		pwrgood = 10;

	sys->print("init: %s%s is a hub with %d port(s), power good in %dms\n",
		indent, name, nports, pwrgood);

	#
	# An xHCI controller routes by topology and must be told how many
	# ports a hub has, and a high-speed hub's TT think time, before it
	# will address anything behind it (os/port/devusb.c, "hub"). A
	# controller that addresses by number takes the same words and does
	# nothing with them. Multiple TTs are an alternate setting this
	# walker never selects, so: one.
	#
	ttt := ((int hubd[3] | (int hubd[4] << 8)) >> 5) & 3;
	if(sys->fprint(dctl, "hub %d %d 0", nports, ttt) < 0)
		sys->print("init: %s%s: the controller would not be told it is a hub: %r\n", indent, name);

	for(port := 1; port <= nports; port++){
		if(portfeature(d, port, Fportpower) < 0){
			sys->print("init: %sport %d power failed: %r\n", indent, port);
			continue;
		}
	}
	sys->sleep(pwrgood);

	devs := array[nports+1] of { * => "" };	# port -> the device on it
	seen := array[nports+1] of { * => 0 };	# port -> was anything there when this looked
	for(port = 1; port <= nports; port++){
		#
		# Poll, rather than asking once.
		#
		# Powering a port is not the same as a device having
		# signalled attach on it: the hub reports power good after
		# pwrgood ms, but the device downstream then has to be seen
		# to connect, and that is its own timescale. Asking exactly
		# once at pwrgood reports an empty port for anything slower
		# than the hub -- which is every port on this board except
		# the one whose device was already up.
		#
		status := -1;
		for(try := 0; try < 10; try++){
			status = portstatus(d, port);
			if(status < 0 || (status & HPpresent))
				break;
			sys->sleep(50);
		}
		if(status < 0){
			sys->print("init: %sport %d status failed: %r\n", indent, port);
			continue;
		}
		#
		# Report every port, not only the ones with something on
		# them. A port that is skipped silently is indistinguishable
		# from a port that was never looked at: the 3B+'s hub walk
		# printed nothing at all for all four ports, which could
		# equally have meant an empty hub, a failed status read or a
		# loop that never ran.
		#
		sys->print("init: %sport %d %#4.4x%s\n",
			indent, port, status, statusflags(status));
		if((status & HPpresent) == 0)
			continue;

		seen[port] = 1;
		devs[port] = portsetup(d, name, port, indent);
	}

	#
	# Keep watching, so plugging something in later works.
	#
	# Without this the bus is walked exactly once and never again: a
	# keyboard connected after boot is invisible until the machine is
	# restarted, which is indistinguishable from the keyboard being
	# broken. Every hub reports port changes, so there is no reason
	# for a device to go unnoticed.
	#
	spawn hubwatch(d, name, nports, indent, devs, seen);
}

#
# Tell devusb a device has gone: every transfer to its endpoints
# fails at once with "device is detached" instead of timing out, the
# driver polling it sees that and exits, and when the last open file
# on it closes the endpoints are freed and the device number can be
# used again. Without this a replugged mouse was a new device every
# time and the old one's endpoints were held for ever.
#
detachdev(dev: string)
{
	c := sys->open("/usb/usb/" + dev + "/ctl", Sys->OWRITE);
	if(c == nil || sys->fprint(c, "detach") < 0)
		sys->print("init: detach %s: %r\n", dev);
}

#
# Watch a hub's ports and act on what changes.
#
# Polled, not driven by the hub's status-change interrupt endpoint.
# The endpoint is the tidier mechanism and this should move to it, but
# it would be the third consumer of an interrupt endpoint on a
# controller whose split-transaction handling has been the single
# largest source of bugs in this port -- whereas GET_PORT_STATUS is an
# ordinary control transfer over a path that is exercised at every
# boot. Correct and boring first.
#
# A second a poll is imperceptible to a person plugging something in
# and negligible beside what the HID drivers already ask of the bus.
#
hubwatch(d: ref Sys->FD, name: string, nports: int, indent: string, devs: array of string, was: array of int)
{
	#
	# was[] is what the WALK saw on each port, not a fresh look. A fresh
	# look loses a device plugged in while the hub was being walked: the
	# walk had passed its port, this found it already present, and
	# "present, as before" is not a change -- it was never enumerated,
	# however long it stayed. Found by hot-plugging a keyboard under
	# QEMU a few seconds into the boot; it needs no emulator to happen.
	#
	# Only where there is an xHCI (see havexhci); elsewhere, the fresh
	# look this has always taken.
	#
	if(!havexhci)
		for(i := 1; i <= nports; i++){
			st := portstatus(d, i);
			was[i] = st >= 0 && (st & HPpresent);
		}

	dead := 0;
	for(;;){
		sys->sleep(Watchival);
		nfail := 0;
		for(port := 1; port <= nports; port++){
			status := portstatus(d, port);
			if(status < 0){
				nfail++;
				continue;
			}
			now := (status & HPpresent) != 0;
			if(now == was[port]){
				#
				# Present before and present now is not "nothing
				# happened". A device that drops off the bus and
				# comes back between two looks reads present both
				# times, and the port it left has disabled itself
				# (xHCI does on any disconnect, as a USB 2.0 hub
				# does): every transfer to it after that is a
				# Transaction Error, and nothing resets the port.
				# A Pi 5 soak lost its USB Ethernet so, 80 minutes
				# in, for the rest of the boot: PORTSC 0x206e1,
				# connected, disabled, its connect change never
				# acknowledged. A port with a device set up on it
				# that is present but no longer enabled is that
				# device gone and back; it is set up again as an
				# attach would be. xHCI only, as above (#679).
				#
				if(havexhci && now && devs[port] != "" && (status & HPenable) == 0){
					sys->print("init: %s%s port %d: %s fell off the bus and came back; setting it up again\n",
						indent, name, port, devs[port]);
					detachdev(devs[port]);
					devs[port] = portsetup(d, name, port, indent);
				}
				continue;
			}
			was[port] = now;

			if(now){
				sys->print("init: %s%s port %d: device attached\n",
					indent, name, port);
				#
				# The same code the boot walk runs. A device
				# that arrives later must not take a
				# different path to one that was already
				# there.
				#
				devs[port] = portsetup(d, name, port, indent);
			}else{
				#
				# Gone. Detach it in devusb so its driver's next
				# transfer fails now rather than after a run of
				# timeouts, and so its endpoints are released
				# once the driver has closed them.
				#
				sys->print("init: %s%s port %d: device removed (%s)\n",
					indent, name, port, devs[port]);
				if(devs[port] != ""){
					detachdev(devs[port]);
					devs[port] = "";
				}
			}
		}

		#
		# The hub itself has gone: every port refused to answer, three
		# passes running. (Whoever watches the port it was on has
		# detached it, and devusb refuses a detached device everything.)
		# What was plugged into it went with it, and nobody else knows
		# those devices existed; and this process holds the hub's
		# endpoint open, which keeps the hub's device -- and on an xHCI
		# controller its slot, of which there are a finite number --
		# for as long as it runs. It used to run for ever.
		#
		if(!havexhci || nfail < nports){
			dead = 0;
			continue;
		}
		if(++dead < 3)
			continue;
		sys->print("init: %s%s has gone; so has what was on it\n", indent, name);
		for(port = 1; port <= nports; port++)
			if(devs[port] != ""){
				detachdev(devs[port]);
				devs[port] = "";
			}
		return;
	}
}

#
# Exercise the JIT across the instruction set, not across one loop.
#
# The existing benchmark runs "acc += (k*3) ^ (k>>2)" two million times.
# That is six opcodes. A miscompilation in loads and stores, calls,
# 64-bit arithmetic, floating point, arrays, strings or channels would
# pass it without a murmur -- and comp-arm64.c is the riskiest thing in
# this tree running somewhere it has never run.
#
# Each class folds its results into a checksum and prints it. The value
# itself means nothing; what means something is that the JIT and the
# interpreter produce the SAME one. The harness builds both kernels and
# compares every line, so a divergence names the class it is in rather
# than reporting that something, somewhere, is wrong.
#
# Timings are printed per class too, which is what makes "benchmarked"
# more than a single arithmetic loop.
#
jitfold(h, v: int): int
{
	return h * 31 + v;
}

#
# The measurement apparatus, per "Reliable Benchmarking with Limbo on
# Inferno" (Vita Nuova, 1999, revised 2000).
#
# Three things distinguish this from timing something once:
#
#   MICROSECONDS. sys->millisec() cannot see a workload that takes less
#   than a millisecond, and reports one that takes 1.6ms as either 1 or
#   2. $Bench gives the generic timer directly -- 52ns a step here.
#
#   REPETITION, and the MINIMUM rather than the mean. Every disturbance
#   -- an interrupt, a driver poll, a cache eviction caused by something
#   else -- makes a sample LONGER, never shorter. So the minimum of many
#   samples is the closest thing to the cost of the work itself, and the
#   spread between minimum and median says how disturbed the machine
#   was while measuring. A mean folds those together and hides both.
#
#   NO COLLECTOR. A garbage collection landing inside a sample is not
#   part of what is being measured and is indistinguishable from a real
#   outlier.
#
Nrep:	con 5;		# samples per workload

bench: Bench;

#
# Does dropping an fd close it NOW, in compiled code?
#
# Limbo has no close(): "fd = nil" closes the file by running the FD's
# destructor when the last reference goes. Under the JIT that drop is
# the MacFRP macro in comp-arm64.c, and until it was fixed the macro
# branched on stale flags and never reached rdestroy -- no compiled
# code ever ran a destructor, every dropped fd stayed open until the
# collector swept it, and etherusb had to dup #c/null over its
# endpoints to hand them to #l. This is the check that would have
# caught it, and the harness asserts on both lines with the JIT on.
#
# The observable is a pipe: hold the read end, drop the write end,
# read. EOF within Fdms means the destructor ran at the drop. Two
# drops, because they are two code paths in the compiler: assignment
# (movp) and a local going out of scope with its frame (macret and
# the frame's own destructor).
#
# Reader and timer are processes that both send into one buffered
# channel, and this receives whichever comes first. No alt, so that
# the check exercises as little of the VM as possible beyond the
# thing under test.
#
Fdms: con 2000;
Fdtimedout: con -2;

fdreader(fd: ref Sys->FD, c: chan of int)
{
	buf := array[16] of byte;
	c <-= sys->read(fd, buf, len buf);
}

fdtimer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= Fdtimedout;
}

# A pipe whose write end has gone with this frame: only the read end
# comes back, and the FD holding the other end is dropped by the
# function's return, not by an assignment.
fdreadend(): ref Sys->FD
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return nil;
	rd := p[0];
	wr := p[1];
	p = nil;
	if(wr == nil)
		return nil;
	return rd;
}

fdreport(what: string, n: int, t0: int)
{
	if(n == 0)
		sys->print("init: fd: %s closed its pipe (EOF after %d ms)\n",
			what, sys->millisec() - t0);
	else if(n == Fdtimedout)
		sys->print("init: fd: %s did NOT close its pipe within %d ms -- the FD destructor did not run\n",
			what, Fdms);
	else
		sys->print("init: fd: %s: read returned %d (%r)\n", what, n);
}

fdcheck()
{
	# By assignment.
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		sys->print("init: fd: cannot make a pipe: %r\n");
		return;
	}
	rd := p[0];
	wr := p[1];
	p = nil;
	res := chan[4] of int;
	t0 := sys->millisec();
	spawn fdreader(rd, res);
	wr = nil;
	spawn fdtimer(res, Fdms);
	fdreport("dropped fd", <-res, t0);

	# By return.
	rd = fdreadend();
	if(rd == nil){
		sys->print("init: fd: cannot make the second pipe: %r\n");
		return;
	}
	res = chan[4] of int;
	t0 = sys->millisec();
	spawn fdreader(rd, res);
	spawn fdtimer(res, Fdms);
	fdreport("fd dropped on return", <-res, t0);
}

jitstress()
{
	bench = load Bench Bench->PATH;
	if(bench == nil){
		sys->print("jit: no $Bench; cannot measure\n");
		return;
	}

	sys->print("jit: stress begins\n");

	#
	# What it costs to take a measurement at all, subtracted from
	# every sample below. Measured the same way it will be used --
	# the doc's point is that this number is only meaningful if it is
	# obtained under the same conditions as the thing it corrects.
	#
	base := big 0;
	for(i := 0; i < Nrep; i++){
		t := bench->microsec();
		d := bench->microsec() - t;
		if(i == 0 || d < base)
			base = d;
	}
	sys->print("jit: measurement overhead %bd us\n", base);

	sample("int", base);
	sample("big", base);
	sample("real", base);
	sample("array", base);
	sample("string", base);
	sample("call", base);
	sample("chan", base);

	sys->print("jit: stress ends\n");
}

#
# Run one workload Nrep times and report what the samples say.
#
sample(what: string, base: big)
{
	lo, hi, mid: big;
	h := 0;

	bench->disablegc();
	for(i := 0; i < Nrep; i++){
		t0 := bench->microsec();
		case what {
		"int" =>	h = jitint();
		"big" =>	h = jitbig();
		"real" =>	h = jitreal();
		"array" =>	h = jitarray();
		"string" =>	h = jitstring();
		"call" =>	h = jitcall();
		"chan" =>	h = jitchan();
		}
		d := bench->microsec() - t0 - base;
		if(d < big 0)
			d = big 0;
		if(i == 0){
			lo = d;
			hi = d;
			mid = d;
		}else{
			if(d < lo)
				lo = d;
			if(d > hi)
				hi = d;
		}
	}
	bench->enablegc();

	#
	# The checksum is the point of the whole exercise and the timings
	# are secondary: it must be IDENTICAL to the interpreter's, and
	# the harness compares the two kernels line by line. A JIT that is
	# merely fast is a miscompilation waiting to be found.
	#
	sys->print("jit: %s %8.8ux min %bd us max %bd us\n", what, h, lo, hi);
}

#
# Integer arithmetic, including the cases that are easy to get wrong:
# negative operands, division and remainder truncation, and shifts.
#
jitint(): int
{
	h := 0;
	for(i := -5000; i < 5000; i++){
		h = jitfold(h, i + 7);
		h = jitfold(h, i - 9);
		h = jitfold(h, i * 3);
		if(i != 0){
			h = jitfold(h, 1000000 / i);
			h = jitfold(h, 1000000 % i);
		}
		h = jitfold(h, i & 16r5A5A);
		h = jitfold(h, i | 16r0F0F);
		h = jitfold(h, i ^ 16r1234);
		h = jitfold(h, i << (i & 7));
		h = jitfold(h, i >> (i & 7));
		if(i < 0)
			h = jitfold(h, -i);
	}
	return h;
}

#
# 64-bit arithmetic. This tree is LP64 and the JIT is new; big is where
# a 32-bit assumption would show up first.
#
jitbig(): int
{
	h := 0;
	b := big 1;
	for(i := 0; i < 20000; i++){
		b = b * big 3 + big i;
		b = b ^ big 16r5A5A5A5A;
		if(b < big 0)
			b = -b;
		b = b % big 1000000007;
		h = jitfold(h, int b);
		h = jitfold(h, int (b >> 16));
	}
	return h;
}

#
# Floating point, including comparisons and the int/real conversions
# either side of it.
#
jitreal(): int
{
	h := 0;
	r := 1.0;
	for(i := 1; i < 20000; i++){
		r = r * 1.0000001 + real i / 1000.0;
		if(r > 1000000.0)
			r = r / 1000.0;
		h = jitfold(h, int (r * 100.0));
		if(r < 1.0)
			h = jitfold(h, 1);
	}
	return h;
}

#
# Loads and stores: indexing, slicing and copying, which is where a
# wrong addressing mode hides.
#
jitarray(): int
{
	h := 0;
	a := array[256] of int;
	b := array[256] of byte;
	for(i := 0; i < len a; i++){
		a[i] = i * i;
		b[i] = byte (i & 16rFF);
	}
	for(n := 0; n < 200; n++){
		for(i = 0; i < len a; i++){
			a[i] = a[i] + a[(i + n) & 16rFF];
			h = jitfold(h, a[i]);
		}
		c := array[64] of byte;
		c[0:] = b[n & 16r7F : (n & 16r7F) + 64];
		for(i = 0; i < len c; i++)
			h = jitfold(h, int c[i]);
	}
	return h;
}

#
# Strings: concatenation, comparison and indexing, which go through the
# runtime rather than being open-coded.
#
jitstring(): int
{
	h := 0;
	for(n := 0; n < 2000; n++){
		s := "";
		for(i := 0; i < 16; i++)
			s += string ((n + i) & 16rF);
		h = jitfold(h, len s);
		for(i = 0; i < len s; i++)
			h = jitfold(h, s[i]);
		if(s < "9")
			h = jitfold(h, 1);
		if(s == "")
			h = jitfold(h, 2);
	}
	return h;
}

#
# Calls: deep recursion and several arguments, exercising frame setup
# and the return path rather than the body.
#
jitrec(n, a, b, c: int): int
{
	if(n <= 0)
		return a ^ b ^ c;
	return jitrec(n - 1, b + 1, c + 2, a + 3) + 1;
}

jitcall(): int
{
	h := 0;
	for(i := 0; i < 2000; i++)
		h = jitfold(h, jitrec(100, i, i * 2, i * 3));
	return h;
}

#
# Channels and spawn: the Dis operations with no C equivalent, and the
# ones a compiler is most likely to leave to the interpreter.
#
jitproducer(c: chan of int, n: int)
{
	for(i := 0; i < n; i++)
		c <-= i * 7;
	c <-= -1;
}

jitchan(): int
{
	h := 0;
	c := chan of int;
	spawn jitproducer(c, 20000);
	for(;;){
		v := <-c;
		if(v < 0)
			break;
		h = jitfold(h, v);
	}
	return h;
}

#
# "ep2.0" -> 2. The device number is what SET_ADDRESS has to carry:
# devusb allocated it, the device does not know it yet, and the two
# only agree once the request has gone out on the wire.
#
devnum(name: string): int
{
	n := 0;

	for(i := 0; i < len name; i++){
		c := name[i];
		if(c >= '0' && c <= '9')
			n = n * 10 + (c - '0');
		else if(n != 0)
			break;
	}
	return n;
}

#
# Declare the boot finished. The kernel side is devcons's "booted"
# sysctl word; what it does to the hardware is in os/bcm/board.c.
# The kernel prints its own line either way, which is what the harness
# checks; this one only reports a write that did not get there.
#
booted()
{
	fd := sys->open("/dev/sysctl", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "booted") < 0)
		sys->print("init: cannot write booted to /dev/sysctl: %r\n");
}

#
# The command line the firmware handed this boot, from #B/bootargs.
#
# The one word that matters here is "tryboot": the tryboot
# configuration on the card puts it there and config.txt's does not,
# so it is how a kernel image -- the same bytes either way -- learns
# that it is the candidate and not the incumbent. A candidate that got
# this far has booted to a shell under the watchdog and is about to
# have that watchdog released, which is exactly the moment to say how
# it is promoted. The commands are printed rather than run: promotion
# is the operator's decision, and a candidate that boots but has a
# broken keyboard driver is one they will not want to keep.
#
bootargs()
{
	fd := sys->open("/dev/bootargs", Sys->OREAD);
	if(fd == nil){
		sys->print("init: /dev/bootargs: %r\n");
		return;
	}
	buf := array[1100] of byte;
	n := sys->read(fd, buf, len buf);
	args := "";
	if(n > 0)
		args = string buf[0:n];
	(nil, words) := sys->tokenize(args, " \t\r\n");
	if(words == nil){
		sys->print("init: bootargs: (none)\n");
		return;
	}
	sys->print("init: bootargs: %s\n", args);
	candidate := 0;
	for(w := words; w != nil; w = tl w)
		if(hd w == "tryboot")
			candidate = 1;
	if(!candidate)
		return;
	sys->print("init: CANDIDATE kernel: this boot came from the tryboot configuration\n");
	sys->print("init: to keep it:     mv /n/dos/tryboot.img /n/dos/infernode8.img\n");
	sys->print("init: to reject it:   echo reboot > /dev/sysctl   (boots infernode8.img)\n");
}

#
# /dev/bootimage is the running kernel's own image, reproduced from
# memory. Read it back and print its size and SHA-1: the harness
# compares both with the file it handed the loader, which is the
# whole claim -- that a kernel can install itself on the card and
# the card then boots what was tested.
#
kernelimage()
{
	fd := sys->open("/dev/bootimage", Sys->OREAD);
	if(fd == nil){
		sys->print("init: /dev/bootimage: %r\n");
		return;
	}
	(nil, d) := sys->fstat(fd);
	kr := load Keyring Keyring->PATH;
	st: ref Keyring->DigestState;
	buf := array[65536] of byte;
	n := 0;
	for(;;){
		m := sys->read(fd, buf, len buf);
		if(m <= 0)
			break;
		if(kr != nil)
			st = kr->sha1(buf[0:m], m, nil, st);
		n += m;
	}
	dig := "no-keyring";
	if(kr != nil){
		h := array[Keyring->SHA1dlen] of byte;
		kr->sha1(nil, 0, h, st);
		dig = "";
		for(i := 0; i < len h; i++)
			dig += sys->sprint("%.2x", int h[i]);
	}
	sys->print("init: /dev/bootimage %d bytes stat %bd sha1 %s\n", n, d.length, dig);
}

#
# Every core's clock, read through the namespace.
#
# /dev/sysstat has one line per running core -- "cpuN ticks T idle D
# intrs I timers F" -- and a core whose tick count does not move between two
# reads a fifth of a second apart has a clock interrupt that arrives
# and does nothing. That was cores 1-3 until secclockinit gave each its
# own hzclock Timer: their interrupt count climbed, their ticks sat at
# 1, and no process on them was ever preempted. The kernel's own
# comments said otherwise, which is why this is measured rather than
# believed. One line, so the harness can assert it.
#
smpticks()
{
	a := cputicks();
	if(a == nil){
		sys->print("init: clock: /dev/sysstat gave no cpu lines\n");
		return;
	}
	sys->sleep(200);
	b := cputicks();
	moving := 0;
	total := 0;
	r := "";
	for(l := a; l != nil; l = tl l){
		(name, t0) := hd l;
		t1 := lookup(b, name);
		total++;
		d := t1 - t0;
		if(t1 >= 0 && d > 0)
			moving++;
		r += sys->sprint(" %s +%d", name, d);
	}
	sys->print("init: clock ticks on %d of %d cores (%s)\n", moving, total, r);
}

#
# The per-core tick counts, in cpu order. Returns nil if the file is
# missing or holds nothing recognisable, so the caller can say so.
#
cputicks(): list of (string, int)
{
	fd := sys->open("/dev/sysstat", Sys->OREAD);
	if(fd == nil){
		sys->print("init: clock: cannot open /dev/sysstat: %r\n");
		return nil;
	}
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	res: list of (string, int);
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " ");
		if(nf >= 3 && hd tl f == "ticks")
			res = (hd f, int hd tl tl f) :: res;
	}
	# tokenize gave the lines in order; consing reversed them
	rev: list of (string, int);
	for(; res != nil; res = tl res)
		rev = hd res :: rev;
	return rev;
}

lookup(l: list of (string, int), name: string): int
{
	for(; l != nil; l = tl l){
		(n, v) := hd l;
		if(n == name)
			return v;
	}
	return -1;
}

#
# GPIO through the namespace: a spare pin driven as an output reads
# back what was written (QEMU models the level registers, the board
# has the real ones), and the console UART's pin refuses to be
# reconfigured. Pin 21 has nothing on it on any Pi header use here.
#
gpiocheck()
{
	ctl := sys->open("/dev/gpio/21/ctl", Sys->OWRITE);
	if(ctl == nil){
		sys->print("init: gpio: no /dev/gpio/21/ctl: %r\n");
		return;
	}
	sys->fprint(ctl, "function out");
	lv := sys->open("/dev/gpio/21/level", Sys->ORDWR);
	if(lv == nil){
		sys->print("init: gpio: no level file: %r\n");
		return;
	}
	r := "";
	for(i := 0; i < 2; i++){
		sys->fprint(lv, "%d", 1 - i);
		sys->seek(lv, big 0, Sys->SEEKSTART);
		buf := array[16] of byte;
		n := sys->read(lv, buf, len buf);
		v := "?";
		if(n > 0)
			v = string buf[0:n-1];
		r += sys->sprint(" %d->%s", 1 - i, v);
	}
	sys->fprint(ctl, "function in");
	u := sys->open("/dev/gpio/14/ctl", Sys->OWRITE);
	refused := "not refused";
	if(u != nil && sys->fprint(u, "function in") < 0)
		refused = sys->sprint("%r");
	sys->print("init: gpio 21 out%s; pin 14: %s\n", r, refused);
}
