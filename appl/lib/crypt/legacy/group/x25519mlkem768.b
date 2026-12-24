implement Tlsgroup;

#
# X25519MLKEM768 (draft-ietf-tls-ecdhe-mlkem): ML-KEM-768 and X25519
# together.
#	client share:	ML-KEM-768 encapsulation key (1184) || X25519 (32)
#	server share:	ML-KEM-768 ciphertext (1088) || X25519 (32)
#	secret:		ML-KEM's (32) || X25519's (32), the codepoint's order
# The private value is the ML-KEM decapsulation key followed by the
# X25519 key, which is this share's alone.
#

include "sys.m";

include "keyring.m";
	keyring: Keyring;
	IPint: import keyring;

include "tlsgroup.m";

EKLEN: con 1184;	# ML-KEM-768 encapsulation key
CTLEN: con 1088;	# ML-KEM-768 ciphertext
XLEN: con 32;		# an X25519 key, public or private, and its result

init(): string
{
	keyring = load Keyring Keyring->PATH;
	if(keyring == nil)
		return "x25519mlkem768: cannot load Keyring";
	return nil;
}

id(): int
{
	return 16r11EC;
}

clientlen(): int
{
	return EKLEN + XLEN;
}

serverlen(): int
{
	return CTLEN + XLEN;
}

keygen(): (array of byte, array of byte)
{
	ek, sk, xpriv, xpub: array of byte;
	{
		(ek, sk) = keyring->mlkem768_keygen();
		if(ek != nil && sk != nil && (xpriv = randomkey()) != nil)
			xpub = keyring->x25519_base(xpriv);
	} exception {
	"*" =>
		xpub = nil;
	}
	if(ek == nil || sk == nil || len ek != EKLEN || xpriv == nil || xpub == nil || len xpub != XLEN) {
		wipe(sk);
		wipe(xpriv);
		return (nil, nil);
	}
	priv := cat(sk, xpriv);
	wipe(sk);
	wipe(xpriv);
	return (priv, cat(ek, xpub));
}

finish(priv, share: array of byte): array of byte
{
	if(priv == nil || len priv <= XLEN || share == nil || len share != CTLEN + XLEN)
		return nil;
	nsk := len priv - XLEN;
	mss, xss: array of byte;
	{
		mss = keyring->mlkem768_decaps(priv[0:nsk], share[0:CTLEN]);
		xss = keyring->x25519(priv[nsk:], share[CTLEN:]);
	} exception {
	"*" =>
		xss = nil;
	}
	# X25519's all zeros: a point of small order (RFC 8446 §7.4.2)
	if(mss == nil || xss == nil || len xss != XLEN || allzero(xss)) {
		wipe(mss);
		wipe(xss);
		return nil;
	}
	# ML-KEM's secret first, then X25519's
	ss := cat(mss, xss);
	wipe(mss);
	wipe(xss);
	return ss;
}

answer(share: array of byte): (array of byte, array of byte)
{
	if(share == nil || len share != EKLEN + XLEN)
		return (nil, nil);
	ct, mss: array of byte;
	{
		(ct, mss) = keyring->mlkem768_encaps(share[0:EKLEN]);
	} exception {
	"*" =>
		ct = nil;
	}
	if(ct == nil || mss == nil || len ct != CTLEN) {
		wipe(mss);
		return (nil, nil);
	}
	xpriv := randomkey();
	xpub, xss: array of byte;
	if(xpriv != nil) {
		{
			xpub = keyring->x25519_base(xpriv);
			xss = keyring->x25519(xpriv, share[EKLEN:]);
		} exception {
		"*" =>
			xss = nil;
		}
		wipe(xpriv);
	}
	if(xpub == nil || xss == nil || len xpub != XLEN || len xss != XLEN || allzero(xss)) {
		wipe(mss);
		wipe(xss);
		return (nil, nil);
	}
	ss := cat(mss, xss);
	wipe(mss);
	wipe(xss);
	return (cat(ct, xpub), ss);
}

# 32 bytes from the system's generator (libsec's genrandom, the one
# Keyring's own key generation draws on), or nil: see x25519.b.
randomkey(): array of byte
{
	r: ref IPint;
	{
		r = IPint.random(0, 8*XLEN);
	} exception {
	"*" =>
		r = nil;
	}
	if(r == nil)
		return nil;
	b := r.iptobytes();
	r = nil;	# freed here, and its digits cleared (mpfree)
	n := len b;
	if(n > XLEN)
		n = XLEN;
	a := array[XLEN] of {* => byte 0};
	a[XLEN-n:] = b[len b - n:];
	wipe(b);
	return a;
}

cat(a, b: array of byte): array of byte
{
	r := array[len a + len b] of byte;
	r[0:] = a;
	r[len a:] = b;
	return r;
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
