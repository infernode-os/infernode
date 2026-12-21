implement Tlssig;

#
# ECDSA with SHA-256 by a P-384 key: X.509's ecdsa-with-SHA256 (RFC
# 5758 3.2) under a P-384 issuer, and TLS 1.2's ecdsa with sha256
# (RFC 5246 7.4.1.4.1), where a scheme names the hash alone.  Not
# TLS 1.3's, where 0x0403 names P-256 (RFC 8446 4.2.3).  It does not
# sign.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "ecdsa-p384-sha256: cannot load " + Sigalg->PATH;
	return sigalg->init();
}

id(): int
{
	return 16r0403;
}

oid(): string
{
	return "1.2.840.10045.4.3.2";
}

tls13(): int
{
	return 0;
}

key(spki: array of byte): string
{
	return sigalg->eckey(spki, Sigalg->P384);
}

verify(spki, msg, sig: array of byte): string
{
	return sigalg->ecdsaverify(spki, Sigalg->P384, Sigalg->SHA256, msg, sig);
}

signs(nil: array of byte): int
{
	return 0;
}

sign(nil, nil: array of byte): array of byte
{
	return nil;
}
