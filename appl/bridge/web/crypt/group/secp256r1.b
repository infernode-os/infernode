implement Tlsgroup;

#
# secp256r1 (P-256; RFC 8446 §4.2.8.2, §7.4.2): a share is a point,
# uncompressed (0x04, x, y: 65 bytes), the secret the 32 bytes of the
# shared point's x.  Under TLS 1.2 (RFC 8422) the same, as the
# ECDHE premaster secret.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;

include "tlsgroup.m";

POINTLEN: con 65;
PRIVLEN: con 32;

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "secp256r1: cannot load Keyring";
	return nil;
}

id(): int
{
	return 16r0017;
}

clientlen(): int
{
	return POINTLEN;
}

serverlen(): int
{
	return POINTLEN;
}

keygen(): (array of byte, array of byte)
{
	priv, pub: array of byte;
	{
		(k, pt) := keyring->p256_keygen();
		priv = k;
		if(k != nil && pt != nil)
			pub = keyring->p256_point_bytes(pt);
	} exception {
	"*" =>
		pub = nil;
	}
	if(priv == nil || pub == nil || len pub != POINTLEN) {
		wipe(priv);
		return (nil, nil);
	}
	return (priv, pub);
}

# The point is checked to be one (0x04, 65 bytes) by p256_make_point
# and to be on the curve by p256_ecdh.
finish(priv, share: array of byte): array of byte
{
	if(priv == nil || len priv != PRIVLEN || share == nil || len share != POINTLEN)
		return nil;
	ss: array of byte;
	{
		pt := keyring->p256_make_point(share);
		if(pt != nil)
			ss = keyring->p256_ecdh(priv, pt);
	} exception {
	"*" =>
		ss = nil;
	}
	return ss;
}

answer(share: array of byte): (array of byte, array of byte)
{
	if(share == nil || len share != POINTLEN)
		return (nil, nil);
	(priv, pub) := keygen();
	if(priv == nil)
		return (nil, nil);
	ss := finish(priv, share);
	wipe(priv);
	if(ss == nil)
		return (nil, nil);
	return (pub, ss);
}

wipe(a: array of byte)
{
	for(i := 0; i < len a; i++)
		a[i] = byte 0;
}
