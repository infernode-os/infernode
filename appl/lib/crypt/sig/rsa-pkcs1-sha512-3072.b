implement Tlssig;

#
# RSA PKCS #1 v1.5 with SHA-512 by a key of 3072 bits or more: rsa-
# pkcs1-sha512 with CNSA's key (RFC 9151 5), for the signatures in a
# chain.  CNSA mode takes it.  It does not sign.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "rsa-pkcs1-sha512-3072: cannot load " + Sigalg->PATH;
	return sigalg->init();
}

id(): int
{
	return 16r0601;
}

oid(): string
{
	return "1.2.840.113549.1.1.13";
}

tls13(): int
{
	return 0;
}

MINBITS: con 3072;

key(spki: array of byte): string
{
	return sigalg->rsakey(spki, MINBITS);
}

verify(spki, msg, sig: array of byte): string
{
	return sigalg->pkcs1verify(spki, MINBITS, Sigalg->SHA512, msg, sig);
}

signs(nil: array of byte): int
{
	return 0;
}

sign(nil, nil: array of byte): array of byte
{
	return nil;
}
