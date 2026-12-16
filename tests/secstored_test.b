implement SecstoredTest;

#
# auth/secstored through secstore(2), on a store and a port of the
# test's own.
#
#   - "GET ." answered the directory's own bytes (stat(5) entries, the
#     verifier's among them); it is a listing now, a line a file, with
#     the file's SHA-256.
#   - any file that could not be opened was answered -1, "no such
#     file": one that was there and could not be read looked like an
#     account with nothing stored, and the client then saved over it.
#   - PAK, the verifier, was a file like any other: GET gave it, and
#     PUT and RM replaced and removed it.
#   - the verifier was made from one SHA-256 of the password, so
#     whoever read the store tried passwords against it for an
#     exponentiation each, some hundredth of the cost of trying one
#     against a file (100000 HMACs).  Version 4's is made from the file
#     key's root; an account at an older version is moved by its next
#     login, and is at version 4 alone from the one after.
#   - a store or a remove was never answered, so a refusal could not be
#     said: version 4's are.
#   - with a second factor enrolled, the password alone still stored
#     and removed the vault: the server now keeps the hash of the
#     vault key, and changes an enrolled account's files only in a
#     session that has shown the key.
#   - version 4's exchange was a PAK over a 2048-bit group alone: a
#     party that could take logarithms (a quantum computer) tried
#     passwords against a login it had recorded.  Version 5 has the
#     account's version 4 verifier and runs an ML-KEM-1024 encapsulation
#     beside the PAK, its proofs and session from both secrets by
#     SHA-384 (secstore(2)'s PAK5); version 4's exchange is not spoken,
#     and in CNSA mode version 6, with version 5's exchange only to
#     move an account at version 4 (one at 3 is refused, saying how).
#   - an account was whatever directory the claimed name opened: on a
#     host whose file names fold case alice, Alice and aLICE are one
#     directory, and each spelling had its own count of attempts.  An
#     account's name is now its directory's name as the store lists
#     it.  Linux folds nothing, so Alias serves the store through a 9P
#     view of the test's own that opens a name in any case, and with
#     dots after it, and lists the names kept, as such a host does.
#   - the lockout counted an attempt when it failed, after the reads
#     that wait on the client: connections opened together all passed
#     the check before any had failed, and as many guesses were had a
#     cooldown as connections were opened.  An attempt is counted when
#     it is asked now, and uncounted when it proves the password.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "dial.m";
include "keyring.m";
	kr: Keyring;
	IPint: import kr;
include "encoding.m";
	base64: Encoding;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;
include "secstore.m";
	secstore: Secstore;
include "testing.m";
	testing: Testing;
	T: import testing;

SecstoredTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/secstored_test.b";

passed := 0;
failed := 0;
skipped := 0;

store: string;
addr: string;
srvgrp := -1;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

