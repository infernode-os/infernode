implement Tlsgroup;

#
# secp384r1 (P-384; RFC 8446 §4.2.8.2, §7.4.2): a share is a point,
# uncompressed (0x04, x, y: 97 bytes), the secret the 48 bytes of the
# shared point's x.  Under TLS 1.2 (RFC 8422) the same, as the
# ECDHE premaster secret.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;

include "tlsgroup.m";

POINTLEN: con 97;
PRIVLEN: con 48;

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "secp384r1: cannot load Keyring";
	return nil;
}

id(): int
{
	return 16r0018;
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
		(priv, pub) = keyring->p384_keygen();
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

# p384_ecdh refuses (an exception) what is not a point on the curve,
# or is the point at infinity.
finish(priv, share: array of byte): array of byte
{
	if(priv == nil || len priv != PRIVLEN || share == nil || len share != POINTLEN)
		return nil;
	ss: array of byte;
	{
		ss = keyring->p384_ecdh(priv, share);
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
