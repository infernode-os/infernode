#
# A signature scheme of TLS and X.509 (tls(2), x509(2)) with its rule
# for the key: one module for each, loaded by tls.b and by x509.b
# from DIR by whatever name it has there.  ECDSA with SHA-384 by a
# P-384 key is one; RSA-PSS with SHA-384 by a key of 2048 bits or
# more is one, and by a key of 3072 bits or more another with the
# same id.  A signature is good if a scheme that is there, with the
# id or the algorithm it was made under, says so.  A scheme whose
# file is not in the name space is not offered, asked for or taken:
# /dis holds the schemes with P-384 and with RSA of 3072 bits or
# more, under SHA-384 or SHA-512, and the rest come with the web
# bridge where the image carries it (bridge(6)).
#

Tlssig: module {

	DIR: con "/dis/lib/crypt/sig";

	init:	fn(): string;			# nil, or why it cannot be used
	id:	fn(): int;			# the TLS SignatureScheme, or 0 if it has none
	oid:	fn(): string;			# the X.509 signature algorithm it verifies in a chain, as "1.2.840.10045.4.3.3"; nil if none
	tls13:	fn(): int;			# whether a TLS 1.3 CertificateVerify may use it

	# nil if the key in spki (a SubjectPublicKeyInfo's DER) is one
	# this scheme takes; else why not.  Asked to say why a signature
	# did not verify: whether the key was one of the scheme's and
	# the signature not the key's, or the key none of its.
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
};
