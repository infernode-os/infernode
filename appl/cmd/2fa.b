implement Cmd2fa;

#
# 2fa — enroll / manage YubiKey-gated secstore login (the strong, key-slot mode).
# See docs/second-factor-auth.md. Run after a normal login (secstored up).
#
#   2fa status     show whether this account is 2FA + whether a key is present
#   2fa enroll     bind the present security key + a recovery passphrase (strong:
#                  login then needs the key, or the recovery passphrase)
#   2fa addkey     add a backup/second key (insert it; authorize with the
#                  recovery passphrase) so losing one key doesn't lock you out
#   2fa disable    revert this account to password-only
#
# The recovery passphrase is the anti-lockout net — store it in your vault.
#
include "sys.m";
	sys: Sys;
include "draw.m";
include "dial.m";
include "keyring.m";
include "security.m";
	random: Random;
	login: Login;
include "secstore.m";
include "twofa.m";
	twofa: Twofa;
include "twofaslot.m";
	ts: Twofaslot;
include "audit.m";
	audit: Audit;

Cmd2fa: module { init: fn(ctxt: ref Draw->Context, argv: list of string); };

stderr: ref Sys->FD;

# auditlog seals one identity-lifecycle event to the tamper-evident
# audit log (AU-2). Loosely coupled: a no-op if auditfs is not mounted.
auditlog(event, msg: string)
{
	if(audit != nil)
		audit->log("2fa", event, msg);
}

# auditgate is the fail-closed check run BEFORE a lifecycle operation
# (enroll/addkey/disable): if this install opted into auditing, the
# operation must be auditable — refuse when the sink can't take the
# record, rather than mutate identity state un-audited. Checked up
# front because these operations cannot be undone to satisfy the log.
auditgate(): string
{
	(rc, nil) := sys->stat(Audit->ONFILE);
	if(rc != 0)
		return nil;	# auditing not opted in: nothing required
	fd := sys->open(Audit->LOGFILE, Sys->OWRITE);
	if(fd == nil)
		return "auditing is required on this system but /mnt/audit/log is not writable";
	return nil;
}

# A secret typed with the console's echo off (login(2)'s readsecret).
# Nothing typed is "", which the PIN may be; a console whose echo cannot
# be turned off, or one that ends, stops the command before it has
# changed anything.
prompt(msg: string): string
{
	(b, err) := login->readsecret(sys->fildes(0), msg);
	if(err != nil){
		sys->fprint(stderr, "2fa: %s\n", err);
		raise "fail:no input";
	}
	s := string b;
	login->zero(b);
	return s;
}

# 32 random bytes for a key's salt, or nil and why.  randombuf raises
# when the generator has nothing to give (it returned zeros, and a salt
# of zeros was used); the exception ended the command with no word.
newsalt(): (array of byte, string)
{
	{
		salt := random->randombuf(Random->ReallyRandom, 32);
		if(salt == nil || len salt != 32)
			return (nil, "the random number generator gave nothing");
		return (salt, nil);
	} exception e {
	"random:*" =>
		return (nil, e);
	}
}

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
	return string buf[0:n];
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	random = load Random Random->PATH;
	login = load Login Login->PATH;
	twofa = load Twofa Twofa->PATH;
	ts = load Twofaslot Twofaslot->PATH;
	if(ts == nil || twofa == nil || login == nil){
		sys->fprint(stderr, "2fa: cannot load modules: %r\n");
		raise "fail:error";
	}
	twofa->init();
	ts->init();
	# Optional: emit identity-lifecycle events to the audit log when present.
	audit = load Audit Audit->PATH;
	if(audit != nil)
		audit->init();

	user := rf("/dev/user");
	if(user == nil)
		user = "inferno";

	cmd := "status";
	if(tl argv != nil)
		cmd = hd tl argv;

	case cmd {
	"status" =>
		sys->print("account %s: 2fa-enrolled=%d  key-present=%d\n",
			user, ts->is2fa(user), twofa->available());
	"disable" or "enroll" or "addkey" =>
		if((ge := auditgate()) != nil){
			sys->fprint(stderr, "2fa %s: %s\n", cmd, ge);
			raise "fail:audit required";
		}
		docmd(cmd, user);
	* =>
		sys->fprint(stderr, "usage: 2fa [status|enroll|addkey|disable]\n");
		raise "fail:usage";
	}
}