has(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

mkdir(d: string): int
{
	return sys->create(d, Sys->OREAD, Sys->DMDIR|8r700) != nil;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

writefile(f: string, b: array of byte): int
{
	fd := sys->create(f, Sys->OWRITE, 8r600);
	if(fd == nil)
		return -1;
	return sys->write(fd, b, len b);
}

# The keys a password gives, kept: the file key's root is 100000 HMACs.
Keys: adt {
	user, pass:	string;
	v1, v3, v4, root:	array of byte;
};
keycache: list of ref Keys;

keys(user, pass: string): ref Keys
{
	for(l := keycache; l != nil; l = tl l)
		if((hd l).user == user && (hd l).pass == pass)
			return hd l;
	k := ref Keys(user, pass, secstore->mkseckey(pass), secstore->mkseckey2(pass), nil, secstore->mkfilekey3(user, pass));
	k.v4 = secstore->mkseckey4(k.root);
	keycache = k :: keycache;
	return k;
}

# an account, its verifier of the version given, as secstore-setup makes it
account(t: ref T, user, pass, version: string)
{
	k := keys(user, pass);
	h := k.v4;
	case version {
	"secstore" =>
		h = k.v1;
	"secstore3" =>
		h = k.v3;
	"secstore6" =>
		h = secstore->mkseckey6(secstore->mkfilekey6(user, pass));
	}
	hexHi := secstore->mkverifier(user, version, h);
	if(hexHi == nil)
		t.fatal("no verifier for " + version);
	mkdir(store + "/" + user);
	if(writefile(store + "/" + user + "/PAK", array of byte (secstore->formatverifier(version, hexHi) + "\n")) < 0)
		t.fatal(sys->sprint("can't write %s's PAK: %r", user));
}

# a version 4 login (moving the account if it must be)
login(user, pass: string): (ref Dial->Connection, string)
{
	k := keys(user, pass);
	(conn, nil, diag) := secstore->connect4(addr, user, k.v1, k.v3, k.v4);
	return (conn, diag);
}

# a login as a client before version 4 makes it
oldlogin(user, pass: string): (ref Dial->Connection, string)
{
	k := keys(user, pass);
	(conn, nil, diag) := secstore->connect2(addr, user, k.v1, k.v3);
	return (conn, diag);
}

mustlogin(t: ref T, user, pass: string): ref Dial->Connection
{
	(conn, diag) := login(user, pass);
	if(conn == nil)
		t.fatal(sys->sprint("can't log in as %s: %s", user, diag));
	return conn;
}

put(conn: ref Dial->Connection, name, text: string): string
{
	if(secstore->putfile(conn, name, array of byte text) < 0)
		return sys->sprint("%r");
	return nil;
}

get(conn: ref Dial->Connection, name: string): string
{
	(f, absent, err) := secstore->fetch(conn, name, 0);
	if(absent)
		return "ABSENT";
	if(err != nil)
		return "ERROR: " + err;
	return string f;
}

testListing(t: ref T)
{
	account(t, "lister", "lister's password", "secstore4");
	conn := mustlogin(t, "lister", "lister's password");
	t.assertnil(put(conn, "factotum", "key one\n"), "a file is stored");
	t.assertnil(put(conn, "notes", "0123456789"), "and another");
	(l, err) := secstore->files(conn);
	t.assert(err == nil && len l == 2, sys->sprint("the account's two files are listed: %d %s", len l, err));
	for(; l != nil; l = tl l){
		(name, size, date, hash, raw) := hd l;
		text := "key one\n";
		if(name == "notes")
			text = "0123456789";
		else
			t.assertseq(name, "factotum", "a listed name");
		t.asserteq(size, len text, name + ": its size");
		t.asserteq(len date, 24, name + ": a date of 24 characters: " + date);
		b := array of byte text;
		d := array[Keyring->SHA256dlen] of byte;
		kr->sha256(b, len b, d, nil);
		t.assertseq(hash, base64->enc(d), name + ": its hash is the SHA-256 of the file");
		t.asserteq(len raw, Keyring->SHA256dlen, name + ": decoded");
	}
	secstore->bye(conn);
}

testAbsentOrError(t: ref T)
{
	account(t, "reader", "reader's password", "secstore4");
	conn := mustlogin(t, "reader", "reader's password");
	t.assertseq(get(conn, "nosuchfile"), "ABSENT", "a file the account does not have is absent");
	# a file that is there and is not served: too long, and a directory
	long := array[Secstore->Maxfilesize + 1] of {* => byte 16r78};
	writefile(store + "/reader/toolong", long);
	mkdir(store + "/reader/adir");
	r := get(conn, "toolong");
	t.assert(has(r, "ERROR"), "a file too long to send is an error, not absent and not a piece of it: " + r[0:40]);
	r = get(conn, "adir");
	t.assert(has(r, "ERROR"), "a directory is an error, not its bytes: " + r[0:10]);
	t.assertnil(put(conn, "after", "still in step"), "and the session goes on");
	t.assertseq(get(conn, "after"), "still in step", "in step");
	secstore->bye(conn);
}

testReserved(t: ref T)
{
	account(t, "owner", "owner's password", "secstore4");
	pak := readfile(store + "/owner/PAK");
	conn := mustlogin(t, "owner", "owner's password");
	names := array[] of {"PAK", "PAK.new", "VAULTKEY", "2fa", ".new.factotum", ".hidden"};
	for(i := 0; i < len names; i++){
		n := names[i];
		r := get(conn, n);
		t.assert(has(r, "ERROR"), n + " is not fetched: " + r);
		e := put(conn, n, "secstore4 AAAA\n");
		t.assert(e != nil, n + " is not stored");
		t.asserteq(secstore->remove(conn, n), -1, n + " is not removed");
	}
	t.assertseq(readfile(store + "/owner/PAK"), pak, "the verifier is as it was");
	bad := array[] of {"a b", "a/b", "..", "a\tb", ""};
	for(i = 0; i < len bad; i++)
		t.assert(put(conn, bad[i], "x") != nil, sys->sprint("%q is no file's name", bad[i]));
	t.assertnil(put(conn, "plain", "x"), "a plain name is still stored");
	t.asserteq(secstore->remove(conn, "plain"), 0, "and removed");
	t.asserteq(secstore->remove(conn, "plain"), -1, "a remove of what is not there is refused");
	t.assert(has(sys->sprint("%r"), "does not exist"), sys->sprint("saying so: %r"));
	secstore->bye(conn);
	(l, nil) := secstore->files(mustlogin(t, "owner", "owner's password"));
	t.assert(l == nil, "and the listing has none of them");
}

testVersion4(t: ref T)
{
	# a new account is at version 4
	account(t, "newer", "newer's password", "secstore4");
	(conn, diag) := login("newer", "newer's password");
	t.assert(conn != nil, "a version 4 account logs in: " + diag);
	secstore->bye(conn);
	(conn, diag) = login("newer", "another password");
	t.assert(conn == nil, "and not with another password: " + diag);
	(conn, diag) = oldlogin("newer", "newer's password");
	t.assert(conn == nil && has(diag, "version"), "a client that knows nothing of version 4 is told the version: " + diag);

	# an account at version 3 is moved by a login
	vers := array[] of {"secstore3", "secstore"};
	for(i := 0; i < len vers; i++){
		user := "mover" + string i;
		pass := user + "'s password";
		account(t, user, pass, vers[i]);
		pakfile := store + "/" + user + "/PAK";
		was := readfile(pakfile);
		(conn, diag) = login(user, pass);
		t.assert(conn != nil, "a " + vers[i] + " account logs in: " + diag);
		pak := readfile(pakfile);
		t.assert(has(pak, "secstore4 "), "and has a version 4 verifier");
		# the old one beside it, until a version 4 login has worked:
		# this login's second half was one
		t.assert(!has(pak, was[0:len was-1]), "and after that login's second step, at version 4, the old verifier is gone");
		t.assertnil(put(conn, "factotum", "moved\n"), "the session it is given stores");
		secstore->bye(conn);
		(conn, diag) = oldlogin(user, pass);
		t.assert(conn == nil, "the old verifier no longer logs in: " + diag);
		(conn, diag) = login(user, pass);
		t.assert(conn != nil && get(conn, "factotum") == "moved\n", "and version 4 does: " + diag);
		secstore->bye(conn);
	}

	# an account whose verifier was being replaced when its machine
	# stopped: PAK gone, PAK.new there
	account(t, "halfway", "halfway's password", "secstore4");
	nd := sys->nulldir;
	nd.name = "PAK.new";
	if(sys->wstat(store + "/halfway/PAK", nd) < 0)
		t.fatal(sys->sprint("can't rename PAK: %r"));
	(conn, diag) = login("halfway", "halfway's password");
	t.assert(conn != nil, "an account left with only PAK.new logs in: " + diag);
	secstore->bye(conn);
	t.assert(readfile(store + "/halfway/PAK") != nil && readfile(store + "/halfway/PAK.new") == nil, "its verifier is PAK again");

	# a session of an older version reads, and does not store
	account(t, "oldie", "oldie's password", "secstore3");
	writefile(store + "/oldie/factotum", array of byte "old keys\n");
	(conn, diag) = oldlogin("oldie", "oldie's password");
	if(conn == nil)
		t.fatal("an old client cannot log in to a version 3 account: " + diag);
	t.assertseq(get(conn, "factotum"), "old keys\n", "a version 3 session reads");
	secstore->putfile(conn, "factotum", array of byte "written by an old session\n");
	sys->sleep(300);
	t.assertseq(readfile(store + "/oldie/factotum"), "old keys\n", "and what it stores is not stored");
	secstore->bye(conn);
}

# what the server answers to text written raw on a connection of its own
Raw: adt {
	conn:	ref Dial->Connection;
};

rawsay(r: ref Raw, msg: string): string
{
	if(sys->fprint(r.conn.dfd, "%s", msg) < 0)
		return sys->sprint("!can't write: %r");
	buf := array[8192] of byte;
	n := sys->read(r.conn.dfd, buf, len buf);
	if(n <= 0)
		return sys->sprint("!nothing: %r");
	return string buf[0:n];
}

rawdial(t: ref T): ref Raw
{
	c := secstore->dial(addr);
	if(c == nil)
		t.fatal(sys->sprint("can't dial %s: %r", addr));
	return ref Raw(c);
}

setcnsa(on: int)
{
	fd := sys->create("/env/cnsamode", Sys->OWRITE, 8r666);
	if(fd != nil)
		sys->fprint(fd, "%d", on);
}

testVersion5(t: ref T)
{
	account(t, "pq", "pq's password", "secstore4");
	two := IPint.inttoip(2).iptostr(64);

	# the version 4 exchange is refused, saying how the account is spoken to
	r := rawdial(t);
	a := rawsay(r, "secstore4\tPAK\nC=pq\nm=" + two + "\n");
	t.assert(has(a, "secstore4 is spoken as secstore5"), "a secstore4 hello is told the version: " + a);

	# version 5's first answer is mu and S, and nothing made from the
	# verifier: the server's proof waits for the client's ML-KEM key
	r = rawdial(t);
	a = rawsay(r, "secstore5\tPAK\nC=pq\nm=" + two + "\n");
	t.assert(has(a, "mu=") && has(a, "S=") && !has(a, "k="), "a secstore5 hello is answered with mu and S alone: " + a);
	# a key of no length, and one that is no ML-KEM key, are refused
	b := rawsay(r, "ek=AAAA\n");
	t.assert(has(b, "bad ML-KEM key"), "a key of the wrong length is refused: " + b);
	r = rawdial(t);
	rawsay(r, "secstore5\tPAK\nC=pq\nm=" + two + "\n");
	ff := array[Keyring->MLKEM1024_PKLEN] of {* => byte 16rFF};
	b = rawsay(r, "ek=" + base64->enc(ff) + "\n");
	t.assert(has(b, "bad ML-KEM key"), "a key whose coefficients are q and past it is refused: " + b);
	# a real key, its seed masked under nothing the server has: a
	# ciphertext and a proof, and the client's proof then refused
	r = rawdial(t);
	a = rawsay(r, "secstore5\tPAK\nC=pq\nm=" + two + "\n");
	(ek, nil) := kr->mlkem1024_keygen();
	b = rawsay(r, "ek=" + base64->enc(ek) + "\n");
	t.assert(has(b, "ct=") && has(b, "k="), "a key that is one is answered with a ciphertext and the server's proof: " + b[0:20]);
	t.assert(len b > 2000, sys->sprint("of ML-KEM-1024's length (%d bytes of text)", len b));
	c := rawsay(r, "k'=" + base64->enc(array[48] of {* => byte 0}) + "\n");
	t.assert(has(c, "didn't match"), "and a proof that is none is refused: " + c);

	# secstore(2) logs in at version 5, with the right password only
	(conn, diag) := login("pq", "pq's password");
	t.assert(conn != nil, "a version 4 account logs in at version 5: " + diag);
	if(conn != nil){
		t.assertnil(put(conn, "factotum", "pq keys\n"), "and the session stores");
		secstore->bye(conn);
	}
	(conn, diag) = login("pq", "another password");
	t.assert(conn == nil && has(diag, "didn't match"), "not with another password: " + diag);

	# CNSA mode: version 5 alone, both ends
	account(t, "pqold", "pqold's password", "secstore3");
	setcnsa(1);
	r = rawdial(t);
	a = rawsay(r, "secstore3\tPAK\nC=pqold\nm=" + two + "\n");
	t.assert(has(a, "CNSA mode"), "in CNSA mode the server refuses secstore3: " + a);
	(conn, diag) = oldlogin("pqold", "pqold's password");
	t.assert(conn == nil && has(diag, "CNSA mode"), "and the client offers no older version: " + diag);
	(conn, diag) = login("pq", "pq's password");
	t.assert(conn == nil && has(diag, "CNSA mode"), "in CNSA mode connect4's version 5 session is not had: " + diag);
	# an account at version 3 is not moved: its exchange is classical,
	# and the refusal says what to do
	(conn, diag) = login6("pqold", "pqold's password");
	t.assert(conn == nil && has(diag, "CNSAMODE unset") && has(diag, "not quantum-resistant"),
		"an account at version 3 is not moved in CNSA mode, saying how to move it: " + diag);
	# an account at version 4 is moved, over version 5's exchange
	# (ML-KEM-1024, SHA-384, AES-256), to version 6, and its files read
	# there: on 0.11.1 it was refused, and the login screen said "log in
	# once outside it" to whoever had turned the mode on
	account(t, "pqmove", "pqmove's password", "secstore4");
	setcnsa(0);
	(conn, diag) = login("pqmove", "pqmove's password");
	if(conn != nil){
		t.assertnil(put(conn, "factotum", "pqmove keys\n"), "a file stored at version 4");
		secstore->bye(conn);
	}
	setcnsa(1);
	(conn, diag) = login6("pqmove", "pqmove's password");
	t.assert(conn != nil, "in CNSA mode an account at version 4 is moved to version 6 and logged in to: " + diag);
	if(conn != nil){
		t.assert(get(conn, "factotum") != "ABSENT", "its files are there at version 6");
		secstore->bye(conn);
	}
	pak := readfile(store + "/pqmove/PAK");
	t.assert(has(pak, "secstore6 ") && !has(pak, "secstore4 "), "and it is at version 6 alone: " + pak);
	# at version 6, version 5 is not spoken to it in CNSA mode
	r = rawdial(t);
	a = rawsay(r, "secstore5\tPAK\nC=pqmove\nm=" + two + "\n");
	t.assert(has(a, "CNSA mode") && !has(a, "mu="), "nor is its version 5 exchange had, once at version 6: " + a);
	(conn, diag) = login6("pqmove", "not pqmove's password");
	t.assert(conn == nil, "and another password is refused: " + diag);
	setcnsa(0);
}

Maxfail: con 10;	# secstored's

# Attempts held open together: each is answered mu and S and then waits
# on its client, its count not yet taken when it was taken at failure.
testParallel(t: ref T)
{
	account(t, "racer", "racer's password", "secstore4");
	two := IPint.inttoip(2).iptostr(64);
	N := 2*Maxfail;
	held: list of ref Raw;
	answered := 0;
	locked := 0;
	for(i := 0; i < N; i++){
		r := rawdial(t);
		a := rawsay(r, "secstore5\tPAK\nC=racer\nm=" + two + "\n");
		if(has(a, "mu="))
			answered++;
		else if(has(a, "locked"))
			locked++;
		held = r :: held;
	}
	t.assert(answered == Maxfail, sys->sprint("of %d attempts held open together, %d are answered (want %d)", N, answered, Maxfail));
	t.assert(locked == N - Maxfail, sys->sprint("and the rest, %d, are told the account is locked", locked));
	held = nil;	# dropped: abandoned attempts, and still counted
	sys->sleep(200);
	(conn, diag) := login("racer", "racer's password");
	t.assert(conn == nil && has(diag, "locked"), "and the right password waits out the cooldown: " + diag);

	# fewer than Maxfail abandoned, then the password proven: counted on
	# ask and cleared by the proof, as many again are let be
	account(t, "steady", "steady's password", "secstore4");
	for(k := 0; k < 2; k++){
		for(i = 0; i < Maxfail-1; i++){
			r := rawdial(t);
			rawsay(r, "secstore5\tPAK\nC=steady\nm=" + two + "\n");
		}
		sys->sleep(200);
		(conn, diag) = login("steady", "steady's password");
		t.assert(conn != nil, sys->sprint("after %d abandoned, the password logs in (round %d): %s", Maxfail-1, k, diag));
		if(conn != nil)
			secstore->bye(conn);
	}

	# a name that is no account is no guess: never locked, however often
	for(i = 0; i < N; i++){
		r := rawdial(t);
		a := rawsay(r, "secstore5\tPAK\nC=nobody\nm=" + two + "\n");
		if(has(a, "locked")){
			t.error(sys->sprint("a name with no account is locked after %d attempts", i));
			break;
		}
	}
}

# a login as clients do now (connect6), moving the account if it must
login6(user, pass: string): (ref Dial->Connection, string)
{
	c := secstore->mkcreds(user, pass);
	(conn, nil, diag) := secstore->connect6(addr, c);
	secstore->erasecreds(c);
	return (conn, diag);
}

#
# Version 6: the verifier from a root of PBKDF2-HMAC-SHA-384 (mkfilekey6,
# mkseckey6).  An account at version 4 is given its version 6 verifier
# by connect6, kept beside the old until a version 6 login has worked,
# and then is at version 6 alone; one at version 3 goes through version
# 4 on the way.  In CNSA mode an account at version 6 logs in.
#
testVersion6(t: ref T)
{
	vers := array[] of {"secstore4", "secstore3"};
	for(i := 0; i < len vers; i++){
		user := "six" + string i;
		pass := user + "'s password";
		account(t, user, pass, vers[i]);
		pakfile := store + "/" + user + "/PAK";
		(conn, diag) := login6(user, pass);
		t.assert(conn != nil, "a " + vers[i] + " account logs in through connect6: " + diag);
		pak := readfile(pakfile);
		t.assert(has(pak, "secstore6 ") && !has(pak, "secstore4 ") && !has(pak, vers[i] + " "), "and is at version 6 alone: " + pak);
		if(conn != nil){
			t.assertnil(put(conn, "factotum", "six keys\n"), "a version 6 session stores");
			secstore->bye(conn);
		}
		(conn, diag) = login(user, pass);
		t.assert(conn == nil, "the old verifier no longer logs in: " + diag);
		(conn, diag) = login6(user, "not the password");
		t.assert(conn == nil, "nor another password: " + diag);
	}
	# a raw secstore6 hello is answered as version 5's: mu and S alone
	r := rawdial(t);
	a := rawsay(r, "secstore6\tPAK\nC=six0\nm=" + IPint.inttoip(2).iptostr(64) + "\n");
	t.assert(has(a, "mu=") && has(a, "S=") && !has(a, "k="), "a secstore6 hello is answered with mu and S: " + a);
	setcnsa(1);
	(conn, diag) := login6("six0", "six0's password");
	t.assert(conn != nil, "in CNSA mode an account at version 6 logs in: " + diag);
	if(conn != nil){
		t.assertseq(get(conn, "factotum"), "six keys\n", "and reads what it stored");
		secstore->bye(conn);
	}
	setcnsa(0);
	# an account made at version 6 (secstore-setup's default)
	account(t, "sixnew", "a new one's password", "secstore6");
	(conn, diag) = login6("sixnew", "a new one's password");
	t.assert(conn != nil, "an account made at version 6 logs in: " + diag);
	if(conn != nil)
		secstore->bye(conn);
}

testVerifier(t: ref T)
{
	account(t, "changer", "the old password", "secstore4");
	conn := mustlogin(t, "changer", "the old password");
	pak := readfile(store + "/changer/PAK");
	bad := array[] of {"", "AA==", "not base 64 !", "AQ=="};
	for(i := 0; i < len bad; i++)
		t.assert(secstore->setverifier(conn, "secstore4", bad[i]) != nil, sys->sprint("a verifier of %q is refused", bad[i]));
	k := keys("changer", "the old password");
	t.assert(secstore->setverifier(conn, "secstore3", secstore->mkverifier("changer", "secstore3", k.v3)) != nil, "and one of an older version");
	t.assertseq(readfile(store + "/changer/PAK"), pak, "the verifier is as it was");
	# a new password: a new verifier, from a session that proved the old
	nk := keys("changer", "the new password");
	t.assertnil(secstore->setverifier(conn, "secstore4", secstore->mkverifier("changer", "secstore4", nk.v4)), "a new verifier is taken");
	secstore->bye(conn);
	(c2, diag) := login("changer", "the old password");
	t.assert(c2 == nil, "the old password no longer logs in: " + diag);
	(c2, diag) = login("changer", "the new password");
	t.assert(c2 != nil, "the new one does: " + diag);
	secstore->bye(c2);
}

testVault(t: ref T)
{
	account(t, "twofa", "twofa's password", "secstore4");
	dk := array[32] of {* => byte 16r5a};
	wk := secstore->vaultkey(dk);
	other := secstore->vaultkey(array[32] of {* => byte 16r11});

	# enrolment: the vault stored, then locked to its key
	conn := mustlogin(t, "twofa", "twofa's password");
	(st, serr) := secstore->vaultstate(conn);
	t.asserteq(st, 0, "no second factor is enrolled: " + serr);
	(shown, verr) := secstore->showvault(conn, wk);
	t.asserteq(shown, 0, "and a vault key shown is answered so: " + verr);
	t.assertnil(put(conn, "factotum", "the vault\n"), "the vault is stored");
	t.assertnil(secstore->enrolvault(conn, wk), "and its key enrolled");
	t.assertnil(put(conn, "factotum", "the vault, again\n"), "the enrolling session still stores");
	secstore->bye(conn);
	vk := readfile(store + "/twofa/VAULTKEY");
	t.assert(vk != nil && !has(vk, secstorehex(wk)), "the server keeps the key's hash, not the key");

	# the password alone
	conn = mustlogin(t, "twofa", "twofa's password");
	(st, serr) = secstore->vaultstate(conn);
	t.asserteq(st, 1, "the account is enrolled: " + serr);
	e := put(conn, "factotum", "a vault of the password holder's own\n");
	t.assert(e != nil && has(e, "second factor"), "with the password alone the vault is not replaced: " + e);
	t.asserteq(secstore->remove(conn, "factotum"), -1, "nor removed");
	t.assert(put(conn, "another", "x") != nil, "nor any other file stored");
	t.assertseq(get(conn, "factotum"), "the vault, again\n", "it is read, as it was");
	t.assert(secstore->enrolvault(conn, other) != nil, "another key is not enrolled over it");
	t.assert(secstore->unenrolvault(conn) != nil, "nor the lock taken off");
	(shown, verr) = secstore->showvault(conn, other);
	t.assert(shown < 0, "a wrong vault key is refused: " + verr);
	t.assert(put(conn, "factotum", "still not\n") != nil, "and stores nothing");
	# the second factor
	(shown, verr) = secstore->showvault(conn, wk);
	t.asserteq(shown, 1, "the vault key is taken: " + verr);
	t.assertnil(put(conn, "factotum", "the vault, changed\n"), "and then the vault is stored");
	secstore->bye(conn);
	t.assertseq(readfile(store + "/twofa/factotum"), "the vault, changed\n", "which is the file");

	# disabling: with the key shown, the lock comes off
	conn = mustlogin(t, "twofa", "twofa's password");
	secstore->showvault(conn, wk);
	t.assertnil(secstore->unenrolvault(conn), "a session that has shown the key takes the lock off");
	secstore->bye(conn);
	conn = mustlogin(t, "twofa", "twofa's password");
	t.assertnil(put(conn, "factotum", "under the password again\n"), "and the password alone stores again");
	secstore->bye(conn);
}

# The store as a host whose file names fold case serves it (macOS,
# Windows): a directory of the root is opened by its name in any case,
# and with dots after it; a listing has the names as they are kept.
# Read only.  A file's qid path is its place in foldnames.
foldnames := array[64] of string;
nfold := 1;	# 0 is the root, ""

foldpath(rel: string): int
{
	for(i := 0; i < nfold; i++)
		if(foldnames[i] == rel)
			return i;
	if(nfold >= len foldnames)
		return 0;
	foldnames[nfold] = rel;
	return nfold++;
}

fold(s: string): string
{
	while(len s > 1 && s[len s-1] == '.')
		s = s[0:len s-1];
	r := "";
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		r[len r] = c;
	}
	return r;
}

listing(d: string): list of string
{
	l: list of string;
	fd := sys->open(d, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;){
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			l = dirs[i].name :: l;
	}
	return l;
}

folddir(idx: int): (ref Sys->Dir, string)
{
	(ok, d) := sys->stat(store + "/" + foldnames[idx]);
	if(ok < 0)
		return (nil, Styxservers->Enotfound);
	d.qid.path = big idx;
	if(d.mode & Sys->DMDIR)
		d.mode = Sys->DMDIR | 8r555;
	else
		d.mode = 8r444;
	return (ref d, nil);
}

foldnav(c: chan of ref Navop)
{
	while((m := <-c) != nil){
		parent := foldnames[int m.path];
		pick n := m {
		Stat =>
			n.reply <-= folddir(int n.path);
		Walk =>
			if(n.name == ".."){
				n.reply <-= folddir(0);	# the tree is two deep
				continue;
			}
			rel: string;
			if(parent == ""){
				for(l := listing(store); l != nil; l = tl l)
					if(fold(hd l) == fold(n.name))
						rel = hd l;
			}else
				rel = parent + "/" + n.name;
			if(rel == nil || sys->stat(store + "/" + rel).t0 < 0)
				n.reply <-= (nil, Styxservers->Enotfound);
			else
				n.reply <-= folddir(foldpath(rel));
		Readdir =>
			i := 0;
			for(l := listing(store + "/" + parent); l != nil; l = tl l){
				if(i >= n.offset && i < n.offset + n.count){
					rel := hd l;
					if(parent != "")
						rel = parent + "/" + rel;
					(d, nil) := folddir(foldpath(rel));
					if(d != nil)
						n.reply <-= (d, nil);
				}
				i++;
			}
			n.reply <-= (nil, nil);
		}
	}
}

foldserve(fd: ref Sys->FD, c: chan of int)
{
	c <-= sys->pctl(Sys->NEWPGRP, nil);
	navc := chan of ref Navop;
	spawn foldnav(navc);
	(tc, srv) := Styxserver.new(fd, Navigator.new(navc), big 0);
	while((gm := <-tc) != nil)
		pick m := gm {
		Read =>
			f := srv.getfid(m.fid);
			if(f == nil || (f.qtype & Sys->QTDIR)){
				srv.default(gm);
				continue;
			}
			b: array of byte;
			fd2 := sys->open(store + "/" + foldnames[int f.path], Sys->OREAD);
			if(fd2 != nil){
				buf := array[8192] of byte;
				nr := sys->read(fd2, buf, len buf);
				if(nr > 0)
					b = buf[0:nr];
			}
			srv.reply(styxservers->readbytes(m, b));
		* =>
			srv.default(gm);
		}
}

killgrp(g: int)
{
	fd := sys->open("#p/" + string g + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

# The spellings of an account's name that a folding host opens its
# directory by are no account, and have no attempts of their own.
# What this shows: with the store served as such a host serves it, the
# server tells every spelling but the kept one "no account" however
# often it is asked, the account's own count is the only one, and the
# account still logs in.  Before, each spelling was taken into the
# exchange with the account's verifier and locked by a count of its own
# (ten more guesses a spelling).  What it does not show: a real macOS
# or Windows store; that rests on their listings giving the name as it
# was made, which devfs's directory read does.
testAlias(t: ref T)
{
	if(styx == nil || styxservers == nil)
		t.skip("no styxservers");
	account(t, "carol", "carol's password", "secstore4");
	mnt := store + ".fold";
	mkdir(mnt);
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	gc := chan of int;
	spawn foldserve(p[0], gc);
	fgrp := <-gc;
	p[0] = nil;
	if(sys->mount(p[1], nil, mnt, Sys->MREPL, nil) < 0)
		t.fatal(sys->sprint("mount: %r"));
	p[1] = nil;
	saved := addr;
	sgrp := -1;
	{
		# the view is what it is meant to be
		t.assert(readfile(mnt + "/CAROL/PAK") != nil, "the view opens carol's directory as CAROL");
		t.assert(readfile(mnt + "/carol./PAK") != nil, "and as carol.");
		t.assert(readfile(mnt + "/dave/PAK") == nil, "and not what is no directory");
		n := 0;
		for(l := listing(mnt); l != nil; l = tl l)
			if(fold(hd l) == "carol"){
				n++;
				t.assertseq(hd l, "carol", "listed under the name kept");
			}
		t.asserteq(n, 1, "listed once");

		a2 := freeaddr();
		c := chan of int;
		spawn server(c, mnt, a2);
		sgrp = <-c;
		sys->sleep(1000);
		addr = a2;

		(conn, diag) := login("carol", "carol's password");
		t.assert(conn != nil, "carol logs in through the view: " + diag);
		if(conn != nil)
			secstore->bye(conn);

		names := array[] of {"Carol", "CAROL", "cAROL", "carol.", "carol..", "Carol."};
		for(i := 0; i < 36; i++){
			name := names[i % len names];
			(conn, diag) = login(name, "a guess");
			if(i < len names)
				t.log(name + ": " + diag);
			t.assert(conn == nil, name + " is not logged in");
			t.assert(has(diag, "no account"), sys->sprint("attempt %d as %s is told there is no account: %s", i, name, diag));
			if(conn != nil)
				secstore->bye(conn);
		}
		r := rawdial(t);
		t.assert(has(rawsay(r, "secstore5\tPAK\nC=Carol\nm=0\n"), "no account"), "the probe says Carol is no account");
		r = rawdial(t);
		t.assert(has(rawsay(r, "secstore5\tPAK\nC=carol\nm=0\n"), "account exists"), "and carol is one");

		# the account's own count is whole after them, and the only one
		(conn, diag) = login("carol", "carol's password");
		t.assert(conn != nil, "carol still logs in: " + diag);
		if(conn != nil)
			secstore->bye(conn);
		for(i = 0; i < 10; i++){
			(conn, diag) = login("carol", "wrong");
			t.assert(conn == nil && !has(diag, "locked"), sys->sprint("carol's wrong attempt %d is an attempt: %s", i, diag));
		}
		(conn, diag) = login("carol", "carol's password");
		t.assert(conn == nil && has(diag, "locked"), "carol is locked after ten: " + diag);
		(conn, diag) = login("Carol", "carol's password");
		t.assert(conn == nil && has(diag, "no account"), "and Carol is no way round the lock: " + diag);
	} exception e {
	"*" =>
		addr = saved;
		if(sgrp >= 0)
			killgrp(sgrp);
		sys->unmount(nil, mnt);
		killgrp(fgrp);
		sys->remove(mnt);
		raise e;
	}
	addr = saved;
	killgrp(sgrp);
	sys->unmount(nil, mnt);
	killgrp(fgrp);
	sys->remove(mnt);

	# on the store itself: names no host should be asked for
	bad := array[] of {"carol.", "carol:x", "carol::$INDEX_ALLOCATION", "."};
	for(i := 0; i < len bad; i++){
		r := rawdial(t);
		t.assert(has(rawsay(r, "secstore5\tPAK\nC=" + bad[i] + "\nm=0\n"), "no account"), bad[i] + " is no account");
	}
}

secstorehex(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2ux", int a[i]);
	return s;
}

server(c: chan of int, store, addr: string)
{
	c <-= sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	# its log, off the console
	null := sys->open("/dev/null", Sys->OWRITE);
	if(null != nil)
		sys->dup(null.fd, 2);
	m := load Command "/dis/auth/secstored.dis";
	if(m == nil)
		return;
	{
		m->init(nil, "secstored" :: "-s" :: store :: "-a" :: addr :: nil);
	} exception {
	"*" =>
		;
	}
}

# a port on the loopback that is free now
freeaddr(): string
{
	(ok, c) := sys->announce("tcp!127.0.0.1!0");
	if(ok < 0)
		return nil;
	fd := sys->open(c.dir + "/local", Sys->OREAD);
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	s := string buf[0:n];
	while(s != nil && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	return "tcp!" + s;
}

rmtree(d: string)
{
	fd := sys->open(d, Sys->OREAD);
	if(fd != nil)
		for(;;){
			(n, dirs) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				if(dirs[i].mode & Sys->DMDIR)
					rmtree(d + "/" + dirs[i].name);
				else
					sys->remove(d + "/" + dirs[i].name);
		}
	fd = nil;
	sys->remove(d);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	kr = load Keyring Keyring->PATH;
	base64 = load Encoding Encoding->BASE64PATH;
	secstore = load Secstore Secstore->PATH;
	if(kr == nil || base64 == nil || secstore == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load modules";
	}
	secstore->init();
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	if(styx != nil && styxservers != nil){
		styx->init();
		styxservers->init(styx);
	}

	sys->pctl(Sys->FORKNS, nil);
	# the files' nonces are from /dev/random, seconds a read on some hosts
	sys->bind("#c/notquiterandom", "/dev/random", Sys->MREPL);
	# the client's progress reports, off the console
	for(i := 0; i < 100; i++){
		store = sys->sprint("/tmp/secstored_test.%d.%d.%d", sys->pctl(0, nil), sys->millisec(), i);
		if(mkdir(store))
			break;
	}
	addr = freeaddr();
	if(addr == nil){
		sys->fprint(sys->fildes(2), "secstored_test: no port: %r\n");
		raise "fail:no port";
	}
	c := chan of int;
	spawn server(c, store, addr);
	srvgrp = <-c;
	sys->sleep(1000);

	run("Listing", testListing);
	run("AbsentOrError", testAbsentOrError);
	run("Reserved", testReserved);
	run("Version4", testVersion4);
	run("Version5", testVersion5);
	run("Version6", testVersion6);
	run("Verifier", testVerifier);
	run("Vault", testVault);
	run("Parallel", testParallel);
	run("Alias", testAlias);

	killgrp(srvgrp);
	rmtree(store);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
