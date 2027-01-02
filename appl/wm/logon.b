implement WmLogon;

#
# InferNode Login Screen / Secstore Unlock
#
# Fullscreen login displayed at boot before the window manager starts.
#
# The form is Tk. There is no window manager yet, but Tk has never
# needed one: it needs a window to draw in, and this allocates a
# screen over the display and gives Tk a backed window covering it.
# That buys everything a text field is expected to do -- click to
# place the caret, arrow keys, Home/End, drag to select, masking --
# and a backing store, so the panel never shows a half-painted frame.
# The first version of this screen drew with the raw draw library and
# hand-rolled a field that could append and backspace and nothing
# else; on bare metal every one of its shortcuts showed.
#
# Shows brand image, password field, version info.
# On Enter: unlocks secstore and loads keys into factotum.
# On Escape (double-press): skip with warning (keys won't persist).
# Exits after unlock, allowing boot to continue.
#
# First boot: prompts for new password + confirmation, creates secstore account.
# Subsequent boots: prompts for password, unlocks secstore, loads keys.
#
# The exit status is the contract with the boot script, and there are
# three outcomes it has to tell apart. Inferno sh treats a command
# that returns as success and one that raises "fail:<reason>" as a
# failure with $status set to <reason>, so:
#
#	logged in	init returns; factotum holds the keys
#	skipped		raise "fail:skipped" -- the user chose to go
#			on without secstore (Escape twice, or Escape
#			after a failed unlock). Deliberate, and the
#			desktop may start, but not silently: it has
#			no factotum and the script must say so.
#	anything else	raise "fail:<why>" -- no display, no keyboard,
#			the form would not build, the keyboard closed.
#			Nothing was authenticated and nothing was
#			chosen; a crash is not a login.
#
# Before this, every one of those returned normally, and the bare-metal
# boot script -- which starts the desktop on success -- could not tell
# a login from a login screen that had died before it drew.
#
# The interface.  The boot script may name the interfaces it can start,
# and a file the choice is kept in:
#
#	wm/logon [-i file] [-d interface=text ...] [interface ...]
#
# With two or more, the form shows them under the field, the one the
# file names chosen (the first if it names none of them); a click or
# the up and down arrows choose another.  -d gives an interface a line
# that says what it is, shown under them while it is the one chosen
# (and left out above the keyboard on a small screen, as the logo is).  When the screen ends with a
# login or a skip, the name chosen is written to the file, a line of
# text, for the boot script to read and start.  This screen starts
# nothing itself and knows nothing of what an interface is: which there
# are and how each is started is the boot script's.  Ended any other
# way, never shown (factotum already had keys), or with one interface
# or none to offer, the file is left as it was.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Screen, Image, Point, Rect, Pointer: import draw;

include "tk.m";
	tk: Tk;

include "lucitheme.m";
	lucitheme: Lucitheme;

include "bufio.m";
	bufio: Bufio;

include "imagefile.m";

include "dial.m";

include "secstore.m";
	secstore: Secstore;

include "keyring.m";
	kr: Keyring;
	IPint: import kr;

include "factotum.m";
	factotum: Factotum;

include "twofaslot.m";

include "developers.m";

include "string.m";

include "env.m";

include "sh.m";

include "arg.m";

include "keyboard.m";

include "bioauth.m";
	bioauth: Bioauth;

include "audit.m";
	audit: Audit;

WmLogon: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);

	# The unlock without its screen, as Enter on the password does it:
	# the account's keys read from the secstore at addr into factotum,
	# and factotum told to save there.  Returns (nil, nil) when both
	# were done; (nil, why) when the keys were loaded and saving was not
	# arranged; (why, nil) when nothing was unlocked.
	unlock: fn(addr, pass: string): (string, string);
};

# where the account's secstore is
SECSTORE: con "tcp!127.0.0.1!5356";
secstoreaddr := SECSTORE;
Minpass: con 8;	# characters in a new account's password

BODYFONT: con "/fonts/combined/go.14.font";
SMALLFONT: con "/fonts/combined/unicode.sans.12.font";
FIELDW:   con 300;
# The longest password the field takes. Not a policy on passwords: a
# bound on a key held down. Something resting on the bench 3B+'s keyboard
# typed into this field 27 times a second for two days; Tk's growing
# copies of the text took the kernel's main pool to its limit, and every
# keystroke after was "out of memory", printed on the console.
MAXPW:    con 1024;
PADDING:  con 16;
ROOMY:	con 360;	# pixels the form needs to show the logo and the lines below

# Login states
STATE_LOGIN:		con 0;
STATE_SETUP_PASS:	con 1;
STATE_SETUP_CONFIRM:	con 2;
STATE_LOGIN_FAILED:	con 3;
STATE_RECOVERY:		con 4;
STATE_FIDOPIN:		con 5;
STATE_BIOOFFER:		con 6;	# unlocked: the face or fingerprint for next time?

# Biometric unlock of secstore (docs/PHONE-PEER-PLAN.md 1.4): the password
# sealed in the phone's biometric store, slot BIOSLOT (bioauth(2)), never
# in a file; the file BIOFLAG (no secret in it) says it is there.
BIOSLOT: con "secstore";
biopass: string;	# the password just used, while the offer is up
biofailed := 0;		# the face or fingerprint did not unlock this time
biochan: chan of string;

# secstore's file for keys the factotum of this version does not take
REFUSED: con "factotum.refused";
nosave: string;		# why factotum is not to save this session

display_g: ref Display;
top: ref Tk->Toplevel;
logo_g: ref Image;	# cached brand image
scr_g: ref Screen;	# the screen its window is on
win_g: ref Image;	# its window: the screen less the keyboard's strip
kbh := 0;		# the keyboard on the screen's strip, pixels (osk(1)'s status)

# Password state
passbuf: string;
confirmbuf: string;
savedpass: string;
savedloginpass: string;	# secstore password held while prompting for the recovery passphrase
current2fadkhex: string;	# 2FA data key (hex) for this session — for DK-encrypted secstore save-back
statusmsg: string;
state: int;
escpending: int;

# How this screen ended, for the exit status described at the top:
# nil means logged in; anything else is raised as "fail:<outcome>"
# once the input readers are dead. The handlers set it when they
# return 1 to leave the loop.
outcome: string;
SKIPPED: con "skipped";

# The interfaces the boot script named, and the file the choice is kept in.
interfaces: array of string;
interfacefile: string;
# what -d says of each, by the index in interfaces; nil for none
abouts: array of string;

