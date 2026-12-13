implement TLS;

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	keyring: Keyring;
	IPint, DigestState: import keyring;

include "asn1.m";
	asn1: ASN1;
	Elem, Tag: import asn1;

include "pkcs.m";
	pkcs: PKCS;
	RSAKey: import PKCS;

include "x509.m";
	x509: X509;
	Signed, Certificate, SubjectPKInfo, PublicKey, ExtClass: import x509;

include "ip.m";
	ip: IP;
	IPaddr: import ip;

include "tls.m";

include "readdir.m";

include "tlsgroup.m";

include "tlssig.m";

include "tlssuite.m";

# Record content types
CT_CHANGE_CIPHER_SPEC:	con 20;
CT_ALERT:		con 21;
CT_HANDSHAKE:		con 22;
CT_APPLICATION_DATA:	con 23;

# Handshake message types
HT_HELLO_REQUEST:		con 0;	# TLS 1.2: a server asking to renegotiate
HT_CLIENT_HELLO:		con 1;
HT_SERVER_HELLO:		con 2;
HT_NEW_SESSION_TICKET:		con 4;
HT_ENCRYPTED_EXTENSIONS:	con 8;
HT_CERTIFICATE:			con 11;
HT_SERVER_KEY_EXCHANGE:		con 12;
HT_CERTIFICATE_REQUEST:		con 13;
HT_SERVER_HELLO_DONE:		con 14;
HT_CERTIFICATE_VERIFY:		con 15;
HT_CLIENT_KEY_EXCHANGE:		con 16;
HT_FINISHED:			con 20;
HT_KEY_UPDATE:			con 24;
HT_MESSAGE_HASH:		con 254;	# RFC 8446 §4.4.1: stands for ClientHello1 after a HelloRetryRequest

# Alert levels
ALERT_WARNING:	con 1;
ALERT_FATAL:	con 2;

# Alert descriptions
ALERT_CLOSE_NOTIFY:		con 0;
ALERT_USER_CANCELED:		con 90;
ALERT_UNEXPECTED_MESSAGE:	con 10;
ALERT_BAD_RECORD_MAC:		con 20;
ALERT_HANDSHAKE_FAILURE:	con 40;
ALERT_BAD_CERTIFICATE:		con 42;
ALERT_CERTIFICATE_EXPIRED:	con 45;
ALERT_CERTIFICATE_UNKNOWN:	con 46;
ALERT_ILLEGAL_PARAMETER:	con 47;
ALERT_DECODE_ERROR:		con 50;
ALERT_DECRYPT_ERROR:		con 51;
ALERT_PROTOCOL_VERSION:		con 70;
ALERT_INTERNAL_ERROR:		con 80;
ALERT_INSUFFICIENT_SECURITY:	con 71;
ALERT_MISSING_EXTENSION:	con 109;
ALERT_UNKNOWN_CA:		con 48;
ALERT_CERTIFICATE_REQUIRED:	con 116;
ALERT_UNRECOGNIZED_NAME:	con 112;
ALERT_NO_APPLICATION_PROTOCOL:	con 120;

# Extension types
EXT_SERVER_NAME:		con 0;
EXT_SUPPORTED_GROUPS:		con 10;
EXT_SIGNATURE_ALGORITHMS:	con 13;
EXT_ALPN:			con 16;
EXT_PRE_SHARED_KEY:		con 41;
EXT_CERTIFICATE_AUTHORITIES:	con 47;
EXT_SUPPORTED_VERSIONS:		con 43;
EXT_COOKIE:			con 44;
EXT_KEY_SHARE:			con 51;

# Named groups: the ids alone, for the orders of preference below
# (clientgroups, clientshares, servergroups, tls12curves) and CNSA
# mode's check.  What each does is its module's (tlsgroup.m).
GROUP_SECP256R1:	con 16r0017;
GROUP_SECP384R1:	con 16r0018;
GROUP_X25519:		con 16r001D;
GROUP_X25519MLKEM768:	con 16r11EC;	# hybrid: ML-KEM-768 + X25519 (4588 decimal), offered by default
GROUP_SECP384R1MLKEM1024: con 16r11ED;	# CNSA 2.0 hybrid: P-384 ECDH + ML-KEM-1024

# A ServerHello with this random is a HelloRetryRequest (RFC 8446 §4.1.3):
# SHA-256("HelloRetryRequest")
HRRRANDOM: con "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c";

# Max record size
MAXRECORD:	con 16384;	# a record's plaintext (RFC 8446 5.1, RFC 5246 6.2.1)
MAXHSMSG:	con 1<<18;	# a handshake message, however many records it takes (certificate chains run to tens of kilobytes)
MAXCIPHER13:	con MAXRECORD + 256;	# a TLS 1.3 record as sent (RFC 8446 5.2)
MAXCIPHER12:	con MAXRECORD + 2048;	# a TLS 1.2 one (RFC 5246 6.2.3)

# After the handshake
MAXIDLE:	con 64;		# records in a row that give the reader no data: empty ones, tickets, KeyUpdates, warnings
MAXTICKET:	con 1<<17;	# a NewSessionTicket (a ticket and its extensions are 64K each at most)
# A sequence number never wraps (RFC 8446 5.3; RFC 5246 6.1): MAXSEQ
# is the last.  How many records a key takes before that is its
# suite's to say (tlssuite.m: keysoft, keyhard).
MAXSEQ:		con big 16r3fffffffffffffff;

# TLS 1.2 record version
RECVERSION: con 16r0303;

# A connection's state is TLS->State (tls.m), held by its Conn: dropped
# with it, wherever its holder stops (a reader killed mid-read included).
ConnState: type State;

# Entropy source fd, opened once in init() and reused for all randombuf() calls.
#
# ENTROPY SOURCE SELECTION — SECURITY NOTE
#
# This module runs in two distinct environments with different entropy capabilities:
#
#   1. emu (Inferno hosted on macOS/Linux):
#        #c/notquiterandom  →  prng() → arc4random_buf() / getrandom()
#        This is a full OS CSPRNG (ChaCha20) seeded from hardware entropy.
#        Fast (nanoseconds per call) and cryptographically secure.
#
#   2. Bare-metal Inferno (no host OS):
#        #c/notquiterandom is backed by libsec genrandom, which may have
#        limited entropy on minimal hardware.
#        #c/random uses timing jitter between two kprocs and is the
#        traditional Inferno entropy source for bare metal.
#
# The open() priority order below handles both environments:
#
#   First:  #c/notquiterandom  — fast OS CSPRNG when running under an OS
#   Second: /dev/urandom       — POSIX fallback (works if host /dev is bound)
#   Third:  #c/random          — timing-based entropy; slow (~80ms/byte) but
#                                correct for bare-metal Inferno where no OS
#                                CSPRNG is available
#
# The name "#c/notquiterandom" is a historical Inferno convention from when
# it was a simple LCG.  In this codebase it has been upgraded to delegate to
# the OS CSPRNG via prng() in libsec/prng.c.  See emu/port/random.c and
# docs/TLS-ENTROPY.md for the full picture.
randomfd: ref Sys->FD;

# The key-exchange groups: a module each (tlsgroup.m), whatever
# Tlsgroup->DIR holds when init is called, as factotum finds its
# protocols in /dis/auth/proto.  A group whose file is not there is
# not offered, not accepted from a server and not chosen for a
# client: the lists of ids below are read through have(), and there
# is nothing to refuse.
Group: adt {
	id:	int;		# the NamedGroup
	name:	string;		# its file's, for messages
	m:	Tlsgroup;
};
kexgroups: list of ref Group;
nogroupwhy: string;	# why the directory could not be listed, if it could not

loadgroups()
{
	kexgroups = nil;
	nogroupwhy = nil;
	readdir := load Readdir Readdir->PATH;
	if(readdir == nil) {
		nogroupwhy = sys->sprint(": cannot load %s: %r", Readdir->PATH);
		return;
	}
	(dirs, nil) := readdir->init(Tlsgroup->DIR, Readdir->NAME|Readdir->COMPACT);
	for(i := 0; i < len dirs; i++) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".dis")
			continue;
		m := load Tlsgroup Tlsgroup->DIR + "/" + n;
		if(m == nil)
			continue;
		e: string;
		{
			e = m->init();
		} exception ex {
		"*" =>
			e = "exception " + ex;
		}
		if(e != nil)
			continue;
		id := m->id();
		if(groupfor(id) == nil)		# the first of a name, should two files claim an id
			kexgroups = ref Group(id, n[0:len n-4], m) :: kexgroups;
	}
}

groupfor(id: int): ref Group
{
	for(l := kexgroups; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	return nil;
}

# Those of ids whose group is loaded, in their order.
have(ids: list of int): list of int
{
	r, l: list of int;
	for(; ids != nil; ids = tl ids)
		if(groupfor(hd ids) != nil)
			r = hd ids :: r;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

nogroup(): string
{
	return "tls: no key-exchange group is available: none loaded from " + Tlsgroup->DIR + nogroupwhy;
}

# A client's supported_groups, in its preference: in CNSA mode the
# CNSA hybrid (SecP384r1MLKEM1024) alone; otherwise it first,
# X25519MLKEM768 next, then X25519, P-256 and P-384.
clientgroups(cnsa: int): list of int
{
	if(cnsa)
		return have(GROUP_SECP384R1MLKEM1024 :: nil);
	return have(GROUP_SECP384R1MLKEM1024 :: GROUP_X25519MLKEM768 :: GROUP_X25519 ::
		GROUP_SECP256R1 :: GROUP_SECP384R1 :: nil);
}

# Those of them a first ClientHello has a share for: two InferNode
# machines agree on the CNSA hybrid with no setting and no extra
# round trip, and a server that has neither hybrid still has X25519.
# P-256 and P-384 get a share only when a server asks for one by
# HelloRetryRequest.
clientshares(cnsa: int): list of int
{
	if(cnsa)
		return have(GROUP_SECP384R1MLKEM1024 :: nil);
	return have(GROUP_SECP384R1MLKEM1024 :: GROUP_X25519MLKEM768 :: GROUP_X25519 :: nil);
}

# The curves of a TLS 1.2 ECDHE key exchange (RFC 8422)
tls12curves(): list of int
{
	return have(GROUP_X25519 :: GROUP_SECP256R1 :: GROUP_SECP384R1 :: nil);
}

# A key for group and its share, the private half kept in cs.eph
# until the server answers (clearephemeral); nil if there is none.
newshare(cs: ref ConnState, group: int): array of byte
{
	g := groupfor(group);
	if(g == nil)
		return nil;
	(priv, share) := g.m->keygen();
	if(priv == nil || share == nil || len share != g.m->clientlen()) {
		wipebytes(priv);
		return nil;
	}
	cs.eph = (group, priv) :: cs.eph;
	return share;
}

# Why a peer's share gave no secret.  The CNSA hybrid keeps the name
# the mode's other messages give it.
kexerr(g: ref Group): string
{
	if(g.id == GROUP_SECP384R1MLKEM1024)
		return "tls: CNSA hybrid key agreement failed";
	return "tls: " + g.name + " key agreement failed";
}

# The signature schemes: a module each (tlssig.m), a scheme with its
# rule for the key, whatever Tlssig->DIR holds when init is called,
# found as the groups are.  A signature is good if a scheme that is
# there with its id says so.  The ids offered (signature_algorithms,
# a CertificateRequest) are those of the schemes that are there, in
# SIGORDER's order; a scheme whose file is not there is not offered,
# not taken and not signed with.  Nothing here knows a hash, a curve,
# a padding or the size of a key.  x509.b loads them for itself, for
# the signatures in a chain.
Sig: adt {
	name:	string;		# its file's, for messages
	id:	int;		# the SignatureScheme
	tls13:	int;		# a TLS 1.3 CertificateVerify may use it
	cnsa:	int;		# CNSA mode takes it (Tlssig->CNSA)
	m:	Tlssig;
};
sigs: list of ref Sig;		# in the order of their names
nosigwhy: string;	# why the directory could not be listed, if it could not

loadsigs()
{
	sigs = nil;
	nosigwhy = nil;
	readdir := load Readdir Readdir->PATH;
	if(readdir == nil) {
		nosigwhy = sys->sprint(": cannot load %s: %r", Readdir->PATH);
		return;
	}
	(dirs, nil) := readdir->init(Tlssig->DIR, Readdir->NAME|Readdir->COMPACT);
	for(i := len dirs - 1; i >= 0; i--) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".dis")
			continue;
		m := load Tlssig Tlssig->DIR + "/" + n;
		if(m == nil)
			continue;
		e: string;
		{
			e = m->init();
		} exception ex {
		"*" =>
			e = "exception " + ex;
		}
		if(e != nil)
			continue;
		n = n[0:len n-4];
		sigs = ref Sig(n, m->id(), m->tls13(), named(Tlssig->CNSA, n), m) :: sigs;
	}
}

# Is word one of the words of s, which blanks separate?
named(s, word: string): int
{
	for(i := 0; i < len s; i++) {
		for(j := i; j < len s && s[j] != ' '; j++)
			;
		if(s[i:j] == word)
			return 1;
		i = j;
	}
	return 0;
}

# The ids offered, in preference: ECDSA by P-256 and by P-384 (common
# under Let's Encrypt and DigiCert: omitting it is handshake_failure
# at those sites), RSA-PSS (TLS 1.3's RSA), then RSA PKCS #1 v1.5
# (TLS 1.2's RSA, and the signatures in a chain, where TLS 1.3 takes
# it: RFC 8446 4.2.3).  A scheme with another id (TLS 1.2's ecdsa with
# SHA-512) is taken, if it is there, and not offered.
SIGORDER := array[] of {
	ECDSA_SECP256R1_SHA256,
	ECDSA_SECP384R1_SHA384,
	RSA_PSS_RSAE_SHA256,
	RSA_PSS_RSAE_SHA384,
	RSA_PKCS1_SHA256,
	RSA_PKCS1_SHA384,
	RSA_PKCS1_SHA512,
};

# The schemes with id, in their order: with tls13, those a TLS 1.3
# CertificateVerify may use (RFC 8446 4.4.3: no PKCS #1 v1.5, and an
# ECDSA scheme names its curve); with cnsa, CNSA mode's alone.
sigsfor(id, tls13, cnsa: int): list of ref Sig
{
	r, l: list of ref Sig;
	for(l = sigs; l != nil; l = tl l)
		if((hd l).id == id && (!tls13 || (hd l).tls13) && (!cnsa || (hd l).cnsa))
			r = hd l :: r;
	for(l = nil; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

# Those of SIGORDER that a scheme which is there has, in its order
sigids(tls13, cnsa: int): list of int
{
	r, ids: list of int;
	for(i := 0; i < len SIGORDER; i++)
		for(l := sigs; l != nil; l = tl l)
			if((hd l).id == SIGORDER[i] && (!tls13 || (hd l).tls13) && (!cnsa || (hd l).cnsa)) {
				r = SIGORDER[i] :: r;
				break;
			}
	for(; r != nil; r = tl r)
		ids = hd r :: ids;
	return ids;
}

# No scheme with id (any, if id is negative) is there to ask
nosig(id, tls13, cnsa: int): string
{
	s := "no signature scheme";
	if(cnsa)
		s = "CNSA mode: no signature scheme of the mode's (" + Tlssig->CNSAWHAT + ")";
	s += " is available";
	if(id >= 0)
		s += sys->sprint(" for 0x%04x", id);
	if(tls13)
		s += " in TLS 1.3";
	return s + ": none loaded from " + Tlssig->DIR + nosigwhy;
}

# A scheme's answers: nil, or why not.  Whatever a scheme does with a
# peer's bytes, the answer is one of those.
sigask(p: ref Sig, spki, msg, sig: array of byte): string
{
	e: string;
	{
		e = p.m->verify(spki, msg, sig);
	} exception ex {
	"*" =>
		e = "exception " + ex;
	}
	return e;
}

keyask(p: ref Sig, spki: array of byte): string
{
	e: string;
	{
		e = p.m->key(spki);
	} exception ex {
	"*" =>
		e = "exception " + ex;
	}
	return e;
}

# The scheme we sign with by a raw private key: the first of
# SIGORDER's, of those a TLS 1.3 CertificateVerify may use, that is
# there and signs with it; nil if there is none.
signer(key: array of byte): ref Sig
{
	for(i := 0; i < len SIGORDER; i++)
		for(l := sigs; l != nil; l = tl l) {
			p := hd l;
			if(p.id != SIGORDER[i] || !p.tls13)
				continue;
			ok := 0;
			{
				ok = p.m->signs(key);
			} exception {
			"*" =>
				ok = 0;
			}
			if(ok)
				return p;
		}
	return nil;
}

nosigner(whose: string): string
{
	return "no signature scheme signs with " + whose + " key: none loaded from " + Tlssig->DIR + nosigwhy;
}

# The leaf's SubjectPublicKeyInfo, as X509 reads the certificate: the
# key a scheme is asked about.
leafspki(certs: list of array of byte): (array of byte, string)
{
	if(certs == nil)
		return (nil, "no certificates");
	(serr, signed) := x509->Signed.decode(hd certs);
	if(serr != nil)
		return (nil, "decode cert: " + serr);
	(cerr, cert) := x509->Certificate.decode(signed.tobe_signed);
	if(cerr != nil)
		return (nil, "decode TBSCert: " + cerr);
	if(cert.subject_pkinfo == nil || cert.subject_pkinfo.der == nil)
		return (nil, "no public key");
	return (cert.subject_pkinfo.der, nil);
}

# Is sig the signature of msg, under scheme id (a TLS 1.2
# SignatureAndHashAlgorithm has the same encoding), by the leaf key
# in certs?  nil if a scheme that is there with the id says so; else
# why not.  With tls13, the schemes of a TLS 1.3 CertificateVerify
# alone; with cnsa, CNSA mode's alone.  Fails closed.
sigverify(certs: list of array of byte, id: int, msg, sig: array of byte, tls13, cnsa: int): string
{
	l := sigsfor(id, tls13, cnsa);
	if(l == nil)
		return nosig(id, tls13, cnsa);
	(spki, err) := leafspki(certs);
	if(err != nil)
		return err;
	# Why not, if no scheme says so: by one that takes the key (the
	# signature is not the key's), else by the first (the key is none
	# of theirs: in CNSA mode, none of the mode's)
	first, taken: string;
	for(c := l; c != nil; c = tl c) {
		p := hd c;
		e := sigask(p, spki, msg, sig);
		if(e == nil)
			return nil;
		e = p.name + ": " + e;
		if(first == nil)
			first = e;
		if(taken == nil && (tl l != nil || cnsa) && keyask(p, spki) == nil)
			taken = e;
	}
	if(taken != nil)
		return taken;
	if(cnsa)
		return "CNSA mode: " + first;
	return first;
}

# Is the leaf key in certs one that a scheme with id takes?  Asked
# where the signature is not: a client that verifies nothing
# (Config.insecure) still holds a server to CNSA mode's scheme and key.
sigkey(certs: list of array of byte, id, tls13, cnsa: int): string
{
	l := sigsfor(id, tls13, cnsa);
	if(l == nil)
		return nosig(id, tls13, cnsa);
	(spki, err) := leafspki(certs);
	if(err != nil)
		return err;
	first: string;
	for(; l != nil; l = tl l) {
		e := keyask(hd l, spki);
		if(e == nil)
			return nil;
		if(first == nil)
			first = (hd l).name + ": " + e;
	}
	if(cnsa)
		return "CNSA mode: " + first;
	return first;
}

# The cipher suites: a module each (tlssuite.m), whatever
# Tlssuite->DIR holds when init is called, found as the groups are.
# A suite is its version of TLS, its key exchange if that is TLS
# 1.2, its hash and its AEAD.  Nothing here knows which AEAD that
# is, or reads anything from a suite's id: what a piece says of
# itself is read once, below, and a record is one call of its seal
# or open.  A suite whose file is not there is not offered, not
# accepted from a server and not chosen for a client; and a version
# of TLS is offered and accepted only where a suite of that version
# is there (versions).
Suite: adt {
	id:	int;		# the CipherSuite
	name:	string;		# its file's
	tls13:	int;		# TLS 1.3's; else TLS 1.2's
	kex:	int;		# TLS 1.2's key exchange: Tlssuite->ECDHE or Tlssuite->RSA
	hash:	int;		# Tlssuite->SHA256 or Tlssuite->SHA384: its digest's length
	keylen:	int;
	ivlen:	int;		# of the IV that comes with the key
	explicit:	int;	# of the nonce a TLS 1.2 record carries: 8, or 0 for none
	taglen:	int;
	soft:	big;		# TLS 1.3: records under one key before it is replaced; 0: no count
	hard:	big;		# and before a reader stops; 0: no count, and it asks for no new key
	cnsa:	int;		# CNSA mode takes it (Tlssuite->CNSA)
	m:	Tlssuite;
};
ciphers: list of ref Suite;	# in the order of their names
nosuitewhy: string;	# why the directory could not be listed, if it could not

# The suites in the order they are offered by default (defaultconfig)
# and timed (fastsuites): the ids alone.  No RSA key exchange
# (TLS_RSA_*) by default: it has no forward secrecy, and a recording
# is read by whoever gets the server's key, or factors it.  A program
# that must reach a server with nothing else puts it in its suites.
TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384:	con 16rC02C;
DEFAULTSUITES := array[] of {
	TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
	TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
	TLS_AES_128_GCM_SHA256,
	TLS_AES_256_GCM_SHA384,
	TLS_CHACHA20_POLY1305_SHA256,
	TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
	TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
};
FASTSUITES := array[] of {
	TLS_AES_128_GCM_SHA256,
	TLS_CHACHA20_POLY1305_SHA256,
	TLS_AES_256_GCM_SHA384,
};

loadsuites()
{
	ciphers = nil;
	nosuitewhy = nil;
	readdir := load Readdir Readdir->PATH;
	if(readdir == nil) {
		nosuitewhy = sys->sprint(": cannot load %s: %r", Readdir->PATH);
		return;
	}
	(dirs, nil) := readdir->init(Tlssuite->DIR, Readdir->NAME|Readdir->COMPACT);
	for(i := 0; i < len dirs; i++) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".dis")
			continue;
		m := load Tlssuite Tlssuite->DIR + "/" + n;
		if(m == nil)
			continue;
		n = n[0:len n-4];
		s: ref Suite;
		{
			if(m->init() == nil)
				s = ref Suite(m->id(), n, m->tls13() != 0, m->kex(), m->hash(),
					m->keylen(), m->ivlen(), m->explicitlen(), m->taglen(),
					m->keysoft(), m->keyhard(), named(Tlssuite->CNSA, n), m);
		} exception {
		"*" =>
			s = nil;
		}
		# the first of a name, should two files claim an id
		if(s != nil && usable(s) && suitefor(s.id) == nil)
			ciphers = s :: ciphers;
	}
	r: list of ref Suite;
	for(; ciphers != nil; ciphers = tl ciphers)
		r = hd ciphers :: r;
	ciphers = r;
}

