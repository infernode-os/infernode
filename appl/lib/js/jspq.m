#
# jspq - ML-KEM (FIPS 203) and ML-DSA (FIPS 204) for a page's crypto.subtle:
# every parameter set, and keys made from their seeds, which Keyring's do
# not do and WebCrypto's formats ask for.
#
Jspq: module
{
	PATH:	con "/dis/lib/js/jspq.dis";

	init:	fn();
	shake256:	fn(d: array of byte, n: int): array of byte;
	sha3_256:	fn(d: array of byte): array of byte;

	# k is 2, 3 or 4: ML-KEM-512, -768, -1024
	kemkey:	fn(k: int, seed: array of byte): (array of byte, array of byte);	# (its public key, its private), of 64 bytes, d and z
	kemok:	fn(k: int, ek: array of byte): int;	# whether it is a public key
	kemenc:	fn(k: int, ek, m: array of byte): (array of byte, array of byte);	# (what is sent, the secret), of 32 random bytes
	kemdec:	fn(k: int, dk, c: array of byte): array of byte;

	# set is 44, 65 or 87
	dsakey:	fn(set: int, seed: array of byte): (array of byte, array of byte);	# of 32 bytes
	dsasign:	fn(set: int, sk, m, ctx, rnd: array of byte): array of byte;	# rnd: 32 random bytes
	dsaverify:	fn(set: int, pk, m, ctx, sig: array of byte): int;
};