stderr: ref Sys->FD;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	args(argv);
	draw = load Draw Draw->PATH;
	tk = load Tk Tk->PATH;
	bufio = load Bufio Bufio->PATH;
	kr = load Keyring Keyring->PATH;
	secstore = load Secstore Secstore->PATH;
	factotum = load Factotum Factotum->PATH;
	lucitheme = load Lucitheme Lucitheme->PATH;
	bioauth = load Bioauth Bioauth->PATH;
	if(bioauth != nil && bioauth->init() != nil)
		bioauth = nil;
	audit = load Audit Audit->PATH;
	if(audit != nil)
		audit->init();
	biochan = chan[1] of string;

	# Open display directly (no wmclient)
	if(ctxt != nil && ctxt.display != nil)
		display_g = ctxt.display;
	if(display_g == nil) {
		display_g = Display.allocate(nil);
		if(display_g == nil)
			giveup(sys->sprint("no display: %r"));
	}

	# If factotum was already started with secstore backing (e.g. headless
	# mode with $SECSTORE_PASSWORD), skip the login screen entirely.
	if(factotumhaskeys())
		return;

	passbuf = "";
	confirmbuf = "";
	savedpass = "";
	escpending = 0;
	outcome = nil;

	# Load brand image once (reloading per-redraw can fail under resource pressure)
	logo_g = loadpng(logopath());

	# Brief delay for display to settle (prevents blank-screen glitch
	# when the display is still initializing on fast startup)
	sys->sleep(200);

	if(!secstoreacctexists()) {
		state = STATE_SETUP_PASS;
		statusmsg = "First boot — choose a secstore password";
	} else {
		state = STATE_LOGIN;
		statusmsg = "Enter password to unlock";
	}

	if(tk == nil || !buildform())
		giveup(sys->sprint("cannot build the login form: %r"));
	redraw();

	# The face or fingerprint, if the user chose it: the password
	# from the biometric store, and the password field if anything
	# goes wrong.
	if(state == STATE_LOGIN && biowanted() && biounlock()){
		saveinterface();
		return;
	}

	# Input straight from the devices: there is no window manager to
	# route it yet. Enter and Escape drive the state machine here;
	# everything else is the field's business and goes to Tk.
	kbdfd := sys->open("/dev/keyboard", Sys->OREAD);
	if(kbdfd == nil)
		giveup(sys->sprint("cannot open /dev/keyboard: %r"));
	ptrfd := sys->open("/dev/pointer", Sys->OREAD);

	kbdch := chan of int;
	ptrch := chan of ref Pointer;
	pids := chan of int;
	spawn kbdreader(kbdfd, kbdch, pids);
	kbdpid := <-pids;
	# the keyboard on the screen (osk(1), started by the boot for a
	# touch screen): the form above its strip, the screen again when
	# it goes
	kbhch := chan of int;
	spawn oskwatch(kbhch, pids);
	oskpid := <-pids;
	ptrpid := -1;
	if(ptrfd != nil){
		spawn ptrreader(ptrfd, ptrch, pids);
		ptrpid = <-pids;
	}

	#
	# A break inside an alt arm leaves the alt, not the loop (the
	# first version of this loop did exactly that and the desktop
	# never started), so the loop's exit is a flag.
	#
	# Nothing in the loop should raise; if something does, that is not a
	# login either, and the readers must still be killed: an exception
	# left init with them reading the desktop's keyboard and pointer.
	done := 0;
	{
	while(!done) alt {
	k := <-kbdch =>
		if(k < 0){
			# The keyboard went away under us. Nobody typed a
			# password and nobody chose to skip.
			outcome = "keyboard closed";
			done = 1;
		}else case k {
		'\n' or '\r' =>
			escpending = 0;
			passbuf = fieldtext();
			done = handleenter();
		Keyboard->Up or Keyboard->Down =>
			# the field has no use for them: they choose the interface
			if(k == Keyboard->Up)
				nextinterface(-1);
			else
				nextinterface(1);
		27 =>	# Escape
			passbuf = fieldtext();
			done = handleescape();
		* =>
			escpending = 0;
			if(k >= ' ' && k != 16r7F && len fieldtext() >= MAXPW)
				break;	# full: only editing keys get through
			tk->keyboard(top, k);
			tk->cmd(top, "update");
		}
	p := <-ptrch =>
		tk->pointer(top, *p);
		showabout();
		# a click on an interface must not take the keys from the field
		if(state != STATE_LOGIN_FAILED)
			tk->cmd(top, "focus .f.pw");
		tk->cmd(top, "update");
	h := <-kbhch =>
		relayout(h);
	b := <-biochan =>
		if(state == STATE_BIOOFFER)
			done = biodecide(b == "yes");
	}
	} exception e {
	"*" =>
		sys->fprint(stderr, "logon: %s\n", e);
		outcome = "internal error: " + e;
	}

	# The readers are blocked in read; left alone they would go on
	# eating the desktop's keystrokes after this screen is gone.
	# Killed BEFORE the raise below, on every path: a raise leaves
	# init at once and would otherwise leave them running.
	kill(kbdpid);
	kill(oskpid);
	if(ptrpid >= 0)
		kill(ptrpid);

	if(outcome == nil || outcome == SKIPPED)
		saveinterface();
	if(outcome != nil)
		raise "fail:" + outcome;
}

usage()
{
	sys->fprint(stderr, "usage: wm/logon [-i file] [-d interface=text ...] [interface ...]\n");
	raise "fail:usage";
}

args(argv: list of string)
{
	arg := load Arg Arg->PATH;
	if(arg == nil)
		return;
	arg->init(argv);
	dl: list of string;
	while((o := arg->opt()) != 0)
		case o {
		'i' =>	interfacefile = arg->earg();
		'd' =>	dl = arg->earg() :: dl;
		* =>	usage();
		}
	l := arg->argv();
	interfaces = array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		interfaces[i++] = hd l;
	abouts = array[len interfaces] of string;
	for(; dl != nil; dl = tl dl){
		d := hd dl;
		j := 0;
		while(j < len d && d[j] != '=')
			j++;
		if(j == len d)
			usage();
		for(k := 0; k < len interfaces; k++)
			if(interfaces[k] == d[0:j] && abouts[k] == nil)
				abouts[k] = d[j+1:];
	}
}

# What -d said of the interface chosen, or nil.
chosenabout(): string
{
	c := choseninterface();
	for(i := 0; i < len interfaces; i++)
		if(interfaces[i] == c)
			return abouts[i];
	return nil;
}

# The line under the interfaces made the chosen one's.
showabout()
{
	if(top != nil && len interfaces > 1)
		tk->cmd(top, ".f.ifabout configure -text " + tk->quote(chosenabout()));
}

# The interface the form shows chosen.
choseninterface(): string
{
	if(len interfaces == 0)
		return nil;
	if(top != nil && len interfaces > 1){
		v := tk->cmd(top, "variable interface");
		for(i := 0; i < len interfaces; i++)
			if(interfaces[i] == v)
				return v;
	}
	# the one kept, if it is still one of them
	if(interfacefile != nil && (kept := rf(interfacefile)) != nil)
		for(i := 0; i < len interfaces; i++)
			if(interfaces[i] == kept)
				return kept;
	return interfaces[0];
}

# The next interface (d 1) or the one before (d -1), round.
nextinterface(d: int)
{
	n := len interfaces;
	if(n < 2 || top == nil)
		return;
	cur := choseninterface();
	i := 0;
	while(i < n && interfaces[i] != cur)
		i++;
	i = (i + d + n) % n;
	tk->cmd(top, ".f.iface.s" + string i + " invoke");
	showabout();
	tk->cmd(top, "update");
}

# Only when there was a choice to make: one interface offered (a phone's)
# is not one chosen, and leaves the file as it was.
saveinterface()
{
	if(interfacefile == nil || len interfaces < 2)
		return;
	s := choseninterface();
	fd := sys->create(interfacefile, Sys->OWRITE, 8r644);
	if(fd == nil || sys->fprint(fd, "%s\n", s) < 0)
		sys->fprint(stderr, "logon: cannot keep the interface in %s: %r\n", interfacefile);
}