# Whether the record layer and the handshakes here can run what a
# piece says it is: a hash there is a transcript for; a nonce that is
# an IV of eight bytes or more under the record's number, or an IV
# and the eight bytes of the number (which a TLS 1.3 record does not
# carry); a TLS 1.2 key exchange handshake12 has.
usable(s: ref Suite): int
{
	if(s.hash != Tlssuite->SHA256 && s.hash != Tlssuite->SHA384)
		return 0;
	if(s.keylen <= 0 || s.taglen <= 0 || s.ivlen < 0 || s.soft < big 0 || s.hard < big 0)
		return 0;
	if(s.explicit == 0 && s.ivlen < 8 || s.explicit != 0 && s.explicit != 8)
		return 0;
	if(s.tls13)
		return s.explicit == 0;
	return s.kex == Tlssuite->ECDHE || s.kex == Tlssuite->RSA;
}

suitefor(id: int): ref Suite
{
	for(l := ciphers; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	return nil;
}

# Those of ids whose suite is loaded, in their order.
havesuites(ids: list of int): list of int
{
	r, l: list of int;
	for(; ids != nil; ids = tl ids)
		if(suitefor(hd ids) != nil)
			r = hd ids :: r;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

# The suites CNSA mode takes, of those that are loaded
cnsasuites(): list of int
{
	r, l: list of int;
	for(c := ciphers; c != nil; c = tl c)
		if((hd c).cnsa)
			r = (hd c).id :: r;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

# A server's (TLS 1.3 alone): any suite of TLS 1.3's that is loaded,
# in CNSA mode the mode's alone
serversuite(id: int, cnsa: int): int
{
	s := suitefor(id);
	return s != nil && s.tls13 && (!cnsa || s.cnsa);
}

# No suite is there: for a client, none of its configuration's; for a
# server, none of TLS 1.3's; in CNSA mode, none of the mode's, worded
# as the mode's want of a signature scheme is (nosig)
nosuite(cnsa, server: int): string
{
	s := "tls: no cipher suite is available";
	which := "none of the configuration's";
	if(server)
		which = "none of TLS 1.3's";
	if(cnsa) {
		s = "tls: CNSA mode: no cipher suite of the mode's (" + Tlssuite->CNSAWHAT + ") is available";
		which = "none";
	}
	if(server)
		s += " to a server";
	return s + ": " + which + " loaded from " + Tlssuite->DIR + nosuitewhy;
}

# The versions a client speaks: of minver to maxver, those that a
# suite of ids (each loaded) belongs to.  TLS 1.3 is offered, and
# taken from a server, only with a TLS 1.3 suite to run it, and TLS
# 1.2 only with one of its own.  (minver, maxver, nil), or why
# there is no version left.
versions(ids: list of int, minver, maxver: int): (int, int, string)
{
	lo := minver;
	hi := maxver;
	has12 := 0;
	has13 := 0;
	for(; ids != nil; ids = tl ids)
		if(suitefor(hd ids).tls13)
			has13 = 1;
		else
			has12 = 1;
	if(!has13 && hi >= TLS13)
		hi = TLS12;
	if(!has12 && lo <= TLS12)
		lo = TLS13;
	# no suite of a version it allows: its list has none of that
	# version, or has and their pieces are not there
	if(lo > hi)
		return (0, 0, sys->sprint("tls: no cipher suite is available for the TLS versions the configuration allows (0x%04x to 0x%04x): its suites that are loaded from %s are of another version", minver, maxver, Tlssuite->DIR));
	return (lo, hi, nil);
}

# how far a server has got through its handshake messages (handshake12, handshake13)
S12cert, S12kx, S12req: con iota + 1;
S13ee, S13req, S13cert, S13cv: con iota + 1;

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "tls: cannot load Sys";

	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "tls: cannot load Keyring";

	asn1 = load ASN1 ASN1->PATH;
	if(asn1 == nil)
		return "tls: cannot load ASN1";
	asn1->init();

	pkcs = load PKCS PKCS->PATH;
	if(pkcs == nil)
		return "tls: cannot load PKCS";
	pkcs->init();

	x509 = load X509 X509->PATH;
	if(x509 == nil)
		return "tls: cannot load X509";
	x509->init();

	# Open entropy source once; reuse fd for all subsequent randombuf() calls.
	# See the ENTROPY SOURCE SELECTION comment above randomfd for the full rationale.
	randomfd = openrandom();

	loadgroups();
	loadsigs();
	loadsuites();

	return nil;
}

# The suites are DEFAULTSUITES's that are loaded; the versions those
# client() finds a suite for.
defaultconfig(): ref Config
{
	ids: list of int;
	for(i := len DEFAULTSUITES - 1; i >= 0; i--)
		ids = DEFAULTSUITES[i] :: ids;
	return ref Config(
		havesuites(ids),	# suites
		TLS12,		# minver
		TLS13,		# maxver
		"",			# servername
		0,			# insecure
		nil,			# clientcert
		nil,			# clientkey
		nil			# pinspki
	);
}

client(fd: ref Sys->FD, config: ref Config): (ref Conn, string)
{
	cs := ref ConnState;
	cs.fd = fd;
	cs.version = 0;
	cs.suite = 0;
	cs.writeseq = big 0;
	cs.readseq = big 0;
	cs.rbuf = nil;
	cs.roff = 0;
	cs.rlen = 0;
	cs.tr256 = nil;
	cs.tr384 = nil;
	cs.cts = nil;
	cs.sts = nil;
	cs.servername = config.servername;
	cs.insecure = config.insecure;
	cs.pinspki = config.pinspki;
	cs.hsencrypted = 0;
	# The caller's config is left as it was.  Its suites are read
	# through what is loaded, and its versions through the suites
	# (versions).  In CNSA mode the mode's suites stand in place of
	# the caller's, and TLS 1.3 in place of its versions whatever
	# they were.  The mode's suites are TLS 1.3's, so versions alone
	# would come to the same for every caller but one that had set
	# maxver below TLS 1.3: it would be refused before anything was
	# sent, where the mode has always overridden it.
	cs.cnsa = cnsapolicy();
	config = ref *config;
	if(cs.cnsa) {
		config.suites = cnsasuites();
		config.minver = TLS13;
		config.maxver = TLS13;
	} else
		config.suites = havesuites(config.suites);
	noway: string;
	if(config.suites == nil)
		noway = nosuite(cs.cnsa, 0);
	else
		(config.minver, config.maxver, noway) = versions(config.suites, config.minver, config.maxver);
	cs.hsbuf = nil;
	cs.hsoff = 0;

	# What the handshake reads is a peer's, most of it before anything
	# says who the peer is.  Whatever it makes of that, the answer is
	# an error: the callers (an LLM client, a mail file server, an MCP
	# client) have no handler, and a server's few bytes ended them.
	# The server side has had the same since it was written.
	err: string;
	{
		err = noway;
		if(err == nil)
			err = handshake(cs, config);
	} exception e {
	"*" =>
		clearephemeral(cs);
		err = "tls: handshake: " + e;
	}
	# In the mode the error says so, where it does not already: the
	# server may be a good one that does not speak CNSA's TLS, and
	# nothing else is offered or taken.
	if(err != nil && cs.cnsa && !namescnsa(err))
		err += " (CNSA mode: only CNSA's TLS is offered and accepted)";
	if(err != nil)
		return (nil, err);
	cs.done = 1;

	conn := ref Conn;
	conn.version = cs.version;
	conn.suite = cs.suite;
	conn.group = cs.group;
	conn.servername = cs.servername;
	conn.st = cs;

	return (conn, nil);
}

# What a connection's reader and writer are told.
#
# read gives the bytes of the next record that has any (at most n, and
# at most len buf: the rest are kept for the next read); 0 once the
# peer has said it is done (its close_notify), and at every read after;
# -1 for anything else, with the reason in the error string (%r) and
# kept, so that every later read is -1 for the same reason.  A
# connection that ends with no close_notify is -1, not 0: what cuts a
# connection short must not be able to make it look finished (RFC 8446
# 6.1).  Whatever the peer sends, read returns: it raises nothing.
#
# It was not so.  A record with no data in it, which a peer may send
# (RFC 8446 5.1), was a read of 0: the end of the file, to a caller
# that had not been sent one.  A handshake message after the handshake
# that went on in a second record ended the connection.  A count past
# the buffer, and a write to a peer that had gone, were exceptions in
# the caller.  A record's size was asked of its ciphertext only.
#
# One Prog may read while another writes (webclient's two pumps do),
# and nothing else is promised: so the reader writes nothing.  It
# sends no alert when it refuses a record, since an alert under the
# writer's key would use the writer's next sequence number beside it;
# and the KeyUpdate a peer asks for is sent by the writer, before its
# next record, which is when RFC 8446 4.6.3 wants it.

Conn.read(conn: self ref Conn, buf: array of byte, n: int): int
{
	cs := conn.st;
	if(cs == nil) {
		sys->werrstr("tls: connection closed");
		return -1;
	}
	if(n > len buf)
		n = len buf;
	if(n <= 0)
		return 0;
	r := -1;
	{
		r = read0(cs, buf, n);
	} exception e {
	"*" =>
		if(cs.rerr == nil)
			cs.rerr = "tls: read: " + e;
		r = -1;
	}
	if(r < 0)
		sys->werrstr(cs.rerr);
	return r;
}

rfail(cs: ref ConnState, why: string): int
{
	if(cs.rerr == nil)
		cs.rerr = why;
	return -1;
}

# a record that gave the reader nothing: one more, or one too many
idlerecord(cs: ref ConnState): int
{
	if(++cs.idle > MAXIDLE)
		return rfail(cs, sys->sprint("tls: more than %d records in a row with no data", MAXIDLE));
	return 0;
}

read0(cs: ref ConnState, buf: array of byte, n: int): int
{
	# Return buffered data first
	if(cs.rlen > 0) {
		m := cs.rlen;
		if(m > n)
			m = n;
		buf[0:] = cs.rbuf[cs.roff:cs.roff+m];
		cs.roff += m;
		cs.rlen -= m;
		if(cs.rlen == 0)
			cs.rbuf = nil;
		return m;
	}
	if(cs.reof)
		return 0;
	if(cs.rerr != nil)
		return -1;

	# Read next record
	for(;;) {
		(ctype, data, err) := readrecord(cs);
		if(err != nil)
			return rfail(cs, err);
		# RFC 8446 5.1: a handshake message that goes on in another
		# record goes on in the next one, with nothing between
		if(cs.phbuf != nil && ctype != CT_HANDSHAKE)
			return rfail(cs, "tls: a record of another type inside a handshake message (unexpected_message)");

		case ctype {
		CT_APPLICATION_DATA =>
			if(len data == 0) {
				# allowed, and nothing to give: not the end of the file
				if(idlerecord(cs) < 0)
					return -1;
				continue;
			}
			cs.idle = 0;
			m := len data;
			if(m > n)
				m = n;
			buf[0:] = data[0:m];
			if(m < len data) {
				cs.rbuf = data;
				cs.roff = m;
				cs.rlen = len data - m;
			}
			return m;

		CT_ALERT =>
			# level and description, and no more (RFC 8446 6)
			if(len data != 2)
				return rfail(cs, "tls: malformed alert (decode_error)");
			level := int data[0];
			desc := int data[1];
			if(desc == ALERT_CLOSE_NOTIFY) {
				cs.reof = 1;
				return 0;
			}
			# TLS 1.3 has no warnings: every alert but close_notify
			# ends the connection, user_canceled excepted, which a
			# close_notify follows.  TLS 1.2's warnings may be
			# passed over (RFC 5246 7.2.2), as many as MAXIDLE.
			if(cs.version == TLS13 && desc == ALERT_USER_CANCELED || cs.version != TLS13 && level == ALERT_WARNING) {
				if(idlerecord(cs) < 0)
					return -1;
				continue;
			}
			return rfail(cs, sys->sprint("tls: alert %d from the peer", desc));

		CT_HANDSHAKE =>
			# Post-handshake messages: a KeyUpdate changes the
			# peer's keys (RFC 8446 §4.6.3); a server's
			# NewSessionTicket is not used; a TLS 1.2 server's
			# HelloRequest is not answered (there is no
			# renegotiation here).  Nothing else may come.
			if(idlerecord(cs) < 0)
				return -1;
			e := posthandshake(cs, data);
			if(e != nil)
				return rfail(cs, e);

		* =>
			return rfail(cs, sys->sprint("tls: record of type %d after the handshake (unexpected_message)", ctype));
		}
	}
}

# write sends buf[0:n] and returns n; or -1, with the reason in the
# error string and kept: no later write sends anything.  It raises
# nothing (a write to a pipe whose reader has gone is an exception).

Conn.write(conn: self ref Conn, buf: array of byte, n: int): int
{
	cs := conn.st;
	if(cs == nil) {
		sys->werrstr("tls: connection closed");
		return -1;
	}
	if(n > len buf)
		n = len buf;
	sent := -1;
	{
		sent = write0(cs, buf, n);
	} exception e {
	"*" =>
		if(cs.werr == nil)
			cs.werr = "tls: write: " + e;
		sent = -1;
	}
	if(sent < 0)
		sys->werrstr(cs.werr);
	return sent;
}

write0(cs: ref ConnState, buf: array of byte, n: int): int
{
	if(cs.werr != nil)
		return -1;
	sent := 0;
	while(sent < n) {
		chunk := n - sent;
		if(chunk > MAXRECORD)
			chunk = MAXRECORD;
		err := rekey(cs);
		if(err == nil)
			err = writerecord(cs, CT_APPLICATION_DATA, buf[sent:sent+chunk]);
		if(err != nil) {
			cs.werr = err;
			return -1;
		}
		sent += chunk;
	}
	return sent;
}

# Before an application data record under TLS 1.3: our KeyUpdate, if
# the peer has asked for one (RFC 8446 4.6.3: "prior to sending its
# next Application Data record"), if we want one of the peer (its key
# has opened the records its suite gives one), or if our own key has sealed that many
# (5.5).  The message goes under the old key and the new one follows.
# (A client never sent one; a server sent it from its reader, beside
# whatever its writer was sending.)
rekey(cs: ref ConnState): string
{
	if(cs.version != TLS13 || cs.cts == nil || cs.sts == nil)
		return nil;
	s := suitefor(cs.suite);
	if(s == nil)
		return lostsuite(cs.suite);
	if(!cs.kureply && !cs.kuask && (s.soft == big 0 || cs.writeseq < s.soft))
		return nil;
	ask := cs.kuask;
	cs.kureply = 0;
	cs.kuask = 0;
	err := writerecord(cs, CT_HANDSHAKE, hsmsg(HT_KEY_UPDATE, array[1] of {byte ask}));
	if(err != nil)
		return err;
	hashlen := s.hash;
	if(cs.isserver) {
		cs.sts = hkdf_expand_label(hashlen, cs.sts, "traffic upd", nil, hashlen);
		(cs.writekey, cs.writeiv) = derivekeys(cs.sts, s);
	} else {
		cs.cts = hkdf_expand_label(hashlen, cs.cts, "traffic upd", nil, hashlen);
		(cs.writekey, cs.writeiv) = derivekeys(cs.cts, s);
	}
	cs.writeseq = big 0;
	return nil;
}

# A connection whose suite has no piece: its State was made by hand
# (tls.m lets one be), or init was called again after the piece had
# left the name space.  It seals and opens nothing more, and says why.
lostsuite(id: int): string
{
	return sys->sprint("tls: cipher suite 0x%04x of this connection is not loaded from %s", id, Tlssuite->DIR);
}

# The connection is over for this end: close_notify is sent (if
# writing has not failed already) and the Conn has no state.  It does
# not close the descriptor, which is its caller's.

Conn.close(conn: self ref Conn): string
{
	cs := conn.st;
	if(cs == nil)
		return "tls: connection closed";

	# Send close_notify alert
	alert := array [2] of byte;
	alert[0] = byte ALERT_WARNING;
	alert[1] = byte ALERT_CLOSE_NOTIFY;
	conn.st = nil;
	{
		if(cs.werr == nil)
			writerecord(cs, CT_ALERT, alert);
	} exception {
	"*" =>
		;	# the peer has gone: there is nobody to tell
	}
	cs.werr = "tls: connection closed";
	return nil;
}

# ================================================================
# TLS Record Layer
# ================================================================

# Read a single TLS record, decrypt if keys are set
readrecord(cs: ref ConnState): (int, array of byte, string)
{
	# Read 5-byte header: content_type(1) + version(2) + length(2)
	hdr := array [5] of byte;
	got := readn(cs.fd, hdr, 5);
	if(got == 0 && cs.done)
		return (0, nil, "tls: connection closed with no close_notify");
	if(got == 0)
		return (0, nil, "tls: connection closed");
	if(got != 5)
		return (0, nil, "tls: record read failed");

	ctype := int hdr[0];
	length := (int hdr[3] << 8) | int hdr[4];

	# RFC 8446 5.1, 5.2 and RFC 5246 6.2: what a record may be at its
	# longest, in clear and enciphered (record_overflow)
	encrypted := cs.readkey != nil && ctype != CT_CHANGE_CIPHER_SPEC;
	max := MAXRECORD;
	if(encrypted) {
		max = MAXCIPHER12;
		if(cs.version == TLS13)
			max = MAXCIPHER13;
	}
	if(length > max)
		return (0, nil, "tls: record too large (record_overflow)");

	# Read payload
	payload := array [length] of byte;
	if(readn(cs.fd, payload, length) != length)
		return (0, nil, "tls: record cut short");

	# TLS 1.3 middlebox compatibility: CCS records are always plaintext
	# (RFC 8446 §5). Don't try to decrypt them.  One is the single
	# byte 01, and comes during a handshake only.
	if(ctype == CT_CHANGE_CIPHER_SPEC) {
		if(cs.done || length != 1 || payload[0] != byte 1)
			return (0, nil, "tls: unexpected ChangeCipherSpec (unexpected_message)");
		return (ctype, payload, nil);
	}

	# Decrypt if keys are established
	if(cs.readkey != nil) {
		if(cs.version == TLS13 && ctype != CT_APPLICATION_DATA) {
			# RFC 8446 5.2: an enciphered record's outer type is
			# application_data.  An alert in clear from a peer that
			# gave up before it had keys is still its alert.
			if(ctype == CT_ALERT && !cs.done)
				return (ctype, payload, nil);
			return (0, nil, sys->sprint("tls: record of type %d in clear after the keys (unexpected_message)", ctype));
		}
		(plaintext, err) := decrypt_record(cs, ctype, payload);
		if(err != nil)
			return (0, nil, err);

		if(cs.version == TLS13) {
			# TLSInnerPlaintext is at most 2^14 + 1 (5.4)
			if(len plaintext > MAXRECORD + 1)
				return (0, nil, "tls: record too large (record_overflow)");
			# TLS 1.3: inner content type is last byte of plaintext
			# Strip padding zeros from end
			i := len plaintext - 1;
			while(i >= 0 && int plaintext[i] == 0)
				i--;
			if(i < 0)
				return (0, nil, "tls: empty inner plaintext (unexpected_message)");
			ctype = int plaintext[i];
			plaintext = plaintext[0:i];
		}
		if(len plaintext > MAXRECORD)
			return (0, nil, "tls: record too large (record_overflow)");

		return (ctype, plaintext, nil);
	}

	return (ctype, payload, nil);
}

# n bytes, or as many as there were before the end or an error
readn(fd: ref Sys->FD, buf: array of byte, n: int): int
{
	i := 0;
	while(i < n) {
		m := sys->read(fd, buf[i:], n - i);
		if(m <= 0)
			break;
		i += m;
	}
	return i;
}

# Write a TLS record, encrypt if keys are set
writerecord(cs: ref ConnState, ctype: int, data: array of byte): string
{
	payload := data;
	explicit: array of byte;	# the part of the nonce a TLS 1.2 record carries, if any

	if(cs.writekey != nil) {
		plaintext := data;
		if(cs.version == TLS13) {
			# TLS 1.3: append real content type
			plaintext = array [len data + 1] of byte;
			plaintext[0:] = data;
			plaintext[len data] = byte ctype;
			ctype = CT_APPLICATION_DATA;
		}
		err: string;
		(explicit, payload, err) = encrypt_record(cs, ctype, plaintext);
		if(err != nil)
			return err;
	}

	# Build record: type(1) + version(2) + length(2) + payload
	rec := array [5 + len explicit + len payload] of byte;
	rec[0] = byte ctype;
	put16(rec, 1, RECVERSION);
	put16(rec, 3, len explicit + len payload);
	if(explicit != nil)
		rec[5:] = explicit;
	rec[5 + len explicit:] = payload;

	n := sys->write(cs.fd, rec, len rec);
	if(n != len rec)
		return "tls: write failed";

	return nil;
}

# ================================================================
# AEAD Encryption/Decryption
# ================================================================
#
# What is the version's is here: the associated data (TLS 1.3's is the
# record's header as sent, RFC 8446 5.2; TLS 1.2's the record's
# number, type, version and the length of its plaintext, RFC 5246
# 6.2.3.3), the sequence numbers, and a nonce put together from the
# key's IV and the record's number by the lengths the suite gives.
# What is the AEAD's is the suite's (tlssuite.m): one call of seal or
# open for a record.

# The nonce of the record numbered seq where the record carries none
# of it: the IV with the number XORed into its last eight bytes (RFC
# 8446 5.3; a TLS 1.2 suite that says so, as RFC 7905's would)
buildnonce(iv: array of byte, seq: big): array of byte
{
	nonce := array [len iv] of byte;
	nonce[0:] = iv;

	o := len iv - 8;
	for(i := 0; i < 8; i++) {
		shift := 56 - i * 8;
		nonce[o + i] ^= byte (int (seq >> shift) & 16rFF);
	}
	return nonce;
}

# (the part of the nonce the record carries, before the rest; the
# ciphertext and its tag; error)
encrypt_record(cs: ref ConnState, ctype: int, plaintext: array of byte): (array of byte, array of byte, string)
{
	# a sequence number is used once under a key, and never wraps
	if(cs.writeseq < big 0 || cs.writeseq >= MAXSEQ)
		return (nil, nil, "tls: no sequence numbers left under this key");
	s := suitefor(cs.suite);
	if(s == nil)
		return (nil, nil, lostsuite(cs.suite));

	nonce, explicit: array of byte;
	if(s.explicit > 0) {
		# TLS 1.2 (RFC 5246 6.2.3.3; AES-GCM's, RFC 5288): the IV
		# from the key material, then the record's number, which
		# goes before the ciphertext
		explicit = array [s.explicit] of byte;
		put64(explicit, 0, cs.writeseq);
		nonce = array [s.ivlen + s.explicit] of byte;
		nonce[0:] = cs.writeiv[0:s.ivlen];
		nonce[s.ivlen:] = explicit;
	} else
		nonce = buildnonce(cs.writeiv, cs.writeseq);

	aad: array of byte;
	if(cs.version == TLS13) {
		aad = array [5] of byte;
		aad[0] = byte ctype;
		put16(aad, 1, RECVERSION);
		put16(aad, 3, len plaintext + s.taglen);
	} else {
		aad = array [13] of byte;
		put64(aad, 0, cs.writeseq);
		aad[8] = byte ctype;
		put16(aad, 9, RECVERSION);
		put16(aad, 11, len plaintext);
	}

	sealed := s.m->seal(cs.writekey, nonce, aad, plaintext);
	if(sealed == nil)
		return (nil, nil, "tls: encrypt failed");

	cs.writeseq++;
	return (explicit, sealed, nil);
}

decrypt_record(cs: ref ConnState, ctype: int, ciphertext: array of byte): (array of byte, string)
{
	if(cs.readseq < big 0 || cs.readseq >= MAXSEQ)
		return (nil, "tls: no sequence numbers left under the peer's key");
	s := suitefor(cs.suite);
	if(s == nil)
		return (nil, lostsuite(cs.suite));
	if(cs.done && cs.version == TLS13 && s.hard > big 0) {
		# the peer's key has opened as many records as one of its
		# suite should (RFC 8446 5.5): it is asked for a new one,
		# and refused if it sends on to the limit without one
		if(cs.readseq >= s.hard)
			return (nil, "tls: too many records under one key from the peer, and no KeyUpdate");
		if(cs.readseq > s.soft)	# (at that count a peer of this kind sends its own)
			cs.kuask = 1;
	}

	# the plaintext's length: what is left without the nonce the
	# record carries, if any, and the tag
	ptlen := len ciphertext - s.explicit - s.taglen;
	if(ptlen < 0)
		return (nil, "tls: ciphertext too short");
	nonce: array of byte;
	if(s.explicit > 0) {
		nonce = array [s.ivlen + s.explicit] of byte;
		nonce[0:] = cs.readiv[0:s.ivlen];
		nonce[s.ivlen:] = ciphertext[0:s.explicit];
		ciphertext = ciphertext[s.explicit:];
	} else
		nonce = buildnonce(cs.readiv, cs.readseq);

	aad: array of byte;
	if(cs.version == TLS13) {
		aad = array [5] of byte;
		aad[0] = byte ctype;
		put16(aad, 1, RECVERSION);
		put16(aad, 3, len ciphertext);
	} else {
		aad = array [13] of byte;
		put64(aad, 0, cs.readseq);
		aad[8] = byte ctype;
		put16(aad, 9, RECVERSION);
		put16(aad, 11, ptlen);
	}

	plaintext := s.m->open(cs.readkey, nonce, aad, ciphertext);
	if(plaintext == nil)
		return (nil, "tls: decrypt/auth failed (bad_record_mac)");

	cs.readseq++;
	return (plaintext, nil);
}

# ================================================================
# Handshake
# ================================================================

# CNSA 2.0 for TLS.  The policy is the system's one CNSA mode
# (docs/compliance/CNSA-2.0.md): on when the machine is in it
# (Keyring->cnsamode: the host's CNSAMODE, a board's cnsamode card
# file), or /env/cnsamode, or /env/cnsatls says so (the emulator sets
# each from the host variable of its name: CNSATLS asks for TLS's part
# of the mode alone).  The mode is SecP384r1MLKEM1024 (P-384 ECDH and
# ML-KEM-1024), TLS 1.3 and TLS_AES_256_GCM_SHA384, and CNSA's
# certificate algorithms (P-384 or RSA of 3072 bits or more, SHA-384 or
# SHA-512): a server serves that alone, and a client offers and takes
# that alone.  Nothing negotiates down: a peer that will not is refused.
#
# Public servers do not offer that group, and a machine in the mode
# does not reach them: there are no exceptions, for a client or a
# server, and the error says the mode is why.
#
# The mode cannot be turned off by a program: the machine's switch is
# read here whatever the program's environment.  (A program that wants
# weaker TLS than the policy can always bring its own; the policy is
# what every program that uses tls(2) gets.)
cnsapolicy(): int
{
	if(keyring->cnsamode())
		return 1;
	return envflag("/env/cnsamode") || envflag("/env/cnsatls");
}

envflag(name: string): int
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array[8] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 0;
	c := int buf[0];
	return c != '0' && c != 'n' && c != 'N' && c != '\n';
}

namescnsa(s: string): int
{
	for(i := 0; i + 4 <= len s; i++)
		if(s[i:i+4] == "CNSA")
			return 1;
	return 0;
}

wipebytes(a: array of byte)
{
	if(a == nil)
		return;
	for(i := 0; i < len a; i++)
		a[i] = byte 0;
}

# Wipe whatever ephemeral key material this handshake made and holds:
# the private half of each share offered.
clearephemeral(cs: ref ConnState)
{
	for(l := cs.eph; l != nil; l = tl l)
		wipebytes((hd l).t1);
	cs.eph = nil;
}

handshake(cs: ref ConnState, config: ref Config): string
{
	e := handshake0(cs, config);
	clearephemeral(cs);
	return e;
}

handshake0(cs: ref ConnState, config: ref Config): string
{
	# A new transcript
	cs.tr256 = nil;
	cs.tr384 = nil;

	# Generate client random, and the legacy session id, both of which
	# a second ClientHello after a HelloRetryRequest repeats
	client_random := randombytes(32);
	session_id := randombytes(32);
	if(client_random == nil || session_id == nil)
		return "tls: no source of random numbers";

	# Key exchange: the groups that are loaded, in clientgroups's
	# order, and a share for each of clientshares's.  Each share has
	# a key of its own: the X25519 share and X25519MLKEM768's X25519
	# half were one key (draft-ietf-tls-ecdhe-mlkem allows it, as
	# browsers do); they are now two, each its group's alone.
	cnsa := cs.cnsa;
	groups := clientgroups(cnsa);		# supported_groups, in preference order
	if(groups == nil)
		return nogroup();
	# and the signature schemes that are loaded: a server's signature
	# is one of theirs, or there is nothing to ask of it
	if(sigids(0, cnsa) == nil)
		return "tls: " + nosig(-1, 0, cnsa);
	shares: list of (int, array of byte);	# key_share entries sent
	rshares: list of (int, array of byte);
	for(sl := clientshares(cnsa); sl != nil; sl = tl sl) {
		share := newshare(cs, hd sl);
		if(share == nil)
			return sys->sprint("tls: %s key generation failed", groupfor(hd sl).name);
		rshares = (hd sl, share) :: rshares;
	}
	for(; rshares != nil; rshares = tl rshares)
		shares = hd rshares :: shares;

	# Build and send ClientHello
	hello := buildclienthello(config, client_random, session_id, groups, shares, nil, cnsa);
	err := sendhsmsg(cs, HT_CLIENT_HELLO, hello);
	if(err != nil)
		return err;

	# Read ServerHello
	(shtype, shdata, sherr) := readhsmsg(cs);
	if(sherr != nil)
		return sherr;
	if(shtype != HT_SERVER_HELLO)
		return "tls: expected ServerHello";

	# A HelloRetryRequest (RFC 8446 §4.1.4): the server wants a share
	# for another group we offered, a cookie echoed, or both.  Answer
	# with a second ClientHello, the same but for those (§4.1.2).
	hrrsuite := 0;
	hrrgroup := 0;
	if(ishrr(shdata)) {
		(suite, group, cookie, herr) := parsehrr(shdata, session_id, config, groups, shares);
		if(herr != nil)
			return herr;
		hrrsuite = suite;
		hrrgroup = group;
		cs.suite = suite;
		cs.version = TLS13;

		# the transcript begins again: ClientHello1 stands as its
		# hash in a message_hash message, then the HRR (§4.4.1)
		hrrtranscript(cs, hsmsg(HT_CLIENT_HELLO, hello), hsmsg(HT_SERVER_HELLO, shdata));

		if(group != 0) {
			# the keys of the shares it passed over have no further use
			clearephemeral(cs);
			share := newshare(cs, group);
			if(share == nil)
				return sys->sprint("tls: %s key generation failed", groupfor(group).name);
			shares = (group, share) :: nil;
		}
		hello = buildclienthello(config, client_random, session_id, groups, shares, cookie, cnsa);
		err = sendhsmsg(cs, HT_CLIENT_HELLO, hello);
		if(err != nil)
			return err;

		(shtype, shdata, sherr) = readhsmsg(cs);
		if(sherr != nil)
			return sherr;
		if(shtype != HT_SERVER_HELLO)
			return "tls: expected ServerHello";
		if(ishrr(shdata))
			return "tls: second HelloRetryRequest";
	}

	# Parse ServerHello
	(server_random, server_suite, server_version, key_share_group, key_share_data, pherr) := parseserverhello(shdata, config);
	if(pherr != nil)
		return pherr;

	if(hrrsuite != 0) {
		# §4.1.4: the ServerHello must agree with the HRR
		if(server_version != TLS13)
			return "tls: ServerHello after HelloRetryRequest is not TLS 1.3";
		if(server_suite != hrrsuite)
			return "tls: ServerHello cipher suite differs from HelloRetryRequest's";
		if(hrrgroup != 0 && key_share_group != hrrgroup)
			return "tls: ServerHello key share differs from HelloRetryRequest's group";
	}

	cs.version = server_version;
	cs.suite = server_suite;
	if(cs.version == TLS13) {
		cs.group = key_share_group;
		# the server's share must answer one we sent (§4.2.8)
		if(sharefor(shares, key_share_group) == nil)
			return sys->sprint("tls: server chose key share group 0x%04x, which we did not send", key_share_group);
	}

	if(cnsa) {
		if(cs.version != TLS13)
			return "tls: CNSA mode requires TLS 1.3";
		if(!suitefor(cs.suite).cnsa)
			return "tls: CNSA mode requires " + Tlssuite->CNSAWHAT;
		if(key_share_group != GROUP_SECP384R1MLKEM1024)
			return "tls: CNSA mode requires SecP384r1MLKEM1024";
	}

	if(cs.version == TLS13)
		return handshake13(cs, config, client_random, server_random,
			key_share_group, key_share_data);
	# TLS 1.2 has no use for the shares: its key is made when the
	# ClientKeyExchange is, for the server's curve
	clearephemeral(cs);
	return handshake12(cs, config, client_random, server_random);
}

# ================================================================
# HelloRetryRequest (RFC 8446 §4.1.4)
# ================================================================

ishrr(shdata: array of byte): int
{
	if(len shdata < 34)
		return 0;
	return hexstr(shdata[2:34]) == HRRRANDOM;
}

hexstr(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%02x", int a[i]);
	return s;
}

# The share entry sent for group, or nil.
sharefor(shares: list of (int, array of byte), group: int): array of byte
{
	for(; shares != nil; shares = tl shares) {
		(g, d) := hd shares;
		if(g == group)
			return d;
	}
	return nil;
}

# Parse a HelloRetryRequest: (cipher suite, selected group or 0, cookie or nil, error).
# It must name a TLS 1.3 suite we offered, echo our session id, carry only
# extensions we sent, and change something in the ClientHello: select a
# group we offered without a share, or send a cookie, or both.
parsehrr(data: array of byte, session_id: array of byte, config: ref Config,
	groups: list of int, shares: list of (int, array of byte)): (int, int, array of byte, string)
{
	if(len data < 38)
		return (0, 0, nil, "tls: HelloRetryRequest too short");
	off := 34;	# legacy_version(2) + random(32)
	sid_len := int data[off++];
	if(off + sid_len + 3 > len data)
		return (0, 0, nil, "tls: HelloRetryRequest truncated");
	if(!bytescmp(data[off:off+sid_len], session_id))
		return (0, 0, nil, "tls: HelloRetryRequest does not echo our session id");
	off += sid_len;
	suite := get16(data, off);
	off += 2;
	if(int data[off++] != 0)
		return (0, 0, nil, "tls: non-null compression");

	if(off + 2 > len data)
		return (0, 0, nil, "tls: HelloRetryRequest has no extensions");
	ext_end := off + 2 + get16(data, off);
	off += 2;
	if(ext_end != len data)
		return (0, 0, nil, "tls: HelloRetryRequest extensions truncated");

	version := 0;
	group := 0;
	cookie: array of byte;
	seen := 0;
	while(off < ext_end) {
		if(off + 4 > ext_end)
			return (0, 0, nil, "tls: HelloRetryRequest extension truncated");
		etype := get16(data, off);
		elen := get16(data, off + 2);
		off += 4;
		if(off + elen > ext_end)
			return (0, 0, nil, "tls: HelloRetryRequest extension truncated");
		bit := 0;
		case etype {
		EXT_SUPPORTED_VERSIONS =>
			bit = 1;
			if(elen != 2)
				return (0, 0, nil, "tls: bad supported_versions in HelloRetryRequest");
			version = get16(data, off);
		EXT_KEY_SHARE =>
			bit = 2;
			if(elen != 2)
				return (0, 0, nil, "tls: bad key_share in HelloRetryRequest");
			group = get16(data, off);
		EXT_COOKIE =>
			bit = 4;
			if(elen < 3 || get16(data, off) != elen - 2)
				return (0, 0, nil, "tls: bad cookie in HelloRetryRequest");
			cookie = data[off+2:off+elen];
		* =>
			return (0, 0, nil, sys->sprint("tls: HelloRetryRequest has extension %d we did not send", etype));
		}
		if(seen & bit)
			return (0, 0, nil, sys->sprint("tls: HelloRetryRequest repeats extension %d", etype));
		seen |= bit;
		off += elen;
	}

	if(version != TLS13)
		return (0, 0, nil, "tls: HelloRetryRequest is not TLS 1.3");
	if(!member(config.suites, suite) || !suitefor(suite).tls13)
		return (0, 0, nil, sys->sprint("tls: HelloRetryRequest chose unsupported suite 0x%04x", suite));
	if(group != 0) {
		if(!member(groups, group))
			return (0, 0, nil, sys->sprint("tls: HelloRetryRequest selected group 0x%04x, which we did not offer", group));
		if(sharefor(shares, group) != nil)
			return (0, 0, nil, sys->sprint("tls: HelloRetryRequest selected group 0x%04x, which we sent a share for", group));
	}else if(cookie == nil)
		return (0, 0, nil, "tls: HelloRetryRequest asks for no change");
	return (suite, group, cookie, nil);
}

member(l: list of int, x: int): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

# After a HelloRetryRequest the transcript is message_hash(ClientHello1)
# followed by the HRR (RFC 8446 §4.4.1), each transcript hashing
# ClientHello1 with its own algorithm.
hrrtranscript(cs: ref ConnState, ch1, hrr: array of byte)
{
	h256 := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(ch1, len ch1, h256, nil);
	h384 := array[Keyring->SHA384dlen] of byte;
	keyring->sha384(ch1, len ch1, h384, nil);
	m256 := hsmsg(HT_MESSAGE_HASH, h256);
	m384 := hsmsg(HT_MESSAGE_HASH, h384);
	cs.tr256 = trcat(m256, hrr);
	cs.tr384 = trcat(m384, hrr);
}

# A handshake message: type(1) + length(3) + body
hsmsg(mtype: int, data: array of byte): array of byte
{
	msg := array [4 + len data] of byte;
	msg[0] = byte mtype;
	put24(msg, 1, len data);
	msg[4:] = data;
	return msg;
}

# ================================================================
# TLS 1.2 Handshake
# ================================================================

handshake12(cs: ref ConnState, config: ref Config,
	client_random, server_random: array of byte): string
{
	server_certs: list of array of byte;
	server_pubkey: array of byte;
	server_ecpoint: array of byte;
	server_curve := 0;
	uses_ecdhe := 0;
	s := suitefor(cs.suite);

	# Read server messages until ServerHelloDone, each once and in the
	# order RFC 5246 7.3 gives them: Certificate, ServerKeyExchange (an
	# ECDHE suite's), CertificateRequest, ServerHelloDone.  They were
	# taken in any order and any number, the last Certificate replacing
	# the one before: a server signed its key exchange with a certificate
	# of its own, then sent another's, and it was the other's chain and
	# name that were verified below.
	st12 := 0;
	got_server_done := 0;
	while(!got_server_done) {
		(mtype, mdata, merr) := readhsmsg(cs);
		if(merr != nil)
			return merr;

		case mtype {
		HT_CERTIFICATE =>
			if(st12 != 0)
				return "tls: Certificate out of order or sent twice";
			(certs, cerr) := parsecertificatemsg(mdata);
			if(cerr != nil)
				return cerr;
			server_certs = certs;
			st12 = S12cert;

		HT_SERVER_KEY_EXCHANGE =>
			if(st12 != S12cert)
				return "tls: ServerKeyExchange out of order or sent twice";
			if(s.kex != Tlssuite->ECDHE)
				return "tls: ServerKeyExchange for a suite that has none";
			# ECDHE key exchange - parse and verify signature
			(curve, ecpoint, skerr) := parseserverkeyexchange(mdata,
				client_random, server_random, server_certs, cs.insecure);
			if(skerr != nil)
				return skerr;
			server_ecpoint = ecpoint;
			server_curve = curve;
			uses_ecdhe = 1;
			st12 = S12kx;

		HT_CERTIFICATE_REQUEST =>
			# a client certificate is asked for: there is none under
			# TLS 1.2 (Config.clientcert is TLS 1.3's), and the
			# server is told so below
			if(st12 != S12cert && st12 != S12kx)
				return "tls: CertificateRequest out of order or sent twice";
			st12 = S12req;

		HT_SERVER_HELLO_DONE =>
			if(st12 == 0)
				return "tls: ServerHelloDone before Certificate";
			got_server_done = 1;

		* =>
			return sys->sprint("tls: unexpected handshake message type %d", mtype);
		}
	}

	# Verify server certificate: mandatory (no anonymous or PSK suites)
	if(!cs.insecure) {
		if(server_certs == nil)
			return "tls: server sent no certificate";
		verr := verifycerts(cs, server_certs);
		if(verr != nil)
			return verr;
	}
	if(s.kex == Tlssuite->ECDHE && !uses_ecdhe)
		return "tls: ECDHE suite without ServerKeyExchange";

	# RFC 5246 7.4.6: a client asked for a certificate that has none
	# to give "MUST send a certificate message containing no
	# certificates", before its key exchange.  (It sent nothing, so
	# every TLS 1.2 server that asks, even one that does not insist,
	# refused the key exchange as out of order.)
	if(st12 == S12req) {
		cerr := sendhsmsg(cs, HT_CERTIFICATE, array[3] of {* => byte 0});
		if(cerr != nil)
			return cerr;
	}

	# Compute premaster secret
	premaster: array of byte;

	if(uses_ecdhe) {
		# ECDHE on the server's curve (parseserverkeyexchange took
		# only one of tls12curves): a key of our own, the premaster
		# secret its group's with the server's point, which the
		# group checks
		g := groupfor(server_curve);
		if(g == nil)
			return sys->sprint("tls: unsupported named curve 0x%04x", server_curve);
		(priv, pub) := g.m->keygen();
		if(priv == nil || pub == nil) {
			wipebytes(priv);
			return "tls: " + g.name + " key generation failed";
		}
		premaster = g.m->finish(priv, server_ecpoint);
		wipebytes(priv);
		if(premaster == nil)
			return kexerr(g);
		cke := buildclientkeyexchange_ecdhe(pub);
		err := sendhsmsg(cs, HT_CLIENT_KEY_EXCHANGE, cke);
		if(err != nil)
			return err;
	} else {
		# RSA key exchange
		premaster = array [48] of byte;
		premaster[0] = byte 3;
		premaster[1] = byte 3;
		if(!randombuf(premaster[2:], 46))
			return "tls: no source of random numbers";

		# Encrypt premaster with server's RSA public key
		if(server_certs == nil)
			return "tls: no server certificate for RSA key exchange";
		(rsakey, pkerr) := extractrsakey(server_certs);
		if(pkerr != nil)
			return pkerr;
		(encerr, encbytes) := pkcs->rsa_encrypt(premaster, rsakey);
		if(encerr != nil)
			return "tls: RSA encryption failed: " + encerr;
		server_pubkey = encbytes;
	}

	# Send ClientKeyExchange (RSA case — ECDHE CKE already sent above)
	if(!uses_ecdhe) {
		cke := buildclientkeyexchange_rsa(server_pubkey);
		err := sendhsmsg(cs, HT_CLIENT_KEY_EXCHANGE, cke);
		if(err != nil)
			return err;
	}

	# Derive keys using TLS 1.2 PRF
	master := tls12_prf(s.hash, premaster,
		s2b("master secret"),
		catbytes(client_random, server_random),
		48);

	keyblock := tls12_prf(s.hash, master,
		s2b("key expansion"),
		catbytes(server_random, client_random),
		2 * (s.keylen + s.ivlen));	# RFC 5246 6.3: two keys and two IVs; an AEAD has no MAC keys

	# Extract keys from key block.
	# In TLS 1.2:
	#   - Write encryption starts AFTER we send CCS (CCS itself is plaintext).
	#   - Read decryption starts only AFTER we receive the server's CCS.
	# Keep both keys local until the right moment.
	writekey, writeiv: array of byte;
	readkey, readiv: array of byte;
	(writekey, writeiv, readkey, readiv) = splitkeyblock(s, keyblock);

	# Send ChangeCipherSpec UNENCRYPTED (cs.writekey still nil here).
	err := writerecord(cs, CT_CHANGE_CIPHER_SPEC, array [] of {byte 1});
	if(err != nil)
		return err;

	# Activate write encryption for the Finished (seq=0) and beyond.
	cs.writekey = writekey;
	cs.writeiv = writeiv;

	# Send Finished (now encrypted, seq=0).
	verify_data := tls12_prf(s.hash, master,
		s2b("client finished"),
		hashfinish(cs),
		12);
	ferr := sendhsmsg(cs, HT_FINISHED, verify_data);
	if(ferr != nil)
		return ferr;

	# Read server ChangeCipherSpec (plaintext — cs.readkey still nil).
	(ccstype, ccspayload, ccserr) := readrecord(cs);
	if(ccserr != nil)
		return ccserr;
	if(ccstype == CT_ALERT) {
		if(len ccspayload >= 2)
			return sys->sprint("tls: server rejected handshake: alert level=%d desc=%d",
				int ccspayload[0], int ccspayload[1]);
		return "tls: server rejected handshake (alert)";
	}
	if(ccstype != CT_CHANGE_CIPHER_SPEC)
		return "tls: expected ChangeCipherSpec";

	# Server has switched to encrypted mode — activate read key.
	cs.readkey = readkey;
	cs.readiv = readiv;

	# Capture transcript hash BEFORE reading server Finished.
	# RFC 5246 §7.4.9: server Finished covers all messages through client Finished
	# but NOT the server Finished itself.
	pre_server_finished := hashfinish(cs);

	# Read server Finished (now encrypted; readhsmsg hashes it into transcript).
	(ftype, fdata, ferr2) := readhsmsg(cs);
	if(ferr2 != nil)
		return ferr2;
	if(ftype != HT_FINISHED)
		return "tls: expected Finished";

	# Verify server Finished using hash that excludes server Finished itself.
	expected := tls12_prf(s.hash, master,
		s2b("server finished"),
		pre_server_finished,
		12);
	if(!bytescmp(fdata, expected))
		return "tls: server Finished verification failed";

	return nil;
}

# ================================================================
# TLS 1.3 Handshake
# ================================================================

handshake13(cs: ref ConnState, config: ref Config,
	client_random, server_random: array of byte,
	key_share_group: int,
	key_share_data: array of byte): string
{
	# The secret is the group's, from the key made with the share and
	# the server's share, which the group checks (its length, that it
	# is a point on the curve, that X25519 does not give zeros).
	g := groupfor(key_share_group);
	priv: array of byte;
	for(el := cs.eph; el != nil; el = tl el)
		if((hd el).t0 == key_share_group)
			priv = (hd el).t1;
	if(g == nil || priv == nil)
		return sys->sprint("tls: server chose key share group 0x%04x, which we did not send", key_share_group);
	shared_secret := g.m->finish(priv, key_share_data);
	clearephemeral(cs);
	if(shared_secret == nil)
		return kexerr(g);

	s := suitefor(cs.suite);
	hashlen := s.hash;

	# TLS 1.3 Key Schedule (RFC 8446 §7.1)
	# Hash algorithm is determined by cs.suite: SHA-256 or SHA-384
	zeros := array [hashlen] of {* => byte 0};
	early_secret := hkdf_extract(hashlen, zeros, zeros);

	# Derive handshake secret
	derived := hkdf_expand_label(hashlen, early_secret, "derived", hash_empty(cs), hashlen);
	handshake_secret := hkdf_extract(hashlen, derived, shared_secret);

	# Derive handshake traffic secrets
	hs_hash := hashcurrent(cs);
	c_hs_traffic := hkdf_expand_label(hashlen, handshake_secret, "c hs traffic", hs_hash, hashlen);
	s_hs_traffic := hkdf_expand_label(hashlen, handshake_secret, "s hs traffic", hs_hash, hashlen);

	# Derive handshake keys
	(cs.readkey, cs.readiv) = derivekeys(s_hs_traffic, s);
	(cs.writekey, cs.writeiv) = derivekeys(c_hs_traffic, s);
	cs.readseq = big 0;
	cs.writeseq = big 0;
	cs.hsencrypted = 1;

	# Read encrypted handshake messages
	server_certs: list of array of byte;
	hs_done := 0;
	got_cv := 0;
	# The server's messages come once each and in the order RFC 8446 4.4
	# gives them: EncryptedExtensions, CertificateRequest (if any),
	# Certificate, CertificateVerify, Finished.  They were taken in any
	# order and any number, the last Certificate replacing the one
	# before: a server sent a certificate of its own, a CertificateVerify
	# made with its key, then another's certificate, and it was the
	# other's chain and name that were verified after Finished.
	st13 := 0;
	# Some peers (e.g. Gmail's SMTP submission frontend) send CertificateRequest
	# during the handshake even when the cert is optional. RFC 8446 §4.4.2
	# requires the client to respond with a Certificate message (empty is OK)
	# before its Finished, echoing the certificate_request_context.
	cert_requested := 0;
	cert_request_context: array of byte;	# nil = empty context
	cert_request: array of byte;	# the CertificateRequest body

	while(!hs_done) {
		# Save transcript hash (as finalized bytes) before reading next message.
		# CertificateVerify and Finished cover transcript EXCLUDING the message itself,
		# but readhsmsg hashes the message before returning.
		pre_read_hash := hashcurrent(cs);

		(mtype, mdata, merr) := readhsmsg(cs);
		if(merr != nil)
			return merr;

		case mtype {
		HT_ENCRYPTED_EXTENSIONS =>
			# Parse but mostly ignore for now
			if(st13 != 0)
				return "tls: EncryptedExtensions out of order or sent twice";
			st13 = S13ee;

		HT_CERTIFICATE_REQUEST =>
			if(st13 != S13ee)
				return "tls: CertificateRequest out of order or sent twice";
			st13 = S13req;
			# RFC 8446 §4.3.2: body =
			#   opaque certificate_request_context<0..2^8-1>;
			#   Extension extensions<2..2^16-1>;
			# We don't have a client cert, but we still MUST send an
			# empty Certificate response (with the echoed context) or
			# the server will respond with unexpected_message(10).
			cert_requested = 1;
			cert_request = mdata;
			if(len mdata >= 1) {
				ctxlen := int mdata[0];
				if(1 + ctxlen <= len mdata && ctxlen > 0)
					cert_request_context = mdata[1:1+ctxlen];
			}

		HT_CERTIFICATE =>
			if(st13 != S13ee && st13 != S13req)
				return "tls: Certificate out of order or sent twice";
			(certs, cerr) := parsecertificatemsg13(mdata);
			if(cerr != nil)
				return cerr;
			server_certs = certs;
			st13 = S13cert;

		HT_CERTIFICATE_VERIFY =>
			# Verify server's signature over transcript (EXCLUDING CertificateVerify)
			if(st13 != S13cert)
				return "tls: CertificateVerify out of order or sent twice";
			st13 = S13cv;
			if(server_certs == nil)
				return "tls: CertificateVerify before Certificate";
			if(!cs.insecure) {
				verr := verifycertverify_hash(cs, mdata, server_certs, pre_read_hash);
				if(verr != nil)
					return verr;
			} else if(cs.cnsa) {
				# insecure skips the chain and the signature, not the
				# mode's scheme and key (sigkey)
				if(len mdata < 2)
					return "tls: CertificateVerify too short";
				if((cerr := sigkey(server_certs, get16(mdata, 0), 1, 1)) != nil)
					return "tls: CertificateVerify: " + cerr;
			}
			got_cv = 1;

		HT_FINISHED =>
			# Without PSK the server must have authenticated itself
			# (RFC 8446 §4.4): a Finished alone proves only knowledge of
			# the (attacker-chosen) key share.
			if(!cs.insecure && (server_certs == nil || !got_cv || st13 != S13cv))
				return "tls: server did not authenticate (Certificate/CertificateVerify missing)";
			if(st13 == 0)
				return "tls: Finished before EncryptedExtensions";
			if(st13 == S13cert)
				return "tls: Finished after a Certificate with no CertificateVerify";
			# Verify server Finished using transcript hash BEFORE Finished was hashed
			fverr := verifyfinished13_hash(cs, mdata, s_hs_traffic, pre_read_hash);
			if(fverr != nil)
				return fverr;
			hs_done = 1;

		* =>
			return sys->sprint("tls: unexpected hs msg type %d in TLS 1.3", mtype);
		}
	}

	# Verify server certificate chain (mandatory: see HT_FINISHED above)
	if(!cs.insecure) {
		if(server_certs == nil)
			return "tls: server sent no certificate";
		verr := verifycerts(cs, server_certs);
		if(verr != nil)
			return verr;
	}

	# Derive application traffic secrets BEFORE sending Client Finished.
	# Per RFC 8446 §7.1, app secrets use transcript through Server Finished only.
	master_derived := hkdf_expand_label(hashlen, handshake_secret, "derived", hash_empty(cs), hashlen);
	master_secret := hkdf_extract(hashlen, master_derived, zeros);

	app_hash := hashcurrent(cs);	# includes Server Finished, not Client Finished
	cs.cts = hkdf_expand_label(hashlen, master_secret, "c ap traffic", app_hash, hashlen);
	cs.sts = hkdf_expand_label(hashlen, master_secret, "s ap traffic", app_hash, hashlen);

	# If the server requested a client certificate, RFC 8446 §4.4.2 requires
	# us to send a Certificate message before our Finished — even when we
	# have no certificate to present. The body is:
	#   opaque certificate_request_context<0..2^8-1>;	(echoed from request)
	#   CertificateEntry certificate_list<0..2^24-1>;
	# with our one certificate, if the config has one, and then a
	# CertificateVerify over the transcript so far.  When the list is
	# empty we MUST NOT send CertificateVerify (§4.4.3).
	if(cert_requested) {
		entry: array of byte;
		csig: ref Sig;
		if(config.clientcert != nil && config.clientkey != nil) {
			csig = signer(config.clientkey);
			if(csig == nil)
				return "tls: " + nosigner("the client's");
			if(!certreqsigalg(cert_request, csig.id))
				return sys->sprint("tls: server does not accept a 0x%04x client signature", csig.id);
			# the mode signs with its own schemes alone
			if(cs.cnsa && !csig.cnsa)
				return "tls: CNSA mode: the client's key is not P-384";
			# CertificateEntry: cert_data<1..2^24-1>, extensions<0..2^16-1>
			c := config.clientcert;
			entry = array [3 + len c + 2] of byte;
			put24(entry, 0, len c);
			entry[3:] = c;
			put16(entry, 3 + len c, 0);
		}
		ctxlen := len cert_request_context;
		cmsg := array [1 + ctxlen + 3 + len entry] of byte;
		cmsg[0] = byte ctxlen;
		if(ctxlen > 0)
			cmsg[1:] = cert_request_context;
		put24(cmsg, 1 + ctxlen, len entry);
		if(entry != nil)
			cmsg[1 + ctxlen + 3:] = entry;
		cerr := sendhsmsg(cs, HT_CERTIFICATE, cmsg);
		if(cerr != nil)
			return cerr;
		if(entry != nil) {
			(cv, cverr) := certverify13("TLS 1.3, client CertificateVerify", hashcurrent(cs), config.clientkey, csig);
			if(cverr != nil)
				return cverr;
			cerr = sendhsmsg(cs, HT_CERTIFICATE_VERIFY, cv);
			if(cerr != nil)
				return cerr;
		}
	}

	# Send client Finished
	finished_key := hkdf_expand_label(hashlen, c_hs_traffic, "finished", nil, hashlen);
	finished_hash := hashcurrent(cs);
	verify_data := hmac_hash(hashlen, finished_key, finished_hash);
	ferr := sendhsmsg(cs, HT_FINISHED, verify_data);
	if(ferr != nil)
		return ferr;

	# Switch to application traffic keys
	(cs.readkey, cs.readiv) = derivekeys(cs.sts, s);
	(cs.writekey, cs.writeiv) = derivekeys(cs.cts, s);
	cs.readseq = big 0;
	cs.writeseq = big 0;

	return nil;
}

# ================================================================
# Handshake Message Building
# ================================================================

buildclienthello(config: ref Config, random, session_id: array of byte,
	groups: list of int, shares: list of (int, array of byte),
	cookie: array of byte, cnsa: int): array of byte
{
	# Build extensions

	# SNI extension
	sni: array of byte;
	if(config.servername != nil && len config.servername > 0)
		sni = buildsniext(config.servername);
	else
		sni = nil;

	# Supported groups + key share: the CNSA hybrid alone, or it and
	# the X25519MLKEM768 hybrid ahead of the classical groups.
	groupsext := buildsupportedgroups(groups);
	keyshare := buildkeyshare(shares);

	# Cookie, echoed from a HelloRetryRequest (RFC 8446 §4.2.2)
	cookieext: array of byte;
	if(cookie != nil) {
		cookieext = array[4 + 2 + len cookie] of byte;
		put16(cookieext, 0, EXT_COOKIE);
		put16(cookieext, 2, 2 + len cookie);
		put16(cookieext, 4, len cookie);
		cookieext[6:] = cookie;
	}

	# Signature algorithms extension
	sigalgs := buildsigalgsext(cnsa);

	# Supported versions extension (for TLS 1.3)
	suppver: array of byte;
	if(config.maxver >= TLS13)
		suppver = buildsupportedversions(config);
	else
		suppver = nil;

	# Concatenate extensions
	extlist := catbytes(sni, catbytes(groupsext, catbytes(sigalgs,
		catbytes(suppver, catbytes(cookieext, keyshare)))));

	# Cipher suites
	suitebytes := buildsuites(config.suites);

	# Build ClientHello body
	# version(2) + random(32) + session_id_len(1) + session_id(32) +
	# suites_len(2) + suites + compressions(2) + extensions
	bodylen := 2 + 32 + 1 + len session_id + 2 + len suitebytes + 2 + 2 + len extlist;
	body := array [bodylen] of byte;
	off := 0;

	# Legacy version: TLS 1.2 (actual version in extension)
	put16(body, off, RECVERSION);
	off += 2;

	# Random
	body[off:] = random;
	off += 32;

	# Session ID
	body[off] = byte len session_id;
	off++;
	body[off:] = session_id;
	off += len session_id;

	# Cipher suites
	put16(body, off, len suitebytes);
	off += 2;
	body[off:] = suitebytes;
	off += len suitebytes;

	# Compression methods (null only)
	body[off] = byte 1;
	off++;
	body[off] = byte 0;
	off++;

	# Extensions
	put16(body, off, len extlist);
	off += 2;
	body[off:] = extlist;

	return body;
}

buildsniext(name: string): array of byte
{
	namebytes := s2b(name);
	# Extension: type(2) + length(2)
	# SNI list: length(2) + entry: type(1) + name_length(2) + name
	listlen := 1 + 2 + len namebytes;
	extlen := 2 + listlen;
	ext := array [4 + extlen] of byte;
	put16(ext, 0, EXT_SERVER_NAME);
	put16(ext, 2, extlen);
	put16(ext, 4, listlen);
	ext[6] = byte 0;	# host_name type
	put16(ext, 7, len namebytes);
	ext[9:] = namebytes;
	return ext;
}

buildsupportedgroups(groups: list of int): array of byte
{
	n := 2 * len groups;
	ext := array [4 + 2 + n] of byte;
	put16(ext, 0, EXT_SUPPORTED_GROUPS);
	put16(ext, 2, 2 + n);
	put16(ext, 4, n);
	off := 6;
	for(; groups != nil; groups = tl groups) {
		put16(ext, off, hd groups);
		off += 2;
	}
	return ext;
}

# signature_algorithms: the ids of the schemes that are there, in
# SIGORDER's order; in CNSA mode the mode's alone (RFC 9151 5: the
# server's CertificateVerify by one of them, and its chain's
# signatures).
buildsigalgsext(cnsa: int): array of byte
{
	ids := sigids(0, cnsa);
	nalgs := len ids;
	ext := array [4 + 2 + nalgs * 2] of byte;
	put16(ext, 0, EXT_SIGNATURE_ALGORITHMS);
	put16(ext, 2, 2 + nalgs * 2);
	put16(ext, 4, nalgs * 2);
	for(i := 0; ids != nil; ids = tl ids)
		put16(ext, 6 + 2 * i++, hd ids);
	return ext;
}

buildsupportedversions(config: ref Config): array of byte
{
	versions: list of int;
	if(config.maxver >= TLS13)
		versions = TLS13 :: versions;
	if(config.minver <= TLS12)
		versions = TLS12 :: versions;

	nver := 0;
	for(l := versions; l != nil; l = tl l)
		nver++;

	ext := array [4 + 1 + nver * 2] of byte;
	put16(ext, 0, EXT_SUPPORTED_VERSIONS);
	put16(ext, 2, 1 + nver * 2);
	ext[4] = byte (nver * 2);
	off := 5;
	for(l = versions; l != nil; l = tl l) {
		put16(ext, off, hd l);
		off += 2;
	}
	return ext;
}

buildkeyshare(shares: list of (int, array of byte)): array of byte
{
	# one entry per share: group(2) + key_len(2) + key
	listlen := 0;
	for(l := shares; l != nil; l = tl l) {
		(nil, d) := hd l;
		listlen += 2 + 2 + len d;
	}
	ext := array [4 + 2 + listlen] of byte;
	put16(ext, 0, EXT_KEY_SHARE);
	put16(ext, 2, 2 + listlen);
	put16(ext, 4, listlen);
	off := 6;
	for(l = shares; l != nil; l = tl l) {
		(g, d) := hd l;
		put16(ext, off, g);
		put16(ext, off+2, len d);
		ext[off+4:] = d;
		off += 4 + len d;
	}
	return ext;
}

buildsuites(suites: list of int): array of byte
{
	n := 0;
	for(l := suites; l != nil; l = tl l)
		n++;
	buf := array [n * 2] of byte;
	off := 0;
	for(l = suites; l != nil; l = tl l) {
		put16(buf, off, hd l);
		off += 2;
	}
	return buf;
}

buildclientkeyexchange_ecdhe(pubkey: array of byte): array of byte
{
	# Length-prefixed EC point (uncompressed format for X25519 is just 32 bytes)
	buf := array [1 + len pubkey] of byte;
	buf[0] = byte len pubkey;
	buf[1:] = pubkey;
	return buf;
}

buildclientkeyexchange_rsa(encrypted_premaster: array of byte): array of byte
{
	# 2-byte length prefix + encrypted premaster
	buf := array [2 + len encrypted_premaster] of byte;
	put16(buf, 0, len encrypted_premaster);
	buf[2:] = encrypted_premaster;
	return buf;
}

# ================================================================
# Handshake Message Parsing
# ================================================================

# "DOWNGRD" and 01 (1.2) or 00 (1.1 and below) at the end of a ServerHello's random
downgraded(random: array of byte): int
{
	if(len random != 32)
		return 0;
	mark := array[] of {byte 16r44, byte 16r4f, byte 16r57, byte 16r4e, byte 16r47, byte 16r52, byte 16r44};
	for(i := 0; i < len mark; i++)
		if(random[24+i] != mark[i])
			return 0;
	return random[31] == byte 1 || random[31] == byte 0;
}

parseserverhello(data: array of byte, config: ref Config): (array of byte, int, int, int, array of byte, string)
{
	if(len data < 38)
		return (nil, 0, 0, 0, nil, "tls: ServerHello too short");

	# version(2) + random(32) + session_id_len(1)...
	off := 0;
	legacy_version := get16(data, off);
	off += 2;

	server_random := data[off:off+32];
	off += 32;

	sid_len := int data[off];
	off++;
	if(off + sid_len + 3 > len data)
		return (nil, 0, 0, 0, nil, "tls: ServerHello truncated");
	off += sid_len;

	suite := get16(data, off);
	off += 2;

	compression := int data[off];
	off++;
	if(compression != 0)
		return (nil, 0, 0, 0, nil, "tls: non-null compression");

	# Parse extensions
	version := legacy_version;
	key_share_group := 0;
	key_share_data: array of byte;

	if(off + 2 <= len data) {
		ext_len := get16(data, off);
		off += 2;
		ext_end := off + ext_len;
		if(ext_end > len data)
			return (nil, 0, 0, 0, nil, "tls: ServerHello extensions truncated");

		while(off + 4 <= ext_end) {
			etype := get16(data, off);
			elen := get16(data, off + 2);
			off += 4;

			if(off + elen > ext_end)
				return (nil, 0, 0, 0, nil, "tls: ServerHello extension truncated");

			case etype {
			EXT_SUPPORTED_VERSIONS =>
				if(elen >= 2)
					version = get16(data, off);

			EXT_KEY_SHARE =>
				# group(2) + key_len(2) + key
				if(elen >= 4) {
					key_share_group = get16(data, off);
					klen := get16(data, off + 2);
					if(off + 4 + klen <= ext_end)
						key_share_data = data[off+4:off+4+klen];
				}
			}
			off += elen;
		}
		if(off != ext_end)
			return (nil, 0, 0, 0, nil, "tls: ServerHello extension truncated");
	}

	# Validate suite
	found := 0;
	for(l := config.suites; l != nil; l = tl l) {
		if(hd l == suite) {
			found = 1;
			break;
		}
	}
	if(!found)
		return (nil, 0, 0, 0, nil, sys->sprint("tls: server chose unsupported suite 0x%04x", suite));

	# Validate version
	if(version != TLS12 && version != TLS13)
		return (nil, 0, 0, 0, nil, sys->sprint("tls: unsupported version 0x%04x", version));
	# within what this configuration allows: a server answering 1.2 to
	# a client set for 1.3 only was taken at its word
	if(version < config.minver || version > config.maxver)
		return (nil, 0, 0, 0, nil, sys->sprint("tls: server chose version 0x%04x, outside what is configured", version));
	# the suite is one of its version's: a 1.3 suite under 1.2 has no key
	# exchange of its own, and was run as RSA key transport
	if((version == TLS13) != suitefor(suite).tls13)
		return (nil, 0, 0, 0, nil, sys->sprint("tls: suite 0x%04x is not one of version 0x%04x", suite, version));
	# RFC 8446 4.1.3: a server that speaks 1.3 and was asked for less
	# says so in the last eight bytes of its random; we offered 1.3, so
	# seeing it means the offer was cut out on the way
	if(version == TLS12 && config.maxver >= TLS13 && downgraded(server_random))
		return (nil, 0, 0, 0, nil, "tls: downgrade to TLS 1.2 detected");

	return (server_random, suite, version, key_share_group, key_share_data, nil);
}

parsecertificatemsg(data: array of byte): (list of array of byte, string)
{
	if(len data < 3)
		return (nil, "tls: Certificate msg too short");

	total_len := get24(data, 0);
	off := 3;
	end := off + total_len;
	if(end > len data)
		return (nil, "tls: Certificate msg truncated");
	certs: list of array of byte;

	while(off + 3 <= end) {
		cert_len := get24(data, off);
		off += 3;
		if(off + cert_len > end)
			return (nil, "tls: certificate truncated");
		certs = data[off:off+cert_len] :: certs;
		off += cert_len;
	}
	if(off != end)
		return (nil, "tls: certificate truncated");

	# Reverse to get original order (leaf first)
	result: list of array of byte;
	for(l := certs; l != nil; l = tl l)
		result = hd l :: result;

	return (result, nil);
}

parsecertificatemsg13(data: array of byte): (list of array of byte, string)
{
	if(len data < 4)
		return (nil, "tls: Certificate msg too short");

	# TLS 1.3: request_context(1) + certificate_list
	ctx_len := int data[0];
	off := 1 + ctx_len;

	if(off + 3 > len data)
		return (nil, "tls: Certificate msg truncated");

	total_len := get24(data, off);
	off += 3;
	certs: list of array of byte;

	end := off + total_len;
	if(end > len data)
		return (nil, "tls: Certificate msg truncated");
	while(off + 3 <= end) {
		cert_len := get24(data, off);
		off += 3;
		if(off + cert_len > end)
			return (nil, "tls: certificate truncated");
		certs = data[off:off+cert_len] :: certs;
		off += cert_len;

		# TLS 1.3: extensions per certificate entry
		if(off + 2 <= end) {
			ext_len := get16(data, off);
			if(off + 2 + ext_len > end)
				return (nil, "tls: certificate extensions truncated");
			off += 2 + ext_len;
		}
	}
	if(off != end)
		return (nil, "tls: certificate truncated");

	# Reverse
	result: list of array of byte;
	for(l := certs; l != nil; l = tl l)
		result = hd l :: result;

	return (result, nil);
}

parseserverkeyexchange(data: array of byte,
	client_random, server_random: array of byte,
	server_certs: list of array of byte, insecure: int): (int, array of byte, string)
{
	if(len data < 4)
		return (0, nil, "tls: ServerKeyExchange too short");

	off := 0;

	# EC parameters
	curve_type := int data[off];
	off++;
	if(curve_type != 3)	# named_curve
		return (0, nil, "tls: unsupported curve type");

	named_curve := get16(data, off);
	off += 2;

	if(!member(tls12curves(), named_curve))
		return (0, nil, sys->sprint("tls: unsupported named curve 0x%04x", named_curve));

	point_len := int data[off];
	off++;
	if(off + point_len > len data)
		return (0, nil, "tls: EC point truncated");

	ecpoint := data[off:off+point_len];
	off += point_len;

	# The signature over the ECDHE params authenticates the key exchange;
	# it is mandatory unless verification is explicitly disabled.
	if(!insecure) {
		if(server_certs == nil)
			return (0, nil, "tls: ServerKeyExchange before Certificate");
		if(off + 4 > len data)
			return (0, nil, "tls: ServerKeyExchange is not signed");
		scheme := get16(data, off);
		off += 2;
		sig_len := get16(data, off);
		off += 2;
		if(off + sig_len != len data)
			return (0, nil, "tls: ServerKeyExchange signature length");
		sig := data[off:off+sig_len];

		# signed content: client_random(32) + server_random(32) + server_params
		params_len := 1 + 2 + 1 + point_len;
		signed_content := array [32 + 32 + params_len] of byte;
		signed_content[0:] = client_random;
		signed_content[32:] = server_random;
		signed_content[64:] = data[0:params_len];

		verr := sigverify(server_certs, scheme, signed_content, sig, 0, 0);
		if(verr != nil)
			return (0, nil, "tls: ServerKeyExchange: " + verr);
	}

	return (named_curve, ecpoint, nil);
}

# ================================================================
# Certificate Verification
# ================================================================

verifycerts(cs: ref ConnState, certs: list of array of byte): string
{
	if(certs == nil)
		return "tls: no server certificates";

	# A pinned key stands in for the chain and the name: the peer is
	# whoever holds that key (its CertificateVerify is checked apart).
	if(cs.pinspki != nil)
		return verifyspkipin(cs.pinspki, hd certs);

	# Use X509 to verify certificate chain
	usage := X509->Usage_ServerAuth;
	if(cs.cnsa)
		usage |= X509->Usage_CNSA;
	(ok, err) := x509->verify_certchain(certs, usage);
	if(!ok && !cs.insecure)
		return "tls: certificate chain verification failed: " + err;

	# Verify hostname matches certificate CN/SAN
	if(cs.servername != nil && len cs.servername > 0) {
		herr := verifyhostname(cs.servername, hd certs);
		if(herr != nil && !cs.insecure)
			return herr;
	}

	# and that it is a server's certificate, for what this handshake
	# does with its key
	s := suitefor(cs.suite);
	uerr := serverusage(hd certs, s.tls13 || s.kex == Tlssuite->ECDHE);
	if(uerr != nil && !cs.insecure)
		return uerr;
	return nil;
}

verifyspkipin(pin: array of byte, leaf: array of byte): string
{
	spki := certspki(leaf);
	if(spki == nil)
		return "tls: no SubjectPublicKeyInfo in the server certificate";
	digest := array [Keyring->SHA256dlen] of byte;
	keyring->sha256(spki, len spki, digest, nil);
	if(!bytescmp(digest, pin))
		return "tls: server key does not match the pinned key";

	# The pinned key must be the key the server's signature is checked
	# with.  certspki finds the bytes the pin is over; the signature is
	# checked (sigverify) with the key X509 reads from the same
	# certificate.  A certificate the two read differently could pass
	# the pin on one key and sign with another, so the key bits and
	# algorithm the pinned bytes hold are matched against X509's.
	(oid, bits) := spkikey(spki);
	if(bits == nil)
		return "tls: the pinned SubjectPublicKeyInfo does not parse";
	(serr, signed) := x509->Signed.decode(leaf);
	if(serr != nil)
		return "tls: decode cert: " + serr;
	(cerr, cert) := x509->Certificate.decode(signed.tobe_signed);
	if(cerr != nil)
		return "tls: decode TBSCert: " + cerr;
	pk := cert.subject_pkinfo;
	if(pk == nil || pk.alg_id == nil || !oideq(pk.alg_id.oid, oid) ||
	   !bytescmp(pk.subject_pk, bits))
		return "tls: the pinned key is not the certificate's key";
	return nil;
}

# The algorithm and key bits of a DER SubjectPublicKeyInfo, read as
# X509's parse_pkinfo reads one: SEQUENCE { AlgorithmIdentifier
# SEQUENCE { OID, ... }, BIT STRING with no unused bits }.
spkikey(spki: array of byte): (ref ASN1->Oid, array of byte)
{
	(err, e) := asn1->decode(spki);
	if(err != nil || e == nil)
		return (nil, nil);
	(ok, el) := e.is_seq();
	if(!ok || len el != 2)
		return (nil, nil);
	al: list of ref ASN1->Elem;
	(ok, al) = (hd el).is_seq();
	if(!ok || al == nil)
		return (nil, nil);
	oid: ref ASN1->Oid;
	(ok, oid) = (hd al).is_oid();
	if(!ok || oid == nil)
		return (nil, nil);
	unused: int;
	bits: array of byte;
	(ok, unused, bits) = (hd tl el).is_bitstring();
	if(!ok || unused != 0 || bits == nil)
		return (nil, nil);
	return (oid, bits);
}

# The DER header at a[off]: (tag, header length, content length), or
# tag -1 if it is malformed or runs past the end of a.
dertlv(a: array of byte, off: int): (int, int, int)
{
	if(off < 0 || off + 2 > len a)
		return (-1, 0, 0);
	tag := int a[off];
	if((tag & 16r1F) == 16r1F)
		return (-1, 0, 0);	# multi-byte tags do not occur here
	n := int a[off+1];
	hdr := 2;
	if(n & 16r80) {
		k := n & 16r7F;
		if(k == 0 || k > 3 || off + 2 + k > len a)
			return (-1, 0, 0);
		# DER lengths are shortest-form: no leading zero and no long form
		# for a value below 128.  Reject BER alternatives so the raw bytes
		# hashed for a pin have exactly one structural interpretation.
		if(a[off+2] == byte 0)
			return (-1, 0, 0);
		n = 0;
		for(i := 0; i < k; i++)
			n = (n << 8) | int a[off+2+i];
		if(n < 128)
			return (-1, 0, 0);
		hdr += k;
	}
	if(n > len a - off - hdr)
		return (-1, 0, 0);
	return (tag, hdr, n);
}

# The raw DER SubjectPublicKeyInfo of a certificate, as it is hashed
# for a pin: Certificate { tbsCertificate { [0] version OPTIONAL,
# serial, signature, issuer, validity, subject, spki, ... } ... }.
certspki(der: array of byte): array of byte
{
	(t, h, n) := dertlv(der, 0);
	if(t != 16r30 || h + n != len der)
		return nil;
	off := h;
	(t, h, n) = dertlv(der, off);	# tbsCertificate
	if(t != 16r30)
		return nil;
	off += h;
	end := off + n;
	(t, h, n) = dertlv(der, off);
	if(t == 16rA0) {
		off += h + n;
		(t, h, n) = dertlv(der, off);
	}
	for(i := 0; i < 5; i++) {	# serial .. subject
		if(t < 0 || off + h + n > end)
			return nil;
		off += h + n;
		(t, h, n) = dertlv(der, off);
	}
	if(t != 16r30 || off + h + n > end)
		return nil;
	return der[off:off+h+n];
}

# The CertificateRequest's signature_algorithms extension offers alg.
certreqsigalg(m: array of byte, alg: int): int
{
	if(len m < 1)
		return 0;
	off := 1 + int m[0];	# skip certificate_request_context
	if(off + 2 > len m)
		return 0;
	end := off + 2 + get16(m, off);
	if(end > len m)
		return 0;
	for(off += 2; off + 4 <= end; ) {
		etype := get16(m, off);
		elen := get16(m, off + 2);
		off += 4;
		if(off + elen > end)
			return 0;
		if(etype == EXT_SIGNATURE_ALGORITHMS && elen >= 2) {
			n := get16(m, off);
			if(2 + n > elen)
				return 0;
			for(i := 0; i + 1 < n; i += 2)
				if(get16(m, off + 2 + i) == alg)
					return 1;
		}
		off += elen;
	}
	return 0;
}

# A CertificateVerify's body (RFC 8446 §4.4.3): scheme p's signature,
# with the raw private key, over 64 spaces, the context string, a
# zero byte and the transcript hash.
certverify13(context_str: string, transcript_hash, key: array of byte, p: ref Sig): (array of byte, string)
{
	content := array [64 + len context_str + 1 + len transcript_hash] of byte;
	for(i := 0; i < 64; i++)
		content[i] = byte 16r20;
	content[64:] = array of byte context_str;
	content[64 + len context_str] = byte 0;
	content[64 + len context_str + 1:] = transcript_hash;

	sig := signwith(p, key, content);
	if(sig == nil)
		return (nil, "tls: CertificateVerify signature failed");
	cv := array [4 + len sig] of byte;
	put16(cv, 0, p.id);
	put16(cv, 2, len sig);
	cv[4:] = sig;
	return (cv, nil);
}

signwith(p: ref Sig, key, msg: array of byte): array of byte
{
	sig: array of byte;
	{
		sig = p.m->sign(key, msg);
	} exception {
	"*" =>
		sig = nil;
	}
	return sig;
}

# Verify that hostname matches the leaf certificate's CN or SAN dNSName entries.
# RFC 6125: prefer SAN over CN; wildcard matching for *.example.com.
verifyhostname(hostname: string, certder: array of byte): string
{
	# Decode the X.509 certificate
	(serr, signed) := x509->Signed.decode(certder);
	if(serr != nil)
		return "tls: hostname verify: decode cert: " + serr;

	(cerr, cert) := x509->Certificate.decode(signed.tobe_signed);
	if(cerr != nil)
		return "tls: hostname verify: decode TBSCert: " + cerr;

	# An IP address is matched against the SAN's iPAddress entries
	# alone, a name against its dNSName entries and then the CN
	# (RFC 6125 1.7.2, 6.2.1).
	(isip, addr) := ipliteral(hostname);

	# SubjectAltName first (RFC 6125). Decode only that extension, so an
	# unrelated extension this x509 cannot parse does not hide it, and
	# fail closed: a SAN that is present but undecodable is an error.
	san_checked := 0;
	san_oid := ref x509->objIdTab[x509->id_ce_subjectAltName];
	for(xl := cert.exts; xl != nil; xl = tl xl) {
		ext := hd xl;
		if(!oideq(ext.oid, san_oid))
			continue;
		(derr, ec) := x509->ExtClass.decode(ext);
		if(derr != "" || ec == nil)
			return sys->sprint("tls: hostname verify: bad subjectAltName: %s", derr);
		pick san := ec {
		SubjectAltName =>
			san_checked = 1;
			for(al := san.alias; al != nil; al = tl al) {
				gn := hd al;
				pick g := gn {
				dNSName =>
					if(!isip && matchhostname(hostname, g.str))
						return nil;
				iPAddress =>
					if(isip && ipmatch(addr, g.ip))
						return nil;
				}
			}
		* =>
			return "tls: hostname verify: subjectAltName decoded as another extension";
		}
	}

	# If SAN was present but didn't match, fail (RFC 6125 §6.4.4)
	if(san_checked)
		return sys->sprint("tls: hostname %s does not match any subjectAltName", hostname);
	if(isip)
		return sys->sprint("tls: certificate names no IP address %s", hostname);

	# Fall back to CN in subject
	for(rdl := cert.subject.rd_names; rdl != nil; rdl = tl rdl) {
		rdn := hd rdl;
		for(al := rdn.avas; al != nil; al = tl al) {
			ava := hd al;
			if(ava.oid != nil && x509->objIdTab != nil &&
			   ava.oid.nums != nil && len ava.oid.nums > 0) {
				cn_oid := ref x509->objIdTab[x509->id_at_commonName];
				if(oideq(ava.oid, cn_oid)) {
					if(matchhostname(hostname, ava.value))
						return nil;
				}
			}
		}
	}

	return sys->sprint("tls: hostname %s does not match certificate", hostname);
}

# An IPv4 or IPv6 address written as text, as a reference identity: one
# with a colon, or digits and dots (IPaddr.parse alone would take an
# all-hex name, a host called cafe, for an IPv6 address)
ipliteral(s: string): (int, IPaddr)
{
	colon := 0;
	numeric := 1;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ':')
			colon = 1;
		else if(c != '.' && (c < '0' || c > '9'))
			numeric = 0;
	}
	if(!colon && !numeric || s == "")
		return (0, IPaddr(nil));
	if(ip == nil) {
		ip = load IP IP->PATH;
		if(ip == nil)
			return (0, IPaddr(nil));
		ip->init();
	}
	(ok, a) := IPaddr.parse(s);
	if(ok < 0)
		return (0, a);
	return (1, a);
}

