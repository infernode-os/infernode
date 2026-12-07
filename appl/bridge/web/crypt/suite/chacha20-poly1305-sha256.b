implement Tlssuite;

#
# TLS_CHACHA20_POLY1305_SHA256 (RFC 8446 B.4): TLS 1.3,
# ChaCha20-Poly1305 (RFC 8439), SHA-256.  The nonce of a record is
# the IV with the record's number XORed in (5.3).  The sequence
# number runs out before the AEAD's margin does (5.5), so a reader
# asks its peer for no new key and never stops for the want of one
# (keyhard 0); a writer changes its own at the count AES-GCM's does,
# as it always has.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;

include "tlssuite.m";

TAGLEN:	con 16;

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "chacha20-poly1305-sha256: cannot load " + Keyring->PATH;
	return nil;
}

id(): int
{
	return 16r1303;
}

tls13(): int
{
	return 1;
}

kex(): int
{
	return 0;
}

hash(): int
{
	return SHA256;
}

keylen(): int
{
	return 32;
}

ivlen(): int
{
	return 12;
}

explicitlen(): int
{
	return 0;
}

taglen(): int
{
	return TAGLEN;
}

keysoft(): big
{
	return big (1<<23);
}

keyhard(): big
{
	return big 0;
}

seal(key, nonce, aad, plaintext: array of byte): array of byte
{
	(ct, tag) := keyring->ccpolyencrypt(plaintext, aad, key, nonce);
	if(ct == nil || tag == nil)
		return nil;
	r := array [len ct + TAGLEN] of byte;
	r[0:] = ct;
	r[len ct:] = tag;
	return r;
}

open(key, nonce, aad, ciphertext: array of byte): array of byte
{
	n := len ciphertext - TAGLEN;
	if(n < 0)
		return nil;
	return keyring->ccpolydecrypt(ciphertext[0:n], aad, ciphertext[n:], key, nonce);
}
