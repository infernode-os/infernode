implement Tlssig;

#
# RSA-PSS with SHA-384 by an rsaEncryption key of 2048 bits or more:
# TLS's rsa_pss_rsae_sha384 (RFC 8446 4.2.3), MGF1 with SHA-384 and
# a salt of the digest's length, which a TLS 1.3 CertificateVerify
# may use and a TLS 1.2 ServerKeyExchange.  No certificate's
# signature here is checked with it.  It does not sign.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "rsa-pss-sha384: cannot load " + Sigalg->PATH;
	return sigalg->init();
}

id(): int
{
	return 16r0805;
}

oid(): string
{
	return nil;
}

tls13(): int
{
	return 1;
}

MINBITS: con 2048;

key(spki: array of byte): string
{
	return sigalg->rsakey(spki, MINBITS);
}

verify(spki, msg, sig: array of byte): string
{
	return sigalg->pssverify(spki, MINBITS, Sigalg->SHA384, msg, sig);
}

signs(nil: array of byte): int
{
	return 0;
}

sign(nil, nil: array of byte): array of byte
{
	return nil;
}