# An iPAddress entry is the address's 4 or 16 bytes (RFC 5280 4.2.1.6)
ipmatch(a: IPaddr, b: array of byte): int
{
	case len b {
	4 =>
		if(!a.isv4())
			return 0;
		v := a.v4();
		for(i := 0; i < 4; i++)
			if(v[i] != b[i])
				return 0;
		return 1;
	16 =>
		return a.eq(IPaddr.newv6(b));
	}
	return 0;
}

oideq(a, b: ref ASN1->Oid): int
{
	if(a == nil || b == nil)
		return 0;
	if(a.nums == nil || b.nums == nil)
		return 0;
	if(len a.nums != len b.nums)
		return 0;
	for(i := 0; i < len a.nums; i++)
		if(a.nums[i] != b.nums[i])
			return 0;
	return 1;
}

# Match hostname against a certificate name pattern.
# Supports wildcards: *.example.com matches foo.example.com
# but not foo.bar.example.com or example.com.
matchhostname(hostname, pattern: string): int
{
	h := strlower(hostname);
	p := strlower(pattern);

	# Exact match
	if(h == p)
		return 1;

	# Wildcard: *.domain
	if(len p > 2 && p[0] == '*' && p[1] == '.') {
		suffix := p[1:];	# .example.com
		# hostname must have exactly one label before the suffix
		dot := strindex(h, '.');
		if(dot > 0 && h[dot:] == suffix)
			return 1;
	}
	return 0;
}

