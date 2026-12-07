implement Tlssig;

#
# ECDSA with SHA-256 by a P-256 key: TLS's ecdsa_secp256r1_sha256
# (RFC 8446 4.2.3), which a TLS 1.3 CertificateVerify may use and a
# TLS 1.2 ServerKeyExchange (RFC 8422 5.4), and X.509's
# ecdsa-with-SHA256 (RFC 5758 3.2).  It signs, with a P-256 private
# scalar.
#

include "sigalg.m";
	sigalg: Sigalg;

include "tlssig.m";

init(): string
{
	sigalg = load Sigalg Sigalg->PATH;
	if(sigalg == nil)
		return "ecdsa-p256-sha256: cannot load " + Sigalg->PATH;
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
	return 1;
}

key(spki: array of byte): string
{
	return sigalg->eckey(spki, Sigalg->P256);
}

verify(spki, msg, sig: array of byte): string
{
	return sigalg->ecdsaverify(spki, Sigalg->P256, Sigalg->SHA256, msg, sig);
}

signs(key: array of byte): int
{
	return len key == Sigalg->P256;
}

sign(key, msg: array of byte): array of byte
{
	return sigalg->ecdsasign(key, Sigalg->P256, Sigalg->SHA256, msg);
}
