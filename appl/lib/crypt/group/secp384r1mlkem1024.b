implement Tlsgroup;

#
# SecP384r1MLKEM1024 (draft-ietf-tls-ecdhe-mlkem), the CNSA 2.0
# hybrid: P-384 ECDH and ML-KEM-1024 together.
#	client share:	P-384 point (97) || ML-KEM-1024 encapsulation key (1568)
#	server share:	P-384 point (97) || ML-KEM-1024 ciphertext (1568)
#	secret:		ECDH's (48) || ML-KEM's (32), the codepoint's order
# The private value is the P-384 scalar (48) followed by the ML-KEM
# decapsulation key.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;

include "tlsgroup.m";

POINTLEN: con 97;	# SEC1 uncompressed point (0x04 || x || y)
PRIVLEN: con 48;	# P-384 scalar
EKLEN: con 1568;	# ML-KEM-1024 encapsulation key
CTLEN: con 1568;	# ML-KEM-1024 ciphertext

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "secp384r1mlkem1024: cannot load Keyring";
	return nil;
}

id(): int
{
	return 16r11ED;
}

clientlen(): int
{
	return POINTLEN + EKLEN;
}

serverlen(): int
{
	return POINTLEN + CTLEN;
}

keygen(): (array of byte, array of byte)
{
	ppriv, ppub, ek, sk: array of byte;
	{
		(ppriv, ppub) = keyring->p384_keygen();
		(ek, sk) = keyring->mlkem1024_keygen();
	} exception {
	"*" =>
		ek = nil;
	}
	if(ppriv == nil || ppub == nil || ek == nil || sk == nil ||
	   len ppriv != PRIVLEN || len ppub != POINTLEN || len ek != EKLEN) {
		wipe(ppriv);
		wipe(sk);
		return (nil, nil);
	}
	priv := cat(ppriv, sk);
	wipe(ppriv);
	wipe(sk);
	return (priv, cat(ppub, ek));
}

# p384_ecdh refuses (an exception) what is not a point on the curve,
# or is the point at infinity.
finish(priv, share: array of byte): array of byte
{
	if(priv == nil || len priv <= PRIVLEN || share == nil || len share != POINTLEN + CTLEN)
		return nil;
	ess, mss: array of byte;
	{
		ess = keyring->p384_ecdh(priv[0:PRIVLEN], share[0:POINTLEN]);
		mss = keyring->mlkem1024_decaps(priv[PRIVLEN:], share[POINTLEN:]);
	} exception {
	"*" =>
		mss = nil;
	}
	if(ess == nil || mss == nil) {
		wipe(ess);
		wipe(mss);
		return nil;
	}
	# ECDH's secret first, then ML-KEM's
	ss := cat(ess, mss);
	wipe(ess);
	wipe(mss);
	return ss;
}

answer(share: array of byte): (array of byte, array of byte)
{
	if(share == nil || len share != POINTLEN + EKLEN)
		return (nil, nil);
	ct, mss: array of byte;
	{
		(ct, mss) = keyring->mlkem1024_encaps(share[POINTLEN:]);
	} exception {
	"*" =>
		ct = nil;
	}
	if(ct == nil || mss == nil || len ct != CTLEN) {
		wipe(mss);
		return (nil, nil);
	}
	ppriv, ppub, ess: array of byte;
	{
		(ppriv, ppub) = keyring->p384_keygen();
		if(ppriv != nil && ppub != nil)
			ess = keyring->p384_ecdh(ppriv, share[0:POINTLEN]);
	} exception {
	"*" =>
		ess = nil;
	}
	wipe(ppriv);
	if(ppub == nil || len ppub != POINTLEN || ess == nil) {
		wipe(mss);
		wipe(ess);
		return (nil, nil);
	}
	ss := cat(ess, mss);
	wipe(ess);
	wipe(mss);
	return (cat(ppub, ct), ss);
}

cat(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

wipe(a: array of byte)
{
	for(i := 0; i < len a; i++)
		a[i] = byte 0;
}