strlower(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'A' && c <= 'Z')
			c = c - 'A' + 'a';
		r[len r] = c;
	}
	return r;
}

strindex(s: string, c: int): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == c)
			return i;
	return -1;
}

verifycertverify(cs: ref ConnState, data: array of byte, certs: list of array of byte): string
{
	return verifycertverify_hash(cs, data, certs, hashcurrent(cs));
}

# certverify_fail_context — wrap a CertificateVerify failure with the
# context users actually need to diagnose it: the negotiated version /
# suite, the expected hostname, and the leaf cert's subject CN. When a
# TLS-intercepting middlebox (corporate proxy, antivirus, captive portal)
# replaces the cert chain, the subject CN here will differ from the
# servername we asked for — that's the smoking gun. Returning a generic
# "ECDSA verification failed" without this context was the GH #230
# experience: identical message regardless of root cause.
certverify_fail_context(cs: ref ConnState, certs: list of array of byte,
	what: string): string
{
	leaf_cn := "<no leaf cert>";
	if(certs != nil) {
		(serr, signed) := x509->Signed.decode(hd certs);
		if(serr == nil) {
			(cerr, cert) := x509->Certificate.decode(signed.tobe_signed);
			if(cerr == nil && cert.subject != nil) {
				# Mirror of verifyhostname's CN extraction (see CN
				# fallback there); fields are cert.subject.rd_names ->
				# RDName.avas -> AVA.{oid,value}.
				cn_oid := ref x509->objIdTab[x509->id_at_commonName];
				for(rdl := cert.subject.rd_names; rdl != nil; rdl = tl rdl) {
					rdn := hd rdl;
					for(al := rdn.avas; al != nil; al = tl al) {
						ava := hd al;
						if(ava.oid != nil && oideq(ava.oid, cn_oid))
							leaf_cn = ava.value;
					}
				}
			}
		}
	}
	hint := "";
	if(cs.servername != "" && leaf_cn != "<no leaf cert>" && leaf_cn != cs.servername)
		hint = " (CN mismatch suggests TLS-intercepting proxy)";
	return sys->sprint("tls: CertificateVerify: %s [host=%s leaf-cn=%s version=0x%04x suite=0x%04x]%s",
		what, cs.servername, leaf_cn, cs.version, cs.suite, hint);
}