# Fail before the input loop ever ran: nothing to kill, nothing on
# screen worth a delay, and the reason goes to stderr as well as to
# the shell -- on a bare-metal boot stderr is the serial console and
# the only place the reason can be read.
giveup(why: string)
{
	sys->fprint(stderr, "logon: %s\n", why);
	raise "fail:" + why;
}

kbdreader(fd: ref Sys->FD, out: chan of int, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	buf := array[64] of byte;
	nb := 0;
	for(;;){
		n := sys->read(fd, buf[nb:], len buf - nb);
		if(n <= 0)
			break;
		nb += n;
		# Whole runes only: the bytes of one cut by the end of a read
		# wait for the rest.  (Each read was converted alone, and the
		# two halves of a character came out as two that are none.)
		k := sys->utfbytes(buf, nb);
		if(k == 0 && nb >= Sys->UTFmax)
			k = nb;	# not the start of anything
		s := string buf[0:k];
		for(i := 0; i < len s; i++)
			out <-= s[i];
		rest := array[nb - k] of byte;
		rest[0:] = buf[k:nb];
		buf[0:] = rest;
		nb -= k;
	}
	out <-= -1;
}

ptrreader(fd: ref Sys->FD, out: chan of ref Pointer, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	buf := array[64] of byte;
	for(;;){
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			break;
		s := string buf[0:n];
		if(len s < 2 || s[0] != 'm')
			continue;
		(nf, f) := sys->tokenize(s[1:], " ");
		if(nf < 3)
			continue;
		x := int hd f; f = tl f;
		y := int hd f; f = tl f;
		b := int hd f;
		out <-= ref Pointer(b, Point(x, y), 0);
	}
}

# where the form goes: the screen above the keyboard's strip
formr(): Rect
{
	r := display_g.image.r;
	if(kbh > 0 && kbh < r.dy())
		r.max.y -= kbh;
	return r;
}

# The keyboard's strip changed: the form's window made again above it.
relayout(h: int)
{
	if(h == kbh || scr_g == nil || top == nil)
		return;
	kbh = h;
	win := scr_g.newwindow(formr(), Draw->Refbackup, Draw->Nofill);
	if(win == nil)
		return;
	win_g = win;
	top.screenr = win.r;
	if(tk->putimage(top, ".", win, nil) != nil)
		return;
	tk->cmd(top, ". configure -width " + string win.r.dx() + " -height " + string win.r.dy());
	layout();
}

