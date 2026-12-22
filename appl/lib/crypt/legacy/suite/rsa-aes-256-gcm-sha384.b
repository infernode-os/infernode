implement Tlssuite;

#
# TLS_RSA_WITH_AES_256_GCM_SHA384 (RFC 5288): TLS 1.2, RSA key
# transport (no forward secrecy: tls(2) does not offer it unless a
# caller names it), AES-256-GCM, SHA-384 in the PRF.  A record
# carries eight bytes of its nonce, after the four that come with
# the key.
#

include "tlsgcm.m";
	gcm: Tlsgcm;

include "tlssuite.m";

init(): string
{
	gcm = load Tlsgcm Tlsgcm->PATH;
	if(gcm == nil)
		return "rsa-aes-256-gcm-sha384: cannot load " + Tlsgcm->PATH;
	return gcm->init();
}

id(): int
{
	return 16r009D;
}

tls13(): int
{
	return 0;
}

kex(): int
{
	return RSA;
}

hash(): int
{
	return SHA384;
}

keylen(): int
{
	return 32;
}

ivlen(): int
{
	return 4;
}

explicitlen(): int
{
	return 8;
}

taglen(): int
{
	return Tlsgcm->TAGLEN;
}

keysoft(): big
{
	return big 0;
}

keyhard(): big
{
	return big 0;
}

seal(key, nonce, aad, plaintext: array of byte): array of byte
{
	return gcm->seal(key, nonce, aad, plaintext);
}

open(key, nonce, aad, ciphertext: array of byte): array of byte
{
	return gcm->open(key, nonce, aad, ciphertext);
}