verifycertverify_hash(cs: ref ConnState, data: array of byte, certs: list of array of byte,
	transcript_hash: array of byte): string
{
	# TLS 1.3 CertificateVerify (RFC 8446 §4.4.3)
	if(len data < 4)
		return "tls: CertificateVerify too short";

	sig_alg := get16(data, 0);
	sig_len := get16(data, 2);
	if(4 + sig_len > len data)
		return "tls: CertificateVerify truncated";
	sig := data[4:4+sig_len];
	context_str := "TLS 1.3, server CertificateVerify";
	content := array [64 + len context_str + 1 + len transcript_hash] of byte;
	for(i := 0; i < 64; i++)
		content[i] = byte 16r20;
	content[64:] = array of byte context_str;
	content[64 + len context_str] = byte 0;
	content[64 + len context_str + 1:] = transcript_hash;

	if(certs == nil)
		return "tls: CertificateVerify without a server Certificate";
	verr := sigverify(certs, sig_alg, content, sig, 1, cs.cnsa);
	if(verr != nil)
		# When this fails on a network where openssl s_client succeeds,
		# the most likely cause is a TLS-intercepting middlebox presenting
		# a substitute chain (INFR-309).
		return certverify_fail_context(cs, certs, verr);
	return nil;
}


verifyfinished13(cs: ref ConnState, data: array of byte, traffic_secret: array of byte): string
{
	return verifyfinished13_hash(cs, data, traffic_secret, hashcurrent(cs));
}

