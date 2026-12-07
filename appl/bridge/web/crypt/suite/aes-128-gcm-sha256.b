implement Tlssuite;

#
# TLS_AES_128_GCM_SHA256 (RFC 8446 B.4): TLS 1.3, AES-128-GCM, SHA-256.
# The nonce of a record is the IV with the record's number XORed
# in (5.3); a key seals 2^23 records (5.5: tlsgcm.m).
#

include "tlsgcm.m";
	gcm: Tlsgcm;

include "tlssuite.m";

init(): string
{
	gcm = load Tlsgcm Tlsgcm->PATH;
	if(gcm == nil)
		return "aes-128-gcm-sha256: cannot load " + Tlsgcm->PATH;
	return gcm->init();
}

id(): int
{
	return 16r1301;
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
	return 16;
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
	return Tlsgcm->TAGLEN;
}

keysoft(): big
{
	return Tlsgcm->KEYSOFT;
}

keyhard(): big
{
	return Tlsgcm->KEYHARD;
}

seal(key, nonce, aad, plaintext: array of byte): array of byte
{
	return gcm->seal(key, nonce, aad, plaintext);
}

open(key, nonce, aad, ciphertext: array of byte): array of byte
{
	return gcm->open(key, nonce, aad, ciphertext);
}
