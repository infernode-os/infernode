implement Tlssig;

#
# ECDSA with SHA-384 by a P-384 key: TLS's ecdsa_secp384r1_sha384
# (RFC 8446 4.2.3), which a TLS 1.3 CertificateVerify may use and a
# TLS 1.2 ServerKeyExchange (RFC 8422 5.4), and X.509's
# ecdsa-with-SHA384 (RFC 5758 3.2).  It signs, with a P-384 private
# scalar. CNSA mode takes it (RFC 9151 5).
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "ecdsa-p384-sha384: cannot load " + Sigalg->PATH;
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
	return 1;
}

key(spki: array of byte): string
{
	return sigalg->eckey(spki, Sigalg->P384);
}

verify(spki, msg, sig: array of byte): string
{
	return sigalg->ecdsaverify(spki, Sigalg->P384, Sigalg->SHA384, msg, sig);
}

signs(key: array of byte): int
{
	return len key == Sigalg->P384;
}

sign(key, msg: array of byte): array of byte
{
	return sigalg->ecdsasign(key, Sigalg->P384, Sigalg->SHA384, msg);
}