verifyfinished13_hash(cs: ref ConnState, data: array of byte, traffic_secret: array of byte,
	transcript_hash: array of byte): string
{
	hashlen := suitefor(cs.suite).hash;
	if(len data != hashlen)
		return "tls: Finished wrong length";

	finished_key := hkdf_expand_label(hashlen, traffic_secret, "finished", nil, hashlen);
	expected := hmac_hash(hashlen, finished_key, transcript_hash);

	if(!bytescmp(data, expected))
		return "tls: server Finished verification failed";

	return nil;
}

# ================================================================
# RSA Public Key Extraction, for TLS 1.2's RSA key exchange
# ================================================================

extractrsakey(certs: list of array of byte): (ref RSAKey, string)
{
	if(certs == nil)
		return (nil, "tls: no certificates");

	leaf := hd certs;

	# Decode the X.509 certificate Signed wrapper
	(serr, signed) := x509->Signed.decode(leaf);
	if(serr != nil)
		return (nil, "tls: decode cert: " + serr);

	# Decode the TBSCertificate
	(cerr, cert) := x509->Certificate.decode(signed.tobe_signed);
	if(cerr != nil)
		return (nil, "tls: decode TBSCert: " + cerr);

	# Extract public key from SubjectPublicKeyInfo
	(pkerr, _, pk) := cert.subject_pkinfo.getPublicKey();
	if(pkerr != nil)
		return (nil, "tls: extract key: " + pkerr);
	if(pk == nil)
		return (nil, "tls: no public key");

	pick rpk := pk {
	RSA =>
		# a peer's key may be made to cost: one of 16384 bits with a
		# huge exponent takes seconds a signature
		k := rpk.pk;
		if(k == nil || k.modulus == nil || k.exponent == nil ||
		   k.modulus.bits() > 8192 || k.exponent.bits() > 32)
			return (nil, "tls: RSA key past 8192 bits or with an exponent past 32 bits");
		return (k, nil);
	* =>
		return (nil, "tls: not an RSA public key");
	}
}

# ================================================================
# Handshake Message I/O
# ================================================================

sendhsmsg(cs: ref ConnState, mtype: int, data: array of byte): string
{
	msg := hsmsg(mtype, data);

	# Hash the handshake message
	updatehash(cs, msg);

	return writerecord(cs, CT_HANDSHAKE, msg);
}

readhsmsg(cs: ref ConnState): (int, array of byte, string)
{
	for(;;) {
		# a whole message buffered (a record may carry several): take it
		if(cs.hsbuf != nil && len cs.hsbuf - cs.hsoff >= 4) {
			rem := cs.hsbuf[cs.hsoff:];
			mtype := int rem[0];
			mlen := get24(rem, 1);
			limit := MAXHSMSG;
			if(cs.hsmax > 0)
				limit = cs.hsmax;
			if(mlen > limit)
				return (0, nil, "tls: handshake message too long");
			if(4 + mlen <= len rem) {
				updatehash(cs, rem[0:4+mlen]);
				cs.hsoff += 4 + mlen;
				if(cs.hsoff >= len cs.hsbuf) {
					cs.hsbuf = nil;
					cs.hsoff = 0;
				}
				return (mtype, rem[4:4+mlen], nil);
			}
		}

		# Read record (possibly encrypted)
		(ctype, payload, rerr) := readrecord(cs);
		if(rerr != nil) {
			# the connection ended part way through a message
			if(cs.hsbuf != nil && cs.hsoff < len cs.hsbuf) {
				if(len cs.hsbuf - cs.hsoff < 4)
					return (0, nil, "tls: handshake message too short");
				return (0, nil, "tls: handshake message truncated");
			}
			return (0, nil, rerr);
		}

		# TLS 1.3: silently skip CCS records (middlebox compatibility)
		if(ctype == CT_CHANGE_CIPHER_SPEC)
			continue;

		if(ctype == CT_ALERT) {
			if(len payload >= 2)
				return (0, nil, sys->sprint("tls: alert level=%d desc=%d",
					int payload[0], int payload[1]));
			return (0, nil, "tls: received alert");
		}

		if(ctype != CT_HANDSHAKE)
			return (0, nil, sys->sprint("tls: expected handshake, got type %d", ctype));
		# RFC 8446 5.1: "Implementations MUST NOT send zero-length
		# fragments of Handshake types" (a peer could send them for
		# ever, each one a turn of this loop)
		if(len payload == 0)
			return (0, nil, "tls: empty handshake record");

		# a message may be longer than a record, and go on in the
		# next (RFC 8446 §5.1, RFC 5246 §6.2.1): a certificate chain
		# often does.  What is left of the last record comes first.
		if(cs.hsbuf == nil || cs.hsoff >= len cs.hsbuf)
			cs.hsbuf = payload;
		else {
			rest := cs.hsbuf[cs.hsoff:];
			nb := array[len rest + len payload] of byte;
			nb[0:] = rest;
			nb[len rest:] = payload;
			cs.hsbuf = nb;
		}
		cs.hsoff = 0;
	}
}

# ================================================================
# Handshake Hashing
# ================================================================

updatehash(cs: ref ConnState, data: array of byte)
{
	# Both transcripts until the suite is known; hashcurrent() hashes
	# the one cs.suite needs.
	cs.tr256 = trcat(cs.tr256, data);
	cs.tr384 = trcat(cs.tr384, data);
}

