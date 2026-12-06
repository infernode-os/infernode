#
# A signature scheme of TLS and X.509 (tls(2), x509(2)) with its rule
# for the key: one module for each, loaded by tls.b and by x509.b
# from DIR by whatever name it has there.  ECDSA with SHA-384 by a
# P-384 key is one; RSA-PSS with SHA-384 by a key of 2048 bits or
# more is one, and by a key of 3072 bits or more another with the
# same id.  A signature is good if a scheme that is there, with the
# id or the algorithm it was made under, says so.  A scheme whose
# file is not in the name space is not offered, asked for or taken.
#

Tlssig: module {

	DIR: con "/dis/lib/crypt/sig";

	init:	fn(): string;			# nil, or why it cannot be used
	id:	fn(): int;			# the TLS SignatureScheme, or 0 if it has none
	oid:	fn(): string;			# the X.509 signature algorithm it verifies in a chain, as "1.2.840.10045.4.3.3"; nil if none
	tls13:	fn(): int;			# whether a TLS 1.3 CertificateVerify may use it

	# nil if the key in spki (a SubjectPublicKeyInfo's DER) is one
	# this scheme takes; else why not.  It is asked where there is
	# a key and no signature of its to check: a path held to CNSA
	# mode's keys asks it of the leaf (x509.b's cnsakey), and a TLS
	# client that verifies nothing (Config.insecure) still asks it
	# of a server's key in the mode (tls.b's sigkey).
	key:	fn(spki: array of byte): string;

	# nil if sig is this scheme's signature of msg by the key in
	# spki; else why not, a key it does not take included.  sig is
	# as TLS carries one (for ECDSA, the DER of r and s); the
	# scheme hashes msg itself.
	verify:	fn(spki, msg, sig: array of byte): string;

	# Whether sign signs with this raw private key (for ECDSA, the
	# scalar).  A TLS server names its scheme when it reads the
	# ClientHello, to refuse a client that does not take it before
	# anything is sent, and a client when it reads the
	# CertificateRequest (tls.b's signer): each before there is
	# anything to sign.
	signs:	fn(key: array of byte): int;

	# Our signature of msg with a raw private key, as verify takes
	# one; nil if this scheme does not sign with it.
	sign:	fn(key, msg: array of byte): array of byte;

	# CNSA mode, until a later change removes it: the schemes the
	# mode takes, by the names of their files, and what an error
	# calls them.  In the mode tls.b and x509.b ask these alone.
	# This is the one thing that knows the mode's signatures; it
	# goes when the mode does.
	CNSA: con "ecdsa-p384-sha384 ecdsa-p384-sha512 rsa-pkcs1-sha384-3072 rsa-pkcs1-sha512-3072 rsa-pss-sha384-3072";
	CNSAWHAT: con "P-384 or RSA of 3072 bits or more, with SHA-384 or SHA-512";
};