# osk's status, followed: a read after the first waits for a change.
# Sends the strip's height (0 when hidden) whenever it changes.  osk
# may mount its files a moment after this starts.
oskwatch(out: chan of int, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	fd: ref Sys->FD;
	for(i := 0; i < 40 && fd == nil; i++){
		fd = sys->open("/mnt/osk/status", Sys->OREAD);
		if(fd == nil)
			sys->sleep(250);
	}
	if(fd == nil)
		return;
	buf := array[512] of byte;
	last := -1;
	for(;;){
		n := sys->pread(fd, buf, len buf, big 0);
		if(n <= 0)
			return;
		(nil, lines) := sys->tokenize(string buf[0:n], "\n");
		st := "";
		h := 0;
		for(; lines != nil; lines = tl lines){
			(nf, f) := sys->tokenize(hd lines, " ");
			if(nf == 2 && hd f == "state")
				st = hd tl f;
			else if(nf == 2 && hd f == "height")
				h = int hd tl f;
		}
		if(st == "hidden")
			h = 0;
		if(h != last){
			last = h;
			out <-= h;
		}
	}
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

#
# " -font <path>" if that font exists, otherwise nothing at all.
#
fontopt(path: string): string
{
	(ok, nil) := sys->stat(path);
	if(ok < 0){
		sys->fprint(stderr, "logon: %s is missing; using the built-in font\n", path);
		return "";
	}
	return " -font " + path;
}

# Whether the face or fingerprint unlocks this account: chosen, and
# the phone has them now.
biowanted(): int
{
	if(bioauth == nil || bioauth->available() != Bioauth->AVAIL_OK)
		return 0;
	return sys->stat(bioflag()).t0 >= 0;
}

bioflag(): string
{
	return "/usr/" + username() + "/lib/biounlock";
}

# The password from the biometric store and secstore unlocked with it;
# 1 if that unlocked, else 0 with the password field to say why.
biounlock(): int
{
	statusmsg = "Unlocking with your face or fingerprint...";
	redraw();
	(pass, err) := bioauth->retrieve(BIOSLOT);
	if(err == nil && pass != nil){
		err = connectfactotum(pass, "", "");
		if(err == nil){
			unlocked(pass);
			pass = nil;
			auditbio("unlock", "ok");
			finishunlock();
			return 1;
		}
	}
	pass = nil;
	auditbio("unlock", "failed");
	biofailed = 1;
	statusmsg = "Not unlocked with your face or fingerprint: enter the password";
	redraw();
	return 0;
}

# Unlocked with the password pass: the face or fingerprint offered for
# next time, where the phone has them and they are not already chosen
# (or did not unlock this time).  1 if the offer is up.
biooffer(pass: string): int
{
	if(bioauth == nil || bioauth->available() != Bioauth->AVAIL_OK || pass == nil)
		return 0;
	if(!biofailed && sys->stat(bioflag()).t0 >= 0)
		return 0;
	biopass = pass;
	state = STATE_BIOOFFER;
	statusmsg = "Unlock with face or fingerprint?";
	redraw();
	return 1;
}

# The offer answered; 1: the screen is done.
biodecide(yes: int): int
{
	if(yes){
		err := bioauth->store(BIOSLOT, biopass);
		if(err == nil){
			mkdirs("/usr/" + username() + "/lib");
			fd := sys->create(bioflag(), Sys->OWRITE, 8r600);
			if(fd != nil)
				sys->fprint(fd, "slot %s\n", BIOSLOT);
			auditbio("enrol", "ok");
		}else
			auditbio("enrol", "failed");
	}
	biopass = nil;
	state = STATE_LOGIN;
	statusmsg = "Starting desktop...";
	redraw();
	return 1;
}

mkdirs(d: string)
{
	if(sys->stat(d).t0 >= 0)
		return;
	for(i := len d - 1; i > 0 && d[i] != '/'; i--)
		;
	if(i > 0)
		mkdirs(d[0:i]);
	fd := sys->create(d, Sys->OREAD, Sys->DMDIR|8r700);
	fd = nil;
}

# Each biometric unlock and enrolment, and their failures, recorded
# where there is an audit log (audit(2)); none is no reason to stop.
auditbio(event, result: string)
{
	if(audit != nil)
		audit->log("logon", "biometric-" + event, "user=" + audit->value(username()) + " result=" + result);
}

fieldtext(): string
{
	return tk->cmd(top, ".f.pw get");
}

# Returns 1 if login screen should exit
handleenter(): int
{
	case state {
	STATE_BIOOFFER =>
		return biodecide(1);

	STATE_SETUP_PASS =>
		if(passbuf == nil || passbuf == "") {
			statusmsg = "Password required";
			redraw();
			return 0;
		}
		# SP 800-63B 5.1.1.2: eight characters at least.  The store
		# is guessed at offline by whoever takes the disk.
		if(len passbuf < Minpass) {
			statusmsg = sys->sprint("The password must be at least %d characters", Minpass);
			passbuf = "";
			redraw();
			return 0;
		}
		savedpass = passbuf;
		passbuf = "";
		state = STATE_SETUP_CONFIRM;
		statusmsg = "Confirm your password";
		redraw();
		return 0;

	STATE_SETUP_CONFIRM =>
		if(passbuf != savedpass) {
			statusmsg = "Passwords don't match — try again";
			passbuf = "";
			savedpass = "";
			state = STATE_SETUP_PASS;
			redraw();
			return 0;
		}
		# Passwords match — create account and unlock
		p := passbuf;
		err := dosetupandunlock(passbuf);
		passbuf = "";
		savedpass = "";
		if(err == nil)
			return !biooffer(p);
		# It used to exit here whatever dosetupandunlock had done,
		# which on a first boot with no secstored running meant a
		# desktop with no factotum and no account, two seconds after
		# an error nobody had time to read. Offer the same two ways
		# out a failed unlock gets; Enter goes back to setup, since
		# there is still no account.
		state = STATE_LOGIN_FAILED;
		statusmsg = err + "\nEnter: try again  |  Escape: continue without secstore";
		redraw();
		return 0;

	STATE_LOGIN =>
		p := passbuf;
		r := dounlock();
		if(r == 1)
			return !biooffer(p);
		if(r == 2){	# moved to the recovery-passphrase prompt
			redraw();
			return 0;
		}
		# Unlock failed — let user retry or skip
		state = STATE_LOGIN_FAILED;
		statusmsg += "\nEnter: try again  |  Escape: continue without secstore";
		redraw();
		return 0;

	STATE_LOGIN_FAILED =>
		# Enter from failed state — go back to password entry, or
		# to account setup if the failure was there and left none.
		passbuf = "";
		if(secstoreacctexists()){
			state = STATE_LOGIN;
			statusmsg = "Enter password to unlock";
		}else{
			state = STATE_SETUP_PASS;
			statusmsg = "First boot — choose a secstore password";
		}
		redraw();
		return 0;

	STATE_RECOVERY =>
		if(passbuf == nil || passbuf == "") {
			statusmsg = "Recovery passphrase required";
			redraw();
			return 0;
		}
		statusmsg = "Unlocking with recovery passphrase...";
		redraw();
		rerr := connectfactotum(savedloginpass, passbuf, "");
		passbuf = "";
		if(rerr == nil) {
			unlocked(savedloginpass);
			savedloginpass = "";
			finishunlock();
			return 1;
		}
		savedloginpass = "";
		state = STATE_LOGIN_FAILED;
		statusmsg = "Recovery failed\nEnter: try again  |  Escape: continue without secstore";
		redraw();
		return 0;

	STATE_FIDOPIN =>
		fidopin := passbuf;		# blank allowed (touch-only keys)
		passbuf = "";
		statusmsg = "Unlocking with your security key (touch it)...";
		redraw();
		ferr := connectfactotum(savedloginpass, "", fidopin);
		if(ferr == nil) {
			unlocked(savedloginpass);
			savedloginpass = "";
			finishunlock();
			return 1;
		}
		if(ferr == "NEEDRECOVERY" || (len ferr >= 13 && ferr[:13] == "NEEDRECOVERY:")) {
			state = STATE_RECOVERY;
			statusmsg = "Security key didn't unlock — enter recovery passphrase";
			if(len ferr > 13)
				statusmsg = "Security key failed (" + ferr[13:] + ") — enter recovery passphrase";
			redraw();
			return 0;
		}
		savedloginpass = "";
		state = STATE_LOGIN_FAILED;
		statusmsg = "Unlock failed: " + ferr + "\nEnter: try again  |  Escape: continue without secstore";
		redraw();
		return 0;
	}
	return 0;
}

# Returns 1 if login screen should exit
handleescape(): int
{
	case state {
	STATE_BIOOFFER =>
		return biodecide(0);
	STATE_SETUP_CONFIRM =>
		# Go back to password entry
		passbuf = "";
		savedpass = "";
		state = STATE_SETUP_PASS;
		statusmsg = "Choose a secstore password";
		redraw();
		return 0;

	STATE_LOGIN_FAILED =>
		# User chose to continue without secstore after failed unlock
		statusmsg = "Continuing without secstore";
		redraw();
		sys->sleep(500);
		outcome = SKIPPED;
		return 1;

	* =>
		# Double-press escape to skip
		if(escpending) {
			statusmsg = "Skipped";
			redraw();
			sys->sleep(300);
			outcome = SKIPPED;
			return 1;
		}
		escpending = 1;
		statusmsg = "Keys won't persist. Press Escape again to skip.";
		redraw();
		return 0;
	}
}

# A Tk colour from a packed lucitheme colour (0xRRGGBBAA).
tkcol(c: int): string
{
	return sys->sprint("#%06x", (c >> 8) & 16rffffff);
}

#
# The form. A screen over the display, a backed window covering it,
# and the widgets; redraw() decides which of them show.
#
buildform(): int
{
	di := display_g.image;

	bg := int 16r1a1a1aff;
	input := int 16r2a2a2aff;
	accent := int 16rff5500ff;
	text := int 16rffffffff;
	dim := int 16r666666ff;
	text2 := int 16rbbbbbbff;
	red := int 16rff4444ff;
	(selbg, seltext) := (accent, bg);
	if(lucitheme != nil){
		th := lucitheme->gettheme();
		if(th != nil){
			bg = th.bg;
			input = th.input;
			accent = th.accent;
			text = th.text;
			dim = th.dim;
			text2 = th.text2;
			red = th.red;
			(selbg, seltext) = (th.selbg, th.seltext);
		}
	}

	scr := Screen.allocate(di, display_g.color(bg), 0);
	if(scr == nil)
		return 0;
	di.draw(di.r, scr.fill, nil, scr.fill.r.min);
	win := scr.newwindow(formr(), Draw->Refbackup, bg);
	if(win == nil)
		return 0;
	scr_g = scr;
	win_g = win;

	top = tk->toplevel(display_g, "-bd 0 -bg " + tkcol(bg));
	if(top == nil)
		return 0;
	top.screenr = win.r;
	e := tk->putimage(top, ".", win, nil);
	if(e != nil){
		sys->fprint(stderr, "logon: tk window: %s\n", e);
		return 0;
	}

	#
	# A named font that will not open takes its whole widget with it:
	# Tk fails the create, nothing is packed, and the screen shows the
	# logo and nothing else -- which is what a card whose font
	# directory had been emptied did. Tk's own default (libtk's
	# utils.c) already falls back to the font built into libdraw, so
	# the fix is to stop naming a font that is not there.
	#
	bodyf := fontopt(BODYFONT);
	smallf := fontopt(SMALLFONT);

	cmds := array[] of {
		". configure -width " + string win.r.dx() + " -height " + string win.r.dy(),
		"pack propagate . 0",
		"frame .f -bd 0 -bg " + tkcol(bg),
		"label .f.prompt -bd 0 -justify center -bg " + tkcol(bg) + " -fg " + tkcol(dim) + bodyf,
		"entry .f.pw -show • -width " + string FIELDW + " -bd 0 -relief flat"
			+ " -bg " + tkcol(input) + " -fg " + tkcol(text)
			+ " -highlightthickness 1 -highlightcolor " + tkcol(accent)
			+ " -selectbackground " + tkcol(selbg) + " -selectforeground " + tkcol(seltext)
			+ bodyf,
		"label .f.status -bd 0 -justify center -bg " + tkcol(bg) + " -fg " + tkcol(dim) + bodyf,
		"label .f.err -bd 0 -justify center -bg " + tkcol(bg) + " -fg " + tkcol(red) + bodyf,
		"label .f.choice -bd 0 -justify center -bg " + tkcol(bg) + " -fg " + tkcol(text) + bodyf,
		"label .f.warn1 -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(dim) + smallf
			+ " -text {Keys and secrets will not be available.}",
		"label .f.warn2 -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(dim) + smallf
			+ " -text {AI integration may not work.}",
		"frame .f.iface -bd 0 -bg " + tkcol(bg),
		"label .f.iface.l -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(dim) + bodyf
			+ " -text {Interface:}",
		"pack .f.iface.l -side left -padx 6",
		# text2, not dim: small text, and dim is under 4.5:1 in some themes
		"label .f.ifabout -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(text2) + smallf,
		"frame .b -bd 0 -bg " + tkcol(bg),
		"label .b.version -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(dim) + smallf,
		"label .b.copy -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(dim) + smallf,
		"pack .b.version .b.copy -side top",
		"pack .b -side bottom -pady " + string PADDING,
		"pack .f -expand 1",
	};
	for(i := 0; i < len cmds; i++){
		e = tk->cmd(top, cmds[i]);
		if(e != nil && e[0] == '!')
			sys->fprint(stderr, "logon: tk: %s: %s\n", cmds[i], e);
	}

	if(logo_g != nil){
		# The brand image is RGBA. Composite it over the background
		# here, once, and hand Tk an opaque image of known geometry.
		flat := display_g.newimage(Rect((0, 0), (logo_g.r.dx(), logo_g.r.dy())), di.chans, 0, bg);
		if(flat != nil){
			flat.draw(flat.r, logo_g, nil, logo_g.r.min);
			logo_g = flat;
		}
		tk->cmd(top, "image create bitmap logo");
		tk->putimage(top, "logo", logo_g, nil);
		tk->cmd(top, "label .f.logo -bd 0 -image logo -bg " + tkcol(bg));
	}
	# The interfaces, one beside the other, the one to start chosen.
	if(len interfaces > 1){
		chosen := choseninterface();
		for(si := 0; si < len interfaces; si++){
			w := ".f.iface.s" + string si;
			tk->cmd(top, "radiobutton " + w + " -variable interface"
				+ " -value " + tk->quote(interfaces[si])
				+ " -text " + tk->quote(interfaces[si])
				+ " -bd 0 -bg " + tkcol(bg) + " -fg " + tkcol(text)
				+ " -activebackground " + tkcol(bg) + " -activeforeground " + tkcol(accent)
				+ " -selectcolor " + tkcol(accent) + bodyf);
			tk->cmd(top, "pack " + w + " -side left -padx 6");
			if(interfaces[si] == chosen)
				tk->cmd(top, w + " invoke");
		}
		showabout();
	}
	# The offer of the face or fingerprint: two buttons, for a touch
	# screen (Enter and Escape answer it too).
	tk->namechan(top, biochan, "bio");
	tk->cmd(top, "frame .f.bio -bg " + tkcol(bg));
	tk->cmd(top, "button .f.bio.yes -text {Yes} -command {send bio yes}" + bodyf);
	tk->cmd(top, "button .f.bio.no -text {Not now} -command {send bio no}" + bodyf);
	tk->cmd(top, "pack .f.bio.yes .f.bio.no -side left -padx 10");

	# There is no window manager to say so: this window has the keyboard.
	tk->cmd(top, "focus -global 1");

	version := rf("/dev/sysctl");
	if(version == nil)
		version = brandname();
	tk->cmd(top, ".b.version configure -text " + tk->quote(version));
	tk->cmd(top, ".b.copy configure -text " + tk->quote(brandcopyright()));
	return 1;
}

#
# Show the state: which widgets are packed and what they say. Every
# state change in the handlers ends by calling this.
#
# The form drawn for its state, an empty password field cleared (a
# password entered and refused, or a new state, leaves passbuf "").
redraw()
{
	if(top == nil)
		return;
	if(state != STATE_LOGIN_FAILED && passbuf == "")
		tk->cmd(top, ".f.pw delete 0 end");
	layout();
}

# A label given text broken between words to fit the window's width (a
# Tk label does not wrap: on a phone a status line ran off both edges).
# Each line is measured in the labels' font: a label's own -actwidth is
# its size when last laid out, and layout() breaks the text while the
# label is unpacked, so it read a stale width and broke nothing.
fitlabel(w, text: string)
{
	if(win_g == nil || (f := labelfont()) == nil){
		tk->cmd(top, w + " configure -text " + tk->quote(text));
		return;
	}
	maxw := win_g.r.dx() - 4*PADDING;
	out := "";
	(nil, paras) := sys->tokenize(text, "\n");
	for(; paras != nil; paras = tl paras){
		line := "";
		(nil, words) := sys->tokenize(hd paras, " ");
		for(; words != nil; words = tl words){
			cand := hd words;
			if(line != "")
				cand = line + " " + hd words;
			if(line != "" && f.width(cand) > maxw){
				out += line + "\n";
				line = hd words;
			}else
				line = cand;
		}
		out += line;
		if(tl paras != nil)
			out += "\n";
	}
	tk->cmd(top, w + " configure -text " + tk->quote(out));
}

labelfont_g: ref Font;

# The font the labels are drawn in (fontopt's choice)
labelfont(): ref Font
{
	if(labelfont_g == nil && display_g != nil){
		if(sys->stat(BODYFONT).t0 >= 0)
			labelfont_g = Font.open(display_g, BODYFONT);
		if(labelfont_g == nil)
			labelfont_g = Font.open(display_g, "*default*");
	}
	return labelfont_g;
}

# The form laid out in its window, the field left as it is: relayout
# calls it when the keyboard on the screen comes or goes, which a key
# typed on the machine's keyboard does (osk hides), and redraw's clear
# took that key out of the field.
layout()
{
	if(top == nil)
		return;

	for(w := list of {".f.logo", ".f.prompt", ".f.pw", ".f.status", ".f.err", ".f.choice", ".f.warn1", ".f.warn2", ".f.iface", ".f.ifabout", ".f.bio"}; w != nil; w = tl w)
		tk->cmd(top, "pack forget " + hd w);

	# Above a keyboard on a small screen (the Pi's 800x480 panel) the
	# logo and the lines along the bottom go: the password field is
	# what must show.
	roomy := win_g == nil || win_g.r.dy() >= ROOMY;
	if(logo_g != nil && roomy)
		tk->cmd(top, "pack .f.logo -side top -pady " + string PADDING);
	if(roomy)
		tk->cmd(top, "pack .b -side bottom -pady " + string PADDING + " -before .f");
	else
		tk->cmd(top, "pack forget .b");

	if(state == STATE_BIOOFFER) {
		fitlabel(".f.prompt", statusmsg);
		tk->cmd(top, "pack .f.prompt -side top -pady 8");
		tk->cmd(top, "pack .f.bio -side top -pady 8");
	} else if(state == STATE_LOGIN_FAILED) {
		# Failed state: show error and choices, no password field
		errline := statusmsg;
		choiceline := "";
		for(si := 0; si < len errline; si++)
			if(errline[si] == '\n') {
				choiceline = errline[si+1:];
				errline = errline[0:si];
				break;
			}
		fitlabel(".f.err", errline);
		tk->cmd(top, "pack .f.err -side top -pady 8");
		if(choiceline != "") {
			fitlabel(".f.choice", choiceline);
			tk->cmd(top, "pack .f.choice -side top -pady 8");
		}
		tk->cmd(top, "pack .f.warn1 .f.warn2 -side top");
	} else {
		prompt := "Password:";
		case state {
		STATE_SETUP_PASS =>
			prompt = "New password:";
		STATE_SETUP_CONFIRM =>
			prompt = "Confirm password:";
		STATE_RECOVERY =>
			prompt = "Recovery passphrase:";
		STATE_FIDOPIN =>
			prompt = "Security key PIN:";
		}
		tk->cmd(top, ".f.prompt configure -text " + tk->quote(prompt));
		tk->cmd(top, "pack .f.prompt -side top -pady 2");
		tk->cmd(top, "pack .f.pw -side top");
		fitlabel(".f.status", statusmsg);
		if(statusmsg != nil && statusmsg != "")
			tk->cmd(top, "pack .f.status -side top -pady " + string PADDING);
		tk->cmd(top, "focus .f.pw");
	}
	# whatever the state: a skip starts the interface chosen too
	if(len interfaces > 1){
		tk->cmd(top, "pack .f.iface -side top -pady " + string PADDING);
		# under it, as the logo goes above a keyboard on a small screen
		if(roomy)
			tk->cmd(top, "pack .f.ifabout -side top");
	}
	tk->cmd(top, "update");
}

# First boot: create secstore account, then unlock.
# Returns nil on success, else what went wrong, for the caller to show.
dosetupandunlock(pass: string): string
{
	statusmsg = "Creating secstore account...";
	redraw();
	err := createsecstoreacct(pass);
	if(err != nil)
		return "Setup failed: " + err;

	statusmsg = "Unlocking (this may take a moment)...";
	redraw();

	err = connectfactotum(pass, "", "");
	if(err == nil)
		unlocked(pass);

	pass = "";

	if(err != nil)
		return err;

	finishunlock();
	return nil;
}

# Normal boot: unlock secstore and load keys.
# Returns 1 on success, 0 on failure.
# 1 if this account has 2FA key-slots (checked locally, before secstore).
accountis2fa(): int
{
	ts := load Twofaslot Twofaslot->PATH;
	if(ts == nil)
		return 0;
	ts->init();
	u := username();
	if(u == nil)
		return 0;
	return ts->is2fa(u);
}

dounlock(): int
{
	if(passbuf == nil || passbuf == "") {
		statusmsg = "Password required";
		redraw();
		return 0;
	}

	# 2FA accounts: collect the security-key PIN (UV / AAL3) before unlocking.
	# Blank PIN is fine for touch-only keys; legacy accounts unlock directly.
	if(accountis2fa()){
		savedloginpass = passbuf;
		passbuf = "";
		state = STATE_FIDOPIN;
		statusmsg = "Enter your security key PIN (blank if none)";
		return 2;
	}

	statusmsg = "Unlocking (this may take a moment)...";
	redraw();

	err := connectfactotum(passbuf, "", "");

	# Establish secstore save-back path so future keys persist
	if(err == nil)
		unlocked(passbuf);

	passbuf = "";	# zero password

	if(err != nil) {
		statusmsg = err;
		redraw();
		return 0;
	}

	finishunlock();
	return 1;
}

# The keys are in factotum: have it save to the secstore from here on.
# If saving cannot be arranged the user is told, for long enough to
# read: the keys are loaded all the same.  (A file was also left in
# /tmp to say an unlock had happened; anything could make it, it
# outlived the boot, and its readers ask /mnt/factotum/secstore now.)
unlocked(pass: string): string
{
	serr := nosave;
	if(serr == nil)
		serr = enablesecstoresave(pass);
	if(serr != nil && top != nil){
		statusmsg = "Unlocked. Keys added now will not be saved: " + serr;
		redraw();
		sys->sleep(3000);
	}
	return serr;
}

unlock(addr, pass: string): (string, string)
{
	if(sys == nil){
		sys = load Sys Sys->PATH;
		stderr = sys->fildes(2);
		kr = load Keyring Keyring->PATH;
		secstore = load Secstore Secstore->PATH;
		factotum = load Factotum Factotum->PATH;
	}
	if(addr != nil)
		secstoreaddr = addr;
	err := connectfactotum(pass, "", "");
	if(err != nil)
		return (err, nil);
	return (nil, unlocked(pass));
}

# The user this is, or nil.  It was "inferno" when /dev/user could not
# be read: another account's name, unlocked or made without a word.
username(): string
{
	u := rf("/dev/user");
	if(u == nil)
		sys->fprint(stderr, "logon: cannot read /dev/user: %r\n");
	return u;
}

# Post-unlock status. logon exits right after this and its last drawn frame
# lingers on screen while lucifer + the veltro tools boot (a few seconds), so
# leave the user on "Starting desktop..." rather than a frozen "Unlocked".
finishunlock()
{
	statusmsg = "Unlocked";
	redraw();
	statusmsg = "Starting desktop...";
	redraw();
}

connectfactotum(pass, recoverypass, fidopin: string): string
{
	current2fadkhex = "";	# set below only if a 2FA slot unlock yields the DK
	if(secstore == nil)
		return "secstore module not loaded";
	secstore->init();
	if(factotum == nil)
		return "factotum module not loaded";
	factotum->init();

	user := username();
	if(user == nil)
		return "cannot tell who the user is (/dev/user)";

	# every key the password gives, for an account and files of any
	# version (secstore(2))
	c := secstore->mkcreds(user, pass);

	# Whatever the server sends, the answer is a string for the screen:
	# an exception here went up through the input loop and out of init.
	err: string;
	{
		err = connectfactotum1(user, recoverypass, fidopin, c);
	} exception e {
	"*" =>
		err = "secstore: " + e;
	}
	# the keys made from the password are done with, however it went
	secstore->erasecreds(c);
	return err;
}

#
# The key file, if it opened under keys of the old form (SGCM2, its
# root of HMAC-SHA256: secstore(2)), written again in the new under
# root and replaced: the account's files move at its next login.  The
# new file is opened again before it is stored, and the old one is
# replaced only by a store the server says it took.
#
movefile(conn: ref Dial->Connection, name: string, plaintext, root: array of byte)
{
	nf := secstore->encrypt3(plaintext, root);
	if(nf == nil)
		return;
	back := secstore->decrypt3(nf, root, nil, nil);
	same := back != nil && len back == len plaintext;
	for(i := 0; same && i < len back; i++)
		if(back[i] != plaintext[i])
			same = 0;
	if(back != nil)
		secstore->erasekey(back);
	if(!same){
		sys->fprint(stderr, "logon: %s not moved to the new form: it did not read back\n", name);
		return;
	}
	if(secstore->putfile(conn, name, nf) < 0)
		sys->fprint(stderr, "logon: %s not moved to the new form: %r\n", name);
	else
		sys->fprint(stderr, "logon: %s moved to the new form (SGCM3)\n", name);
}

connectfactotum1(user, recoverypass, fidopin: string, c: ref Secstore->Creds): string
{
	# version 6 of the exchange; an account at an older version is
	# moved to it by this login (secstore(2))
	(conn, nil, diag) := secstore->connect6(secstoreaddr, c);
	if(conn == nil) {
		if(diag != nil)
			return "secstore: " + diag;
		return sys->sprint("secstore: %r");
	}

	(file, absent, ferr) := secstore->fetch(conn, "factotum", 0);

	# An account with nothing stored yet has no file, and the server says
	# so.  A file that could not be read is another matter: it was taken
	# for the same, the login "succeeded" with no keys, and the next key
	# added was saved over the file that had not been read.  It is a
	# failed unlock, and nothing is saved over what was not read.
	if(absent) {
		developers(conn, c.root6);
		secstore->bye(conn);
		sys->fprint(stderr, "logon: secstore has no factotum file for %s (a new account)\n", user);
		return nil;
	}
	if(ferr != nil){
		secstore->bye(conn);
		return "secstore: cannot read the keys: " + ferr;
	}
	if(len file == 0){
		secstore->bye(conn);
		return "secstore: the key file is empty (damaged); remove it with auth/secstore d factotum to start again";
	}

	# 2FA accounts encrypt the factotum blob under a data key wrapped in
	# YubiKey/recovery key-slots; legacy password-only accounts have no slots
	# and take the unchanged path below. Strictly additive — no slots, no change.
	plaintext, vaultdk: array of byte;
	twofaslot := load Twofaslot Twofaslot->PATH;
	is2fa := 0;
	if(twofaslot != nil){
		twofaslot->init();
		is2fa = twofaslot->is2fa(user);
	}
	if(is2fa){
		# Try the present YubiKey (touch); if recoverypass is given, unlock()
		# also tries the recovery slot.
		(dk, unlockerr) := twofaslot->unlock(user, c, recoverypass, fidopin);	# touch + (FIDO PIN if UV)
		if(dk != nil){
			plaintext = secstore->decrypt3(file, dk, nil, nil);
			if(plaintext != nil){
				vaultdk = dk;
				current2fadkhex = tohex(dk);	# retain DK so save-back stays DK-encrypted (no downgrade)
				# the vault has been read under the data key: from
				# now nothing under the password alone is the vault
				twofaslot->markenrolled(user);
				# a vault of the old form (SGCM2) is written again in
				# the new, under the same data key; the server takes
				# it from a session that has shown the vault key
				if(!secstore->iscurrent(file)){
					(nil, verr) := secstore->showvault(conn, secstore->vaultkey(dk));
					if(verr == nil)
						movefile(conn, "factotum", plaintext, dk);
				}
			}
		}
		# A vault still under the password is taken only while the
		# second factor is being enrolled or disabled (twofaslot's
		# state: an enrolment or a disable that stopped part way, or an
		# account whose vault has never yet been read under its data
		# key).  It was taken whenever it decrypted: whoever had the
		# password could store a vault of their own under it, and it
		# was loaded with no second factor.
		st := twofaslot->state(user);
		if(plaintext == nil && (st == "enrolling" || st == "disabling"))
			(plaintext, nil) = secstore->openfile(file, c);
		if(plaintext == nil){
			secstore->bye(conn);
			if(recoverypass == ""){
				# NEEDRECOVERY tells logon to prompt for the recovery passphrase.
				# Suffix the actual derive error so the screen can show "PIN
				# invalid" / "PIN blocked" instead of leaving the user guessing.
				if(unlockerr != nil && unlockerr != "")
					return "NEEDRECOVERY:" + unlockerr;
				return "NEEDRECOVERY";
			}
			return "recovery passphrase did not unlock";
		}
	}else{
		# SGCM3 under the version 6 root, or SGCM2 under the old root,
		# which this login moves to the new; an older file is moved by
		# auth/secstore m, with the password (secstore(2))
		current: int;
		(plaintext, current) = secstore->openfile(file, c);
		if(plaintext == nil){
			secstore->bye(conn);
			if(!secstore->iscurrent(file) && !(len file >= 6 && string file[0:6] == "SGCM2\n"))
				return "the keys are in an old format: move them with auth/secstore m factotum";
			return "wrong password";
		}
		if(!current)
			movefile(conn, "factotum", plaintext, c.root6);
	}

	# Parse key lines and add to running factotum
	lines := string plaintext;
	secstore->erasekey(plaintext);

	fd := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
	if(fd == nil){
		secstore->bye(conn);
		return sys->sprint("cannot open factotum: %r");
	}

	nloaded := nrefused := 0;
	refused := array[0] of byte;
	line := "";
	for(i := 0; i <= len lines; i++) {
		if(i < len lines && lines[i] != '\n') {
			line[len line] = lines[i];
			continue;
		}
		if(len line > 4 && line[0:4] == "key ") {
			b := array of byte line;
			if(sys->write(fd, b, len b) == len b)
				nloaded++;
			else {
				sys->fprint(stderr, "logon: factotum refused a key: %r\n");
				nrefused++;
				r := array[len refused + len b + 1] of byte;
				r[0:] = refused;
				r[len refused:] = b;
				r[len r - 1] = byte '\n';
				secstore->erasekey(refused);
				refused = r;
			}
			secstore->erasekey(b);
		}
		line = "";
	}

	# factotum saves the keys it holds over the file these came from, so
	# one it refused (its rules grow stricter: a control character in a
	# password was once taken) would be gone at the next save, a line on
	# the console its only trace.  It is kept in a file of its own first;
	# if it cannot be, nothing is saved this session.
	nosave = nil;
	if(nrefused > 0) {
		root := c.root6;
		e: string;
		if(vaultdk != nil) {
			root = vaultdk;
			(nil, e) = secstore->showvault(conn, secstore->vaultkey(vaultdk));
		}
		if(e == nil)
			e = secstore->keep(conn, REFUSED, refused, root);
		if(e == nil)
			sys->fprint(stderr, "logon: %d of the keys refused, kept in secstore's file %s\n", nrefused, REFUSED);
		else {
			nosave = sys->sprint("%d of the keys in secstore are not taken by this version, and could not be kept apart: %s", nrefused, e);
			sys->fprint(stderr, "logon: %s\n", nosave);
		}
	}
	secstore->erasekey(refused);
	droot := c.root6;
	if(vaultdk != nil)
		droot = vaultdk;
	developers(conn, droot);
	secstore->bye(conn);

	sys->fprint(stderr, "logon: loaded %d keys from secstore\n", nloaded);

	return nil;
}

# the developers the owner trusts besides InferNode's releases (sign(3)): their
# keys go in the kernel now
developers(conn: ref Dial->Connection, root: array of byte)
{
	d := load Developers Developers->PATH;
	if(d == nil)
		return;
	d->init();
	dir := "/usr/inferno/dist";
	env := load Env Env->PATH;
	str := load String String->PATH;
	if(env != nil && str != nil){
		l := str->unquoted(env->getenv("distdir"));
		if(l != nil && hd l != "")
			dir = hd l;
	}
	(who, err) := d->grant(dir, conn, root);
	for(; who != nil; who = tl who)
		sys->fprint(stderr, "logon: programs signed by %s are trusted too\n", hd who);
	if(err != nil)
		sys->fprint(stderr, "logon: trusted developers: %s\n", err);
}

createsecstoreacct(pass: string): string
{
	if(secstore == nil)
		return "secstore module not loaded";
	secstore->init();

	user := username();
	if(user == nil)
		return "cannot tell who the user is (/dev/user)";

	storedir := "/usr/inferno/secstore";
	userdir := storedir + "/" + user;

	# Every directory on the way, not only the last two: a Pi card's
	# usr/ starts empty, and /usr/inferno itself did not exist, so the
	# first boot's account could not be made ("'/usr/inferno' does not
	# exist"). A hosted tree has them all already; creating one that
	# exists fails harmlessly, which is why only the last is checked.
	for(d := "/usr/inferno" :: storedir :: nil; d != nil; d = tl d)
		sys->create(hd d, Sys->OREAD, Sys->DMDIR | 8r700);
	fd := sys->create(userdir, Sys->OREAD, Sys->DMDIR | 8r700);
	if(fd == nil)
		return sys->sprint("can't create %s: %r", userdir);
	fd = nil;

	# version 6's verifier: from the file key's root (PBKDF2-HMAC-SHA-384),
	# so that a guess costs as much against it as against the files
	# (secstore(2))
	rootkey := secstore->mkfilekey6(user, pass);
	pwhash6 := secstore->mkseckey6(rootkey);
	secstore->erasekey(rootkey);
	hexHi := secstore->mkverifier(user, "secstore6", pwhash6);
	secstore->erasekey(pwhash6);
	if(hexHi == nil)
		return "can't make the verifier";

	pakpath := userdir + "/PAK";
	fd = sys->create(pakpath, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("can't create %s: %r", pakpath);
	# all of it or no account: a verifier cut short is an account nobody
	# can log in to, and the write's result was not looked at
	b := array of byte (secstore->formatverifier("secstore6", hexHi) + "\n");
	if(sys->write(fd, b, len b) != len b){
		e := sys->sprint("can't write %s: %r", pakpath);
		fd = nil;
		sys->remove(pakpath);
		return e;
	}
	fd = nil;

	sys->fprint(stderr, "logon: secstore account created for %s\n", user);
	return nil;
}

#
# Tell running factotum to use secstore for persistence.
# This enables the save-back path so new keys are persisted.
#
tohex(a: array of byte): string
{
	h := "0123456789abcdef";
	s := "";
	for(i := 0; i < len a; i++){
		s[len s] = h[(int a[i] >> 4) & 16rf];
		s[len s] = h[int a[i] & 16rf];
	}
	return s;
}

#
# Returns nil, or why factotum will not be saving.
#
# The line is "secstore addr user password [datakey]", which factotum
# splits at blanks: a password with a blank in it reached factotum as
# its first word, every save was then a failed login at the server, and
# the account locked itself out.  Such a password goes quoted (as %q
# writes it) under the verb secstoreq, which splits as the shell does; a
# factotum that does not know the verb refuses the line, and saving is
# then off rather than wrong.
#
enablesecstoresave(pass: string): string
{
	user := username();
	if(user == nil)
		return "cannot tell who the user is (/dev/user)";

	# For a 2FA account, hand factotum the data key so its save-back stays
	# DK-encrypted (auth still uses the password). Ordinary accounts pass no
	# DK and factotum encrypts under the password-derived root key as before.
	cmd: string;
	if(needsquote(pass))
		cmd = sys->sprint("secstoreq %s %s %q", secstoreaddr, user, pass);
	else
		cmd = "secstore " + secstoreaddr + " " + user + " " + pass;
	dk := current2fadkhex != "";
	if(dk)
		cmd += " " + current2fadkhex;
	current2fadkhex = "";
	fd := sys->open("/mnt/factotum/ctl", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("cannot open factotum: %r");
	b := array of byte cmd;
	for(i := 0; i < len cmd; i++)
		cmd[i] = 0;
	n := sys->write(fd, b, len b);
	e := sys->sprint("%r");
	secstore->erasekey(b);
	if(n != len b){
		sys->fprint(stderr, "logon: secstore save-back not enabled: %s\n", e);
		if(needsquote(pass))
			return "this factotum does not take a password with a blank in it (" + e + ")";
		return e;
	}
	if(dk)
		sys->fprint(stderr, "logon: secstore save-back enabled (DK-encrypted)\n");
	else
		sys->fprint(stderr, "logon: secstore save-back enabled\n");
	return nil;
}

# a password factotum's split at blanks would not leave whole
needsquote(pass: string): int
{
	for(i := 0; i < len pass; i++)
		if(pass[i] == ' ' || pass[i] == '\t')
			return 1;
	return 0;
}

# Check if factotum already has keys (e.g. loaded via -S -P in profile)
factotumhaskeys(): int
{
	fd := sys->open("/mnt/factotum/ctl", Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	return n > 0;
}

secstoreacctexists(): int
{
	user := username();
	if(user == nil)
		return 0;
	(ok, nil) := sys->stat("/usr/inferno/secstore/" + user + "/PAK");
	return ok >= 0;
}

loadpng(path: string): ref Image
{
	if(bufio == nil || display_g == nil)
		return nil;
	readpng := load RImagefile RImagefile->READPNGPATH;
	remap := load Imageremap Imageremap->PATH;
	if(readpng == nil || remap == nil)
		return nil;
	readpng->init(bufio);
	remap->init(display_g);
	fd := bufio->open(path, Bufio->OREAD);
	if(fd == nil)
		return nil;
	(raw, nil) := readpng->read(fd);
	if(raw == nil)
		return nil;
	(img, nil) := remap->remap(raw, display_g, 0);
	return img;
}

# Product name, from /lib/lucifer/brand/name (default "InferNode").
brandname(): string
{
	n := rf("/lib/lucifer/brand/name");
	if(n == nil)
		return "InferNode";
	return n;
}

# Footer copyright, from /lib/lucifer/brand/copyright (built-in default below).
brandcopyright(): string
{
	c := rf("/lib/lucifer/brand/copyright");
	if(c == nil)
		return "© 2026 InferNode.io";
	return c;
}

# The login picture: the theme's own (login-screen-<theme>.png, the
# same artwork in the colour of its toolbar logo) if it has one, else
# Brimstone's.
logopath(): string
{
	path := "/lib/lucifer/login-screen.png";
	name := rf("/lib/lucifer/theme/current");
	if(name != nil && name != "brimstone"){
		tpath := "/lib/lucifer/login-screen-" + name + ".png";
		if((fd := sys->open(tpath, Sys->OREAD)) != nil){
			fd = nil;
			path = tpath;
		}
	}
	return path;
}

rf(name: string): string
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	while(n > 0 && (buf[n-1] == byte '\n' || buf[n-1] == byte ' '))
		n--;
	if(n == 0)
		return nil;
	return string buf[0:n];
}