# a then b, in a new array: the transcript shares no bytes with a
# buffer the record layer reuses.
trcat(a, b: array of byte): array of byte
{
	c := array[len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

hashcurrent(cs: ref ConnState): array of byte
{
	# The transcript hash for the negotiated suite
	if(suitefor(cs.suite).hash == Tlssuite->SHA384) {
		digest := array [Keyring->SHA384dlen] of byte;
		keyring->sha384(cs.tr384, len cs.tr384, digest, nil);
		return digest;
	}
	digest := array [Keyring->SHA256dlen] of byte;
	keyring->sha256(cs.tr256, len cs.tr256, digest, nil);
	return digest;
}

hashfinish(cs: ref ConnState): array of byte
{
	return hashcurrent(cs);
}

hash_empty(cs: ref ConnState): array of byte
{
	# Hash of empty string using the suite's hash algorithm
	hashlen := suitefor(cs.suite).hash;
	digest := array [hashlen] of byte;
	if(hashlen == Tlssuite->SHA384)
		keyring->sha384(nil, 0, digest, nil);
	else
		keyring->sha256(nil, 0, digest, nil);
	return digest;
}

# ================================================================
# Key Derivation
# ================================================================

# A suite's hash is h below: Tlssuite->SHA256 or Tlssuite->SHA384,
# which is the length of its digest.

# TLS 1.2 PRF — RFC 5246 §5: P_hash where hash is suite's PRF hash (SHA-256 or SHA-384)
tls12_prf(h: int, secret, label, seed: array of byte, n: int): array of byte
{
	labelseed := catbytes(label, seed);
	result := array [n] of byte;
	off := 0;

	# A(0) = seed, A(i) = HMAC(secret, A(i-1))
	a := labelseed;
	while(off < n) {
		a = hmac_hash(h, secret, a);
		p := hmac_hash(h, secret, catbytes(a, labelseed));
		m := len p;
		if(off + m > n)
			m = n - off;
		result[off:] = p[0:m];
		off += m;
	}
	return result;
}

# HKDF-Extract (RFC 5869)
hkdf_extract(h: int, salt, ikm: array of byte): array of byte
{
	return hmac_hash(h, salt, ikm);
}

# HKDF-Expand (RFC 5869)
hkdf_expand(h: int, prk, info: array of byte, length: int): array of byte
{
	hashlen := h;
	n := (length + hashlen - 1) / hashlen;
	result := array [n * hashlen] of byte;
	t: array of byte;

	for(i := 1; i <= n; i++) {
		input: array of byte;
		if(t == nil)
			input = catbytes(info, array [1] of {byte i});
		else
			input = catbytes(t, catbytes(info, array [1] of {byte i}));
		t = hmac_hash(h, prk, input);
		off := (i - 1) * hashlen;
		result[off:] = t;
	}
	return result[0:length];
}

# HKDF-Expand-Label (TLS 1.3)
hkdf_expand_label(h: int, secret: array of byte, label: string, context: array of byte, length: int): array of byte
{
	# HkdfLabel = length(2) + label_len(1) + "tls13 " + label + context_len(1) + context
	full_label := s2b("tls13 " + label);
	ctx := context;
	if(ctx == nil)
		ctx = array [0] of byte;

	info := array [2 + 1 + len full_label + 1 + len ctx] of byte;
	put16(info, 0, length);
	info[2] = byte len full_label;
	info[3:] = full_label;
	info[3 + len full_label] = byte len ctx;
	if(len ctx > 0)
		info[4 + len full_label:] = ctx;

	return hkdf_expand(h, secret, info, length);
}

# Derive traffic keys from a traffic secret (RFC 8446 7.3), of the
# lengths the suite's AEAD takes
derivekeys(secret: array of byte, s: ref Suite): (array of byte, array of byte)
{
	key := hkdf_expand_label(s.hash, secret, "key", nil, s.keylen);
	iv := hkdf_expand_label(s.hash, secret, "iv", nil, s.ivlen);

	return (key, iv);
}

# HMAC with the hash h
hmac_hash(h: int, key, data: array of byte): array of byte
{
	digest := array [h] of byte;

	case h {
	Tlssuite->SHA384 =>
		keyring->hmac_sha384(data, len data, key, digest, nil);
	* =>
		keyring->hmac_sha256(data, len data, key, digest, nil);
	}
	return digest;
}

# A TLS 1.2 key block (RFC 5246 6.3) as the client's key and IV and
# the server's, each of the lengths the suite's AEAD takes
splitkeyblock(s: ref Suite, keyblock: array of byte): (array of byte, array of byte, array of byte, array of byte)
{
	klen := s.keylen;
	ivlen := s.ivlen;
	off := 0;

	cw_key := keyblock[off:off+klen];
	off += klen;
	sw_key := keyblock[off:off+klen];
	off += klen;
	cw_iv := keyblock[off:off+ivlen];
	off += ivlen;
	sw_iv := keyblock[off:off+ivlen];

	return (cw_key, cw_iv, sw_key, sw_iv);
}


put16(buf: array of byte, off: int, val: int)
{
	buf[off] = byte (val >> 8);
	buf[off + 1] = byte val;
}

put24(buf: array of byte, off: int, val: int)
{
	buf[off] = byte (val >> 16);
	buf[off + 1] = byte (val >> 8);
	buf[off + 2] = byte val;
}

put64(buf: array of byte, off: int, val: big)
{
	for(i := 0; i < 8; i++) {
		shift := 56 - i * 8;
		buf[off + i] = byte (int (val >> shift) & 16rFF);
	}
}

get16(buf: array of byte, off: int): int
{
	return (int buf[off] << 8) | int buf[off + 1];
}

get24(buf: array of byte, off: int): int
{
	return (int buf[off] << 16) | (int buf[off + 1] << 8) | int buf[off + 2];
}

s2b(s: string): array of byte
{
	return array of byte s;
}

catbytes(a, b: array of byte): array of byte
{
	if(a == nil)
		return b;
	if(b == nil)
		return a;
	r := array [len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

bytescmp(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	d := 0;
	for(i := 0; i < len a; i++)
		d |= int a[i] ^ int b[i];
	return d == 0;
}

# n random bytes, or nil: there is no handshake without them
randombytes(n: int): array of byte
{
	buf := array [n] of byte;
	if(!randombuf(buf, n))
		return nil;
	return buf;
}

# the generator, by its name in the name space first: a name space made
# without the devices (NODEVS) has no #c, and has /dev/random only if it
# was given it
openrandom(): ref Sys->FD
{
	names := array[] of {"#c/notquiterandom", "/dev/notquiterandom", "/dev/urandom", "#c/random", "/dev/random"};
	for(i := 0; i < len names; i++){
		fd := sys->open(names[i], Sys->OREAD);
		if(fd != nil)
			return fd;
	}
	return nil;
}

#
# Fill buf with n random bytes; 0 if that cannot be done.  A read's count
# was not looked at, so a short one left the rest of a key zero; and with
# no generator to open (a name space with no #c and no /dev/random) the
# bytes were made from the millisecond clock, which anyone watching the
# connection knows to within a few values: the X25519 private key, the
# RSA premaster secret and the client random with them.  Now the
# handshake does not happen.
#
randombuf(buf: array of byte, n: int): int
{
	if(randomfd == nil)
		randomfd = openrandom();
	if(randomfd == nil)
		return 0;
	for(o := 0; o < n; ){
		m := sys->read(randomfd, buf[o:n], n-o);
		if(m <= 0)
			return 0;
		o += m;
	}
	return 1;
}

keptfds(): list of int
{
	if(randomfd == nil)
		return nil;
	return randomfd.fd :: nil;
}

# ================================================================
# Post-handshake messages (both sides, TLS 1.3)
# ================================================================

# The handshake messages of one record after the handshake: nil, or
# why the connection ends.  What may come (RFC 8446 4.6):
#	KeyUpdate, either way under TLS 1.3: the peer's key moves on
#		(4.6.3), and if it asks for ours the writer is told
#		(rekey);
#	NewSessionTicket, to a client under TLS 1.3: not used, there is
#		no resumption;
#	HelloRequest, to a client under TLS 1.2: not answered, there is
#		no renegotiation (RFC 5246 7.4.1.1 lets a client ignore
#		it);
# and nothing else: a CertificateRequest was not offered
# (post_handshake_auth), a ClientHello or ServerHello after the
# handshake is a renegotiation.  A message may go on in the next record
# (5.1): its beginning is kept in phbuf, once its type and length have
# been seen to be ones that may come.  (The rest of a split message
# was read as the start of another, which ended the connection; and
# under TLS 1.2 any message at all was passed over.)
posthandshake(cs: ref ConnState, data: array of byte): string
{
	if(len data == 0)
		return "tls: empty handshake record (decode_error)";
	if(cs.phbuf != nil) {
		nb := array[len cs.phbuf + len data] of byte;
		nb[0:] = cs.phbuf;
		nb[len cs.phbuf:] = data;
		data = nb;
		cs.phbuf = nil;
	}
	off := 0;
	while(off + 4 <= len data) {
		mtype := int data[off];
		mlen := get24(data, off+1);
		max := -1;
		if(cs.version == TLS13) {
			case mtype {
			HT_KEY_UPDATE =>
				max = 1;
			HT_NEW_SESSION_TICKET =>
				if(!cs.isserver)
					max = MAXTICKET;
			}
		} else if(mtype == HT_HELLO_REQUEST && !cs.isserver)
			max = 0;
		if(max < 0)
			return sys->sprint("tls: handshake message of type %d after the handshake (unexpected_message)", mtype);
		if(mlen > max || mtype == HT_KEY_UPDATE && mlen != 1)
			return sys->sprint("tls: handshake message of type %d of %d bytes (decode_error)", mtype, mlen);
		if(off + 4 + mlen > len data)
			break;
		body := data[off+4:off+4+mlen];
		off += 4 + mlen;
		if(mtype == HT_KEY_UPDATE) {
			if(int body[0] > 1)
				return "tls: KeyUpdate asks for neither (illegal_parameter)";
			# 5.1: a message does not span a change of key, and
			# what follows a KeyUpdate is under the new one
			if(off != len data)
				return "tls: more in a KeyUpdate's record (unexpected_message)";
			s := suitefor(cs.suite);
			hashlen := s.hash;
			if(cs.isserver) {
				cs.cts = hkdf_expand_label(hashlen, cs.cts, "traffic upd", nil, hashlen);
				(cs.readkey, cs.readiv) = derivekeys(cs.cts, s);
			} else {
				cs.sts = hkdf_expand_label(hashlen, cs.sts, "traffic upd", nil, hashlen);
				(cs.readkey, cs.readiv) = derivekeys(cs.sts, s);
			}
			cs.readseq = big 0;
			if(int body[0] == 1)
				cs.kureply = 1;	# ours, before the writer's next record
		}
	}
	if(off < len data) {
		rest := array[len data - off] of byte;
		rest[0:] = data[off:];
		cs.phbuf = rest;
	}
	return nil;
}

# ================================================================
# Server (TLS 1.3 only)
# ================================================================
#
# What a ClientHello offers.  Each list is in the order the client
# sent it.

Hello: adt {
	sessid:		array of byte;
	suites:		list of int;
	versions:	list of int;
	groups:		list of int;
	shares:		list of (int, array of byte);
	sigalgs:	list of int;
	sni:		string;
	alpn:		list of string;
	hasalpn:	int;
	hassigalgs:	int;
	haskeyshare:	int;
};

# The groups a server takes, in its preference: the CNSA hybrid
# first, then the other post-quantum one, of those that are loaded;
# in CNSA mode (cnsapolicy) the CNSA hybrid alone.  Among the suites
# (serversuite) the client's order decides: it knows whether it has
# AES instructions.
servergroups(cnsa: int): list of int
{
	if(cnsa)
		return have(GROUP_SECP384R1MLKEM1024 :: nil);
	return have(GROUP_SECP384R1MLKEM1024 :: GROUP_X25519MLKEM768 :: GROUP_X25519 :: GROUP_SECP256R1 :: nil);
}

# Is a suite there for a server at all?
anyserversuite(cnsa: int): int
{
	for(l := ciphers; l != nil; l = tl l)
		if(serversuite((hd l).id, cnsa))
			return 1;
	return 0;
}

server(fd: ref Sys->FD, config: ref ServerConfig): (ref Conn, string)
{
	if(config == nil || config.certs == nil || config.key == nil)
		return (nil, "tls: server has no certificate or key");
	sig := signer(config.key);
	if(sig == nil)
		return (nil, "tls: " + nosigner("the server's"));
	cs := ref ConnState;
	cs.fd = fd;
	cs.isserver = 1;
	cs.cnsa = cnsapolicy();
	# the mode signs with its own schemes alone
	if(cs.cnsa && !sig.cnsa)
		return (nil, "tls: CNSA mode: the server's key is not P-384");
	if(servergroups(cs.cnsa) == nil)
		return (nil, nogroup());
	if(!anyserversuite(cs.cnsa))
		return (nil, nosuite(cs.cnsa, 1));
	cs.hsmax = config.maxhello;
	if(cs.hsmax <= 0)
		cs.hsmax = 16384;
	cs.writeseq = big 0;
	cs.readseq = big 0;

	alpn: string;
	err: string;
	alert := 0;
	{
		(alert, alpn, err) = server0(cs, config, sig);
	} exception e {
	"tls:*" =>
		(alert, err) = (ALERT_INTERNAL_ERROR, e);
	"*" =>
		# the peer's end gone under a write ("write on closed
		# pipe"), and the like: an error, not an exception
		(alert, err) = (0, "tls: " + e);
	}
	clearephemeral(cs);
	if(err != nil) {
		if(alert != 0) {
			# best effort, under whatever keys are set; the peer may
			# be gone ("write on closed pipe")
			a := array[2] of byte;
			a[0] = byte ALERT_FATAL;
			a[1] = byte alert;
			{
				writerecord(cs, CT_ALERT, a);
			} exception {
			"*" =>
				;
			}
		}
		return (nil, err);
	}
	cs.hsmax = 0;
	cs.done = 1;

	conn := ref Conn;
	conn.version = cs.version;
	conn.suite = cs.suite;
	conn.group = cs.group;
	conn.servername = cs.servername;
	conn.alpn = alpn;
	conn.peercerts = cs.peercerts;
	cs.peercerts = nil;
	conn.st = cs;
	return (conn, nil);
}

# The handshake: (alert to send or 0, ALPN protocol, error or nil)
server0(cs: ref ConnState, config: ref ServerConfig, sig: ref Sig): (int, string, string)
{
	(mtype, ch, err) := readhsmsg(cs);
	if(err != nil)
		return (0, nil, err);
	if(mtype != HT_CLIENT_HELLO)
		return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: expected ClientHello");
	# §5.1: nothing after it in its record, as the keys change at it
	if(cs.hsbuf != nil && cs.hsoff < len cs.hsbuf)
		return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: more after the ClientHello in its record");
	(h, alert, herr) := parsehello(ch);
	if(herr != nil)
		return (alert, nil, herr);
	if(!member(h.versions, TLS13))
		return (ALERT_PROTOCOL_VERSION, nil, "tls: client does not offer TLS 1.3");

	# ours if we say (the cipher fastest here), else the client's order
	suite := 0;
	for(l := config.suites; l != nil && suite == 0; l = tl l)
		if(serversuite(hd l, cs.cnsa) && member(h.suites, hd l))
			suite = hd l;
	for(l = h.suites; l != nil && suite == 0; l = tl l)
		if(serversuite(hd l, cs.cnsa))
			suite = hd l;
	if(suite == 0)
		return (ALERT_HANDSHAKE_FAILURE, nil, "tls: no cipher suite in common");
	if(!h.hassigalgs)
		return (ALERT_MISSING_EXTENSION, nil, "tls: no signature_algorithms");
	myscheme := sig.id;
	if(!member(h.sigalgs, myscheme))
		return (ALERT_HANDSHAKE_FAILURE, nil, sys->sprint("tls: client does not take signature scheme 0x%04x", myscheme));
	if(!h.haskeyshare)
		return (ALERT_MISSING_EXTENSION, nil, "tls: no key_share");

	alpn: string;
	if(h.hasalpn && config.alpn != nil) {
		for(a := config.alpn; a != nil && alpn == nil; a = tl a)
			for(b := h.alpn; b != nil; b = tl b)
				if(hd a == hd b) {
					alpn = hd a;
					break;
				}
		if(alpn == nil)
			return (ALERT_NO_APPLICATION_PROTOCOL, nil, "tls: no application protocol in common");
	}

	# A group the client sent a share for, else one it supports with no
	# share: asked for by HelloRetryRequest, once.
	group := 0;
	share: array of byte;
	for(g := servergroups(cs.cnsa); g != nil && group == 0; g = tl g)
		if((d := sharefor(h.shares, hd g)) != nil) {
			group = hd g;
			share = d;
		}
	cs.suite = suite;
	cs.version = TLS13;
	sentccs := 0;
	if(group == 0) {
		for(g = servergroups(cs.cnsa); g != nil && group == 0; g = tl g)
			if(member(h.groups, hd g))
				group = hd g;
		if(group == 0)
			return (ALERT_HANDSHAKE_FAILURE, nil, "tls: no key exchange group in common");

		hrr := buildserverhello(hexbytes(HRRRANDOM), h.sessid, suite, group, nil);
		hrrtranscript(cs, hsmsg(HT_CLIENT_HELLO, ch), hsmsg(HT_SERVER_HELLO, hrr));
		if((err = writerecord(cs, CT_HANDSHAKE, hsmsg(HT_SERVER_HELLO, hrr))) != nil)
			return (0, nil, err);
		if(len h.sessid > 0) {
			if((err = sendccs(cs)) != nil)
				return (0, nil, err);
			sentccs = 1;
		}

		ch2: array of byte;
		(mtype, ch2, err) = readhsmsg(cs);
		if(err != nil)
			return (0, nil, err);
		if(mtype != HT_CLIENT_HELLO)
			return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: expected a second ClientHello");
		if(cs.hsbuf != nil && cs.hsoff < len cs.hsbuf)
			return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: more after the second ClientHello in its record");
		h2: ref Hello;
		(h2, alert, herr) = parsehello(ch2);
		if(herr != nil)
			return (alert, nil, herr);
		# §4.1.2: the same but for the share asked for
		if(!member(h2.versions, TLS13) || !member(h2.suites, suite) ||
		   !bytescmp(h2.sessid, h.sessid) || !member(h2.sigalgs, myscheme))
			return (ALERT_ILLEGAL_PARAMETER, nil, "tls: second ClientHello differs from the first");
		if(h2.shares == nil || tl h2.shares != nil || (hd h2.shares).t0 != group)
			return (ALERT_ILLEGAL_PARAMETER, nil, "tls: second ClientHello does not answer the HelloRetryRequest");
		share = (hd h2.shares).t1;
		h = h2;
	}
	cs.group = group;
	cs.servername = h.sni;

	# our share and the secret, from the group; it refuses a share of
	# the wrong length, a point not on its curve, an X25519 point of
	# small order
	(myshare, secret) := groupfor(group).m->answer(share);
	if(myshare == nil || secret == nil)
		return (ALERT_ILLEGAL_PARAMETER, nil, sys->sprint("tls: client's %s key share is not usable", groupfor(group).name));

	srandom := randombytes(32);
	if(srandom == nil)
		return (0, nil, "tls: no source of random numbers");
	sh := buildserverhello(srandom, h.sessid, suite, group, myshare);
	if((err = sendhsmsg(cs, HT_SERVER_HELLO, sh)) != nil)
		return (0, nil, err);
	if(len h.sessid > 0 && !sentccs)
		if((err = sendccs(cs)) != nil)
			return (0, nil, err);

	# The key schedule (RFC 8446 §7.1), as the client's but turned round
	s := suitefor(suite);
	hashlen := s.hash;
	zeros := array [hashlen] of {* => byte 0};
	early_secret := hkdf_extract(hashlen, zeros, zeros);
	derived := hkdf_expand_label(hashlen, early_secret, "derived", hash_empty(cs), hashlen);
	hs_secret := hkdf_extract(hashlen, derived, secret);
	wipebytes(secret);
	hs_hash := hashcurrent(cs);
	c_hs := hkdf_expand_label(hashlen, hs_secret, "c hs traffic", hs_hash, hashlen);
	s_hs := hkdf_expand_label(hashlen, hs_secret, "s hs traffic", hs_hash, hashlen);
	(cs.readkey, cs.readiv) = derivekeys(c_hs, s);
	(cs.writekey, cs.writeiv) = derivekeys(s_hs, s);
	cs.readseq = big 0;
	cs.writeseq = big 0;
	cs.hsencrypted = 1;

	# EncryptedExtensions: the protocol agreed, if any
	ee: array of byte;
	if(alpn != nil) {
		ab := s2b(alpn);
		ee = array[2 + 4 + 2 + 1 + len ab] of byte;
		put16(ee, 0, 4 + 2 + 1 + len ab);
		put16(ee, 2, EXT_ALPN);
		put16(ee, 4, 2 + 1 + len ab);
		put16(ee, 6, 1 + len ab);
		ee[8] = byte len ab;
		ee[9:] = ab;
	} else
		ee = array[2] of {* => byte 0};
	if((err = sendhsmsg(cs, HT_ENCRYPTED_EXTENSIONS, ee)) != nil)
		return (0, nil, err);

	# CertificateRequest (§4.3.2): no context, the schemes we verify,
	# and the CAs we take, so a browser offers only certificates they
	# issued (and asks no one else to choose)
	if(config.clientroots != nil) {
		if((err = sendhsmsg(cs, HT_CERTIFICATE_REQUEST, certrequest(config.clientroots, cs.cnsa))) != nil)
			return (0, nil, err);
		cs.hsmax = 65536;	# a client's chain, RSA keys and all
	}

	# Certificate: no context, each entry with no extensions
	total := 0;
	for(c := config.certs; c != nil; c = tl c)
		total += 3 + len hd c + 2;
	cm := array[1 + 3 + total] of byte;
	cm[0] = byte 0;
	put24(cm, 1, total);
	off := 4;
	for(c = config.certs; c != nil; c = tl c) {
		put24(cm, off, len hd c);
		cm[off+3:] = hd c;
		off += 3 + len hd c;
		put16(cm, off, 0);
		off += 2;
	}
	if((err = sendhsmsg(cs, HT_CERTIFICATE, cm)) != nil)
		return (0, nil, err);

	(cv, cverr) := certverify13("TLS 1.3, server CertificateVerify", hashcurrent(cs), config.key, sig);
	if(cverr != nil)
		return (ALERT_INTERNAL_ERROR, nil, cverr);
	if((err = sendhsmsg(cs, HT_CERTIFICATE_VERIFY, cv)) != nil)
		return (0, nil, err);

	fkey := hkdf_expand_label(hashlen, s_hs, "finished", nil, hashlen);
	if((err = sendhsmsg(cs, HT_FINISHED, hmac_hash(hashlen, fkey, hashcurrent(cs)))) != nil)
		return (0, nil, err);

	# the application secrets cover the transcript through our Finished
	md := hkdf_expand_label(hashlen, hs_secret, "derived", hash_empty(cs), hashlen);
	master := hkdf_extract(hashlen, md, zeros);
	app_hash := hashcurrent(cs);
	cs.cts = hkdf_expand_label(hashlen, master, "c ap traffic", app_hash, hashlen);
	cs.sts = hkdf_expand_label(hashlen, master, "s ap traffic", app_hash, hashlen);
	wipebytes(hs_secret);
	wipebytes(master);

	# the client's Certificate and CertificateVerify if we asked for
	# them, then its Finished, under its handshake keys
	pre := hashcurrent(cs);
	fin: array of byte;
	(mtype, fin, err) = readhsmsg(cs);
	if(err != nil)
		return (0, nil, err);
	if(config.clientroots != nil) {
		if(mtype != HT_CERTIFICATE)
			return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: expected the client's Certificate");
		(certs, cerr) := parseclientcerts(fin);
		if(cerr != nil)
			return (ALERT_DECODE_ERROR, nil, cerr);
		if(certs == nil) {
			if(config.clientneed)
				return (ALERT_CERTIFICATE_REQUIRED, nil, "tls: the client sent no certificate");
		} else {
			cvhash := hashcurrent(cs);
			cv: array of byte;
			(mtype, cv, err) = readhsmsg(cs);
			if(err != nil)
				return (0, nil, err);
			if(mtype != HT_CERTIFICATE_VERIFY)
				return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: expected the client's CertificateVerify");
			if((err = verifyclientcv(cv, certs, cvhash, cs.cnsa)) != nil)
				return (ALERT_DECRYPT_ERROR, nil, err);
			usage := X509->Usage_ClientAuth;
			if(cs.cnsa)
				usage |= X509->Usage_CNSA;
			(ok, verr) := x509->verify_certchain_roots(certs, config.clientroots, config.clientcrls, clocknow(config.clock), usage);
			if(!ok)
				return (ALERT_BAD_CERTIFICATE, nil, "tls: client certificate refused: " + verr);
			if((err = clientusage(hd certs)) != nil)
				return (ALERT_BAD_CERTIFICATE, nil, err);
			cs.peercerts = certs;
		}
		pre = hashcurrent(cs);
		(mtype, fin, err) = readhsmsg(cs);
		if(err != nil)
			return (0, nil, err);
	}
	if(mtype != HT_FINISHED)
		return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: expected the client's Finished");
	if(verifyfinished13_hash(cs, fin, c_hs, pre) != nil)
		return (ALERT_DECRYPT_ERROR, nil, "tls: client Finished verification failed");
	if(cs.hsbuf != nil && cs.hsoff < len cs.hsbuf)
		return (ALERT_UNEXPECTED_MESSAGE, nil, "tls: data after the client's Finished in its record");
	wipebytes(c_hs);
	wipebytes(s_hs);

	(cs.readkey, cs.readiv) = derivekeys(cs.cts, s);
	(cs.writekey, cs.writeiv) = derivekeys(cs.sts, s);
	cs.readseq = big 0;
	cs.writeseq = big 0;
	cs.tr256 = nil;
	cs.tr384 = nil;
	return (0, alpn, nil);
}

# A ServerHello (or, with HRRRANDOM, a HelloRetryRequest: share nil,
# the key_share then the group alone)
buildserverhello(random, sessid: array of byte, suite, group: int, share: array of byte): array of byte
{
	kslen := 2;
	if(share != nil)
		kslen = 4 + len share;
	extlen := 4 + 2 + 4 + kslen;
	b := array[2 + 32 + 1 + len sessid + 2 + 1 + 2 + extlen] of byte;
	off := 0;
	put16(b, off, RECVERSION);
	off += 2;
	b[off:] = random;
	off += 32;
	b[off++] = byte len sessid;
	b[off:] = sessid;
	off += len sessid;
	put16(b, off, suite);
	off += 2;
	b[off++] = byte 0;
	put16(b, off, extlen);
	off += 2;
	put16(b, off, EXT_SUPPORTED_VERSIONS);
	put16(b, off+2, 2);
	put16(b, off+4, TLS13);
	off += 6;
	put16(b, off, EXT_KEY_SHARE);
	put16(b, off+2, kslen);
	put16(b, off+4, group);
	if(share != nil) {
		put16(b, off+6, len share);
		b[off+8:] = share;
	}
	return b;
}

sendccs(cs: ref ConnState): string
{
	return writerecord(cs, CT_CHANGE_CIPHER_SPEC, array[1] of {byte 1});
}

hexbytes(s: string): array of byte
{
	b := array[len s / 2] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte ((hexval(s[2*i]) << 4) | hexval(s[2*i+1]));
	return b;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return 0;
}

# A ClientHello's offers, checked as RFC 8446 §4.1.2 and §4.2 have
# them: (offers, alert, error)
parsehello(d: array of byte): (ref Hello, int, string)
{
	nohello: ref Hello;
	bad := (nohello, ALERT_DECODE_ERROR, "tls: malformed ClientHello");
	h := ref Hello;
	if(len d < 2 + 32 + 1)
		return bad;
	off := 34;
	n := int d[off++];
	if(n > 32 || off + n + 2 > len d)
		return bad;
	h.sessid = d[off:off+n];
	off += n;
	n = get16(d, off);
	off += 2;
	if(n < 2 || n & 1 || off + n + 1 > len d)
		return bad;
	h.suites = list16(d[off:off+n]);
	off += n;
	n = int d[off++];
	if(n < 1 || off + n > len d)
		return bad;
	# TLS 1.3: the null method alone
	if(n != 1 || d[off] != byte 0)
		return (nil, ALERT_ILLEGAL_PARAMETER, "tls: ClientHello offers compression");
	off += n;
	if(off == len d)
		return (nil, ALERT_PROTOCOL_VERSION, "tls: ClientHello has no extensions (not TLS 1.3)");
	if(off + 2 > len d)
		return bad;
	end := off + 2 + get16(d, off);
	off += 2;
	if(end != len d)
		return bad;
	seen: list of int;
	nexts := 0;
	while(off < end) {
		if(off + 4 > end)
			return bad;
		etype := get16(d, off);
		elen := get16(d, off+2);
		off += 4;
		if(off + elen > end)
			return bad;
		if(member(seen, etype))
			return (nil, ALERT_ILLEGAL_PARAMETER, sys->sprint("tls: ClientHello repeats extension %d", etype));
		seen = etype :: seen;
		if(++nexts > 64)
			return bad;
		e := d[off:off+elen];
		off += elen;
		case etype {
		EXT_SERVER_NAME =>
			if(elen < 2 || get16(e, 0) != elen - 2)
				return bad;
			for(o := 2; o < elen; ) {
				if(o + 3 > elen)
					return bad;
				nl := get16(e, o+1);
				if(o + 3 + nl > elen)
					return bad;
				if(int e[o] == 0 && h.sni == nil) {
					name := string e[o+3:o+3+nl];
					if(!hostname(name))
						return (nil, ALERT_ILLEGAL_PARAMETER, "tls: server_name is not a host name");
					h.sni = strlower(name);
				}
				o += 3 + nl;
			}
		EXT_SUPPORTED_GROUPS =>
			if(elen < 2 || get16(e, 0) != elen - 2 || elen & 1)
				return bad;
			h.groups = list16(e[2:]);
		EXT_SIGNATURE_ALGORITHMS =>
			if(elen < 2 || get16(e, 0) != elen - 2 || elen & 1)
				return bad;
			h.sigalgs = list16(e[2:]);
			h.hassigalgs = 1;
		EXT_ALPN =>
			if(elen < 2 || get16(e, 0) != elen - 2)
				return bad;
			h.hasalpn = 1;
			protos: list of string;
			for(o := 2; o < elen; ) {
				pl := int e[o];
				if(pl == 0 || o + 1 + pl > elen)
					return bad;
				protos = string e[o+1:o+1+pl] :: protos;
				o += 1 + pl;
			}
			for(; protos != nil; protos = tl protos)
				h.alpn = hd protos :: h.alpn;
		EXT_SUPPORTED_VERSIONS =>
			if(elen < 1 || int e[0] != elen - 1 || (elen - 1) & 1)
				return bad;
			h.versions = list16(e[1:]);
		EXT_KEY_SHARE =>
			if(elen < 2 || get16(e, 0) != elen - 2)
				return bad;
			h.haskeyshare = 1;
			rev: list of (int, array of byte);
			groups: list of int;
			for(o := 2; o < elen; ) {
				if(o + 4 > elen)
					return bad;
				g := get16(e, o);
				kl := get16(e, o+2);
				if(kl == 0 || o + 4 + kl > elen)
					return bad;
				if(member(groups, g))
					return (nil, ALERT_ILLEGAL_PARAMETER, "tls: key_share repeats a group");
				groups = g :: groups;
				rev = (g, e[o+4:o+4+kl]) :: rev;
				o += 4 + kl;
			}
			for(; rev != nil; rev = tl rev)
				h.shares = hd rev :: h.shares;
		EXT_PRE_SHARED_KEY =>
			# §4.2.11: the last extension.  We hold no tickets, and
			# answer as though it were not there.
			if(off != end)
				return (nil, ALERT_ILLEGAL_PARAMETER, "tls: pre_shared_key is not the last extension");
		}
	}
	return (h, 0, nil);
}

list16(b: array of byte): list of int
{
	l: list of int;
	for(i := len b - 2; i >= 0; i -= 2)
		l = get16(b, i) :: l;
	return l;
}

# A DNS name as SNI carries one: letters, digits, '-', '_' and '.',
# 1 to 253 bytes, no empty label.
hostname(s: string): int
{
	if(len s == 0 || len s > 253 || s[0] == '.' || s[len s - 1] == '.')
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		     c == '-' || c == '_' || c == '.'))
			return 0;
		if(c == '.' && s[i+1] == '.')
			return 0;
	}
	return 1;
}

checkserver(config: ref ServerConfig): string
{
	if(config == nil || config.certs == nil)
		return "no certificate";
	p := signer(config.key);
	if(p == nil)
		return nosigner("the");
	if(cnsapolicy() && !p.cnsa)
		return "CNSA mode: the key is not a P-384 private key";
	for(c := config.certs; c != nil; c = tl c) {
		(serr, nil) := x509->Signed.decode(hd c);
		if(serr != nil)
			return "a certificate does not parse: " + serr;
	}
	(spki, perr) := leafspki(config.certs);
	if(perr != nil)
		return "the certificate's key cannot be read (" + perr + ")";
	if((kerr := keyask(p, spki)) != nil)
		return "the certificate's key is not one the key's scheme takes (" + p.name + ": " + kerr + ")";
	msg := array of byte "InferNode TLS: does this key match its certificate?";
	sig := signwith(p, config.key, msg);
	if(sig == nil)
		return "the key does not sign";
	if(sigask(p, spki, msg, sig) != nil)
		return "the key is not the certificate's";
	return nil;
}

pemblocks(pem: string, label: string): list of array of byte
{
	begin := "-----BEGIN " + label + "-----";
	end := "-----END " + label + "-----";
	rev: list of array of byte;
	for(;;) {
		i := strfind(pem, begin);
		if(i < 0)
			break;
		pem = pem[i + len begin:];
		j := strfind(pem, end);
		if(j < 0)
			break;
		b := unbase64(pem[0:j]);
		if(b == nil)
			return nil;
		rev = b :: rev;
		pem = pem[j + len end:];
	}
	l: list of array of byte;
	for(; rev != nil; rev = tl rev)
		l = hd rev :: l;
	return l;
}

strfind(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return i;
	return -1;
}

# Base64 with white space between; nil for anything else
unbase64(s: string): array of byte
{
	out := array[len s * 3 / 4 + 3] of byte;
	n := 0;
	acc := 0;
	bits := 0;
	pad := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		v := -1;
		if(c >= 'A' && c <= 'Z')
			v = c - 'A';
		else if(c >= 'a' && c <= 'z')
			v = c - 'a' + 26;
		else if(c >= '0' && c <= '9')
			v = c - '0' + 52;
		else if(c == '+')
			v = 62;
		else if(c == '/')
			v = 63;
		else if(c == '=') {
			pad++;
			continue;
		} else if(c == ' ' || c == '\t' || c == '\r' || c == '\n')
			continue;
		else
			return nil;
		if(pad)
			return nil;
		acc = (acc << 6) | v;
		bits += 6;
		if(bits >= 8) {
			bits -= 8;
			out[n++] = byte (acc >> bits);
			acc &= (1 << bits) - 1;
		}
	}
	return out[0:n];
}

