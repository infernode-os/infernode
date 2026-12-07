implement Tlssig;

#
# RSA PKCS #1 v1.5 with SHA-512 by a key of 2048 bits or more:
# X.509's sha512WithRSAEncryption (RFC 4055 5) and TLS 1.2's
# rsa_pkcs1_sha512 (RFC 5246 7.4.1.4.1).  Not a TLS 1.3
# CertificateVerify's (RFC 8446 4.4.3), though TLS 1.3 offers it for
# the signatures in a chain (4.2.3).  It does not sign.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "rsa-pkcs1-sha512: cannot load " + Sigalg->PATH;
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

MINBITS: con 2048;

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
