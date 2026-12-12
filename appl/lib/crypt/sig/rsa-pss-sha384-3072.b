implement Tlssig;

#
# RSA-PSS with SHA-384 by an rsaEncryption key of 3072 bits or more:
# rsa-pss-sha384 with CNSA's key (RFC 9151 5).  CNSA mode takes it.
# It does not sign.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "rsa-pss-sha384-3072: cannot load " + Sigalg->PATH;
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

MINBITS: con 3072;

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
