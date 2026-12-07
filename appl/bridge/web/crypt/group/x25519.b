implement Tlsgroup;

#
# X25519 (RFC 7748; RFC 8446 §4.2.8.2, §7.4.2): a share is the 32
# bytes of a public key, the secret the 32 of the function's result.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;
	IPint: import keyring;

include "tlsgroup.m";

KEYLEN: con 32;

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "x25519: cannot load Keyring";
	return nil;
}

id(): int
{
	return 16r001D;
}

clientlen(): int
{
	return KEYLEN;
}

serverlen(): int
{
	return KEYLEN;
}

keygen(): (array of byte, array of byte)
{
	priv := randomkey();
	if(priv == nil)
		return (nil, nil);
	pub: array of byte;
	{
		pub = keyring->x25519_base(priv);
	} exception {
	"*" =>
		pub = nil;
	}
	if(pub == nil || len pub != KEYLEN) {
		wipe(priv);
		return (nil, nil);
	}
	return (priv, pub);
}

finish(priv, share: array of byte): array of byte
{
	if(priv == nil || len priv != KEYLEN || share == nil || len share != KEYLEN)
		return nil;
	ss: array of byte;
	{
		ss = keyring->x25519(priv, share);
	} exception {
	"*" =>
		ss = nil;
	}
	# all zeros: the peer's point was of small order (RFC 8446 §7.4.2,
	# RFC 7748 §6.1), and the secret is one anyone knows
	if(ss == nil || len ss != KEYLEN || allzero(ss))
		return nil;
	return ss;
}

answer(share: array of byte): (array of byte, array of byte)
{
	if(share == nil || len share != KEYLEN)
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

# 32 bytes from the system's generator (libsec's genrandom, the one
# Keyring's own key generation draws on), or nil.  No file is held
# open for them: a caller that keeps only the descriptors it names
# (pctl NEWFD) or has no #c in its name space still has a key.
randomkey(): array of byte
{
	r: ref IPint;
	{
		r = IPint.random(0, 8*KEYLEN);
	} exception {
	"*" =>
		r = nil;
	}
	if(r == nil)
		return nil;
	b := r.iptobytes();
	r = nil;	# freed here, and its digits cleared (mpfree)
	n := len b;
	if(n > KEYLEN)
		n = KEYLEN;
	a := array[KEYLEN] of {* => byte 0};
	a[KEYLEN-n:] = b[len b - n:];
	wipe(b);
	return a;
}

allzero(a: array of byte): int
{
	z := 0;
	for(i := 0; i < len a; i++)
		z |= int a[i];
	return z == 0;
}

wipe(a: array of byte)
{
	for(i := 0; i < len a; i++)
		a[i] = byte 0;
}