docmd(cmd, user: string)
{
	case cmd {
	"disable" =>
		dpass := prompt("secstore password: ");
		drec := prompt("recovery passphrase (blank if the key is present): ");
		dpin := prompt("FIDO2 PIN (blank for touch-only): ");
		e := ts->disable(user, dpass, drec, dpin);
		if(e == nil){
			auditlog("disable", "user="+user);
			sys->print("2fa disabled for %s (password-only)\n", user);
		}else{
			sys->fprint(stderr, "2fa disable: %s\n", e);
			raise "fail:error";
		}
	"enroll" =>
		doenroll(user);
	"addkey" =>
		doaddkey(user);
	}
}

doenroll(user: string)
{
	if(!twofa->available()){
		sys->fprint(stderr, "2fa: no security key present — insert your YubiKey first\n");
		raise "fail:error";
	}
	sys->print("Insert ONLY the key to enroll (unplug any others, or enrollment fails).\n");
	pass := prompt("secstore password: ");
	if(pass == ""){
		sys->fprint(stderr, "2fa: password required\n");
		raise "fail:error";
	}
	recpass := prompt("recovery passphrase (anti-lockout, store in vault): ");
	if(recpass == ""){
		sys->fprint(stderr, "2fa: recovery passphrase required\n");
		raise "fail:error";
	}
	# typed unseen, and a slip in it would be found only on the day the
	# key is lost
	if(prompt("recovery passphrase again: ") != recpass){
		sys->fprint(stderr, "2fa: the two recovery passphrases differ: nothing changed\n");
		raise "fail:error";
	}
	fidopin := prompt("FIDO2 PIN (UV / AAL3; blank = touch-only): ");

	sys->print("Creating a credential on the present key — touch it when it blinks...\n");
	(cred, ce) := twofa->enroll(fidopin);
	if(ce != nil){
		sys->fprint(stderr, "2fa: enroll credential failed: %s\n", ce);
		raise "fail:error";
	}
	(salt, serr) := newsalt();
	if(salt == nil){
		sys->fprint(stderr, "2fa: cannot generate salt: %s\n", serr);
		raise "fail:error";
	}
	keys: list of (string, string, string);
	keys = ("key", cred, tohex(salt)) :: nil;

	sys->print("Binding the key and writing slots — touch the key again...\n");
	err := ts->enroll(user, pass, recpass, keys, fidopin);
	if(err != nil){
		sys->fprint(stderr, "2fa: enroll failed: %s\n", err);
		raise "fail:error";
	}
	auditlog("enroll", "user="+user);
	sys->print("2FA enrolled for %s. Login now requires this key (or the recovery passphrase).\n", user);
}

doaddkey(user: string)
{
	if(!ts->is2fa(user)){
		sys->fprint(stderr, "2fa: account is not 2FA — run '2fa enroll' first\n");
		raise "fail:error";
	}
	if(!twofa->available()){
		sys->fprint(stderr, "2fa: insert the BACKUP security key first\n");
		raise "fail:error";
	}
	sys->print("Insert ONLY the backup key (unplug the others, or it fails).\n");
	pass := prompt("secstore password: ");
	if(pass == ""){
		sys->fprint(stderr, "2fa: password required\n");
		raise "fail:error";
	}
	recpass := prompt("recovery passphrase (authorizes adding a key): ");
	if(recpass == ""){
		sys->fprint(stderr, "2fa: recovery passphrase required\n");
		raise "fail:error";
	}
	newpin := prompt("FIDO2 PIN for the BACKUP key (UV / AAL3; blank = touch-only): ");

	sys->print("Creating a credential on the BACKUP key — touch it when it blinks...\n");
	(cred, ce) := twofa->enroll(newpin);
	if(ce != nil){
		sys->fprint(stderr, "2fa: backup credential failed: %s\n", ce);
		raise "fail:error";
	}
	(salt, serr) := newsalt();
	if(salt == nil){
		sys->fprint(stderr, "2fa: cannot generate salt: %s\n", serr);
		raise "fail:error";
	}
	sys->print("Binding the backup key — touch it again...\n");
	err := ts->addkey(user, pass, recpass, cred, tohex(salt), newpin);
	if(err != nil){
		sys->fprint(stderr, "2fa: addkey failed: %s\n", err);
		raise "fail:error";
	}
	sys->print("Backup key added for %s. Either key (+ password) now unlocks login.\n", user);
}
