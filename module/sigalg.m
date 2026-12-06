#
# What the signature schemes of TLS and X.509 (tlssig.m) have in
# common: the key in a SubjectPublicKeyInfo, RSA PKCS #1 v1.5 and
# RSA-PSS verification (RFC 8017), ECDSA over P-256 and P-384 (FIPS
# 186-5) with its signatures in DER (RFC 5480 appendix A).  A scheme
# is its id, its rule for the key and a call here.
#

Sigalg: module {

	PATH: con "/dis/lib/crypt/sigalg.dis";

	init:	fn(): string;		# nil, or why it cannot be used

	# hashes, by the length of their digests
	SHA256:	con 32;
	SHA384:	con 48;
	SHA512:	con 64;
	# curves, by the length of their scalars
	P256:	con 32;
	P384:	con 48;

	# The key a SubjectPublicKeyInfo holds: (nil, RSA, the
	# RSAPublicKey's DER, as PKCS->decode_rsapubkey takes it) or
	# (nil, EC, the point: uncompressed, of the curve the
	# parameters name, 65 bytes for P-256 and 97 for P-384); else
	# (why not, 0, nil).  keyof is the same from the fields X509
	# has read: the algorithm's object identifier as text, its
	# parameters' DER (nil if absent) and the key's bits.
	RSA, EC: con iota + 1;
	spkikey:	fn(spki: array of byte): (string, int, array of byte);
	keyof:	fn(oid: string, params, bits: array of byte): (string, int, array of byte);

	# A SubjectPublicKeyInfo for an RSA key (modulus and public
	# exponent, big-endian) and for a point of P-256 or P-384, for
	# a caller that holds a key and not the bytes it came in; nil
	# if it is no such key.
	rsaspki:	fn(modulus, exponent: array of byte): array of byte;
	ecspki:	fn(point: array of byte): array of byte;

	# The rules for a key, each nil or why not.  rsakey: an RSA key
	# PKCS->decode_rsapubkey takes (an odd modulus of 2048 to 8192
	# bits, an odd exponent of 3 or more below it) of minbits or
	# more, its exponent of 32 bits at most (one longer costs
	# seconds a signature).  eckey: a point of the curve.
	rsakey:	fn(spki: array of byte, minbits: int): string;
	eckey:	fn(spki: array of byte, curve: int): string;

	# Is sig the signature of msg by the key in spki?  nil, or why
	# not: a key the rule above refuses, an encoding that is not
	# the one encoding, a signature that is not the key's.
	# pkcs1verify: EMSA-PKCS1-v1_5, the whole block rebuilt and
	# compared.  pssverify: EMSA-PSS with SHA-256 or SHA-384, MGF1
	# with the same hash, a salt of the hash's length.
	# ecdsaverify: sig the DER of two positive INTEGERs in the
	# fewest bytes, and nothing else.
	pkcs1verify:	fn(spki: array of byte, minbits, hash: int, msg, sig: array of byte): string;
	pssverify:	fn(spki: array of byte, minbits, hash: int, msg, sig: array of byte): string;
	ecdsaverify:	fn(spki: array of byte, curve, hash: int, msg, sig: array of byte): string;

	# An ECDSA signature of msg, in DER, with the raw private
	# scalar key; nil if key is not the curve's length or does not
	# sign.
	ecdsasign:	fn(key: array of byte, curve, hash: int, msg: array of byte): array of byte;
};