# prime256v1, 1.2.840.10045.3.1.7, as DER content
P256OID := array[] of {byte 16r2A, byte 16r86, byte 16r48, byte 16rCE, byte 16r3D, byte 16r03, byte 16r01, byte 16r07};

p256key(der: array of byte): (array of byte, string)
{
	(k, err) := eckey(der);
	if(k != nil && len k != 32)
		return (nil, "not a P-256 key");
	return (k, err);
}

P384OID := array[] of {byte 16r2B, byte 16r81, byte 16r04, byte 16r00, byte 16r22};

# The scalar of a P-256 (32 bytes) or P-384 (48 bytes) private key in
# DER: SEC1's ECPrivateKey or PKCS #8's PrivateKeyInfo
eckey(der: array of byte): (array of byte, string)
{
	return eckey0(der, 0);
}

eckey0(der: array of byte, curve: int): (array of byte, string)
{
	(t, h, n) := dertlv(der, 0);
	if(t != 16r30 || h + n != len der)
		return (nil, "not a DER key");
	off := h;
	(t, h, n) = dertlv(der, off);
	if(t != 16r02 || n != 1)
		return (nil, "not a private key");
	version := int der[off+h];
	off += h + n;
	case version {
	0 =>
		# PKCS #8: AlgorithmIdentifier { id-ecPublicKey, the curve },
		# then the SEC1 key in an OCTET STRING
		(t, h, n) = dertlv(der, off);
		if(t != 16r30)
			return (nil, "not a PKCS #8 key");
		alg := der[off+h:off+h+n];
		if(hasbytes(alg, P256OID))
			curve = 32;
		else if(hasbytes(alg, P384OID))
			curve = 48;
		else
			return (nil, "not a P-256 or P-384 key");
		off += h + n;
		(t, h, n) = dertlv(der, off);
		if(t != 16r04)
			return (nil, "not a PKCS #8 key");
		return eckey0(der[off+h:off+h+n], curve);
	1 =>
		# SEC1 ECPrivateKey: privateKey OCTET STRING, [0] the curve
		(t, h, n) = dertlv(der, off);
		if(t != 16r04 || (n != 32 && n != 48))
			return (nil, "not a P-256 or P-384 private key");
		k := der[off+h:off+h+n];
		off += h + n;
		if(off < len der) {
			(t, h, n) = dertlv(der, off);
			if(t == 16rA0) {
				p := der[off+h:off+h+n];
				if(len k == 32 && !hasbytes(p, P256OID))
					return (nil, "not a P-256 key");
				if(len k == 48 && !hasbytes(p, P384OID))
					return (nil, "not a P-384 key");
			}
		}
		if(curve != 0 && len k != curve)
			return (nil, "the key is not of its algorithm's curve");
		key := array[len k] of byte;
		key[0:] = k;
		return (key, nil);
	}
	return (nil, "not a private key we know");
}

hasbytes(a, b: array of byte): int
{
	for(i := 0; i + len b <= len a; i++)
		if(bytescmp(a[i:i+len b], b))
			return 1;
	return 0;
}

fastsuites(): list of int
{
	rec := array[MAXRECORD + 1] of {* => byte 16r33};
	aad := array[5] of {* => byte 16r17};
	ss := array[len FASTSUITES] of ref Suite;
	n := 0;
	for(i := 0; i < len FASTSUITES; i++)
		if(serversuite(FASTSUITES[i], 0))
			ss[n++] = suitefor(FASTSUITES[i]);
	cost := array[n] of int;
	for(i = 0; i < n; i++) {
		s := ss[i];
		k := array[s.keylen] of {* => byte 16r5A};
		nonce := array[s.ivlen] of {* => byte 16rA5};
		t0 := sys->millisec();
		recs := 0;
		# at least 8 records and 20ms: a coarse clock on a slow board
		while(recs < 8 || sys->millisec() - t0 < 20) {
			s.m->seal(k, nonce, aad, rec);
			recs++;
		}
		cost[i] = (sys->millisec() - t0) * 1000 / recs;
	}
	# cheapest first; ties keep the order above
	l: list of int;
	for(j := 0; j < n; j++) {
		best := -1;
		for(i = 0; i < n; i++)
			if(cost[i] >= 0 && (best < 0 || cost[i] < cost[best]))
				best = i;
		l = ss[best].id :: l;
		cost[best] = -1;
	}
	r: list of int;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# ================================================================
# Client certificates (server side)
# ================================================================

# The schemes a client's CertificateVerify may use: the ids of those
# that are there for a TLS 1.3 CertificateVerify (sigids), in CNSA
# mode the mode's alone
certrequest(roots: list of array of byte, cnsa: int): array of byte
{
	schemes := sigids(1, cnsa);
	sa := array[2 + 2 * len schemes] of byte;
	put16(sa, 0, 2 * len schemes);
	for(i := 0; schemes != nil; schemes = tl schemes)
		put16(sa, 2 + 2 * i++, hd schemes);
	dns: array of byte;
	for(r := roots; r != nil; r = tl r) {
		dn := certsubject(hd r);
		if(dn == nil)
			continue;
		e := array[2 + len dn] of byte;
		put16(e, 0, len dn);
		e[2:] = dn;
		dns = catbytes(dns, e);
	}
	exts := ext(EXT_SIGNATURE_ALGORITHMS, sa);
	if(dns != nil && len dns + 2 < 65536 - 64) {
		ca := array[2 + len dns] of byte;
		put16(ca, 0, len dns);
		ca[2:] = dns;
		exts = catbytes(exts, ext(EXT_CERTIFICATE_AUTHORITIES, ca));
	}
	m := array[1 + 2 + len exts] of byte;
	m[0] = byte 0;	# certificate_request_context: empty
	put16(m, 1, len exts);
	m[3:] = exts;
	return m;
}

ext(etype: int, body: array of byte): array of byte
{
	e := array[4 + len body] of byte;
	put16(e, 0, etype);
	put16(e, 2, len body);
	e[4:] = body;
	return e;
}

# A certificate's raw subject Name (DER), as a CertificateRequest names
# a CA: tbsCertificate's sixth field, before its SubjectPublicKeyInfo
certsubject(der: array of byte): array of byte
{
	(t, h, n) := dertlv(der, 0);
	if(t != 16r30 || h + n != len der)
		return nil;
	off := h;
	(t, h, n) = dertlv(der, off);
	if(t != 16r30)
		return nil;
	off += h;
	end := off + n;
	(t, h, n) = dertlv(der, off);
	if(t == 16rA0) {
		off += h + n;
		(t, h, n) = dertlv(der, off);
	}
	for(i := 0; i < 4; i++) {	# serial, signature, issuer, validity
		if(t < 0 || off + h + n > end)
			return nil;
		off += h + n;
		(t, h, n) = dertlv(der, off);
	}
	if(t != 16r30 || off + h + n > end)
		return nil;
	return der[off:off+h+n];
}

# A client's Certificate message, strictly (§4.4.2): an empty context
# (we sent one), each entry a certificate and its extensions, the list
# exactly the message, at most 10 certificates.  nil: none sent.
parseclientcerts(m: array of byte): (list of array of byte, string)
{
	bad := "tls: malformed client Certificate";
	if(len m < 4 || m[0] != byte 0)
		return (nil, bad);
	total := get24(m, 1);
	if(4 + total != len m)
		return (nil, bad);
	rev: list of array of byte;
	n := 0;
	for(off := 4; off < len m; ) {
		if(off + 3 > len m)
			return (nil, bad);
		cl := get24(m, off);
		off += 3;
		if(cl == 0 || off + cl + 2 > len m)
			return (nil, bad);
		rev = m[off:off+cl] :: rev;
		off += cl;
		el := get16(m, off);
		off += 2 + el;
		if(off > len m)
			return (nil, bad);
		if(++n > 10)
			return (nil, "tls: client sent too many certificates");
	}
	certs: list of array of byte;
	for(; rev != nil; rev = tl rev)
		certs = hd rev :: certs;
	return (certs, nil);
}

# The client's CertificateVerify over the transcript through its
# Certificate, with the client's context string, by its leaf's key
verifyclientcv(data: array of byte, certs: list of array of byte, transcript_hash: array of byte, cnsa: int): string
{
	if(len data < 4)
		return "tls: client CertificateVerify too short";
	scheme := get16(data, 0);
	slen := get16(data, 2);
	if(4 + slen != len data)
		return "tls: client CertificateVerify malformed";
	if(!member(sigids(1, 0), scheme))
		return sys->sprint("tls: client CertificateVerify by scheme 0x%04x, not asked for", scheme);
	ctx := "TLS 1.3, client CertificateVerify";
	content := array[64 + len ctx + 1 + len transcript_hash] of {* => byte 16r20};
	content[64:] = array of byte ctx;
	content[64 + len ctx] = byte 0;
	content[64 + len ctx + 1:] = transcript_hash;
	err := sigverify(certs, scheme, content, data[4:], 1, cnsa);
	if(err != nil)
		return "tls: client CertificateVerify does not verify: " + err;
	return nil;
}

# A leaf a client may authenticate with: its extended key usage, if it
# has one, names clientAuth (or any purpose), and its key usage, if it
# has one, digitalSignature -- a server's certificate from the same CA
# is not a client's
OID_EKU := array[] of {2,5,29,37};
OID_KU := array[] of {2,5,29,15};
CLIENTAUTH := array[] of {byte 16r2B, byte 16r06, byte 16r01, byte 16r05, byte 16r05, byte 16r07, byte 16r03, byte 16r02};
SERVERAUTH := array[] of {byte 16r2B, byte 16r06, byte 16r01, byte 16r05, byte 16r05, byte 16r07, byte 16r03, byte 16r01};
ANYEKU := array[] of {byte 16r55, byte 16r1D, byte 16r25, byte 16r00};

clientusage(der: array of byte): string
{
	return leafusage(der, "client", CLIENTAUTH, "client authentication", 1);
}

# The mirror image, for the server's leaf (it was not asked: a
# certificate issued to a client, or for signing mail, with the host's
# name in it, was a server's).  RFC 5280 4.2.1.12: with an extended
# key usage, the certificate is for the purposes it names, serverAuth
# here or anyExtendedKeyUsage; with none, for any.  Its key usage, if
# it has one, must allow what the handshake does with the key: sign
# (TLS 1.3's CertificateVerify, RFC 8446 4.4.2.2; an ECDHE
# ServerKeyExchange, RFC 5246 7.4.2) or, for RSA key exchange,
# encipher a key.
serverusage(der: array of byte, signs: int): string
{
	return leafusage(der, "server", SERVERAUTH, "server authentication", signs);
}

leafusage(der: array of byte, who: string, purpose: array of byte, what: string, signs: int): string
{
	(serr, signed) := x509->Signed.decode(der);
	if(serr != nil)
		return "tls: " + who + " certificate: " + serr;
	(cerr, c) := x509->Certificate.decode(signed.tobe_signed);
	if(cerr != nil)
		return "tls: " + who + " certificate: " + cerr;
	for(l := c.exts; l != nil; l = tl l) {
		e := hd l;
		if(oidis(e.oid, OID_EKU)) {
			v := e.value;
			(t, h, n) := dertlv(v, 0);
			if(t != 16r30 || h + n != len v)
				return "tls: " + who + " certificate's extended key usage malformed";
			found := 0;
			for(off := h; off < len v; ) {
				(ot, oh, on) := dertlv(v, off);
				if(ot != 16r06)
					return "tls: " + who + " certificate's extended key usage malformed";
				o := v[off+oh:off+oh+on];
				if(bytescmp(o, purpose) || bytescmp(o, ANYEKU))
					found = 1;
				off += oh + on;
			}
			if(!found)
				return "tls: " + who + " certificate not for " + what + " (extended key usage)";
		} else if(oidis(e.oid, OID_KU)) {
			v := e.value;
			(t, h, n) := dertlv(v, 0);
			if(t != 16r03 || h + n != len v || n < 2)
				return "tls: " + who + " certificate's key usage malformed";
			# digitalSignature is bit 0, keyEncipherment bit 2
			if(signs && (int v[h+1] & 16r80) == 0)
				return "tls: " + who + " certificate's key usage lacks digitalSignature";
			if(!signs && (int v[h+1] & 16r20) == 0)
				return "tls: " + who + " certificate's key usage lacks keyEncipherment";
		}
	}
	return nil;
}

oidis(o: ref ASN1->Oid, nums: array of int): int
{
	if(o == nil || len o.nums != len nums)
		return 0;
	for(i := 0; i < len nums; i++)
		if(o.nums[i] != nums[i])
			return 0;
	return 1;
}

# Seconds since the epoch from /dev/time (fd, or opened); 0 if none,
# when every certificate is out of date and refused
clocknow(fd: ref Sys->FD): int
{
	if(fd == nil)
		fd = sys->open("/dev/time", Sys->OREAD);
	if(fd == nil)
		return 0;
	b := array[32] of byte;
	n := sys->pread(fd, b, len b, big 0);
	if(n <= 0)
		return 0;
	return int (big string b[0:n] / big 1000000);
}

certcn(der: array of byte): string
{
	(serr, signed) := x509->Signed.decode(der);
	if(serr != nil)
		return nil;
	(cerr, c) := x509->Certificate.decode(signed.tobe_signed);
	if(cerr != nil || c.subject == nil)
		return nil;
	cn: string;
	for(r := c.subject.rd_names; r != nil; r = tl r)
		for(a := (hd r).avas; a != nil; a = tl a)
			if(oidis((hd a).oid, array[] of {2,5,4,3}))
				cn = (hd a).value;	# the last, the most specific
	return cn;
}

certfingerprint(der: array of byte): string
{
	d := array[Keyring->SHA256dlen] of byte;
	keyring->sha256(der, len der, d, nil);
	return "sha256:" + hexstr(d);
}
