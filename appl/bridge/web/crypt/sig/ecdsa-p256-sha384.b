implement Tlssig;

#
# ECDSA with SHA-384 by a P-256 key: X.509's ecdsa-with-SHA384 (RFC
# 5758 3.2) under a P-256 issuer, and TLS 1.2's ecdsa with sha384
# (RFC 5246 7.4.1.4.1), where a scheme names the hash alone.  Not
# TLS 1.3's, where 0x0503 names P-384 (RFC 8446 4.2.3).  It does not
# sign.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "ecdsa-p256-sha384: cannot load " + Sigalg->PATH;
	return sigalg->init();
}

id(): int
{
	return 16r0503;
}

oid(): string
{
	return "1.2.840.10045.4.3.3";
}

tls13(): int
{
	return 0;
}

key(spki: array of byte): string
{
	return sigalg->eckey(spki, Sigalg->P256);
}

verify(spki, msg, sig: array of byte): string
{
	return sigalg->ecdsaverify(spki, Sigalg->P256, Sigalg->SHA384, msg, sig);
}

signs(nil: array of byte): int
{
	return 0;
}

sign(nil, nil: array of byte): array of byte
{
	return nil;
}
